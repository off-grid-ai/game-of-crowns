extends AnimationTree
## The picture of how a person moves, while he is near the lens: Godot's animation state machine
## (AnimationTree + AnimationNodeStateMachine) applying what his gait (gait.gd, the one decider, his meta "gait")
## decides. It decides nothing itself: gait.gd calls _show* as it decides, and every move asked of him goes to the
## gait (People.play, once, repeat, die). Past the ring he has no picture at all (vat_crowd.gd draws him from his gait).
##
## The machine: loop_a/b, once_a/b, hold_a/b, rest (a blend space from stance through a walk to a run, a load in the
## arms over it), dead; a gesture's OneShot over the upper body on top. Two slots of each kind, used in turn, so the
## machine always cross-fades from one move into the next (even the same move again) and never snaps. Each move is its
## own node with its own loop setting: the shared clips are never changed.

const Gait := preload("res://scripts/gait.gd")
static var XFADE: float = preload("res://scripts/data.gd").num("people", "steer.xfade", 0.2)  # between moves (people.json steer.xfade; Mac: changes of action must blend, never snap)
static var XFADE_HIT: float = preload("res://scripts/data.gd").num("people", "motion.xfade_hit", 0.1)  # (people.json motion.xfade_hit) into a blow, a reel or a fall: fast, it's a shock
static var XFADE_STAND: float = preload("res://scripts/data.gd").num("people", "motion.xfade_stand", 0.45)  # (people.json motion.xfade_stand) between two standing moves, slow enough that feet planted apart don't skid across
static var SETTLE: float = Gait.SETTLE
static var STEP_FLOOR: float = Gait.STEP_FLOOR
static var STEP_CEIL: float = Gait.STEP_CEIL
const RUNS := Gait.RUNS
const WALKS := Gait.WALKS
const LOW := Gait.LOW
const MOVING := Gait.MOVING
## The body above the hips, for a gesture over the legs (with ARMS).
const UPPER := ["Spine", "Chest", "UpperChest", "Neck", "Head"]
const ARMS := ["LeftShoulder", "LeftUpperArm", "LeftLowerArm", "LeftHand", "RightShoulder", "RightUpperArm", "RightLowerArm", "RightHand",
	"LeftThumbMetacarpal", "LeftThumbProximal", "LeftThumbDistal", "LeftIndexProximal", "LeftIndexIntermediate", "LeftIndexDistal",
	"LeftMiddleProximal", "LeftMiddleIntermediate", "LeftMiddleDistal", "LeftRingProximal", "LeftRingIntermediate", "LeftRingDistal",
	"LeftLittleProximal", "LeftLittleIntermediate", "LeftLittleDistal", "RightThumbMetacarpal", "RightThumbProximal", "RightThumbDistal",
	"RightIndexProximal", "RightIndexIntermediate", "RightIndexDistal", "RightMiddleProximal", "RightMiddleIntermediate", "RightMiddleDistal",
	"RightRingProximal", "RightRingIntermediate", "RightRingDistal", "RightLittleProximal", "RightLittleIntermediate", "RightLittleDistal"]

var gait: Gait  # what he does: this only draws it
var _nodes := {}  # state name -> its AnimationNodeAnimation
var _sm: AnimationNodeStateMachine
var _go: AnimationNodeStateMachinePlayback
var _feet: AnimationNodeBlendSpace1D  # the rest state: stance, walk, run
var _legs := {}  # "stand", "walk", "run" -> their AnimationNodeAnimation
var _carry: AnimationNodeAnimation  # the arms' load over the legs, when carrying
var _sk: Node3D = null  # the body's skeleton, whose size in the world sizes the stride
var _at := "parameters/"  # where the state machine's parameters live (under "sm/": the gesture sits over the state machine)
var _gesture: AnimationNodeAnimation  # the upper body's one-shot move

# His gait's, read and set through the picture by callers that hold it (People.motion, spacing, the minds, probes).
var speed: float:
	get: return gait.speed if gait else 1.0
	set(v):
		if gait:
			gait.speed = v
var strides: Dictionary:
	get: return gait.strides if gait else {}
	set(v):
		if gait:
			gait.strides = v
var errand_load: String:
	get: return gait.errand_load if gait else ""
	set(v):
		if gait:
			gait.errand_load = v
var _pace: float:
	get: return gait._pace if gait else 0.0
var _last: Vector3:
	get: return gait._last if gait else Vector3.INF
	set(v):
		if gait:
			gait._last = v
var _yaw: float:
	get: return gait._yaw if gait else INF
var _held_for: String:
	get: return gait._held_for if gait else ""


