extends Node
const PerfTools := preload("res://scripts/perf_tools.gd")  # the frame-cost probe
## Level of detail for every person in the realm: how often their body moves
## and how often their mind thinks, by how far they are from the camera.
##
## Bodies (people.gd registers each one's player): Godot animates every skeleton
## every frame unless told otherwise, seen or not. Here a person near the camera
## moves every frame, one further off one frame in STRIDE, one past MID one in STRIDE_FAR (with the time it
## skipped, so they keep pace), and one off screen or past sight not at all
## until they come back into view. A person's pose is worked out on a worker thread (Lane).
## Each time a body moves, its state machine also reads how fast the person is
## going (motion.gd), which drives their legs.
##
## Minds (npc_mind.gd hands each BTPlayer over): each person decides once every
## DECIDE_S seconds while on screen (view_tier.gd: off screen or FAR they wait), with the time owed, so their waits and holds keep
## the clock. Staggered by person, so about 1/DECIDE_S of them decide each second and
## never all on one frame; a person new to the realm, or one something just happened to
## (wake), decides at once (Mac, FPS P0, 2026-11-14: "the reaction time is just too much";
## MIND_BUDGET_MS caps their cost). Walking is the mover's, every frame, on screen.

static var NEAR: float = preload("res://scripts/data.gd").num("people", "lod.near", 6.0)  # world units: closer than this, every frame (people.json lod.near)
## Only a body this near the lens casts a shadow (people.json lod.shadow_near): past it a person is a few dozen pixels,
## their shadow a smudge that still cost every shadow split a skinned draw (supervisor, fps: people and town props
## casting shadows). Switched only when it changes (_shading), so a crowd costs no calls standing still.
static var SHADOW_NEAR: float = preload("res://scripts/data.gd").num("people", "lod.shadow_near", 6.0)
static var STRIDE: int = int(preload("res://scripts/data.gd").num("people", "lod.stride", 3))  # further off, one frame in this many (people.json lod.stride)
## Past MID a body is a few dozen pixels: it moves one frame in STRIDE_FAR (people.json lod.mid, lod.stride_far), so
## the crowd across a square costs a fraction of the near ones (2026-12-03, Mac: "use all 32 threads and the GPU,
## nothing heavy on the main thread"; Kingsmere's process frame averaged 146 ms with hundreds of townsfolk posed).
static var MID: float = preload("res://scripts/data.gd").num("people", "lod.mid", 10.0)
static var STRIDE_FAR: int = int(preload("res://scripts/data.gd").num("people", "lod.stride_far", ceili(STRIDE * 1.5)))
## Frames between a body's looks at where it stands (people.json lod.recheck): its every() answer is kept that long,
## and each frame only that share of the realm's bodies is looked at afresh, so a crowd off screen or past sight costs
## nothing a frame (fps round 2026-11-15: 6.5 ms a frame walking every body to find the few that move).
## Beautiful and Finest draw the townsfolk whole (people.json lod_rich): every one in sight animated every frame and
## casting a shadow. Smooth keeps lod.near / lod.shadow_near / lod.stride (the 2026-11-15 fps round's cuts: past 3.5
## nobody had a shadow or a full frame rate, and the nearest the camera comes is 10, so in every view the folk stood
## flat and jerky; the fps was the towns being built, 2026-11-20). main.gd apply_graphics calls this.
static func use_graphics(smooth: bool) -> void:
	var D := preload("res://scripts/data.gd")
	var key := "lod" if smooth else "lod_rich"
	NEAR = D.num("people", key + ".near", D.num("people", "lod.near", 6.0))
	SHADOW_NEAR = D.num("people", key + ".shadow_near", D.num("people", "lod.shadow_near", 6.0))
	STRIDE = int(D.num("people", key + ".stride", D.num("people", "lod.stride", 3)))
	MID = D.num("people", key + ".mid", D.num("people", "lod.mid", 10.0))
	STRIDE_FAR = maxi(STRIDE, int(D.num("people", key + ".stride_far", D.num("people", "lod.stride_far", ceili(STRIDE * 1.5)))))
	VatCrowd.use_graphics(key)
	_seen.clear()  # every body looked at afresh under the new reach