## A person's picture: the machine built, the moves from their AnimationPlayer's library, and his gait drawn from
## where it stands (`g`, his own already when he comes near; a new one with `stance` when he is made whole at once).
func setup(player: AnimationPlayer, stance: String, g: Gait = null) -> void:
	name = "Motion"
	_sm = AnimationNodeStateMachine.new()
	for st in Gait.STATES + ["dead"]:
		if st == "rest":
			continue
		var n := AnimationNodeAnimation.new()
		_nodes[st] = n
		_sm.add_node(st, n)
	# On their feet: stance at a standstill, the walk at a walking pace, the run
	# beyond; the blend between them follows the ground covered.
	_feet = AnimationNodeBlendSpace1D.new()
	_feet.min_space = 0.0
	_feet.max_space = Gait.RUN_PACE * 1.2  # _show_fit sets it to this body's own run
	# Walk and run kept in step: their cycles time-scaled to one (Godot 4.7).
	_feet.sync_mode = AnimationNodeBlendSpace1D.SYNC_MODE_CYCLIC_MUTABLE
	for leg in [["stand", 0.0], ["walk", Gait.WALK_PACE], ["run", Gait.RUN_PACE]]:
		var n := AnimationNodeAnimation.new()
		_legs[leg[0]] = n
		_feet.add_blend_point(n, leg[1], -1, StringName(leg[0]))
	_nodes["rest"] = _legs["stand"]
	# The legs, with a load in the arms over them when there is one.
	var rest := AnimationNodeBlendTree.new()
	rest.add_node("feet", _feet)
	_carry = AnimationNodeAnimation.new()
	rest.add_node("carry", _carry)
	var mix := AnimationNodeBlend2.new()
	mix.filter_enabled = true
	for b in ARMS:
		mix.set_filter_path(NodePath("%GeneralSkeleton:" + b), true)
	rest.add_node("mix", mix)
	rest.connect_node("mix", 0, "feet")
	rest.connect_node("mix", 1, "carry")
	rest.connect_node("output", 0, "mix")
	_sm.add_node("rest", rest)
	for a in Gait.STATES:
		for b in Gait.STATES:
			if a == b:
				continue
			var t := AnimationNodeStateMachineTransition.new()
			t.xfade_time = XFADE
			if b == "rest" and a.begins_with("once"):
				# A one-off move, done: back to the ready stance on its own.
				t.switch_mode = AnimationNodeStateMachineTransition.SWITCH_MODE_AT_END
				t.advance_mode = AnimationNodeStateMachineTransition.ADVANCE_MODE_AUTO
			elif b.begins_with("once") or b.begins_with("hold"):
				t.xfade_time = XFADE_HIT
			elif b.begins_with("loop") and (a.begins_with("loop") or a == "rest"):
				t.xfade_time = XFADE_STAND
			_sm.add_transition(a, b, t)
		# Anything can end in death; nothing comes back from it.
		var die := AnimationNodeStateMachineTransition.new()
		die.xfade_time = XFADE_HIT
		_sm.add_transition(a, "dead", die)
	# A gesture (a nod, a wave) over whatever the body is doing: Godot's
	# OneShot, filtered to the spine, neck, head and arms, on top of the
	# state machine, so the legs keep their own clip under it.
	var top := AnimationNodeBlendTree.new()
	top.add_node("sm", _sm)
	_gesture = AnimationNodeAnimation.new()
	top.add_node("gesture", _gesture)
	top.add_node("gscale", AnimationNodeTimeScale.new())
	top.connect_node("gscale", 0, "gesture")
	var shot := AnimationNodeOneShot.new()
	shot.fadein_time = 0.15
	shot.fadeout_time = 0.2
	shot.filter_enabled = true
	for b in UPPER + ARMS:
		shot.set_filter_path(NodePath("%GeneralSkeleton:" + b), true)
	top.add_node("shot", shot)
	top.connect_node("shot", 0, "sm")
	top.connect_node("shot", 1, "gscale")
	top.connect_node("output", 0, "shot")
	tree_root = top
	_at = "parameters/sm/"
	# The moves themselves: the same shared libraries the player holds.
	for lib in player.get_animation_library_list():
		add_animation_library(lib, player.get_animation_library(lib))
	callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	active = true
	_go = get(_at + "playback")
	_go.start("rest")
	var body := player.get_parent() as Node3D
	if g == null:
		g = Gait.new()
		g.setup(body, player.get_animation_library(""), stance)
	gait = g
	_draw()
	g.view = self


## The picture brought to where his gait stands (made whole near, or made at once): every slot's move, the load,
## the legs' blend and the state.
func _draw() -> void:
	for leg in ["stand", "walk", "run"]:
		_show(leg, String(gait.legs[leg]), Animation.LOOP_LINEAR, randf())
	if gait.carry != "":
		_show("carry", gait.carry, Animation.LOOP_LINEAR, randf())
	_show_carry(gait.carry_on)
	_show_feet(gait.feet)
	for lib in gait._libs:
		if lib != "":
			_show_moves(lib, gait._libs[lib])
	var st := gait._now()
	if st != "rest":
		var a := gait.get_animation(gait.clip)
		var once := st.begins_with("once") or st.begins_with("hold") or st == "dead"
		_show(st, gait.clip, Animation.LOOP_NONE if once else Animation.LOOP_LINEAR, 0.0)
		_go.start(st)
		if a:
			(_nodes[st] as AnimationNodeAnimation).start_offset = gait.position()  # from where he is in it, not its start
	_show_fit()


# The gait's whole API, for callers that hold the picture (People.motion): each is the gait's.
func play(clip: String, rate := 1.0, hold := false, phase := -1.0, repeat := false) -> float:
	return gait.play(clip, rate, hold, phase, repeat)
func track(delta: float) -> void:
	gait.track(delta)
func sync_held() -> void:
	gait.sync_held()
func held_clip() -> String:
	return gait.held_clip()
func held_state() -> String:
	return gait.held_state()
func is_low() -> bool:
	return gait.is_low()
func die(clip: String, rate := 1.0) -> void:
	gait.die(clip, rate)
func set_ready(clip: String) -> void:
	gait.set_ready(clip)
func dead() -> bool:
	return gait != null and gait.dead()
func current(st := "") -> String:
	return gait.current(st)
static func is_once(clip: String) -> bool:
	return Gait.is_once(clip)
func add_moves(lib_name: String, lib: AnimationLibrary) -> void:
	gait.add_moves(lib_name, lib)
func gesture(clip: String, rate := 1.0) -> float:
	return gait.gesture(clip, rate)
func body_busy() -> bool:
	return gait.body_busy()
func _leg_pace(leg: String) -> float:
	return gait._leg_pace(leg)


# What the gait decided, drawn.

func _show(slot: String, clip: String, loop: int, phase: float) -> void:
	var n: AnimationNodeAnimation = _legs[slot] if _legs.has(slot) else (_carry if slot == "carry" else _nodes.get(slot))
	if n == null:
		return
	n.animation = clip
	if _feet and (slot == "walk" or slot == "run"):
		# The legs' point for this way of going moves to its own pace (its stride on these legs).
		_feet.set_blend_point_position(1 if slot == "walk" else 2, gait._leg_pace(slot) if gait else 0.0)
	if not has_animation(clip):
		return
	var a := get_animation(clip)
	n.use_custom_timeline = true
	n.timeline_length = a.length
	n.stretch_time_scale = false
	n.loop_mode = loop
	# Each person joins a repeating move at their own point in it, so no two move in step; a one-off from its start.
	n.start_offset = clampf(phase, 0.0, 1.0) * a.length * 0.999


func _show_travel(st: String) -> void:
	_go.travel(st)


func _show_carry(on: bool) -> void:
	set(_at + "rest/mix/blend_amount", 1.0 if on else 0.0)


func _show_feet(at: float) -> void:
	set(_at + "rest/feet/blend_position", at)


func _show_moves(lib_name: String, lib: AnimationLibrary) -> void:
	if not has_animation_library(lib_name):
		add_animation_library(lib_name, lib)


## The legs' walk and run points at this body's own stride in the world (the gait's _refit, when his size changes).
func _show_fit() -> void:
	if gait == null or gait._sk_scale <= 0.0:
		return
	_feet.max_space = maxf(gait._leg_pace("run"), gait._leg_pace("walk")) * 1.2
	_feet.set_blend_point_position(1, gait._leg_pace("walk"))
	_feet.set_blend_point_position(2, gait._leg_pace("run"))


## His skeleton's size in the world (the gait's stride is measured in it).
func _sk_size() -> float:
	if _sk == null:
		_sk = get_parent().find_child("GeneralSkeleton", true, false) as Node3D if get_parent() else null
		if _sk == null:
			return 0.0
	return _sk.global_transform.basis.z.length()


func _show_gesture(clip: String, rate: float) -> float:
	if _gesture == null:
		return 0.0
	_show_slot(_gesture, clip)
	set("parameters/gscale/scale", rate)
	set("parameters/shot/request", AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE)
	return get_animation(clip).length / maxf(rate, 0.01)


func _show_slot(n: AnimationNodeAnimation, clip: String) -> void:
	n.animation = clip
	var a := get_animation(clip)
	n.use_custom_timeline = true
	n.timeline_length = a.length
	n.stretch_time_scale = false
	n.loop_mode = Animation.LOOP_NONE
	n.start_offset = 0.0


## A body whose own knees or seat sink in a low move (people.gd _kneel_up, meta "low_lift": move -> how far its
## skeleton is raised): eased up while that move plays, and back down as it ends. Bodies that kneel true carry none.
var _low_up := Vector3.ZERO  # how far the skeleton is raised now
var _low_sk: Node3D
func _kneel(body: Node3D, delta: float) -> void:
	if not body.has_meta("low_lift"):
		return
	var want: Vector3 = (body.get_meta("low_lift") as Dictionary).get(gait.current(), Vector3.ZERO)
	if want.is_equal_approx(_low_up):
		return
	if _low_sk == null:
		_low_sk = body.find_child("GeneralSkeleton", true, false) as Node3D
		if _low_sk == null:
			return
	var next := _low_up.lerp(want, 1.0 - exp(-delta * 8.0))
	if next.distance_to(want) < want.length() * 0.02 + 0.00001:
		next = want
	_low_sk.position += next - _low_up
	_low_up = next