static var RECHECK: int = maxi(1, int(preload("res://scripts/data.gd").num("people", "lod.recheck", 4)))
## A still lens (2026-12-04 frame report: the per-body distance pass ran every frame though nothing had moved): while the
## camera has gone less than STILL_MOVE world units and turned less than STILL_TURN radians since the last pass, and no
## body was handed over, the distance pass (the share of looks, the shadow reach) is skipped and every() keeps its
## answers; one share is still looked at every STILL_EVERY frames, so a walker crossing VatCrowd.AT or into sight is
## caught (people.json lod.still_move, lod.still_turn, lod.still_every).
static var STILL_MOVE: float = preload("res://scripts/data.gd").num("people", "lod.still_move", 0.05)
static var STILL_TURN: float = preload("res://scripts/data.gd").num("people", "lod.still_turn", 0.005)
static var STILL_EVERY: int = maxi(1, int(preload("res://scripts/data.gd").num("people", "lod.still_every", 12)))
static var _still := false  # this frame's lens is still (_lens_still): every() keeps the answers it has
static var _roster := 0  # bodies handed over so far (add): a new one ends a still spell
var _roster_seen := -1
var _lens := Transform3D()  # where the lens stood at the last distance pass
var _lens_fov := -1.0
## Frames the distance pass ran and was skipped: what the probe reads (tools/anim_lod_still_probe.gd).
static var passes := 0
static var skipped := 0
static var DECIDE_S: float = preload("res://scripts/data.gd").num("people", "lod.decide_s", 30.0)  # game seconds between a person's decisions (people.json lod.decide_s)
## Milliseconds of a frame the minds may take (people.json lod.mind_budget_ms): minds due past it wait for the next
## frame, which starts where this one stopped (round robin), so a crowd arriving at once never holds a frame
## (Mac: "too many long running operations"). A mind kept waiting is given all the time it is owed.
## Frames between a waiting mind's looks at whether its body is in sight (people.json lod.mind_look_frames).
static var MIND_LOOK: int = maxi(1, int(preload("res://scripts/data.gd").num("people", "lod.mind_look_frames", 8)))
static var MIND_BUDGET_MS: float = preload("res://scripts/data.gd").num("people", "lod.mind_budget_ms", 3.0)
var _turn := 0  # where in _minds the next frame's thinking starts
static var _woken := {}  # mind instance id -> WeakRef: minds something just happened to, decided first next frame (wake)
const People = preload("res://scripts/people.gd")
## The crowd on the GPU (2026-12-03, Mac: "the RTX PRO 6000 does the work; crowds must be cheap on the CPU without losing
## the look"; "the main thread never calculates"): past VatCrowd.AT (people.json lod.vat, 6 units) a baked townsman is
## an instance of his body's batch skinned on the GPU, his skeleton hidden and his state machine still; a skeleton is
## kept only for the few nearer (or anyone People.keep_whole holds). The old far path (a skeleton posed at a stride
## past MID) is gone for them. A man in the crowd is handed over on this node's RECHECK looks (_pick) and is never walked
## here each frame: vat_crowd.gd writes his place in one batch a frame and steps his machine only when his move changes.
const VatCrowd := preload("res://scripts/vat_crowd.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # on screen and how far out the lens is: the one decider
const BODY_R := 0.22  # a body's height, its sphere for the screen test (head in view, feet not, still seen)

static var _players: Array[WeakRef] = []  # every body handed over: looked at RECHECK frames apart, a share a frame
var _scan := 0  # where in _players this frame's share of looks starts
## Player instance id -> WeakRef: the bodies whose last look found them in sight, so moving (the one answer to "who is
## in view": presence.gd looks round among these, never the whole realm).
static var live := {}
static var _minds: Array[WeakRef] = []
## True while a LOD node is in the tree to tick minds; minds handed over without
## one keep their own clock (tools, close-up stages built alone).
static var ticking := false
## Every person, near or far, every frame: the measuring probe's reference (mind_probe.gd --flat).
static var flat := false
## Bodies moved and minds ticked so far: the work done, which the probe reads
## (wall-clock shares swing with whatever else the machine is doing).
static var moved := 0
static var thought := 0


## `reach`: how far off it still moves, as far as it's drawn (a horse or a farm beast is drawn further
## than a person, People.SEEN_TO: past it, it stood frozen in batch 7's paddock and levy shots).
static func add(player: AnimationMixer, reach := -1.0) -> void:
	player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	if reach > 0.0:
		player.set_meta("lod_reach", reach)
	_players.append(weakref(player))
	_roster += 1
	# The meshes its shadow is switched on (_shade), found once here as the body is made, never in a frame's pass.
	var body := player.get_parent()
	_meshes[player.get_instance_id()] = body.find_children("*", "GeometryInstance3D", true, false) if body else []
	# A person's skeleton is hidden until his first pose (posed): he is never drawn in his bind pose while he waits
	# his turn, and his first pose is paced (_queue) or never made at all if the GPU crowd draws him (vat_crowd.gd).
	if ticking and body and player.has_method("track"):
		var sk := body.find_child("GeneralSkeleton", true, false) as Node3D
		if sk:
			player.set_meta(&"unposed", true)
			sk.visible = false


## His first pose is made: his skeleton is shown, unless the crowd draws him (vat_crowd.gd hides it while he is in it).
## people.gd release calls it too, for a body a close-up stage drives itself.
static func posed(player: AnimationMixer, shown := true) -> void:
	if not player.has_meta(&"unposed"):
		return
	player.remove_meta(&"unposed")
	var body := player.get_parent()
	var sk := body.find_child("GeneralSkeleton", true, false) as Node3D if shown and body else null
	if sk:
		sk.visible = true


## A person's mind thinks by distance from now on. False (and the mind keeps its
## own clock) when nothing is here to tick it.
static func add_mind(mind: BTPlayer) -> bool:
	if not ticking:
		return false
	mind.update_mode = BTPlayer.MANUAL
	_minds.append(weakref(mind))
	return true


var _shading := {}  # player instance id -> casting now
static var _meshes := {}  # player instance id -> the body's meshes as it was made (add)
var _owed := {}  # player instance id -> time it hasn't been given yet
var _mind_owed := {}  # mind instance id -> time it hasn't been given yet; a new mind starts on its own phase of DECIDE_S


var _crowd: VatCrowd  # the crowd's batches (vat_crowd.gd)
var _whole := {}  # player instance id -> WeakRef: the live bodies with skeletons, the ones walked every frame
## Townsmen who are only their record (People.hollow; Mac 2026-12-04: "crowds on the GPU, nothing built on the main
## thread"): looked at RECHECK frames apart as the bodies are. Past the ring and in sight the crowd draws them; inside
## it they are made whole (People.whole), a few a frame on the staging pot. A whole townsman the crowd has taken in is
## made his record again, paced the same way.
static var _shells: Array[WeakRef] = []
var _shell_scan := 0
var _to_whole := {}  # person instance id -> WeakRef: inside the ring, to be made whole
var _to_hollow := {}  # person instance id -> WeakRef: drawn by the crowd, to be made his record


## A townsman who is only his record now (People.hollow): looked at here from now on.
static func add_shell(person: Node3D) -> void:
	_shells.append(weakref(person))


func _enter_tree() -> void:
	process_priority = 100  # after the movers: a body is turned and its legs read the ground once it has moved this frame
	ticking = true
	if _crowd == null:
		_crowd = VatCrowd.new()
		_crowd.name = "FarCrowd"
		add_child(_crowd)
	# The bakes are read when a body first comes into the crowd (VatCrowd.takes: _ready_for), not all at boot: ~140 MB of
	# video memory at the title with no crowd on screen (W15 census, 2026-12-05).
	preload("res://scripts/people.gd").warm_measures()  # every body's stand, kneel, stride and height measured on Jobs now, never by its first maker


## Leaving: every mind goes back to its own clock, so nobody freezes.
func _exit_tree() -> void:
	ticking = false
	live.clear()
	_whole.clear()
	for w in _minds:
		var m: BTPlayer = w.get_ref()
		if m != null:
			m.update_mode = BTPlayer.IDLE
	_minds.clear()


func _process(delta: float) -> void:
	var vp := get_viewport()
	var cam := vp.get_camera_3d()
	# Minds first, then bodies: whatever a mind sets this frame (a facing, a
	# step) is turned and posed by the body's motion in the same frame, never
	# shown raw for a frame (a turn snap).
	if not PerfTools.probing:
		_think(delta, vp, cam)
		_animate(delta, vp, cam)
		return
	var t0 := Time.get_ticks_usec()
	_think(delta, vp, cam)
	var t1 := Time.get_ticks_usec()
	_animate(delta, vp, cam)
	PerfTools.add("minds", t1 - t0)  # its shares of the frame (GOC_PERF_PROBE)
	PerfTools.add("anim_lod", Time.get_ticks_usec() - t1)


## How often a person at this distance is seen to: 1 every frame, n one frame in
## n, 0 out of sight (off screen or past People.SEEN_TO).
## Asked up to three times a frame for each person (their mind, their legs, their mover: moves_now),
## so worked out once and kept RECHECK frames (_seen: body key -> [frame looked, answer]); the legs and the mover
## read the same answer, so a stride and the ground it covers stay on the same frames.
static var _seen := {}
static func every(cam: Camera3D, body: Node3D, reach := -1.0) -> int:
	if flat:
		return 1
	var key := _key(body, reach)
	var was: Array = _seen.get(key, [])
	if not was.is_empty() and fresh(int(was[0])):
		return was[1]
	return _look(cam, body, reach, key)


## Whether an answer looked at on frame `looked` still stands (RECHECK frames, or while the lens is still); -1: never
## looked. every() keeps its answers by body; a Mover crowd (mover.gd Crowd, a battle's men held as data) keeps its men's
## itself and asks the same two things: fresh(), else sight() at his place.
static func fresh(looked: int) -> bool:
	return looked >= 0 and (_still or Engine.get_process_frames() - looked < RECHECK)


## every()'s answer for a body standing at `at` (world): 1 every frame, n one frame in n, 0 out of sight.
static func sight(cam: Camera3D, at: Vector3, reach := -1.0) -> int:
	var d := (at + Vector3(0, 0.1, 0)).distance_to(cam.global_position)
	if d > (reach if reach > 0.0 else People.SEEN_TO) or ViewTier.of(at, BODY_R) <= ViewTier.FAR:
		return 0  # past where a body is drawn, off screen, or the lens out at FAR (view_tier.gd): nothing moves
	if d < NEAR:
		return 1
	return STRIDE if d < MID else STRIDE_FAR


## A body asked about with a reach of its own (a horse, a beast) is kept apart from the same body asked about by its mover.
static func _key(body: Node3D, reach: float) -> int:
	var id := body.get_instance_id()
	return ~id if reach > 0.0 else id


static func _look(cam: Camera3D, body: Node3D, reach: float, key: int) -> int:
	var n := _every(cam, body, reach)
	_seen[key] = [Engine.get_process_frames(), n]
	return n


static func _every(cam: Camera3D, body: Node3D, reach: float) -> int:
	return sight(cam, body.global_position, reach)


## Each frame a share of the bodies (1 in RECHECK) is looked at afresh: in sight it joins the live ones, out of it
## it leaves them. Only the live ones are walked every frame, to move on their frames with the time they are owed.
func _animate(delta: float, vp: Viewport, cam: Camera3D) -> void:
	_crowd.cast_shadow = VatCrowd.AT < SHADOW_NEAR
	_pick(delta, vp, cam)
	_rest_lanes()
	_crowd.flush()


## The bodies to move this frame, each turned and its legs read (on the main thread: that reads and sets the scene);
## their poses are handed to their lanes (_queue), worked out on every core at the start of the next frame.
func _pick(delta: float, vp: Viewport, cam: Camera3D) -> void:
	var frame := Engine.get_process_frames()
	_still = _lens_still(cam)
	var looks := not _still or frame % STILL_EVERY == 0
	if _still:
		skipped += 1
	else:
		passes += 1
	var count := _players.size()
	var share := mini(count, ceili(float(count) / RECHECK)) if looks else 0
	for k in share:
		if _players.is_empty():
			break
		if _scan >= _players.size():
			_scan = 0
			_forget(frame)
		var w: WeakRef = _players[_scan]
		var p: AnimationMixer = w.get_ref()
		if p == null:
			_players[_scan] = _players[-1]  # gone: the last takes its place, looked at in its turn
			_players.pop_back()
			continue
		_scan += 1
		var body := p.get_parent() as Node3D
		var id := p.get_instance_id()
		if body == null or cam == null or p.get_viewport() != vp:
			live[id] = w  # a close-up stage's own camera: moved every frame, as before
			_whole[id] = w
			continue
		var reach := float(p.get_meta("lod_reach", -1.0))
		if _look(cam, body, reach, _key(body, reach)) > 0:
			live[id] = w
			# Past VatCrowd.AT: the crowd draws him on the GPU and his tree is never posed or walked here (vat_crowd.gd).
			if reach <= 0.0 and _crowd.takes(body, cam) and _crowd.enter(body):
				_whole.erase(id)
				_owed.erase(id)
				if body.has_meta(&"made"):
					_to_hollow[body.get_instance_id()] = weakref(body)
				continue
			if _crowd.has(body):
				_owed[id] = float(_owed.get(id, 0.0)) + _crowd.release(body)  # near again: his tree catches up on the time it stood still
			_whole[id] = w
		elif live.has(id):
			live.erase(id)
			_whole.erase(id)
			_owed.erase(id)
			_crowd.release(body)  # out of sight: whole again, nothing drawn for him
	_look_shells(looks, vp, cam)
	_reshape()
	for id in _whole.keys():
		var p: AnimationMixer = _whole[id].get_ref()
		if p == null:
			live.erase(id)
			_whole.erase(id)
			_owed.erase(id)
			_shading.erase(id)
			continue
		var body := p.get_parent() as Node3D
		if body == null or not body.is_inside_tree() or not body.is_visible_in_tree() or not p.active:
			continue
		# Close-up stages (a lord's portrait, a duel) have cameras of their own.
		if cam == null or p.get_viewport() != vp:
			_queue(p, delta)
			continue
		var reach := float(p.get_meta("lod_reach", -1.0))
		var n := every(cam, body, reach)
		if n == 0:
			live.erase(id)
			_whole.erase(id)
			_owed.erase(id)
			continue
		if PerfTools.probing and n != 1:
			PerfTools.seen_clip(People.clip(body))  # the ring's clips, counted for the VAT bake's list (perf.log)
		var owed: float = _owed.get(id, 0.0) + delta
		var turn: bool = n == 1 or (frame + id) % n == 0  # the same frames moves_now gives the body's mover
		if looks:
			_shade(id, body.global_position.distance_to(cam.global_position) < SHADOW_NEAR)
		if turn and _queue(p, owed):
			_owed.erase(id)
		else:
			_owed[id] = owed


## This frame's share of the townsmen who are only their record: in sight past the ring the crowd draws them, out of
## sight nothing does, inside the ring (or held whole) they are to be made whole.
func _look_shells(looks: bool, vp: Viewport, cam: Camera3D) -> void:
	var count := _shells.size()
	var share := mini(count, ceili(float(count) / RECHECK)) if looks else 0
	for k in share:
		if _shells.is_empty():
			break
		if _shell_scan >= _shells.size():
			_shell_scan = 0
		var body: Node3D = _shells[_shell_scan].get_ref()
		if body == null or People.motion(body) != null or People.gait(body) == null:
			_shells[_shell_scan] = _shells[-1]  # gone, or whole again: the last takes its place
			_shells.pop_back()
			continue
		_shell_scan += 1
		if cam == null or body.get_viewport() != vp or not body.is_inside_tree():
			continue
		if _look(cam, body, -1.0, _key(body, -1.0)) == 0:
			_crowd.release(body)  # out of sight: nothing drawn for him
		elif not (_crowd.takes(body, cam) and _crowd.enter(body)):
			_to_whole[body.get_instance_id()] = weakref(body)


## Townsmen made whole (inside the ring) and made their record (drawn by the crowd), each on the frame's staging pot.
func _reshape() -> void:
	for id in _to_whole.keys():
		if not ViewTier.spend_ok(&"people.whole"):
			break
		var body: Node3D = _to_whole[id].get_ref()
		_to_whole.erase(id)
		if body == null or not body.is_inside_tree() or People.motion(body) != null:
			continue
		var owed := _crowd.release(body)
		if People.whole(body):
			var mo := People.motion(body)
			_owed[mo.get_instance_id()] = owed  # his picture catches up on the time he was only his record
	for id in _to_hollow.keys():
		if not ViewTier.spend_ok(&"people.hollow"):
			break
		var body: Node3D = _to_hollow[id].get_ref()
		_to_hollow.erase(id)
		if body == null or not body.is_inside_tree() or not _crowd.drawn(body):
			continue
		var mo := People.motion(body)
		if mo == null:
			continue
		var pid := mo.get_instance_id()
		_crowd.hollowed(body)
		if People.hollow(body):
			for d in [live, _whole, _owed, _shading, _meshes, _lanes, _cold, _ran, _ran_now]:
				d.erase(pid)
			add_shell(body)


## Whether the lens is where it stood at the last distance pass (within STILL_MOVE and STILL_TURN, the same zoom) and no
## body has been handed over since; when it is not, this frame's pass is the new mark.
func _lens_still(cam: Camera3D) -> bool:
	if cam == null:
		return false
	var xf := cam.global_transform
	var same := _roster == _roster_seen and absf(cam.fov - _lens_fov) < 0.01 \
		and xf.origin.distance_squared_to(_lens.origin) < STILL_MOVE * STILL_MOVE \
		and xf.basis.z.normalized().distance_to(_lens.basis.z.normalized()) < STILL_TURN
	if not same:
		_lens = xf
		_lens_fov = cam.fov
		_roster_seen = _roster
	return same


## Once round all the bodies: answers no one has asked for in a while (bodies gone) are dropped, and shading kept only
## for the living.
func _forget(frame: int) -> void:
	var keep := RECHECK * 8 * (STILL_EVERY if _still else 1)  # a still lens looks a share every STILL_EVERY frames
	for key in _seen.keys():
		if frame - int(_seen[key][0]) > keep:
			_seen.erase(key)
	for id in _shading.keys():
		if not live.has(id) and not is_instance_valid(instance_from_id(id)):
			_shading.erase(id)
	for id in _meshes.keys():
		if not is_instance_valid(instance_from_id(id)):
			_meshes.erase(id)
	for id in _mind_look.keys():
		if frame - int(_mind_look[id][0]) > MIND_LOOK * 8:
			_mind_look.erase(id)
	for id in _lanes.keys():
		if not is_instance_valid(_lanes[id]):
			_lanes.erase(id)
			_cold.erase(id)


## A body casts a shadow near the lens and none past SHADOW_NEAR; its meshes were found as it was made (add).
func _shade(id: int, near: bool) -> void:
	if _shading.has(id) and bool(_shading[id]) == near:
		return
	_shading[id] = near
	var cast := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if near else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for g in _meshes.get(id, []):
		if is_instance_valid(g):
			(g as GeometryInstance3D).cast_shadow = cast


## Something happened to this person (a stimulus near them, a call to meet: awareness.gd): they decide next frame,
## ahead of the round robin and its budget, with all the time they are owed (Mac: "the reaction time is just too much").
static func wake(mind: BTPlayer) -> void:
	_woken[mind.get_instance_id()] = weakref(mind)


func _think(delta: float, vp: Viewport, cam: Camera3D) -> void:
	var now := {}  # the woken, decided this frame before the rest
	# The woken share the frame's budget, first: a stimulus by a crowd woke dozens at once, all decided in one frame
	# (Godot's profiler in play, 2026-11-19: _think 16 ms a frame on a 3 ms budget). Those past it decide next frame,
	# still ahead of the round robin.
	var until := Time.get_ticks_usec() + int(MIND_BUDGET_MS * 1000.0)
	var later := {}
	for id in _woken:
		if Time.get_ticks_usec() > until:
			later[id] = _woken[id]
			continue
		var wm: BTPlayer = _woken[id].get_ref()
		if wm == null or not wm.is_inside_tree() or not wm.active or not wm.can_process() or wm.get_parent() == null:
			continue
		_update(wm, float(_mind_owed.get(id, 0.0)) + delta)
		thought += 1
		_mind_owed[id] = 0.0
		now[id] = true
	_woken = later
	var keep: Array[WeakRef] = []
	var count := _minds.size()
	var start := _turn % maxi(count, 1)
	var spent := false
	for k in count:
		var i := (start + k) % count
		var w: WeakRef = _minds[i]
		var m: BTPlayer = w.get_ref()
		if m == null:
			continue
		keep.append(w)
		var body := m.get_parent() as Node3D
		var id := m.get_instance_id()
		if now.has(id):
			continue  # decided this frame, woken
		# Paused with its town or system (the intro, the perf cycle): as its own clock would be.
		if body == null or not m.is_inside_tree() or not m.active or not m.can_process():
			_mind_owed.erase(id)
			continue
		var fresh := not _mind_owed.has(id)
		var owed: float = delta if fresh else float(_mind_owed[id]) + delta
		if not fresh and (owed < DECIDE_S or _unseen(id, body)):
			_mind_owed[id] = owed  # off screen or the lens out at FAR: it thinks with all it is owed once seen
			continue
		if not spent and Time.get_ticks_usec() > until:
			spent = true
			_turn = keep.size() - 1  # the next frame starts with this one
		if spent:
			if not fresh:
				_mind_owed[id] = owed  # still due: decides next frame with all it is owed
			continue
		_update(m, owed)
		thought += 1
		# New: then on a phase of its own (its id spread over DECIDE_S); else from now.
		_mind_owed[id] = fposmod(float(id) * 0.6180339, 1.0) * DECIDE_S if fresh else 0.0
	if not spent:
		_turn = 0
	_minds = keep


## One mind's turn; under GOC_PERF_PROBE a turn past 5 ms is named by its tree (mind.slow.<tree>), so the one long
## decision that blows the frame's budget (minds max 64 ms in play12, 2026-12-05) is found by name.
static func _update(m: BTPlayer, dt: float) -> void:
	if not PerfTools.probing:
		m.update(dt)
		return
	var t0 := Time.get_ticks_usec()
	m.update(dt)
	var spent := Time.get_ticks_usec() - t0
	if spent > 5000:
		# By the work it is at (its post: npc_mind.gd sets it), else its tree's file, else what its tree is built of.
		var body := m.get_parent()
		var bt: BehaviorTree = m.behavior_tree
		var name := String(body.get_meta(&"post", "")) if body else ""
		if name == "" and bt:
			name = bt.resource_path.get_file().get_basename() if bt.resource_path != "" else "%s/%d" % [bt.root_task.get_class() if bt.root_task else "?", bt.root_task.get_child_count() if bt.root_task else 0]
		PerfTools.add("mind.slow." + name, spent)
		if spent > 50000 and m.get_bt_instance():
			print("MIND-SLOW %.1f ms %s: %s" % [spent / 1000.0, name, _chain(m.get_bt_instance().get_root_task())])


## The tasks that ran in a mind's last update, root to leaf (the probe's MIND-SLOW line): each ticked task's class,
## its own name where it has one, and its status.
static func _chain(t: BTTask, depth := 0) -> String:
	if t == null or depth > 12:
		return ""
	var sc: Script = t.get_script()
	var me := "%s/%s[%d]" % [t.get_task_name(), sc.get_global_name() if sc and sc.get_global_name() != "" else (sc.resource_path.get_file() if sc else t.get_class()), t.get_status()]
	var out := []
	for i in t.get_child_count():
		var c := t.get_child(i)
		if c.get_status() != BTTask.FRESH:
			out.append(_chain(c, depth + 1))
	return me + ("{" + ", ".join(out) + "}" if not out.is_empty() else "")


## Whether a mind's body is off screen or the lens out at FAR (view_tier.gd), looked at afresh once in MIND_LOOK
## frames: a crowd kept waiting off screen cost a frustum test each, every frame (Godot's profiler in play, 2026-11-19).
var _mind_look := {}  # mind instance id -> [frame looked, unseen]
func _unseen(id: int, body: Node3D) -> bool:
	var f := Engine.get_process_frames()
	var was: Array = _mind_look.get(id, [])
	if not was.is_empty() and f - int(was[0]) < MIND_LOOK:
		return was[1]
	var out := ViewTier.of(body.global_position, BODY_R) <= ViewTier.FAR
	_mind_look[id] = [f, out]
	return out


## Whether a person's body is moved this frame: their mover (villagers.gd) moves
## them on the same frames as their legs, so a stride never plays while the body
## waits for its turn (feet sliding). Bodies with no motion of their own: always.
static func moves_now(body: Node3D) -> bool:
	if flat or body == null:
		return true
	var mo: Object = body.get_node_or_null("Motion")
	if mo == null and body.has_meta(&"gait"):
		mo = body  # a townsman who is only his record moves on his own frames, as a whole one does
	elif mo == null or not mo is AnimationMixer:
		return true
	var vp := body.get_viewport()
	var cam := vp.get_camera_3d() if vp else null
	if cam == null:
		return true
	var n := every(cam, body)
	if n == 0:
		return false  # out of sight: not moved at all; the walk goes on from where it was once seen (FPS P0)
	return n == 1 or (Engine.get_process_frames() + mo.get_instance_id()) % n == 0


## A body moves by the time it's owed: legs read the ground covered (motion.gd) here on the main thread, then its
## state machine plays at the pace of its current move. A horse's or a beast's AnimationPlayer is posed here; a
## person's state machine (motion.gd) is handed to its lane (Lane), posed on a worker thread.
## False when his first pose waits for a later frame (the time stays owed: _pick keeps it).
func _queue(p: AnimationMixer, dt: float) -> bool:
	moved += 1
	if not p.has_method("track"):
		_advance(p, dt)
		return true
	var id := p.get_instance_id()
	var had: Variant = _lanes.get(id)  # untyped: a freed lane in a typed variable is a script error, not a null
	var fresh: bool = had == null or not is_instance_valid(had)
	# A first pose builds the tree's caches on the main thread (~1 ms each): a few a frame on the staging pot, never a
	# town's worth at once (2026-12-04 frame log: anim_lod 4.3 s in one frame as towns arrived). One waiting keeps his
	# time owed, his lane idle, and stays hidden (add) or in his last pose.
	if (fresh or _cold.has(id)) and not ViewTier.spend_ok(&"anim_lod.pose"):
		if not fresh:
			(had as Lane).set_process(false)
		return false
	var tt := Time.get_ticks_usec() if PerfTools.probing else 0
	p.track(dt)
	if PerfTools.probing:
		PerfTools.add("anim_lod.track", Time.get_ticks_usec() - tt)
	var step := dt * float(p.get("speed"))
	var tl := Time.get_ticks_usec() if PerfTools.probing else 0
	var lane: Lane = _lane(p) if fresh else had
	if PerfTools.probing:
		PerfTools.add("anim_lod.lane", Time.get_ticks_usec() - tl)
	if _cold.has(id):
		_cold.erase(id)
		var tc := Time.get_ticks_usec() if PerfTools.probing else 0
		p.advance(step + lane.dt)  # builds its caches here, where it may look its skeleton up
		if PerfTools.probing:
			PerfTools.add("anim_lod.cold", Time.get_ticks_usec() - tc)
		lane.dt = 0.0
		posed(p)
		return true
	lane.dt += step
	if not lane.is_processing():
		lane.set_process(true)
	_ran_now[id] = lane
	return true


## Every person's poses on every core (2026-12-03, Mac: "use all 32 threads and the GPU, nothing heavy on the main
## thread"). Godot's profiler in Kingsmere: anim_lod._pose 3 ms plus most of a 146 ms frame in the engine posing
## hundreds of townsfolk's AnimationTrees and skeletons, all on the main thread.
## Each person's state machine (motion.gd) is its own scene thread group (Node.PROCESS_THREAD_GROUP_SUB_THREAD), and
## its lane, an internal child, advances it there by the time the main thread worked out (_queue). Godot runs every
## sub-thread group at once on its WorkerThreadPool, the main thread waiting, so nothing else in the scene moves
## meanwhile. Inside its own group a tree may emit its signals, which is what sank the plain WorkerThreadPool tried on
## 2026-11-19 (16,130 "can't call emit_signalp()" errors, the folk in T-pose). The tree writes only its own skeleton's
## bones; the skeleton queues its update on the main group's locked call queue. Order -1: the groups run before the
## main group in a frame, so that queue is flushed, and the skin drawn, in the same frame as the pose.
## Only the state machine is threaded, never the whole town: a person's mover, mind and timers read the navigation
## and shared tables, which only the main thread may touch.
## A tree builds its track caches by looking its skeleton up by node path, which only the main thread may do: a tree
## new to its lane, or whose caches Godot dropped (caches_cleared, a new move or library), is posed once here (_cold).
class Lane extends Node:
	var mixer: AnimationMixer
	var dt := 0.0  # the time owed, set on the main thread, spent on the group's worker

	func _ready() -> void:
		set_process(dt > 0.0)

	func _process(_delta: float) -> void:
		if dt <= 0.0 or mixer == null:
			return
		var t := dt
		dt = 0.0
		mixer.advance(t)


var _lanes := {}  # state machine instance id -> its Lane
static var _cold := {}  # state machine instance id -> true: its caches are built on the main thread before a worker poses it
var _ran := {}  # lanes given time last frame: those given none this frame stop processing (_rest_lanes)
var _ran_now := {}


func _lane(p: AnimationMixer) -> Lane:
	var id := p.get_instance_id()
	if p.process_thread_group != Node.PROCESS_THREAD_GROUP_SUB_THREAD:
		p.process_thread_group_order = -1
		p.process_thread_group = Node.PROCESS_THREAD_GROUP_SUB_THREAD
	var lane := Lane.new()
	lane.name = "LodLane"
	lane.mixer = p
	p.add_child(lane, false, Node.INTERNAL_MODE_BACK)  # internal: never duplicated or kept with a Life (people_store.gd)
	_lanes[id] = lane
	_cold[id] = true
	for sig in [&"caches_cleared", &"animation_list_changed", &"animation_libraries_updated"]:
		if not p.is_connected(sig, _chill.bind(id)):
			p.connect(sig, _chill.bind(id))
	return lane


static func _chill(id: int) -> void:
	_cold[id] = true


## A lane given no time this frame stops processing, so a strided or unseen body's group costs the workers nothing.
## Switched on the main thread only, and only when it changes.
func _rest_lanes() -> void:
	for id in _ran:
		if not _ran_now.has(id):
			var lane: Variant = _ran[id]
			if is_instance_valid(lane) and (lane as Lane).dt <= 0.0:
				(lane as Lane).set_process(false)
	var was := _ran
	_ran = _ran_now
	_ran_now = was
	_ran_now.clear()


static func _advance(p: AnimationMixer, dt: float) -> void:
	p.advance(dt * float(p.get("speed")) if p is AnimationTree and p.get("speed") != null else dt)

