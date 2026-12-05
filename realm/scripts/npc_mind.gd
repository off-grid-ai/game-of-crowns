extends RefCounted
## A townsperson's mind on LimboAI behaviour trees (docs/review/npc-activities.md):
## a person does activities made of steps, as in RimWorld's jobs and The Sims'
## activities, never one move on a loop. Stock LimboAI 1.8.1 composites and
## decorators; the only glue is four small tasks below (a run of a working move,
## a breaker, one move once, a step about the post).
##
## Rules every tree keeps:
## - a working move plays only in runs of 3-5, and a breaker or a step follows;
## - the same clip, breaker or activity never twice running;
## - each person on their own clock (a random first wait), so no crowd moves as one.

const People := preload("res://scripts/people.gd")
const WorldClock := preload("res://scripts/world_clock.gd")  # the realm's clock: stops while paused
const SceneKinds := preload("res://scripts/scene_kinds.gd")
const Motion := preload("res://scripts/motion.gd")
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand
const Awareness := preload("res://scripts/awareness.gd")  # the realm's rules as the bridge sends them (season length, bands)
const Weapons := preload("res://scripts/weapons.gd")  # what a move needs in hand (can_play)
const AnimLOD := preload("res://scripts/anim_lod.gd")  # minds think by distance from the camera
const Works := preload("res://scripts/works.gd")  # the working buildings: their spots, stacks, horses and state weights

# Breakers between runs (section 2's shared pools).
const REST := ["Weight_Shift", "Breathing_Idle", "Bored", "Relieved_Sigh", "Looking_Around"]
const LOOK := ["Looking_Around", "Thinking", "Look_Away"]
const SWIG := ["Drinking"]


## Plays a working move from `pool` for a run of lo..hi times (never the clip
## played last), then succeeds.
const Mover := preload("res://scripts/mover.gd")  # the one way to move (CLAUDE.md)
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data
const Danger := preload("res://scripts/danger.gd")  # the one answer to what to run from (and how far, how fast)

class PlayRun extends BTAction:
	@export var pool: Array = []
	@export var lo := 3
	@export var hi := 5
	var _left := 0.0

	func _enter() -> void:
		var last: String = blackboard.get_var(&"last_clip", "", false)
		var choices := pool.filter(func(c): return c != last and _has(c))
		var again := choices.is_empty()  # the only move there is was just played: once more, briefly
		if again:
			choices = pool.filter(func(c): return _has(c))
		if choices.is_empty():
			_left = 0.0
			return
		var clip: String = choices[randi() % choices.size()]
		var n := 1 if again else randi_range(lo, hi)
		# Up off the ground first, when the last move left them there and this one stands.
		_rise = GetUp.rise_first(agent, blackboard, clip)
		_pending = clip
		blackboard.set_var(&"last_clip", clip)
		if _rise <= 0.0:
			_start(clip)
		# A run is a few goes of a short move, never one long loop held: capped at
		# about 8 s, so a long clip (a dance) plays once or twice, then something else.
		_left = minf(_length(clip) * n, maxf(_length(clip), 8.0) if _length(clip) <= 8.0 else 8.0)

	var _rise := 0.0
	var _pending := ""

	func _start(clip: String) -> void:
		if Motion.is_once(clip):
			People.repeat(agent, clip)
		else:
			People.play(agent, clip)

	func _tick(delta: float) -> Status:
		if _rise > 0.0:
			_rise -= delta
			if _rise <= 0.0:
				_start(_pending)
			return RUNNING
		_left -= delta
		return RUNNING if _left > 0.0 else SUCCESS

	func _has(clip: String) -> bool:
		var ap: AnimationPlayer = agent.get_node_or_null("Anim")
		return ap != null and ap.has_animation(clip) and Weapons.can_play(clip)

	func _length(clip: String) -> float:
		var ap: AnimationPlayer = agent.get_node_or_null("Anim")
		return maxf(0.8, ap.get_animation(clip).length) if ap and ap.has_animation(clip) else 2.0


## A breaker: one move from `pool` (not the one used last time) for 2-5 s.
class Breaker extends BTAction:
	@export var pool: Array = []
	var _left := 0.0

	func _enter() -> void:
		var last: String = blackboard.get_var(&"last_breaker", "", false)
		var last_clip: String = blackboard.get_var(&"last_clip", "", false)  # never the move just played, either side
		var ap: AnimationPlayer = agent.get_node_or_null("Anim")
		var choices := pool.filter(func(c): return c != last and c != last_clip and ap != null and ap.has_animation(c) and Weapons.can_play(c))
		if choices.is_empty():
			choices = ["Idle"]
		var clip: String = choices[randi() % choices.size()]
		var rise := GetUp.rise_first(agent, blackboard, clip)
		blackboard.set_var(&"last_breaker", clip)
		blackboard.set_var(&"last_clip", clip)
		_pending = clip
		_rise = rise
		if rise <= 0.0:
			People.play(agent, clip)
		_left = randf_range(2.0, 5.0)

	var _rise := 0.0
	var _pending := ""

	func _tick(delta: float) -> Status:
		if _rise > 0.0:
			_rise -= delta
			if _rise <= 0.0:
				People.play(agent, _pending)
			return RUNNING
		_left -= delta
		return RUNNING if _left > 0.0 else SUCCESS


## A step about the post: walk to a spot within `reach` of it (or `back`
## paces straight back from the work), then succeed. Never off the post.
class Step extends BTAction:
	@export var reach := 0.25
	@export var back := 0.0
	@export var spot := ""  # a meta on the person naming a town-local spot to step to (the forge's trough), else about the post
	var _to := Vector3.ZERO
	var _left := 0.0

	func _enter() -> void:
		var post: Vector3 = blackboard.get_var(&"post", agent.position, false)
		if spot != "" and agent.has_meta(spot):
			var sp: Vector3 = agent.get_meta(spot)
			var near := sp + (post - sp).normalized() * 0.07  # beside it, not in it
			_to = near
			blackboard.set_var(&"at_post", false)
			var g0: Callable = blackboard.get_var(&"ground", Callable(), false)
			if g0.is_valid():
				_to.y = g0.call(_to)
			var f0 := Vector2(sp.x - agent.position.x, sp.z - agent.position.z)
			if f0.length() > 0.01:
				Turn.toward(agent as Node3D, atan2(f0.x, f0.y))
			People.play(agent, "Walk")
			_left = maxf(0.3, Vector2(_to.x - agent.position.x, _to.z - agent.position.z).length() / Danger.speed("person", "walk"))
			_walk(_to)
			return
		if back > 0.0:
			var fwd := Vector3(sin(agent.rotation.y), 0, cos(agent.rotation.y))
			_to = agent.position - fwd * back
		elif blackboard.get_var(&"at_post", true, false):
			# A few paces somewhere nobody already stands; no room anywhere, they keep their place.
			_to = post
			for i in 6:
				var to := post + Vector3(randf_range(-reach, reach), 0.0, randf_range(-reach, reach))
				if _room_at(to):
					_to = to
					break
		else:
			_to = post
		if _to.distance_to(agent.position) > 0.01 and not _room_at(_to):
			_to = agent.position  # someone there now (behind them, or on their post): they stay put
		# Spoken for while they step there: nobody else steps onto it meanwhile.
		claim(agent as Node3D, (agent.get_parent() as Node3D).to_global(_to) if agent.get_parent() is Node3D else _to)
		blackboard.set_var(&"at_post", _to.distance_to(post) < 0.05)
		var ground: Callable = blackboard.get_var(&"ground", Callable(), false)
		if ground.is_valid():
			_to.y = ground.call(_to)
		var flat := Vector2(_to.x - agent.position.x, _to.z - agent.position.z)
		if flat.length() > 0.01 and back <= 0.0:
			Turn.toward(agent as Node3D, atan2(flat.x, flat.y))  # turned over a beat, not snapped
		People.play(agent, "Walk")
		_left = maxf(0.3, flat.length() / Danger.speed("person", "walk"))
		_walk(_to)

	## The few paces taken by the Mover (CLAUDE.md, one way to move): routed round whatever stands between,
	## on the person's own ground. `to` is in the person's parent's space, as their post is.
	func _walk(to: Vector3) -> void:
		var parent := agent.get_parent() as Node3D
		var m: Node = Mover.of(agent as Node3D)
		m.speed = Danger.speed("person", "walk")  # a person's walk (gait.json)
		m.clip = ""  # Walk is already playing
		# On the land's own height at each step, the one height every body stands at (ground.gd height; Mac
		# 2026-11-15: townsfolk sank by their town's own height, the blackboard's ground being town-relative).
		m.ground = Ground.height
		m.go(parent.to_global(to) if parent else to)

	## Nobody else on the ground within a shoulder's width (0.11, about 0.9 m)
	## of `to`, and no fire, stall, cart or table there (any footprint of the
	## town's, its life's included: a bonfire's ring is one).
	func _room_at(to: Vector3) -> bool:
		var at := (agent.get_parent() as Node3D).to_global(to) if agent.get_parent() is Node3D else to
		return not in_the_way(agent, blackboard, at) and room(agent, at)

	## The one rule for where a body may stop (every mind that stands someone somewhere asks it): nobody else, a person
	## or another body on the ground (group bodies: a town dog, a hen, the market cart), stands within `r` of `at`
	## (world), and nobody is stepping there (their step_to: where they're going is theirs too). `but`: the one they're
	## with (a dog at its man's heel). A body wider than a person says how much more ground it stands on (meta room,
	## world units: the market cart's half-length), and that much more is kept clear of it and of where it goes.
	## Asked of the cells round `at` in a grid of every body's spot and spoken-for step, made once a frame (a spatial
	## hash, as crowd sims keep their neighbours): each ask walked every body in the realm, and a free spot is looked
	## for ring by ring, up to 91 asks (Godot's profiler in play, 2026-11-19: Step.room 1.8 ms a frame).
	static func room(agent: Node, at: Vector3, r := 0.11, but: Node = null) -> bool:
		_index(agent.get_tree())
		var reach := r + _reach
		var lo := _cell_of(at - Vector3(reach, 0.0, reach))
		var hi := _cell_of(at + Vector3(reach, 0.0, reach))
		for cx in range(lo.x, hi.x + 1):
			for cz in range(lo.y, hi.y + 1):
				for e in _grid.get(Vector2i(cx, cz), []):
					var n = e[0]
					if not is_instance_valid(n) or n == agent or n == but:
						continue
					var s: Vector3 = e[1]
					if Vector2(s.x - at.x, s.z - at.z).length() < r + float(e[2]):
						return false
		return true

	## A spot spoken for by `agent` (world): its step_to, which the stopping rule reads, and in this frame's grid at
	## once, so another asking this same frame finds it taken. Every writer of step_to goes through here.
	static func claim(agent: Node3D, at: Vector3) -> void:
		agent.set_meta("step_to", at)
		if _grid_frame == Engine.get_process_frames():
			_put(agent, at, float(agent.get_meta("room", 0.0)))

	const CELL := 0.25  # world units: a grid cell, a few shoulders wide
	static var _grid := {}  # Vector2i -> [[body, spot, its room]]
	static var _grid_frame := -1
	static var _grid_count := -1  # bodies in the realm when it was made
	static var _reach := 0.0  # the widest body's own room this frame

	static func _index(tree: SceneTree) -> void:
		var f := Engine.get_process_frames()
		var count := tree.get_node_count_in_group(&"people") + tree.get_node_count_in_group(&"bodies")
		if f == _grid_frame and count == _grid_count:
			return  # made this frame, and nobody new stood in since (a scene staging its people one by one)
		_grid_frame = f
		_grid_count = count
		_grid.clear()
		_reach = 0.0
		for g in ["people", "bodies"]:
			for p in tree.get_nodes_in_group(g):
				var n := p as Node3D
				if n == null or not n.is_visible_in_tree():
					continue
				var rm := float(n.get_meta("room", 0.0))
				_reach = maxf(_reach, rm)
				_put(n, n.global_position, rm)
				if n.has_meta("step_to"):
					_put(n, n.get_meta("step_to"), rm)

	static func _put(n: Node3D, at: Vector3, rm: float) -> void:
		var c := _cell_of(at)
		if not _grid.has(c):
			_grid[c] = []
		(_grid[c] as Array).append([n, at, rm])
		_reach = maxf(_reach, rm)

	static func _cell_of(at: Vector3) -> Vector2i:
		return Vector2i(floori(at.x / CELL), floori(at.z / CELL))

	## Whether `at` (world) is inside something standing in a town: a building,
	## or its life's fire, stall, cart or table (read off what stands there, nav_ground.gd). A scene's
	## person finds the town as the Life they stand in; a villager through villagers.gd.
	static func in_the_way(agent: Node, bb: Blackboard, at: Vector3) -> bool:
		var life := agent.get_parent()
		if life and life.name == "Life" and life.get_parent() is Node3D:
			return not Ground.inside(at).is_empty() or load("res://scripts/town_life.gd").on_lane(life.get_parent(), at)
		var v = bb.get_var(&"vill", null, false)
		if v != null and "towns" in v and v.towns != null:
			return not Ground.is_clear(at)
		return false

	func _exit() -> void:
		Mover.of(agent as Node3D).stop()  # cut short (news, danger): they stop where they stand

	func _tick(delta: float) -> Status:
		_left -= delta
		# Done once the body is there, not when the clock says: the next move
		# begun while the step's tween still carries them is a standing pose sliding.
		if Mover.of(agent as Node3D).moving() and _left > -2.0:
			return RUNNING
		agent.remove_meta("step_to")
		if spot == "":
			var face: float = blackboard.get_var(&"face", agent.rotation.y, false)
			Turn.toward(agent as Node3D, face)  # back round to the work, over a beat
		return SUCCESS


## A turn on the spot to `yaw`, eased over a beat at people.json steer.turn (rad a second; at least steer.turn_min
## seconds): never a snap. Returns how long it takes. With the steer switch off, at once, as before.
class Turn:
	static func toward(n: Node3D, yaw: float) -> float:
		var K: Dictionary = preload("res://scripts/data.gd").value("people", "steer", {})
		var off := absf(angle_difference(n.rotation.y, yaw))
		if not bool(K.get("on", true)) or OS.get_cmdline_user_args().has("--steer=off") or off < 0.05:
			n.rotation.y = yaw
			return 0.0
		var secs := maxf(off / maxf(float(K.get("turn", 5.0)), 0.1), float(K.get("turn_min", 0.25)))
		# A big turn on the spot steps round with the feet (people.json steer.turn_clips, yaw taken out at load):
		# Left_Turn for a turn to their left (yaw up), Right_Turn for the other way, the turn taking the clip's length.
		if rad_to_deg(off) > float(K.get("turn_clip_over", 60.0)):
			var signed := angle_difference(n.rotation.y, yaw)
			for clip in K.get("turn_clips", []):
				var turned := float(People.TURNED.get(String(clip), 0.0))
				var ap: AnimationPlayer = n.get_node_or_null("Anim")
				if turned * signed > 0.0 and ap and ap.has_animation(String(clip)):
					People.play(n, String(clip))
					secs = maxf(secs, ap.get_animation(String(clip)).length * float(K.get("turn_clip_share", 0.85)))
					break
		var from := n.rotation.y
		var tw := n.create_tween()
		tw.tween_method(func(t: float): n.rotation.y = lerp_angle(from, yaw, t), 0.0, 1.0, secs).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		return secs


## The activity's name goes on the blackboard; fails if it was the last one,
## so the selector tries another (never the same activity twice running).
class Begin extends BTAction:
	@export var name_ := ""

	func _tick(_delta: float) -> Status:
		if blackboard.get_var(&"last_activity", "", false) == name_ and blackboard.get_var(&"choices", 2, false) > 1:
			return FAILURE
		blackboard.set_var(&"last_activity", name_)
		return SUCCESS


static func run(pool: Array, lo := 3, hi := 5) -> BTTask:
	var t := PlayRun.new()
	t.pool = pool
	t.lo = lo
	t.hi = hi
	return t


## Up off the ground: Getting_Up, played only when the last move left them
## kneeling or sitting on it (from a standing move it would dip and rise).
## Straight from kneeling to a standing move, a body pops upright between frames.
class GetUp extends BTAction:
	const GROUND := Motion.LOW  # the low postures: one list, the body's own (motion.gd)
	var _left := 0.0

	func _enter() -> void:
		_left = 0.0
		var last := String(blackboard.get_var(&"last_clip", "", false))
		if last in GROUND:
			var clip := rise_clip(agent, last)
			if clip != "":
				People.play(agent, clip)
				blackboard.set_var(&"last_clip", clip)
				_left = (agent.get_node("Anim") as AnimationPlayer).get_animation(clip).length

	func _tick(delta: float) -> Status:
		_left -= delta
		return RUNNING if _left > 0.0 else SUCCESS

	## The move that brings them up from `last` (people.json rise; Mac's clip of the square, 2026-11-12: someone
	## lay flat on their back with their legs in the air for 8 s, and another hung mid-leap: Getting_Up, Mixamo's
	## rise from lying on the back, played after every sit and kneel). Off a bench: Sitting_Exit; from lying:
	## Getting_Up; from a kneel or a seat on the ground: none, the next move blends them up. "" when there's none.
	static func rise_clip(agent: Node, last: String) -> String:
		var R: Dictionary = preload("res://scripts/data.gd").value("people", "rise", {})
		var clip := ""
		if last in (R.get("lying", ["Sleeping_Idle"]) as Array):
			clip = String(R.get("from_lying", "Getting_Up"))
		elif last in (R.get("seated", ["Sitting_Idle", "Sitting_Drinking", "Sitting_Talking"]) as Array):
			clip = String(R.get("from_seat", "Sitting_Exit"))
		elif not bool(R.get("on", true)):
			clip = "Getting_Up"  # the switch back: Getting_Up after every low move, as before
		var ap: AnimationPlayer = agent.get_node_or_null("Anim")
		return clip if clip != "" and ap != null and ap.has_animation(clip) else ""

	## For a move about to start: if the last left them on the ground and this
	## one stands, their rise now, and how long it takes (else 0: start at once).
	static func rise_first(agent: Node, bb: Blackboard, next: String) -> float:
		var last := String(bb.get_var(&"last_clip", "", false))
		if not last in GROUND or next in GROUND:
			return 0.0
		var clip := rise_clip(agent, last)
		if clip == "":
			return 0.0
		People.play(agent, clip)
		return (agent.get_node("Anim") as AnimationPlayer).get_animation(clip).length


static func get_up() -> BTTask:
	return GetUp.new()


static func once(clip: String) -> BTTask:
	return run([clip], 1, 1)


static func brk(pool: Array) -> BTTask:
	var t := Breaker.new()
	t.pool = pool
	return t


## A step to the spot the person's meta `key` names (town-local) and stop there facing it; step(0.0) goes back.
## A sack onto the shoulder (`on`) or off it (town_life.shoulder_sack): the porter's load, carried through every move.
class Sack extends BTAction:
	@export var on := true

	func _tick(_delta: float) -> Status:
		load("res://scripts/town_life.gd").shoulder_sack(agent as Node3D, on)
		return SUCCESS


static func sack(on: bool) -> BTTask:
	var t := Sack.new()
	t.on = on
	return t


static func spot_step(key: String) -> BTTask:
	var t := Step.new()
	t.spot = key
	return t


static func step(reach := 0.25, back := 0.0) -> BTTask:
	var t := Step.new()
	t.reach = reach
	t.back = back
	return t


static func seq(name: String, steps: Array) -> BTTask:
	var s := BTSequence.new()
	var b := Begin.new()
	b.name_ = name
	s.add_child(b)
	for t in steps:
		s.add_child(t)
	return s


## The activities of a scene post (section 2), each a sequence of steps.
static func post_activities(post: String) -> Array:
	match post:
		"build":
			return [
				seq("frame", [run(["Fixing_Kneeling"]), once("Getting_Up"), step(0.0, 0.15), brk(LOOK), step(0.0), run(["Interact"]), brk(REST + SWIG)]),
				seq("timber", [step(0.3), once("PickUp_Table"), step(0.0), once("PickUp_Table"), run(["Pushing"], 2, 3), brk(REST)]),
				seq("rubble", [once("PickUp_Table"), step(0.3), once("PickUp_Table"), brk(REST + SWIG)]),
			]
		"trade":
			return [
				# A keeper stands at the counter (never on one knee, Interact: down there
				# the counter and the goods hide him, and the stall reads unkept).
				seq("mind", [run(["Idle_Talking", "Nodding"], 1, 2), once("Looking_Around"), once("PickUp_Table"), run(["Pointing_Forward", "Idle_Talking"], 1, 2), brk(["Bored", "Weight_Shift", "Drinking", "Whispering"])]),
				seq("cry", [run(["Yelling"], 1, 2), once("Talking_Hands"), once("Waving"), brk(REST)]),
			]
		"smith":  # the crown's market: a smith at his anvil on the square (towns.json market.crown.smith)
			return [
				seq("forge", [run(["Hammer_Swing"], 3, 5), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("turn", [once("PickUp_Table"), run(["Hammer_Swing"], 2, 3), once("Looking_Around"), brk(REST)]),
				seq("quench", [once("PickUp_Table"), spot_step("spot_quench"), once("Watering"), step(0.0), run(["Hammer_Swing"], 1, 2), brk(["Wiping_Sweat", "Arm_Stretching"])]),  # the hot iron into the trough, back to the anvil
				seq("judge", [once("PickUp_Table"), run(["Thinking"], 1, 1), once("Firm_Nod"), run(["Hammer_Swing"], 1, 2), brk(["Weight_Shift", "Slow_Nod"])]),  # the blade held up to the light, a nod, back to it
			]
		"bellows":  # the second smith at the hearth: pumps the bellows, turns the iron in the coals, wipes his brow
			return [
				seq("blow", [run(["Pushing"], 3, 5), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("stoke", [once("PickUp_Table"), run(["Pushing"], 2, 3), once("Looking_Around"), brk(REST)]),
				seq("coal", [spot_step("spot_coal"), once("PickUp_Table"), step(0.0), once("PickUp_Table"), run(["Pushing"], 2, 3), brk(["Wiping_Sweat", "Weight_Shift"])]),  # a scuttle of coal from the store to the hearth
			]
		# --- at the working buildings (town_life._works, works.json) ---
		"miller":  # at the mill's door: sacks in, flour out
			return [
				seq("grind", [once("PickUp_Table"), run(["Pushing"], 2, 3), once("Looking_Around"), brk(REST)]),
				seq("stack", [once("PickUp_Table"), step(0.2), once("PickUp_Table"), step(0.0), brk(REST + SWIG)]),
				seq("check", [once("Looking_Around"), run(["Thinking", "Pointing_Forward"], 1, 1), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("shift", [step(0.15), run(["Push_Heavy"], 1, 1), step(0.0), once("Slow_Nod"), brk(REST)]),  # a full sack shoved up to the door
			]
		"tanner":  # at the vats
			return [
				seq("scrape", [run(["Fixing_Kneeling"]), get_up(), brk(REST)]),
				seq("soak", [once("PickUp_Table"), step(0.2), run(["Pushing"], 1, 2), step(0.0), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("hang", [once("PickUp_Table"), run(["Pick_Fruit"], 1, 2), brk(LOOK)]),
			]
		"dyer":  # at the vats: cloth stirred in the dye, lifted out, hung on the line to dry
			return [
				seq("stir", [run(["Pushing"], 2, 3), once("Looking_Around"), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("lift", [once("PickUp_Table"), step(0.2), run(["Pick_Fruit"], 1, 2), step(0.0), brk(REST)]),
				seq("check", [once("PickUp_Table"), run(["Thinking"], 1, 1), once("Slow_Nod"), brk(LOOK)]),
			]
		"brewer":  # at the alehouse's barrels: rolled out, filled, the ale tasted
			return [
				seq("roll", [step(0.15), run(["Push_Heavy"], 1, 2), step(0.0), brk(REST)]),
				seq("fill", [once("PickUp_Table"), run(["Pushing"], 1, 2), once("PickUp_Table"), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("taste", [run(["Drinking"], 1, 1), once("Firm_Nod"), brk(["Laughing", "Weight_Shift"])]),
			]
		"miner":  # at a gold mine's mouth: the rock cut, the barrow shoved, ore carried to the heap
			return [
				seq("cut", [run(["Axe_Down", "Axe_Horizontal"], 3, 5), brk(["Wiping_Sweat", "Arm_Stretching"])]),
				seq("barrow", [step(0.2), run(["Push_Heavy"], 1, 2), step(0.0), brk(REST)]),
				seq("carry", [once("PickUp_Table"), step(0.25), run(["Carrying"], 1, 1), step(0.0), brk(["Wiping_Sweat", "Weight_Shift"])]),
			]
		"queue":  # a line at the granary's door when it runs low
			return [
				seq("wait", [run(["Weight_Shift", "Bored", "Looking_Around"], 1, 2), brk(["Thinking", "Breathing_Idle"])]),
				seq("grumble", [run(["Arguing", "Talking", "Annoyed"], 1, 2), once("Shake_No"), brk(LOOK)]),
				seq("scoff", [once("Dismiss"), run(["Annoyed", "Weight_Shift"], 1, 1), brk(["Bored", "Looking_Around"])]),
				seq("shuffle", [step(0.06), brk(["Weight_Shift", "Bored", "Wiping_Sweat"])]),
			]
		"levy":  # men called up, at the armoury for their arms
			return [
				seq("wait", [run(["Weight_Shift", "Looking_Around", "Bored"], 1, 2), brk(["Thinking", "Breathing_Idle"])]),
				seq("arm", [stock("rack", -1), once("PickUp_Table"), once("Salute"), brk(["Weight_Shift", "Looking_Around"])]),
				seq("talk", [run(["Talking", "Idle_Talking", "Arguing"], 1, 2), once("Nodding"), brk(LOOK)]),
				seq("cry", [once("Battlecry"), brk(["Weight_Shift", "Looking_Around"])]),
				seq("swagger", [run(["Cocky"], 1, 1), once("Sarcastic_Nod"), brk(["Weight_Shift", "Annoyed"])]),  # the bold and the unwilling
			]
		"crier":  # the crier in the square with the news
			return [
				seq("cry", [run(["Yelling"], 1, 2), run(["Pointing_Forward", "Talking"], 1, 2), brk(["Weight_Shift"])]),
				seq("read", [run(["Talking", "Talking_2", "Idle_Talking"], 2, 3), brk(LOOK)]),
				seq("call", [once("Waving"), run(["Yelling"], 1, 1), once("Talking_Hands"), brk(REST)]),
			]
		"listener":  # round the crier: what they make of the news shows (works.json weights)
			return [
				seq("listen", [run(["Nodding", "Thinking", "Looking_Around", "Slow_Nod"], 1, 2), brk(["Weight_Shift", "Bored"])]),
				seq("murmur", [run(["Whispering", "Telling_Secret", "Telling_A_Secret", "Talking"], 1, 2), once("Sarcastic_Nod"), brk(LOOK)]),
				seq("cheer", [run(["Cheering", "Clapping"], 1, 2), once("Laughing"), brk(["Weight_Shift"])]),
				seq("dismay", [run(["Arguing", "Shake_No", "Disappointed"], 1, 2), once("Defeated"), brk(LOOK)]),
			]
		"drinker":  # on the inn's bench by day
			return [
				seq("sit", [run(["Sitting_Drinking", "Sitting_Talking"], 2, 3), brk(["Laughing", "Idle_Talking"])]),
				seq("toast", [run(["Drinking"], 2, 3), run(["Laughing", "Telling_Secret", "Idle_Talking"], 1, 2), brk(["Drunk_Idle", "Weight_Shift"])]),
				seq("talk", [run(["Idle_Talking", "Laughing", "Telling_Secret", "Whispering"], 2, 3), brk(["Sitting_Idle", "Weight_Shift"])]),
				seq("yarn", [run(["Sitting_Talking"], 2, 3), run(["Sitting_Drinking"], 1, 1), brk(["Laughing", "Sitting_Idle"])]),  # a long tale on the bench
			]
		# --- the countryside's fields through the year (field_work.gd, fieldwork.json) ---
		"sower":  # casting seed from the hip, a step on, again
			return [
				seq("cast", [step(0.2), run(["Throw_Object"], 2, 3), step(0.2), run(["Throw_Object"], 1, 2), brk(["Weight_Shift", "Looking_Around"])]),
				seq("fill", [once("PickUp_Table"), step(0.15), run(["Planting"], 1, 2), get_up(), brk(REST)]),
			]
		"weeder":  # summer: weeds pulled, the rows hoed and watered
			return [
				seq("pull", [run(["Fixing_Kneeling"], 2, 3), get_up(), step(0.2), brk(["Wiping_Sweat", "Arm_Stretching"])]),
				seq("hoe", [run(["Digging"], 2, 3), step(0.15), once("Wiping_Sweat"), brk(REST)]),
				seq("water", [step(0.2), run(["Watering"], 1, 2), brk(["Weight_Shift", "Looking_Around"])]),
			]
		"reaper":  # the gold cut low with a sickle, stooping along the row, or swung through
			return [
				seq("sickle", [run(["Crouch_Fwd", "Crouch_Idle"], 2, 3), step(0.12), run(["Crouch_Fwd"], 1, 2), brk(["Wiping_Sweat", "Arm_Stretching"])]),
				seq("swing", [run(["Axe_Horizontal"], 3, 4), step(0.12), run(["Axe_Horizontal"], 2, 3), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("drink", [once("Wiping_Sweat"), run(["Drinking"], 1, 1), brk(["Looking_Around", "Relieved_Sigh"])]),
			]
		"binder":  # the cut gathered into sheaves and stood in stooks
			return [
				seq("bind", [run(["Crouch_Idle"], 1, 2), once("PickUp_Table"), step(0.2), once("PickUp_Table"), brk(REST)]),
				seq("carry", [run(["Carrying"], 1, 2), step(0.25), once("PickUp_Table"), brk(["Wiping_Sweat", "Weight_Shift"])]),
			]
		"gleaner":  # after the reapers, what they dropped picked from the stubble
			return [
				seq("glean", [run(["Pick_Fruit", "Crouch_Idle"], 2, 3), step(0.2), run(["Pick_Fruit"], 1, 2), brk(["Weight_Shift", "Wiping_Sweat"])]),
				seq("call", [run(["Idle_Talking", "Laughing"], 1, 2), brk(["Looking_Around"])]),
				seq("rest", [run(["Sitting_Ground"], 1, 1), get_up(), brk(["Arm_Stretching"])]),
			]
		"lifter":  # cabbages and beans lifted and carried off
			return [
				seq("lift", [run(["Dig_And_Plant"], 2, 3), once("PickUp_Table"), step(0.2), brk(REST)]),
				seq("carry", [run(["Carrying"], 1, 2), step(0.25), once("PickUp_Table"), brk(["Wiping_Sweat"])]),
			]
		"shepherd":  # with his flock on the fallow
			return [
				seq("watch", [run(["Weight_Shift", "Looking_Around", "Bored"], 2, 3), brk(["Breathing_Idle", "Thinking"])]),
				seq("call", [once("Waving"), once("Pointing_Forward"), step(0.3), brk(LOOK)]),
				seq("sit", [run(["Sitting_Ground"], 1, 2), get_up(), brk(["Arm_Stretching", "Looking_Around"])]),
			]
		"gossip":  # a knot of neighbours in the square, talking over the day (turning to news: React)
			return [
				seq("talk", [run(["Idle_Talking", "Talking", "Talking_2", "Happy_Gesture"], 2, 3), once("Nodding"), brk(["Weight_Shift", "Laughing"])]),
				seq("whisper", [run(["Whispering", "Telling_Secret", "Telling_A_Secret"], 1, 2), once("Sarcastic_Nod"), brk(LOOK)]),
				seq("laugh", [run(["Laughing"], 1, 2), once("Slow_Nod"), brk(["Weight_Shift", "Bored"])]),
				seq("point", [once("Pointing_Forward"), run(["Talking", "Arguing"], 1, 2), once("Dismiss"), brk(LOOK)]),
			]
		"play":  # children at play by the well (town_scenes.json kids_play; it named this post, which had no activities: no mind)
			return [
				seq("clap", [run(["Clapping", "Cheering"], 2, 3), brk(["Laughing"])]),
				seq("dance", [run(["Dance"], 2, 3), once("Laughing"), brk(["Waving"])]),
				seq("wave", [run(["Waving", "Laughing"], 1, 2), step(0.15), brk(["Cheering"])]),
			]
		"yardhand":  # at the barn's beasts (town_life._yard)
			return [
				seq("milk", [run(["Milking"], 2, 3), get_up(), brk(REST)]),
				seq("feed", [step(0.2), once("PickUp_Table"), run(["Crouch_Idle"], 1, 2), once("Crouch_And_Point"), step(0.0), brk(["Wiping_Sweat", "Weight_Shift"])]),  # down among the pigs with the swill
				seq("trough", [step(0.25), run(["Watering"], 1, 2), step(0.0), brk(REST)]),
				seq("muck", [step(0.15), run(["Push"], 1, 2), once("Wiping_Sweat"), step(0.0), brk(["Arm_Stretching", "Weight_Shift"])]),
			]
		# --- along the roads (roadside.gd): a coaching inn's yard is a work site like a town's ---
		"yard":  # standing drinkers in an inn's yard (soldiers at their ale too)
			return [
				seq("toast", [run(["Drinking"], 2, 3), run(["Laughing", "Telling_Secret", "Idle_Talking"], 1, 2), brk(["Drunk_Idle", "Weight_Shift"])]),
				seq("talk", [run(["Idle_Talking", "Talking", "Talking_2", "Laughing"], 2, 3), once("Nodding"), brk(LOOK)]),
				seq("argue", [run(["Arguing"], 1, 2), once("Shake_No"), brk(["Bored", "Weight_Shift"])]),
				seq("song", [run(["Clapping", "Cheering"], 1, 2), brk(["Laughing"])]),
			]
		"host":  # the innkeeper at the door
			return [
				seq("greet", [run(["Idle_Talking", "Nodding"], 1, 2), once("Waving"), brk(REST)]),
				seq("watch", [once("Looking_Around"), step(0.12), run(["Thinking"], 1, 1), step(0.0), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("serve", [once("PickUp_Table"), step(0.2), once("PickUp_Table"), step(0.0), brk(REST)]),
			]
		"minstrel":
			return [
				seq("play", [run(["Lute_Playing"], 2, 3), brk(["Bored", "Weight_Shift"])]),
				seq("drink", [run(["Drinking"], 1, 2), brk(["Laughing", "Looking_Around"])]),
				seq("bow", [once("Bow"), run(["Laughing", "Waving"], 1, 1), brk(REST)]),
			]
		"stablehand":  # at the horses: an inn's, a mill's, the stables' heap
			return [
				seq("fodder", [once("PickUp_Table"), step(0.3), once("PickUp_Table"), step(0.0), brk(REST)]),
				seq("groom", [run(["PickUp_Table", "Pushing"], 2, 3), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("carry", [run(["Carrying"], 1, 1), once("PickUp_Table"), brk(LOOK)]),
				seq("water", [step(0.25), once("Watering"), step(0.0), brk(["Wiping_Sweat", "Arm_Stretching"])]),  # the trough filled
			]
		"fieldhand":  # a hamlet's fields
			return [
				seq("dig", [run(["Digging", "Dig_And_Plant"]), once("Wiping_Sweat"), brk(REST)]),
				seq("plant", [step(0.2), run(["Planting", "Watering"], 3, 4), brk(REST + SWIG)]),
				seq("pick", [run(["Pick_Fruit"], 2, 4), step(0.2), brk(LOOK)]),
			]
		"woodcutter":  # an axe in hand at the camp
			return [
				seq("fell", [run(["Axe_Down", "Axe_Horizontal"], 3, 5), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("split", [step(0.15), run(["Axe_Down"], 2, 3), step(0.0), brk(["Arm_Stretching", "Bored"])]),
				seq("rest", [once("Wiping_Sweat"), run(["Looking_Around", "Bored"], 1, 1), brk(SWIG)]),
			]
		"pilgrim":  # at a wayside shrine
			return [
				seq("pray", [run(["Praying", "Kneeling"], 2, 3), get_up(), brk(LOOK)]),
				seq("bow", [once("Bow"), run(["Praying"], 1, 2), get_up(), brk(["Weight_Shift"])]),
				seq("rest", [run(["Sitting_Ground"], 1, 1), get_up(), brk(["Looking_Around"])]),
			]
		"onlooker":  # someone staring at the gallows
			return [
				seq("stare", [run(["Looking_Around", "Thinking"], 1, 2), brk(["Weight_Shift"])]),
				seq("point", [once("Pointing_Forward"), run(["Whispering", "Shake_No"], 1, 1), brk(LOOK)]),
				seq("pray", [run(["Praying"], 1, 2), brk(["Defeated", "Looking_Around"])]),
			]
		"traveller":  # just in off the road, a horse tied at the inn's rail
			return [
				seq("unload", [once("PickUp_Table"), step(0.15), once("PickUp_Table"), step(0.0), brk(REST)]),
				seq("ask", [run(["Talking", "Pointing_Forward"], 1, 2), once("Nodding"), brk(LOOK)]),
				seq("rest", [once("Arm_Stretching"), run(["Drinking"], 1, 2), brk(["Weight_Shift", "Wiping_Sweat"])]),
			]
		"porter":  # the crown's market: goods fetched to the stalls and set down (towns.json market.crown.porters)
			return [
				seq("fetch", [once("PickUp_Table"), step(0.3), once("PickUp_Table"), step(0.0), brk(REST + SWIG)]),
				seq("hold", [run(["Carrying"], 1, 2), once("PickUp_Table"), brk(LOOK)]),
			]
		"buy":
			return [
				seq("browse", [once("Looking_Around"), once("PickUp_Table"), run(["Thinking", "Doubtful"], 1, 1), step(0.25), brk(LOOK)]),
				seq("haggle", [run(["Idle_Talking", "Arguing"], 2, 4), run(["Nod_Yes", "Shake_No"], 1, 1), once("PickUp_Table"), brk(["Pleased", "Looking_Around"])]),
			]
		"drill":
			return [
				seq("cuts", [run(["SS_Slash_1", "SS_Slash_3", "SS_Slash_4", "SS_Slash_5", "SS_Attack_4"], 3, 4), brk(["Weight_Shift", "Breathing_Idle"])]),
				seq("thrusts", [run(["Spear_Thrust"], 3, 4), brk(["Weight_Shift", "Breathing_Idle"])]),
			]
		"bows":
			return [
				seq("loose", [once("Bow_Draw"), once("Bow_Aim"), once("Bow_Shoot"), once("Bow_Draw"), once("Bow_Aim"), once("Bow_Shoot"), brk(["Bow_Idle", "Weight_Shift"])]),
				seq("fetch", [step(0.5), once("PickUp_Table"), step(0.0), brk(["Bow_Idle", "Looking_Around"])]),  # out to the butts for the arrows, and back
			]
		"guard":  # the watch at a door the crowd presses on
			return [
				seq("hold", [run(["Sword_Idle", "SS_Idle_2", "SS_Block_Idle"], 2, 3), brk(["Weight_Shift", "Looking_Around"])]),
				seq("warn", [once("Spear_Thrust"), run(["Yelling"], 1, 2), once("Pointing_Forward"), brk(["Sword_Idle"])]),
				seq("watch", [once("Looking_Around"), step(0.12), run(["Sword_Idle"], 1, 2), brk(["Bored", "Weight_Shift"])]),
			]
		"riot":  # a rioter at the door
			return [
				seq("shout", [run(["Yelling", "Arguing"], 2, 4), once("Pointing_Forward"), brk(["Looking_Around", "Weight_Shift"])]),
				seq("press", [step(0.15), run(["Pushing"], 1, 2), once("Shove_Reaction"), step(0.0, 0.15), brk(["Arguing"])]),
				seq("throw", [once("Throw_Object"), run(["Yelling"], 1, 2), brk(["Looking_Around"])]),
			]
		"beg":  # the hungry at the town's edge
			return [
				seq("plead", [run(["Kneeling", "Praying"], 2, 3), get_up(), brk(["Defeated", "Looking_Around"])]),
				seq("slump", [run(["Sitting_Ground", "Defeated"], 1, 2), get_up(), brk(["Looking_Around"]), step(0.12)]),
				seq("ask", [step(0.15), once("Pointing_Arm_Bent"), run(["Defeated"], 1, 1), step(0.0)]),
			]
		"mourn":
			return [
				seq("weep", [run(["Crying"], 2, 3), brk(["Defeated"])]),
				seq("vigil", [run(["Kneeling", "Praying"], 2, 3), get_up(), brk(["Crying", "Looking_Around"])]),
				seq("sit", [run(["Sitting_Ground"], 1, 2), get_up(), brk(["Defeated"])]),
			]
		"refugee":
			return [
				seq("huddle", [run(["Sitting_Cross_Legged", "Sitting_Ground"], 1, 2), get_up(), brk(["Looking_Around"])]),
				seq("rest", [run(["Sleeping_Idle"], 1, 1), once("Getting_Up"), brk(["Arm_Stretching", "Weight_Shift"])]),
				seq("wait", [run(["Defeated", "Looking_Around", "Thinking"], 1, 2), step(0.15), brk(["Crying", "Bored"])]),
			]
		# --- the town's trades at their doors (town_scenes.json baker, cooper, weaver; 01-town: trades seen at work) ---
		"baker":  # loaves out to the table by the door, the oven seen to
			return [
				seq("loaves", [once("PickUp_Table"), step(0.15), once("PickUp_Table"), run(["Pointing_Forward", "Idle_Talking"], 1, 2), brk(REST)]),
				seq("oven", [run(["Interact"], 1, 2), once("Wiping_Sweat"), brk(LOOK)]),
			]
		"cooper":  # hoops driven on a barrel at the door
			return [
				seq("hoop", [run(["Hammer_Swing"], 2, 4), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("stave", [run(["Fixing_Kneeling"], 1, 2), get_up(), once("PickUp_Table"), brk(REST)]),
			]
		"weaver":  # at the bench by the door, the yarn and the cloth
			return [
				seq("weave", [run(["Interact"], 2, 3), once("Looking_Around"), brk(["Weight_Shift"])]),
				seq("yarn", [once("PickUp_Table"), step(0.1), run(["Interact"], 1, 2), brk(REST)]),
			]
		"elder":  # the old folk on the bench by their door, watching the street (town_scenes.json elders): they stay sat
			return [
				seq("watch", [run(["Sitting_Idle"], 2, 3), brk(["Sitting_Idle"])]),
				seq("yarn", [run(["Sitting_Talking"], 2, 3), brk(["Sitting_Idle"])]),
			]
		"revel":  # round the feast's bonfire
			return [
				seq("dance", [run(["Dance"], 2, 4), brk(["Laughing", "Cheering"])]),
				seq("toast", [run(["Drinking"], 2, 3), run(["Cheering", "Laughing"], 1, 2), brk(["Weight_Shift"])]),
				seq("clap", [run(["Clapping", "Cheering"], 2, 3), step(0.15), brk(["Laughing"])]),
				seq("song", [run(["Lute_Playing"], 2, 3), brk(["Laughing"])]),
			]
	return []


## Gives a person posted at a scene their mind: a BTPlayer whose tree picks among
## the post's activities by their weights' plan (Weigh; never the same twice running), with Danger
## first: struck or threatened, they react and get clear, then go back to work.
## `ground(p)` gives the ground height at a point. Returns false for an unknown post.
static func give(person: Node3D, post: String, ground: Callable, seed: int, opening: Array = [], town := -1) -> bool:
	var P := preload("res://scripts/perf_tools.gd")  # each part's share under the probe: mind.tree, .player, .assign, .enter, .record
	var tp := Time.get_ticks_usec()
	var shared := _post_tree(post)
	tp = _part(P, "mind.tree", tp)
	if shared.is_empty():
		return false
	var bt: BehaviorTree = shared[0]
	if not opening.is_empty():
		# Once, at once, before the post's own life (a riot pair's scuffle, in step): this body's own tree, the
		# post's shared life cloned in after its opening (rare: only rows with blows).
		var root := BTSequence.new()
		for t in opening:
			root.add_child(t)
		var life_root: BTTask = bt.root_task
		for i in life_root.get_child_count():
			root.add_child(life_root.get_child(i).clone())
		bt = BehaviorTree.new()
		bt.root_task = root
	person.set_meta(&"post", post)  # the work they're at: how their moves sound (soundscape.gd, sounds.json posts)
	var player := BTPlayer.new()
	player.name = "Mind"
	player.set_scene_root_hint(person)  # made at runtime, with no owner: LimboAI needs to be told its scene
	player.behavior_tree = bt
	tp = _part(P, "mind.player", tp)
	Awareness.assign(player, {"post": person.position, "face": person.rotation.y, "ground": ground, "danger": false,
		"last_activity": "", "last_clip": "", "last_breaker": "", "alert": false, "at_post": true, "choices": int(shared[1]),
		"weigh_phase": absi(seed)})  # its starting state, through the store (its place in the round: Weigh)
	tp = _part(P, "mind.assign", tp)
	person.add_child(player)
	AnimLOD.add_mind(player)
	_attach(player, town)
	Danger.watch(person)  # within a threat's reach and near the camera, their Flee (danger.gd)
	tp = _part(P, "mind.enter", tp)
	# The mind as its record (people_store.gd): a town's kept Life gives it again on load (regive), its round's seed with
	# it; a riot's opening blows are not given again (they were struck).
	preload("res://scripts/people_store.gd").redo(person, "res://scripts/npc_mind.gd", "regive", [post, seed, town])
	_part(P, "mind.record", tp)
	return true


## A part of give timed under the probe (GOC_PERF_PROBE), the clock read again for the next: free when not probing.
static func _part(P: Script, label: String, since: int) -> int:
	if not P.probing:
		return since
	var now := Time.get_ticks_usec()
	P.add(label, now - since)
	return now


## A posted person's mind given again on load (give's record, people_store.gd live): the same post and round, standing
## on the town's ground as its town_life reads it.
static func regive(person: Node3D, ctx: Dictionary, post: String, seed: int, town: int) -> void:
	var tl: Object = ctx.get("tl")
	var at: Vector3 = (ctx["root"] as Node3D).position
	give(person, post, func(q: Vector3) -> float: return tl._y(at, q), seed, [], town)


## One BehaviorTree per post, built once and shared (LimboAI's BehaviorTree is a Resource: each BTPlayer
## instances its own copy of the tasks from it, so nobody shares a task's state): [tree, how many activities], or
## [] for a post with none. A body's own place in the round goes on its blackboard (weigh_phase), not in the tree
## (supervisor's live run 12: resume.town_scenes.mind 1233 ms and 1327 ms frames, every body's tree built anew).
static var _post_trees := {}
static func _post_tree(post: String) -> Array:
	if _post_trees.has(post):
		return _post_trees[post]
	var acts := post_activities(post)
	if acts.is_empty():
		_post_trees[post] = []
		return []
	var life := BTDynamicSelector.new()
	life.add_child(danger_branch())
	life.add_child(react())
	if post == "trade":
		life.add_child(serve())  # a shopper at the counter: turn to them, talk it over, hand it across
	# Posted: the post's activities, one at a time, weighed by the town's state.
	life.add_child(weighed(acts))
	var root := BTSequence.new()
	var first := BTRandomWait.new()  # then each on their own clock
	first.min_duration = 0.5
	first.max_duration = 6.0
	root.add_child(first)
	var forever := BTRepeat.new()
	forever.forever = true
	forever.add_child(life)
	root.add_child(forever)
	var bt := BehaviorTree.new()
	bt.root_task = root
	_post_trees[post] = [bt, acts.size()]
	return _post_trees[post]


## Joins the town's scope (awareness.gd), when the realm has one.
static func _attach(player: BTPlayer, town: int) -> void:
	if town >= 0 and Engine.has_meta("awareness"):
		Engine.get_meta("awareness").attach(player, town)


# --- awareness: news, and the town's state (awareness.gd) ---------------------

## The one reaction to danger (danger.gd decides what and how far; duplication audit M1: before, seven ways): they
## run, `flee.dist` clear of `flee.from` and away from it at the panic pace (gait.json), then cower there a while,
## looking back at it, before the day takes them back to their post (Mac 2026-12-05: "why aren't people panicking
## and running away"). A villager runs by their town's walk map (villagers.gd route), and from raiders (a kind that
## sends folk indoors, towns.json panic.kinds) runs home instead, where villagers.gd takes them in. Anyone else runs
## by their Mover; its pace and clip are given back when the run ends.
class Flee extends BTAction:
	var _left := 0.0
	var _cower := 0.0
	var _from := Vector3.ZERO
	var _routed := false  # a villager: walked by their town's route, not the Mover
	var _was := []  # the Mover's speed and clip, or the villager's pace and gait, before the run

	func _enter() -> void:
		var me := agent as Node3D
		var f: Dictionary = blackboard.get_var(&"flee", {}, false)
		if f.is_empty():  # set on them without a threat's word (an old save, a tool): from what they saw last
			var seen: Dictionary = blackboard.get_var(&"seen", {}, false)
			f = {"from": seen.get("at", me.global_position), "dist": randf_range(Danger._p("flee_min", 2.0), Danger._p("flee_max", 3.5)), "kind": String(seen.get("kind", ""))}
		_from = f.get("from", me.global_position)
		var dist := float(f.get("dist", Danger._p("flee_min", 2.0)))
		var run := Danger.speed("person", "panic")
		var goal := Danger.flee_goal(me.global_position, _from, dist)
		blackboard.set_var(&"at_post", false)  # the day walks them back afterwards
		var c := Danger.clip_of(me, Danger.CLIPS_RUN)
		var a: Variant = blackboard.get_var(&"va", null, false)
		var v: Variant = blackboard.get_var(&"vill", null, false)
		_routed = a is Dictionary and v is Node and is_instance_valid(v) and v.has_method("route_to")
		if _routed:
			var va: Dictionary = a
			if Danger.indoors(String(f.get("kind", ""))) and va.has("home"):
				goal = va["home"]  # raiders: home, and in (villagers.gd raid indoors)
			_was = [va.get("pace", 1.0), va.get("gait", "Walk")]
			va["pace"] = run / maxf(Danger.speed("person", "walk"), 0.01)  # their walk times this: the panic pace (villagers.gd _step)
			va["gait"] = "Running" if c == "Running" or c == "Running_A" else "Walk"
			(v as Node).route_to(va, goal)
			_left = me.global_position.distance_to(goal) / run + 3.0
		else:
			if blackboard.has_var(&"va"):
				var va2: Dictionary = blackboard.get_var(&"va")
				va2["route"] = PackedVector2Array()
			if c != "":
				People.play(me, c)
			var m: Node = Mover.of(me)
			_was = [m.speed, m.clip]
			m.speed = run
			m.clip = ""  # the run is playing
			m.ground = Ground.height
			m.go(goal)
			_left = dist / run + 1.5
		_cower = 0.0

	func _moving() -> bool:
		if _routed:
			var a: Dictionary = blackboard.get_var(&"va", {}, false)
			return not PackedVector2Array(a.get("route", PackedVector2Array())).is_empty()
		return Mover.of(agent as Node3D).moving()

	func _tick(delta: float) -> Status:
		var me := agent as Node3D
		if _left > 0.0:
			_left -= delta
			if _left > 0.0 and _moving():
				return RUNNING
			_left = 0.0
			_stop_run()
			var f := Vector2(_from.x - me.global_position.x, _from.z - me.global_position.z)
			if f.length() > 0.01:
				me.rotation.y = atan2(f.x, f.y)  # looking back at it
			var c := Danger.clip_of(me, [Danger.CLIPS_COWER[randi() % Danger.CLIPS_COWER.size()]] + Danger.CLIPS_COWER)
			if c != "":
				People.play(me, c)
			_cower = Danger.cower_s()
			return RUNNING
		_cower -= delta
		return RUNNING if _cower > 0.0 else SUCCESS

	## The run's pace and gait given back (the next walk is a walk again, not a run).
	func _stop_run() -> void:
		if _was.is_empty():
			return
		if _routed:
			var a: Dictionary = blackboard.get_var(&"va", {}, false)
			a["route"] = PackedVector2Array()
			a["pace"] = _was[0]
			a["gait"] = _was[1] if String(_was[1]) != "Running" else "Walk"
		else:
			var m: Node = Mover.of(agent as Node3D)
			m.stop()
			m.speed = float(_was[0])
			m.clip = String(_was[1])
		_was = []

	func _exit() -> void:
		_stop_run()  # cut short (a dynamic selector re-picks) or done: never left at a run
		blackboard.set_var(&"flee", {})


## News just seen (awareness.perceive set `seen` and `alert`): turn to it, then
## react as the news is to them. Steel close by → Danger takes over (they run);
## further off they watch, point and keep clear. A feast draws cheers, grief
## tears, the King's banner what his name has earned. Then alert is cleared.
class React extends BTAction:
	var _left := 0.0

	func _enter() -> void:
		_left = 0.0
		var seen: Dictionary = blackboard.get_var(&"seen", {}, false)
		var kind := String(seen.get("kind", ""))
		var at: Vector3 = seen.get("at", agent.position)
		var flat := Vector2(at.x - agent.position.x, at.z - agent.position.z)
		if flat.length() > 0.01:
			agent.rotation.y = atan2(flat.x, flat.y)
		if blackboard.has_var(&"va"):
			var a: Dictionary = blackboard.get_var(&"va")
			a["route"] = PackedVector2Array()  # they stop where they are
		if SceneKinds.tone(kind) == SceneKinds.HOSTILE and float(seen.get("near", 1.0)) < 0.5:
			# Close to it: Danger says whether to run, and how far (the news itself was posted there:
			# town_scenes.gd _on_stimulus); out of its reach they stand and look, as anyone further off does.
			var f := Danger.should_flee((agent as Node3D).global_position)
			if not f.is_empty():
				blackboard.set_var(&"flee", f)
				blackboard.set_var(&"danger", true)
				return
		var pool := reaction(kind, String(blackboard.get_var(&"king_name", "", false)))
		var ap: AnimationPlayer = agent.get_node_or_null("Anim")
		pool = pool.filter(func(c): return ap != null and ap.has_animation(c) and Weapons.can_play(c))
		if pool.is_empty():
			return
		var last: String = blackboard.get_var(&"last_clip", "", false)
		if pool.size() > 1:
			pool = pool.filter(func(c): return c != last)
		var clip: String = pool[randi() % pool.size()]
		blackboard.set_var(&"last_clip", clip)  # what comes next won't play it again
		var Mo := preload("res://scripts/motion.gd")
		if Mo.is_once(clip):
			People.repeat(agent, clip)
		else:
			People.play(agent, clip)
		_left = clampf(ap.get_animation(clip).length * randi_range(2, 3), 2.0, 7.0)

	func _tick(delta: float) -> Status:
		_left -= delta
		if _left > 0.0:
			return RUNNING
		blackboard.set_var(&"alert", false)
		return SUCCESS

	## The moves a piece of news calls for. The King's name decides how his
	## banner is met: cheered, bowed to in fear, or barely looked at.
	static func reaction(kind: String, king: String) -> Array:
		var tone := SceneKinds.tone(kind)
		if tone == SceneKinds.HOSTILE:
			return ["Terrified", "Looking_Around", "Pointing_Forward"]
		if tone in [SceneKinds.GRIEF, SceneKinds.TROUBLE]:
			return ["Crying", "Kneeling", "Praying", "Defeated"]
		if tone == SceneKinds.JOY:
			return ["Cheering", "Clapping", "Laughing"]
		if kind == "king":
			var k := king.to_lower()
			if k.contains("good") or k.contains("merciful") or k.contains("just") or k.contains("generous") or k.contains("golden"):
				return ["Cheering", "Waving", "Clapping"]
			if k.contains("cruel") or k.contains("conqueror") or k.contains("tyrant") or k.contains("terrible") or k.contains("bloody"):
				return ["Bow", "Terrified", "Defeated"]
			if k.contains("idle") or k.contains("absent") or k.contains("weak"):
				return ["Looking_Around", "Bored"]
			return ["Waving", "Bow", "Looking_Around"]
		return ["Looking_Around", "Pointing_Forward", "Nodding"]


## A stall keeper's customer (villagers.at_stall set meta customer on them): there, close, and not long gone.
class HasCustomer extends BTCondition:
	func _tick(_delta: float) -> Status:
		var c: Variant = agent.get_meta("customer") if agent.has_meta("customer") else null
		var K: Dictionary = preload("res://scripts/data.gd").value("crowd", "square_agents.serve", {})
		if c is Node3D and is_instance_valid(c) and (c as Node3D).global_position.distance_to((agent as Node3D).global_position) < float(K.get("reach", 0.4)) \
				and WorldClock.msec() - int(agent.get_meta("customer_at", 0)) < int(float(K.get("within", 20.0)) * 1000.0):
			return SUCCESS
		if agent.has_meta("customer"):
			agent.remove_meta("customer")
		return FAILURE


## Turns on the spot to face the customer, over a beat.
class FaceCustomer extends BTAction:
	var _left := 0.0

	func _enter() -> void:
		var c: Variant = agent.get_meta("customer") if agent.has_meta("customer") else null
		_left = 0.0
		if c is Node3D and is_instance_valid(c):
			var me := (agent as Node3D).global_position
			var to := (c as Node3D).global_position - me
			_left = Turn.toward(agent as Node3D, atan2(to.x, to.z))

	func _tick(delta: float) -> Status:
		_left -= delta
		return RUNNING if _left > 0.0 else SUCCESS


## Done serving: the customer is let go and the keeper faces their counter again.
class Served extends BTAction:
	func _tick(_delta: float) -> Status:
		var life := agent.get_parent()
		if life and life.get_parent() is Node3D and agent.has_meta("customer_stall"):
			load("res://scripts/town_life.gd").pile(life.get_parent(), int(agent.get_meta("customer_stall")), -1)  # one off the stall's pile: sold
		agent.remove_meta("customer")
		if agent.has_meta("customer_stall"):
			agent.remove_meta("customer_stall")
		Turn.toward(agent as Node3D, float(blackboard.get_var(&"face", (agent as Node3D).rotation.y, false)))
		return SUCCESS


## The keeper serves (the research's pair at the counter, The Sims' paired object): turns to the shopper, talks it
## over, bends to the goods and holds one out (the hand-over the shopper takes with their own PickUp_Table), nods,
## and turns back to the counter.
## Succeeds unless the villager's claimed slot is a queue's (villagers.gd _slot "wait").
class NotQueued extends BTCondition:
	func _tick(_delta: float) -> Status:
		var a: Dictionary = blackboard.get_var(&"va", {}, false)
		return FAILURE if String(a.get("slot_kind", "")) == "wait" else SUCCESS


## At a stall: straight to it, or, all its buying slots taken, a wait behind in the queue (shifting weight, looking
## about) and up to a buying slot as one frees; none frees, the activity is off and they go elsewhere.
static func to_stall() -> BTTask:
	var sel := BTSelector.new()
	sel.add_child(NotQueued.new())
	sel.add_child(plain([brk(["Weight_Shift", "Looking_Around", "Bored"]), brk(["Weight_Shift", "Looking_Around"]), go("stall_buy")]))
	return plain([go("stall"), sel])


static func serve() -> BTTask:
	return plain([HasCustomer.new(), FaceCustomer.new(), run(["Talking", "Idle_Talking", "Talking_Hands"], 2, 3), once("PickUp_Table"), once("Nodding"), Served.new()])


static func react() -> BTTask:
	return plain([flag(&"alert"), get_up(), React.new()])


## The pick among a mind's activities, planned: smooth weighted round-robin (nginx's upstream balancing). Each
## pick, every activity adds its weight now (weight(): the town's and the realm's state, read up the scopes) to its
## credit; they are tried highest credit first (one that can't start now, or was the last, gives way to the next),
## and the one taken pays the round's total back. Same weights, the same order: each comes up its share, spread
## through the day, never a run of luck. The state shifts what people already do; it never adds a second system.
## A villager's plan from the bridge minds (va.plan: where they mean to be) leans it: an activity walking to that
## place weighs its bend more (TownScenes.plan_bend, town_scenes.json plan).
class Weigh extends BTComposite:
	@export var phase := 0  # this person's place in the round (picks made on paper at the start): a calling's folk out of step
	var _credit: Array[float] = []
	var _order: Array[int] = []
	var _at := 0
	var _total := 0.0
	var _taken := -1
	var _can: Array[bool] = []  # each activity known playable (M16: walked on every enter)
	static var _TS: GDScript  # town_scenes.gd, loaded once for every Weigh (M16: a load on every enter)

	func _enter() -> void:
		var n := get_child_count()
		if _credit.size() != n:
			_credit.resize(n)
			_credit.fill(0.0)
		_order.clear()
		_total = 0.0
		var ws: Array[float] = []
		var va: Variant = blackboard.get_var(&"va", null, false)
		var meant := String((va.get("plan", {}) as Dictionary).get("where", "")) if va is Dictionary else ""
		if _TS == null:
			_TS = load("res://scripts/town_scenes.gd")  # the director's rows (load: it preloads this file); once (M16)
		if _can.size() != n:
			_can.resize(n)
			_can.fill(false)
		for i in n:
			var act := get_child(i)
			if not _can[i]:
				_can[i] = _playable(act)  # a playable activity stays so; one waiting on a tool's model is asked again
			var bend: float = 1.0 if meant == "" else float(_TS.plan_bend(meant, _place(act)))
			var w: float = weight(_name(act), blackboard) * bend if _can[i] else 0.0
			ws.append(w)
			if w <= 0.0:
				_credit[i] = 0.0  # off now (a wartime watch in peace): it starts level when its state comes
				continue
			_credit[i] += w
			_total += w
			_order.append(i)
		# Its place in the round: the tree's own (phase) and the body's (weigh_phase on its blackboard: a shared tree,
		# npc_mind _post_tree), both taken on the first pick only.
		blackboard.set_var(&"picks", int(blackboard.get_var(&"picks", 0, false)) + 1)  # its place in the round, kept with a town's Life (people_store.gd _thought)
		var ph := phase + int(blackboard.get_var(&"weigh_phase", 0, false))
		if blackboard.has_var(&"weigh_phase"):
			blackboard.set_var(&"weigh_phase", 0)
		for k in ph % maxi(1, _order.size() * 2):
			var best := _order[0]
			for i in _order:
				if _credit[i] > _credit[best]:
					best = i
			_credit[best] -= _total
			for i in _order:
				_credit[i] += ws[i]
		phase = 0
		_order.sort_custom(func(x: int, y: int) -> bool: return _credit[x] > _credit[y] or (_credit[x] == _credit[y] and x < y))
		_at = 0
		_taken = -1

	func _tick(delta: float) -> Status:
		if _taken >= 0:
			return get_child(_taken).execute(delta)
		while _at < _order.size():
			var i := _order[_at]
			var st := get_child(i).execute(delta)
			if st == FAILURE:
				_at += 1  # it can't start now: the next in the plan
				continue
			_taken = i
			_credit[i] -= _total
			return st
		return FAILURE

	## Where an activity walks first (its first GoTo), or "".
	static func _place(act: BTTask) -> String:
		for i in act.get_child_count():
			var t := act.get_child(i)
			if t is GoTo:
				return (t as GoTo).where
		return ""

	static func _name(act: BTTask) -> String:
		var begin = act.get_child(0) if act.get_child_count() > 0 else null
		return begin.name_ if begin != null and "name_" in begin else ""

	## An activity with a run of moves none of which can be played (each
	## needs a tool with no model yet: a lute) is never picked.
	static func _playable(act: BTTask) -> bool:
		for i in act.get_child_count():
			var t := act.get_child(i)
			if t is PlayRun and not (t as PlayRun).pool.is_empty() and not (t as PlayRun).pool.any(func(c): return Weapons.can_play(c)):
				return false
		return true

	## How likely an activity is now, from the town's and the realm's state: the town's states as the bridge decided
	## them once (Awareness.town_in: view.js townStates, data/townstate.json), never worked out again here.
	static func weight(act: String, bb: Blackboard) -> float:
		var w := 1.0
		var war := Awareness.town_in(bb, "war")
		var riot := Awareness.town_in(bb, "riot")
		var hunger := Awareness.town_in(bb, "hunger")
		var grief := Awareness.town_in(bb, "mourning")
		var rich := Awareness.town_in(bb, "prosperous")
		var sour: bool = bb.get_var(&"grasping", false, false) or float(bb.get_var(&"favour", 100.0, false)) < float(Awareness.bands.get("steady", 0.0))  # cooling or worse, by the bridge's bands
		var winter := String(bb.get_var(&"season", "", false)) == "winter"
		var wet := String(bb.get_var(&"weather", "clear", false)) in ["rain", "storm"]
		var merry := act in ["dance", "song", "toast", "clap", "lute"]
		var play := act in ["play", "tag", "hide", "sit"]
		# States that have activities of their own, unlikely otherwise.
		if act == "road":
			return 4.0 if war else 0.0
		if act == "mutter":
			return 3.0 if sour else 0.0
		# A guard levels his spear and shouts only at a crowd pressing the door:
		# a watchman at a camp's road edge or the tax table thrusting at empty
		# air reads as madness (the judge's winter road-edge frame).
		if act == "warn":
			return 2.0 if riot else 0.0
		if war:
			w *= {"hold": 3.0, "watch": 3.0, "browse": 0.5, "haggle": 0.5, "gossip": 1.5, "chat": 1.5}.get(act, 1.0)
			if play:
				w *= 0.2
		if hunger and merry:
			w *= 0.1
		if grief:
			w *= 0.05 if merry or play else ({"pray": 3.0, "vigil": 3.0, "weep": 3.0, "prayers": 3.0}.get(act, 1.0))
		if rich:
			w *= {"browse": 2.0, "haggle": 2.0, "carry": 2.0, "lute": 3.0, "song": 2.0, "promenade": 2.0, "sell": 2.0}.get(act, 1.0)
		if sour and act in ["greet", "preach", "song"]:
			w *= 0.3  # a cold shoulder for the crown's own
		if winter and act in ["lounge", "nap", "sit", "tag", "hide", "dig", "weed", "tend"]:
			w *= 0.3
		# Rain empties the square: folk keep to doors, the tavern and the sept; the stalls carry on.
		if wet:
			w *= {"lounge": 0.1, "nap": 0.2, "sit": 0.1, "tag": 0.1, "hide": 0.2, "chat": 0.4, "gossip": 0.4, "promenade": 0.2, "browse": 0.4,
				"drink": 2.0, "song": 1.5, "pray": 1.5, "craft": 1.5, "counter": 1.5}.get(act, 1.0)
		return w * Works.weight(act, bb)  # war, a levy, a low granary, a feast at the working buildings (works.json weights)


## Activities a state brings out, offered to every calling (weight 0 unless
## the state holds): watching the road in wartime, muttering knots when the
## crown grasps or is hated.
static func state_activities() -> Array:
	return [
		seq("road", [go("home"), once("Looking_Around"), run(["Pointing_Forward", "Looking_Around", "Thinking"], 1, 2), brk(["Weight_Shift"])]),
		seq("mutter", [partner(["Whispering", "Arguing", "Telling_Secret"]), go("meet"), Talk.new(), once("Disappointed"), brk(LOOK)]),
	]


## The pick among a list of activities: by the plan of their weights (Weigh).
static func weighed(acts: Array, phase := 0) -> BTTask:
	var w := Weigh.new()
	w.phase = absi(phase)
	for a in acts:
		w.add_child(a)
	return w


# --- villagers: farmers and market folk (slice 1) ------------------------------

## Walk to a place of the villager's day through villagers.gd's own routing
## (nav map, crowd avoidance, room in the square), with `gait` (Walk, or
## Carrying for a load: the carry blend), and succeed on arrival.
class GoTo extends BTAction:
	@export var where := "market"
	@export var gait := "Walk"
	var _started := false
	var _none := false  # nowhere to go (no field in reach): the activity is off

	func _enter() -> void:
		var a: Dictionary = blackboard.get_var(&"va")
		var v: Node = blackboard.get_var(&"vill")
		var rng: RandomNumberGenerator = a["rng"]
		var to: Vector3 = a["home"]
		_none = where == "field" and a.get("field", Vector3.INF) == Vector3.INF
		if where.contains(".") or where == "gate":
			# A work spot at one of the town's buildings (works.gd): none here, the activity is off.
			to = v.work_spot(a, where) if v.has_method("work_spot") else Vector3.INF
			_none = to == Vector3.INF
		if _none:
			return
		if not (where.contains(".") or where == "gate"):
			match where:
				"field": to = v.nearby(a["field"], rng, 0.15)  # at the crops, never out on bare ground
				"bench": to = a["bench"]
				"home": to = a["home"]
				"meet": to = blackboard.get_var(&"meet", a["home"], false)  # where a talk was arranged
				"bucket": to = blackboard.get_var(&"bucket_at", a["home"], false)  # their place in a bucket line (fire.gd)
				_: to = v.slots.place(a, where)
		if to == Vector3.INF:
			_none = true  # no slot to be had (up from a queue): the activity is off
			return
		a["gait"] = gait
		v.route_to(a, to)
		_to = to
		_waited = 0.0
		_turn_left = -1.0
		_started = true

	var _to := Vector3.ZERO
	var _waited := 0.0
	var _turn_left := -1.0  # arrived and turning to what the slot faces: seconds left; -1 not turning

	## Where a villager's route was to end (villagers.gd keeps the goal town-local).
	static func _goal_world(a: Dictionary) -> Vector3:
		var c: Vector3 = a["center"]
		var g: Vector2 = a.get("goal", Vector2.ZERO)
		return Vector3(c.x + g.x, 0, c.z + g.y)

	const ARRIVED := 0.06  # about half a metre from where they were going: there
	static var GIVE_UP: float = preload("res://scripts/data.gd").num("crowd", "minds.give_up_secs", 3.0)  # seconds with no way there (the town's walk map not ready, or nowhere to stand): off

	func _tick(delta: float) -> Status:
		if _none:
			return FAILURE  # no field to go to: something else to do instead
		var a: Dictionary = blackboard.get_var(&"va")
		if not (a["route"] as PackedVector2Array).is_empty():
			return RUNNING
		# No route left is "arrived" only when they're there. An empty route from
		# a walk map not ready yet is no arrival: the work would start in the
		# middle of the square (a man digging at the heart of the town).
		var here := (agent as Node3D).position
		var goal: Vector3 = _goal_world(a) if a.has("center") and a.has("goal") else here
		# A goal moved far from where this was going (a step aside for a traveller,
		# a stranded walker's): not this arrival. Ask for the way again.
		var mine := Vector2(goal.x - _to.x, goal.z - _to.z).length() < 0.6 if a.has("center") and not a.has("parent") else true  # (a child's goal is by their parent, by design)
		if not mine or Vector2(here.x - goal.x, here.z - goal.z).length() > ARRIVED:
			_waited += delta
			if _waited > GIVE_UP:
				return FAILURE
			if fmod(_waited, 0.5) < delta:
				var v: Node = blackboard.get_var(&"vill")
				v.route_to(a, _to)  # ask again: the map may answer now
			return RUNNING
		# Arrived: this is now their post, and they face the way they came in, or what the slot they claimed
		# faces (a stall's counter, the well, on along the street: villagers.gd _slot).
		var fa: Vector3 = a.get("face_at", Vector3.INF)
		if fa != Vector3.INF and _turn_left <= -1.0:
			var to_f := Vector2(fa.x - here.x, fa.z - here.z)
			if to_f.length() > 0.01:
				_turn_left = Turn.toward(agent as Node3D, atan2(to_f.x, to_f.y))  # turned on the spot, then the work
		if _turn_left > -1.0:
			_turn_left -= delta
			if _turn_left > 0.0:
				return RUNNING
		_turn_left = -1.0
		if where in ["stall", "stall_buy"]:
			var vv: Node = blackboard.get_var(&"vill")
			if vv.get("slots") != null:
				vv.slots.at_stall(a, agent as Node3D)  # the keeper turns to serve them
		blackboard.set_var(&"post", agent.position)
		blackboard.set_var(&"face", agent.rotation.y)
		blackboard.set_var(&"at_post", true)
		a["gait"] = "Walk"
		return SUCCESS


## Succeeds while the villager's part of the day is one of `blocks`.
class BlockIs extends BTCondition:
	@export var blocks: Array = []

	func _tick(_delta: float) -> Status:
		var a: Dictionary = blackboard.get_var(&"va")
		return SUCCESS if String(a.get("block", "")) in blocks else FAILURE


## A field task for the season (villagers.field_work): planting, watering,
## picking; nothing to do in winter (fails, so another activity is picked).
class FieldRun extends PlayRun:
	func _enter() -> void:
		var a: Dictionary = blackboard.get_var(&"va")
		var v: Node = blackboard.get_var(&"vill")
		var tend: String = v.field_work(a["rng"])
		pool = [tend] if tend != "" else []
		super._enter()

	func _tick(delta: float) -> Status:
		return FAILURE if pool.is_empty() else super._tick(delta)


## Talk takes two: finds someone of the same town nearby who's free (no news
## to react to, no danger, not already talking), and calls them to a spot
## between the two of them, near where they stand. Fails with nobody free, so
## the selector picks something done alone.
class FindPartner extends BTAction:
	static var NEAR: float = preload("res://scripts/data.gd").num("crowd", "minds.partner_near", 2.5)
	static var TALK_GAP: float = preload("res://scripts/data.gd").num("crowd", "minds.talk_gap", 0.14)  # two talking stand this far apart (about 1.1 m), as villagers.gd's pairs do
	static var FRESH_MS: int = int(preload("res://scripts/data.gd").num("crowd", "minds.news_fresh_ms", 90000))  # news older than this isn't worth telling
	@export var talk: Array = []  # the moves both use (a muttering knot argues); empty: everyday talk
	static var BOOKED_MS: int = int(preload("res://scripts/data.gd").num("crowd", "minds.booked_ms", 20000))  # a talk arranged this long ago and not begun or ended is off

	## Spoken for: called or talking, lately (an interrupted arrangement lapses).
	static func booked(bb: Blackboard) -> bool:
		var on: bool = bb.get_var(&"called", false, false) or bb.get_var(&"talking", false, false)
		return on and WorldClock.msec() - int(bb.get_var(&"called_at", 0, false)) < BOOKED_MS

	func _tick(_delta: float) -> Status:
		var me := agent.get_node_or_null("Mind") as BTPlayer
		if me == null or not me.has_meta("town"):
			return FAILURE
		var best: BTPlayer = null
		var best_d := NEAR
		for m in agent.get_tree().get_nodes_in_group("minds"):
			var other := m as BTPlayer
			if other == me or other.get_meta("town", -2) != me.get_meta("town") or not other.blackboard.has_var(&"va"):
				continue
			if booked(other.blackboard) or other.blackboard.get_var(&"alert", false, false) or other.blackboard.get_var(&"danger", false, false):
				continue
			var d: float = (other.get_parent() as Node3D).global_position.distance_to((agent as Node3D).global_position)
			if d < best_d:
				best_d = d
				best = other
		if best == null:
			return FAILURE
		var them := best.get_parent() as Node3D
		var mine: Vector3 = (agent as Node3D).global_position
		var meet: Vector3 = (mine + them.global_position) * 0.5
		# Never a third knot on a spot, nor a talk on top of someone standing there.
		var v0: Node = blackboard.get_var(&"vill", null, false)
		if v0 != null and v0.get("talk") != null and not v0.talk.room_to_talk(blackboard.get_var(&"va"), (agent as Node3D).position + (meet - mine), bb_va(best)):
			return FAILURE
		var off: Vector3 = (mine - them.global_position).normalized() * TALK_GAP * 0.5  # face to face, a pace apart
		blackboard.set_var(&"meet", (agent as Node3D).position + (meet + off - mine))
		blackboard.set_var(&"partner", them)
		# Its partner's part, handed it through the store; both spoken for until the talk ends: nobody calls either away.
		Awareness.assign(best, {"meet": them.position + (meet - off - them.global_position), "partner": agent, "called": true,
			"called_at": WorldClock.msec(), "talking": true, "talk_pool": talk})
		blackboard.set_var(&"called_at", WorldClock.msec())
		blackboard.set_var(&"talking", true)
		blackboard.set_var(&"talk_pool", talk)
		# The topic: what the one who starts it saw last, passed on as their own news.
		var memory: Array = (blackboard.get_var(&"memory", [], false) as Array).filter(func(x): return WorldClock.msec() - int(x.get("ms", 0)) < FRESH_MS)
		if not memory.is_empty():
			var heard: Dictionary = (memory[0] as Dictionary).duplicate()
			heard["near"] = 1.0  # heard of, not seen
			var theirs: Array = best.blackboard.get_var(&"memory", [], false)
			theirs = theirs.filter(func(x): return x.get("kind") != heard.get("kind"))
			theirs.push_front(heard)
			blackboard.set_var(&"topic", String(heard.get("kind", "")))
			Awareness.assign(best, {"memory": theirs.slice(0, 3), "topic": String(heard.get("kind", ""))})
			if OS.get_cmdline_user_args().has("--probe"):
				print("TALK %s tells %s of %s" % [agent.name, them.name, heard.get("kind", "")])
		else:
			blackboard.set_var(&"topic", "")
			Awareness.assign(best, {"topic": ""})
		# Overheard: the two are a gathering chatter.gd puts words over (villagers.open_talk).
		var v: Node = blackboard.get_var(&"vill", null, false)
		if v != null and v.get("talk") != null:
			var key: int = v.talk.open_talk(blackboard.get_var(&"va"), bb_va(best), "talk" if talk.is_empty() else "mutter", String(blackboard.get_var(&"topic", "", false)))
			blackboard.set_var(&"talk_key", key)
			Awareness.assign(best, {"talk_key": key})
		return SUCCESS

	static func bb_va(p: BTPlayer) -> Dictionary:
		return p.blackboard.get_var(&"va", {}, false)


## Two talking: face each other and talk, and whatever the topic is shows in a
## gesture a player reads without words (Kingdom Two Crowns): a raid gets a
## finger pointed down the road and a shake of the head, a feast a laugh, a
## death tears, the King a nod. Then the talk ends for both.
class Talk extends PlayRun:
	const EVERYDAY := ["Idle_Talking", "Talking", "Talking_2", "Telling_Secret", "Whispering", "Laughing"]

	## Listening while the other has the floor (a caption over their head).
	const LISTEN := ["Nodding", "Thinking", "Idle", "Nodding", "Laughing", "Slow_Nod"]
	static var WAIT_SECS: float = preload("res://scripts/data.gd").num("crowd", "minds.partner_wait_secs", 8.0)  # the other not here by then: they aren't coming
	static var LINE_CAP: float = preload("res://scripts/data.gd").num("crowd", "minds.line_cap_secs", 25.0)  # a talk held past its moves for lines still being read, at most this
	var _talking := []  # the talking moves chosen for this talk
	var _waited := 0.0
	var _held := 0.0
	var _started := false
	var _floor := -2  # who had the floor at the last look

	func _init() -> void:
		pool = EVERYDAY
		lo = 2
		hi = 3

	func _enter() -> void:
		_face()
		var chosen: Array = blackboard.get_var(&"talk_pool", [], false)
		pool = chosen if not chosen.is_empty() else EVERYDAY
		var topic := String(blackboard.get_var(&"topic", "", false))
		var gesture: Array = TOPIC_GESTURE.get(SceneKinds.tone(topic), []) if topic != "" else []
		pool = (gesture + pool) if randf() < 0.6 else (pool + gesture)
		_talking = pool
		_waited = 0.0
		_held = 0.0
		_floor = -2
		_started = false
		# Nobody talks to the air: until the other stands face to face with
		# them, they wait at the spot and look for them.
		_stepped = false
		_both_for = 0.0
		_step_at = -100000
		_settled = 0.0
		People.play(agent, "Idle")

	## A talk is a stance entered in steps, as people do (a posture graph):
	## approach (each walks to their spot), close (a step to a pace apart,
	## _in_place), turn (the body round to face them, at a person's rate), settle
	## (a beat, face to face), and only then converse: the moves start and the
	## talk is one the town overhears (villagers.gd _in_talk reads "conversing").
	static var SETTLED: float = preload("res://scripts/data.gd").num("crowd", "minds.settled_secs", 0.4)  # seconds face to face before the first word
	const FACING := 0.35  # radians (20 deg): the body is round to them
	var _settled := 0.0

	func _begin() -> void:
		_started = true
		(blackboard.get_var(&"va", {}, false) as Dictionary)["conversing"] = true
		super._enter()

	## Whether the body, as drawn, has come round to face the partner: the
	## motion machine's own turning yaw where it keeps one (v2), else the wish.
	func _facing() -> bool:
		var them := blackboard.get_var(&"partner", null, false) as Node3D
		if them == null:
			return false
		var here := (agent as Node3D).global_position
		var want := atan2(them.global_position.x - here.x, them.global_position.z - here.z)
		var mo := People.motion(agent)
		var yaw = mo.get("_yaw") if mo else null
		var now: float = float(yaw) if yaw != null and is_finite(float(yaw)) else (agent as Node3D).global_rotation.y
		return absf(angle_difference(now, want)) < FACING

	## The other has arrived and stopped, within talking distance.
	func _near() -> bool:
		var them = blackboard.get_var(&"partner", null, false)
		if not (them is Node3D and is_instance_valid(them)):
			return false
		var d := Vector2((them as Node3D).global_position.x - (agent as Node3D).global_position.x, (them as Node3D).global_position.z - (agent as Node3D).global_position.z).length()
		var theirs: Dictionary = FindPartner.bb_va((them as Node3D).get_node_or_null("Mind") as BTPlayer) if (them as Node3D).get_node_or_null("Mind") else {}
		var walking: bool = not theirs.is_empty() and not (theirs.get("route", PackedVector2Array()) as PackedVector2Array).is_empty()
		return d < 0.3 and not walking

	var _stepped := false

	## Both here, and a pace apart (FindPartner.TALK_GAP, about 1.15 m: the
	## distance two people talk at, Hall's personal space). Each walks to their
	## own spot and stops within half a metre of it, so two arrive anywhere from
	## brushing shoulders to calling across: then both settle into it, as people
	## do, each taking a short step to cover half what's off (whoever moves,
	## the gap closes), a step every second or so. Four seconds after both
	## stand (SETTLE), they talk where they are.
	static var SETTLE: float = preload("res://scripts/data.gd").num("crowd", "minds.settle_secs", 4.0)
	var _both_for := 0.0  # seconds both have stood within reach, for this talk
	var _step_at := -100000  # when this one last stepped (msec)

	func _in_place() -> bool:
		if not _near() or not (blackboard.get_var(&"va", {}, false).get("route", PackedVector2Array()) as PackedVector2Array).is_empty():
			return false  # (still taking their own step)
		var them := blackboard.get_var(&"partner") as Node3D
		var here := (agent as Node3D).global_position
		var flat := Vector2(here.x - them.global_position.x, here.z - them.global_position.z)
		var off := flat.length() - FindPartner.TALK_GAP  # >0 too far, <0 too close
		if absf(off) < 0.025 or _both_for > SETTLE:
			return true
		if WorldClock.msec() - _step_at < 1200:
			return false  # (settling: the other may be stepping too)
		_step_at = WorldClock.msec()
		_stepped = true
		var v: Node = blackboard.get_var(&"vill", null, false)
		var dir := flat.normalized() if flat.length() > 0.005 else Vector2.from_angle(randf() * TAU)
		# Half of what's off, aimed past by the walker's arrival reach (villagers.ARRIVE): a
		# waypoint counts as reached that near, so a short step aimed exactly barely moved them
		# (talkers stayed ~1.8 m apart, gate r3-r4).
		var reach: float = float(v.get("ARRIVE")) if v != null and v.get("ARRIVE") != null else 0.0
		var to := here - Vector3(dir.x, 0, dir.y) * (off * 0.5 + signf(off) * reach)
		if v != null and v.has_method("step_to"):
			v.step_to(blackboard.get_var(&"va"), (agent as Node3D).position + (to - here))
		return false

	## The talk goes on only while the other is still here and still talking
	## to them; while a line of theirs is being read they listen, and the talk
	## isn't cut off mid-line.
	func _tick(delta: float) -> Status:
		var them = blackboard.get_var(&"partner", null, false)
		if not (them is Node3D and is_instance_valid(them)):
			return SUCCESS
		var their_mind := (them as Node3D).get_node_or_null("Mind") as BTPlayer
		if their_mind == null or their_mind.blackboard.get_var(&"partner", null, false) != agent:
			return SUCCESS
		if (blackboard.get_var(&"va", {}, false).get("route", PackedVector2Array()) as PackedVector2Array).is_empty():
			_face()  # (taking their step, they face the way they walk, and turn once there)
		if not _started:
			_waited += delta
			if _waited > WAIT_SECS:
				return FAILURE  # they didn't come: the talk is off, nothing after it is played alone
			if _waited > 2.0 and not _stepped:
				People.play(agent, "Looking_Around")
			if _near():
				_both_for += delta
			if _in_place():
				# Turn and settle: face to face for a beat, then the first word.
				# (A body the machine can't turn, past SETTLE and two more seconds, talks as it stands.)
				_settled = _settled + delta if _facing() else 0.0
				if _settled >= SETTLED or _both_for > SETTLE + 2.0:
					_begin()
			else:
				_settled = 0.0
			return RUNNING
		var f := _floor_now()
		if f != _floor:
			_floor = f
			var me: Dictionary = blackboard.get_var(&"va", {}, false)
			if f >= 0 and f != int(me.get("i", -1)):
				People.play(agent, LISTEN[randi() % LISTEN.size()])
			elif f >= 0:
				People.play(agent, _talking[randi() % _talking.size()])
		var done := super._tick(delta)
		if done == SUCCESS and f >= 0 and _held < LINE_CAP:
			_held += delta
			return RUNNING
		return done

	## Villager index with the floor in this talk (villagers.floor_of), or -1.
	func _floor_now() -> int:
		var v: Node = blackboard.get_var(&"vill", null, false)
		var me: Dictionary = blackboard.get_var(&"va", {}, false)
		if v == null or me.is_empty() or not blackboard.has_var(&"talk_key") or v.get("talk") == null:
			return -1
		return v.talk.floor_of(int(me["town"]), int(blackboard.get_var(&"talk_key")))

	func _face() -> void:
		# Others have joined: the ring faces in, to its centre (villagers.talk_centre), not the two face to face.
		var v: Node = blackboard.get_var(&"vill", null, false)
		var me: Dictionary = blackboard.get_var(&"va", {}, false)
		if v != null and v.get("talk") != null and blackboard.has_var(&"talk_key") and not me.is_empty():
			var ctr: Vector3 = v.talk.talk_centre(int(me["town"]), int(blackboard.get_var(&"talk_key")))
			if ctr != Vector3.INF:
				var here0: Vector3 = (agent as Node3D).global_position
				var f0 := Vector2(ctr.x - here0.x, ctr.z - here0.z)
				if f0.length() > 0.001:
					agent.rotation.y = lerp_angle(agent.rotation.y, atan2(f0.x, f0.y), 0.15)
				return
		var them = blackboard.get_var(&"partner", null, false)
		if them is Node3D and is_instance_valid(them):
			var here: Vector3 = (agent as Node3D).global_position
			var there: Vector3 = (them as Node3D).global_position
			var flat := Vector2(there.x - here.x, there.z - here.z)
			if flat.length() > 0.001:
				agent.rotation.y = atan2(flat.x, flat.y)

	func _exit() -> void:
		(blackboard.get_var(&"va", {}, false) as Dictionary).erase("conversing")
		blackboard.set_var(&"called", false)
		blackboard.set_var(&"talking", false)
		blackboard.set_var(&"partner", null)
		close(blackboard)

	## The talk is off the town's gatherings: nothing more is said over them.
	static func close(bb: Blackboard) -> void:
		if not bb.has_var(&"talk_key"):
			return
		var v: Node = bb.get_var(&"vill", null, false)
		var a: Dictionary = bb.get_var(&"va", {}, false)
		if v != null and not a.is_empty() and v.get("talk") != null:
			v.talk.close_talk(int(a["town"]), int(bb.get_var(&"talk_key")))
		bb.erase_var(&"talk_key")


## Joining a talk under way (the square's gossip: circles of 2-4, FFXV's conversation spots): to a free spot on its
## ring, a turn in to its centre, then listening, nodding, a laugh, and their own turn to talk when chatter.gd
## gives them the floor; they leave when the talk ends or after a while (crowd.json square_agents.circle).
class JoinCircle extends BTAction:
	const TALKING := ["Talking", "Talking_2", "Idle_Talking", "Talking_Hands", "Telling_Secret", "Happy_Gesture"]
	const HEARING := ["Nodding", "Laughing", "Thinking", "Slow_Nod", "Weight_Shift", "Sarcastic_Nod"]
	var _key := -1
	var _ctr := Vector3.ZERO
	var _left := 0.0
	var _clip_left := 0.0
	var _turned := false
	var _floor := -2

	func _enter() -> void:
		_key = -1
		var v: Node = blackboard.get_var(&"vill", null, false)
		var a: Dictionary = blackboard.get_var(&"va", {}, false)
		if v == null or a.is_empty() or v.get("talk") == null:
			return
		var got: Array = v.talk.join_talk(a)
		if got.is_empty():
			return
		_key = int(got[0])
		_ctr = got[2]
		var span: Array = preload("res://scripts/data.gd").value("crowd", "square_agents.circle.secs", [10.0, 20.0])
		_left = randf_range(float(span[0]), float(span[1]))
		_turned = false
		_clip_left = 0.0
		_floor = -2
		a["gait"] = "Walk"
		v.route_to(a, got[1])

	func _tick(delta: float) -> Status:
		if _key < 0:
			return FAILURE  # no talk with room nearby: something else
		var v: Node = blackboard.get_var(&"vill", null, false)
		var a: Dictionary = blackboard.get_var(&"va", {}, false)
		if not (a.get("route", PackedVector2Array()) as PackedVector2Array).is_empty():
			return RUNNING
		if not _turned:
			var here := (agent as Node3D).global_position
			_clip_left = Turn.toward(agent as Node3D, atan2(_ctr.x - here.x, _ctr.z - here.z))
			_turned = true
			return RUNNING
		_left -= delta
		var f: int = v.talk.floor_of(int(a["town"]), _key) if v.get("talk") != null else -1
		var open := false
		for g in v.talk.talks.get(a["town"], []):
			if int(g["key"]) == _key:
				open = true
		if _left <= 0.0 or not open:
			return SUCCESS
		_clip_left -= delta
		if f != _floor or _clip_left <= 0.0:
			_floor = f
			var pool := TALKING if f == int(a.get("i", -1)) else HEARING
			var last := String(blackboard.get_var(&"last_clip", "", false))
			var choices := pool.filter(func(c): return c != last)
			var clip: String = choices[randi() % choices.size()]
			blackboard.set_var(&"last_clip", clip)
			People.play(agent, clip)
			_clip_left = randf_range(2.5, 4.5)
		return RUNNING

	func _exit() -> void:
		var v: Node = blackboard.get_var(&"vill", null, false)
		var a: Dictionary = blackboard.get_var(&"va", {}, false)
		if _key >= 0 and v != null and v.get("talk") != null and not a.is_empty():
			v.talk.leave_talk(a, _key)
		_key = -1


## The gesture that shows what a talk is about, by the news's tone.
const TOPIC_GESTURE := {
	"hostile": ["Pointing_Forward", "Disappointed", "Pointing_Arm_Bent"],
	"trouble": ["Disappointed", "Defeated"],
	"grief": ["Crying", "Disappointed"],
	"joy": ["Laughing", "Clapping", "Cheering"],
	"crown": ["Nodding", "Pointing_Forward"],
}


## Answering a call to talk (FindPartner set `called`): go to the spot, face
## them, talk. Comes before anything they were doing but after danger and news.
static func answer() -> BTTask:
	return plain([FreshCall.new(), get_up(), go("meet"), Talk.new(), brk(LOOK)])  # up off the ground first, if a call found them kneeling


## Someone called them to talk a moment ago. A call left unanswered (danger or
## news came first) goes stale, and they're free again: nobody walks to a spot
## their caller left long since.
class FreshCall extends BTCondition:
	func _tick(_delta: float) -> Status:
		if not blackboard.get_var(&"called", false, false):
			return FAILURE
		var them = blackboard.get_var(&"partner", null, false)
		if not (them is Node3D and is_instance_valid(them)) or not FindPartner.booked(blackboard):
			blackboard.set_var(&"called", false)
			blackboard.set_var(&"talking", false)
			blackboard.set_var(&"partner", null)
			Talk.close(blackboard)
			return FAILURE
		return SUCCESS


static func partner(talk: Array = []) -> BTTask:
	var t := FindPartner.new()
	t.talk = talk
	return t


## Turns to face a work spot (the anvil, the rack), and keeps that as the way
## they face their work. Succeeds either way: with no such spot they face as they were.
class FaceSpot extends BTAction:
	@export var key := ""

	func _tick(_delta: float) -> Status:
		var v: Variant = blackboard.get_var(&"vill", null, false)
		if v == null or not (v as Object).has_method("work_spot") or not blackboard.has_var(&"va"):
			return SUCCESS
		var at: Vector3 = v.work_spot(blackboard.get_var(&"va"), key, false)
		var me := (agent as Node3D).global_position
		var flat := Vector2(at.x - me.x, at.z - me.z)
		if at != Vector3.INF and flat.length() > 0.01:
			(agent as Node3D).rotation.y = atan2(flat.x, flat.y)
			blackboard.set_var(&"face", (agent as Node3D).rotation.y)
		return SUCCESS


## A horse on a halter (works.gd): take one loose in the paddock (`take`) or
## tied at the inn (`tied`), and it walks behind them; `tie` leaves it at the
## rail where they stand, `free` lets it loose. Taking fails with no horse to take.
class Lead extends BTAction:
	@export var how := "take"

	func _tick(_delta: float) -> Status:
		if how in ["take", "tied"]:
			var h: Node3D = Works.take_horse(Works.work_root(agent, blackboard), agent as Node3D, how == "tied")
			if h == null:
				return FAILURE
			blackboard.set_var(&"horse", h)
			return SUCCESS
		var h: Variant = blackboard.get_var(&"horse", null, false)
		if h != null and is_instance_valid(h):
			Works.let_go(h, how == "tie")
		blackboard.set_var(&"horse", null)
		return SUCCESS


## Sets something down on a stack, or takes one off (works.gd stock: swords on
## the armoury's rack, sacks by the mill). Taking from an empty stack fails.
class Stock extends BTAction:
	@export var what := "rack"
	@export var n := 1

	func _tick(_delta: float) -> Status:
		var root := Works.work_root(agent, blackboard)
		if root == null:
			return SUCCESS if n >= 0 else FAILURE
		return SUCCESS if Works.add_stock(root, what, n) else FAILURE


static func face(key: String) -> BTTask:
	var t := FaceSpot.new()
	t.key = key
	return t


static func lead(how: String) -> BTTask:
	var t := Lead.new()
	t.how = how
	return t


static func stock(what: String, n: int) -> BTTask:
	var t := Stock.new()
	t.what = what
	t.n = n
	return t


## A load pushed on the barrow where there is one (weapons.gd), else carried.
static func cart() -> String:
	return "Wheelbarrow" if Weapons.can_play("Wheelbarrow") else "Carrying"


static func go(where: String, gait := "Walk") -> BTTask:
	var t := GoTo.new()
	t.where = where
	t.gait = gait
	return t


static func block_is(blocks: Array) -> BTTask:
	var t := BlockIs.new()
	t.blocks = blocks
	return t


## Danger first, for every mind (posted, a villager, a passing scene's person): danger set on them (danger.gd: the
## watcher found them within a threat's reach, or they were struck): a flinch, the one Flee (a run clear of it, or
## home and indoors from raiders, then a cower), then calm and back to what they were doing.
static func danger_branch() -> BTTask:
	var danger := BTSequence.new()
	var check := BTCheckVar.new()
	check.variable = &"danger"
	check.check_type = LimboUtility.CHECK_EQUAL
	var yes := BBVariant.new()
	yes.saved_value = true
	check.value = yes
	danger.add_child(check)
	danger.add_child(get_up())
	danger.add_child(once("React_Front"))
	danger.add_child(Flee.new())
	var calm := BTSetVar.new()
	calm.variable = &"danger"
	var no := BBVariant.new()
	no.saved_value = false
	calm.value = no
	danger.add_child(calm)
	return danger


## A house afire near them and a place for them in the bucket line (fire.gd sets firefight, bucket_at and
## fire_at; Manor Lords' villagers running to the well): they run to it, turn to the fire and pass pails,
## lift and pass, until the roof falls in and the line breaks up (firefight false).
static func villager_fire() -> BTTask:
	var fire := BTSequence.new()
	var check := BTCheckVar.new()
	check.variable = &"firefight"
	check.check_type = LimboUtility.CHECK_EQUAL
	var yes := BBVariant.new()
	yes.saved_value = true
	check.value = yes
	fire.add_child(check)
	fire.add_child(get_up())
	fire.add_child(go("bucket", "Running"))
	fire.add_child(FaceFire.new())
	fire.add_child(run(["Watering", "PickUp_Table", "Looking_Around"], 2, 4))
	return fire


## Turn to the burning house (fire_at).
class FaceFire extends BTAction:
	func _tick(_delta: float) -> Status:
		var at: Vector3 = blackboard.get_var(&"fire_at", Vector3.INF, false)
		var me := (agent as Node3D).global_position
		var flat := Vector2(at.x - me.x, at.z - me.z)
		if at != Vector3.INF and flat.length() > 0.01:
			(agent as Node3D).rotation.y = atan2(flat.x, flat.y)
			blackboard.set_var(&"face", (agent as Node3D).rotation.y)
		return SUCCESS


static func villager_activities(role: String) -> Array:
	match role:
		"farmer":
			var tend := FieldRun.new()
			tend.lo = 3
			tend.hi = 5
			return [
				seq("tend", [go("field"), tend, get_up(), brk(REST + SWIG), step(0.2), run(["Pick_Fruit", "Planting", "Watering"], 3, 5), get_up(), brk(LOOK)]),
				seq("dig", [go("field"), run(["Digging", "Dig_And_Plant"]), once("Wiping_Sweat"), brk(REST)]),
				seq("weed", [go("field"), run(["Fixing_Kneeling"]), get_up(), brk(["Relieved_Sigh", "Arm_Stretching", "Weight_Shift"]), step(0.2), run(["Fixing_Kneeling"]), get_up()]),
				seq("chores", [go("bench"), once("PickUp_Table"), run(["Watering", "Thinking"]), brk(REST)]),  # at the door nothing lies on the ground: no kneeling or shoving at air
				seq("barn", [go("field"), once("PickUp_Table"), go("barn.door", "Carrying"), once("PickUp_Table"), brk(REST)]),  # the cut crop to the barn (none: off)
			]
		# --- the working buildings' hands (works.json jobs) ---
		"apprentice":  # the smith's lad: bellows, quench, coal, and the finished arms to the armoury
			return [
				seq("bellows", [go("forge.bellows"), face("forge.hearth"), run(["Pushing"], 3, 5), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("quench", [go("forge.trough"), face("forge.trough"), once("PickUp_Table"), run(["Watering"], 1, 2), brk(REST)]),
				seq("coal", [go("forge.store"), once("PickUp_Table"), go("forge.hearth", "Carrying"), face("forge.hearth"), once("PickUp_Table"), brk(REST + SWIG)]),
				seq("deliver", [go("forge.anvil"), once("PickUp_Table"), go("armoury.rack", "Carrying"), face("armoury.rack"), once("PickUp_Table"), stock("rack", 1), brk(REST)]),
				seq("stoke", [go("forge.hearth"), face("forge.hearth"), run(["Crouch_Idle"], 1, 2), once("Crouch_And_Point"), brk(["Wiping_Sweat", "Weight_Shift"])]),  # down at the fire's mouth, raking it
			]
		"groom":  # the stables: a horse led to the inn's rail or the gate, fetched home, fed and mucked out
			return [
				seq("lead", [go("paddock.gate"), lead("take"), go("inn.hitch"), lead("tie"), once("PickUp_Table"), brk(REST)]),
				seq("fetch", [go("inn.hitch"), lead("tied"), go("paddock.gate"), lead("free"), brk(LOOK)]),
				seq("gate", [go("paddock.gate"), lead("take"), go("gate"), run(["Looking_Around", "Pointing_Forward", "Waving"], 1, 2), go("paddock.gate"), lead("free"), brk(REST)]),
				seq("fodder", [go("barn.door"), once("PickUp_Table"), go("paddock.gate", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("muck", [go("stables.door"), once("PickUp_Table"), go("stables.heap", "Carrying"), once("PickUp_Table"), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("hoof", [go("inn.hitch"), lead("tied"), run(["Crouch_Idle"], 1, 2), once("Firm_Nod"), go("paddock.gate"), lead("free"), brk(REST)]),  # a hoof looked at on the way home
			]
		"carter":  # the grain chain: field to mill, flour to the granary, bread to the market
			return [
				seq("sacks", [go("field"), once("PickUp_Table"), go("mill.sacks", cart()), once("PickUp_Table"), stock("mill", 1), brk(REST)]),
				seq("flour", [go("mill.door"), stock("mill", -1), once("PickUp_Table"), go("granary.sacks", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("bread", [go("bakery.door"), once("PickUp_Table"), go("market", "Carrying"), once("PickUp_Table"), brk(LOOK)]),
				seq("rest", [go("mill.door"), run(["Idle_Talking", "Wiping_Sweat"], 1, 2), brk(REST)]),
				seq("load", [go("granary.door"), run(["Push_Heavy"], 1, 1), once("PickUp_Table"), go("market", cart()), once("PickUp_Table"), brk(LOOK)]),  # the granary's grain out to the market stalls
			]
		"market" when load("res://scripts/town_life.gd").square_agents_on():  # (loaded, not preloaded: town_life preloads this)
			# The square's shopper (crowd.json square_agents): in off a street, to a stall's front, haggles, takes
			# what was bought and is off up a street with it; or browses along the stalls; or meets a neighbour.
			return [
				# Waits a beat at the counter, points out what they want and talks it over, weighs it up, takes it
				# (the hand-over), nods it's done, and leaves carrying it.
				seq("shop", [go("street"), to_stall(), brk(["Weight_Shift", "Looking_Around"]), run(["Pointing_Forward", "Idle_Talking", "Talking_Hands"], 2, 3), run(["Thinking", "Shake_No", "Arguing"], 1, 1), once("PickUp_Table"), once("Nod_Yes"), brk(["Holding_Idle", "Weight_Shift"]), go("street", "Carrying"), brk(LOOK)]),
				seq("browse", [go("stall"), once("Looking_Around"), run(["Thinking", "Doubtful"], 1, 1), go("stall"), once("PickUp_Table"), run(["Nod_Yes", "Nodding"], 1, 1), brk(LOOK)]),
				seq("gossip", [partner(), go("meet"), Talk.new(), brk(LOOK)]),
				seq("join", [JoinCircle.new(), once("Nod_Yes"), go("stall"), brk(LOOK)]),  # a neighbour's talk joined on the way, then on to the stalls
				seq("errand", [go("stall"), run(["Idle_Talking", "Nodding"], 1, 2), once("PickUp_Table"), go("home", "Carrying"), once("PickUp_Table"), brk(REST)]),
			]
		"gossip":  # the square's gossip: meets a neighbour and talks it over, strolls by the stalls, waves at the well
			return [
				seq("chat", [partner(), go("meet"), Talk.new(), once("Waving"), go("street"), brk(LOOK)]),  # the talk done, a wave, and off up a street
				seq("join", [JoinCircle.new(), once("Waving"), go("street"), brk(["Weight_Shift", "Looking_Around"])]),  # into a talk under way, a third or a fourth
				seq("stroll", [go("stall"), once("Pointing_Forward"), run(["Thinking", "Doubtful"], 1, 1), go("street"), brk(["Weight_Shift", "Arm_Stretching"])]),
				seq("well", [go("draw"), once("Waving"), run(["Idle_Talking", "Laughing", "Nodding"], 1, 2), brk(["Weight_Shift", "Bored"])]),
			]
		"water":  # the square's water carrier: to the well's rim, draws, carries it home or up a street
			return [
				# The bucket set down on the rim, the windlass wound a few turns, the bucket lifted off, a breath, and home with it.
				seq("draw", [go("draw"), once("PickUp_Table"), run(["Pull_Plant"] if Weapons.can_play("Pull_Plant") else ["Pushing"], 2, 3), once("PickUp_Table"), brk(["Wiping_Sweat", "Relieved_Sigh"]), go("home", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("sell", [go("draw"), once("PickUp_Table"), run(["Pushing"], 1, 1), go("stall", "Carrying"), once("PickUp_Table"), run(["Idle_Talking", "Nodding"], 1, 1), brk(LOOK)]),
				seq("chat", [go("draw"), run(["Idle_Talking", "Laughing", "Nodding"], 2, 3), brk(LOOK)]),
			]
		"porter":  # the square's porter: sacks off the market cart, or a load in off the street, to a stall, and back
			return [
				# The cart drawn up at the market: a sack off its tail onto the shoulder, to a stall's pile, set down.
				seq("unload", [go("cart"), once("PickUp_Table"), sack(true), go("stall"), brk(["Weight_Shift", "Looking_Around"]), once("PickUp_Table"), sack(false), run(["Wiping_Sweat", "Arm_Stretching"], 1, 1), brk(REST)]),
				seq("haul", [go("street"), once("PickUp_Table"), sack(true), go("stall"), brk(["Weight_Shift", "Looking_Around"]), once("PickUp_Table"), sack(false), run(["Wiping_Sweat", "Idle_Talking"], 1, 1), brk(REST)]),
				seq("box", [go("stall"), once("PickUp_Table"), go("street", "Box_Walk" if Weapons.can_play("Box_Walk") else "Carrying"), once("PickUp_Table"), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("rest", [go("draw"), run(["Wiping_Sweat", "Idle_Talking"], 1, 2), brk(REST)]),
			]
		"market":
			return [
				seq("browse", [go("market"), once("Looking_Around"), once("PickUp_Table"), run(["Thinking", "Doubtful"], 1, 1), brk(LOOK)]),
				seq("haggle", [go("market"), run(["Idle_Talking", "Arguing"], 2, 4), run(["Nod_Yes", "Shake_No"], 1, 1), brk(["Pleased", "Looking_Around"])]),
				seq("carry", [go("market"), once("PickUp_Table"), go("home", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("gossip", [partner(), go("meet"), Talk.new(), brk(LOOK)]),
			]
		"pious":  # the priest and the devout
			return [
				seq("pray", [go("sept"), run(["Praying", "Kneeling"], 2, 3), get_up(), brk(LOOK)]),
				seq("preach", [go("well"), run(["Talking", "Idle_Talking"], 2, 3), once("Bow"), brk(["Weight_Shift"])]),
				seq("alms", [go("bench"), once("PickUp_Table"), go("sept", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("tend", [go("sept"), run(["Praying", "Kneeling"]), brk(REST)]),
			]
		"tavern":  # a drinker
			return [
				seq("drink", [go("tavern"), run(["Drinking"], 2, 3), run(["Laughing", "Telling_Secret", "Idle_Talking"], 2, 3), brk(["Drunk_Idle", "Weight_Shift"])]),
				seq("sit", [go("tavern"), step(0.3), once("Stand_To_Sit"), run(["Sitting_Drinking"], 2, 3), brk(["Laughing"])]),
				seq("song", [go("tavern"), run(["Clapping", "Cheering"], 2, 3), run(["Dance"], 1, 2), brk(["Laughing"])]),
				seq("home", [go("tavern"), run(["Drinking"], 1, 2), go("home", "Injured_Walk"), brk(["Drunk_Idle", "Weight_Shift"])]),
			]
		"keeper":  # the tavern keeper
			return [
				seq("serve", [go("tavern"), once("PickUp_Table"), step(0.3), once("PickUp_Table"), run(["Idle_Talking", "Nodding"], 1, 2), brk(REST)]),
				seq("counter", [go("tavern"), run(["PickUp_Table"]), brk(["Wiping_Sweat", "Weight_Shift"])]),
				seq("barrels", [go("bench"), once("PickUp_Table"), go("tavern", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("lute", [go("tavern"), run(["Lute_Playing"], 2, 3), brk(["Bored"])]),
			]
		"gentry":
			return [
				seq("promenade", [go("market"), once("Looking_Around"), run(["Nodding", "Idle_Talking", "Whispering"], 1, 2), brk(["Weight_Shift"])]),
				seq("prayers", [go("sept"), run(["Praying"], 2, 3), get_up(), brk(LOOK)]),
				seq("greet", [go("well"), once("Bow"), run(["Talking", "Telling_Secret", "Laughing"], 2, 3), once("Waving")]),
			]
		"child":
			return [
				seq("play", [go("home"), run(["Dance", "Waving", "Laughing"], 2, 3), brk(["Looking_Around"])]),
				seq("tag", [go("well", "Running"), run(["Dodge_Left", "Dodge_Right"], 2, 3), go("home", "Running"), brk(["Laughing"])]),
				seq("hide", [go("bench", "Sneak"), run(["Looking_Around"], 1, 1), go("well", "Running"), brk(["Laughing"])]),
				seq("sit", [go("well"), run(["Sitting_Cross_Legged", "Sitting_Ground"], 1, 2), get_up(), brk(["Waving"])]),
				seq("errand", [go("market"), once("PickUp_Table"), go("home", "Carrying"), once("PickUp_Table")]),
			]
		"crafter":
			return [
				seq("craft", [go("bench"), run(["PickUp_Table", "Thinking"]), once("Wiping_Sweat"), brk(REST)]),
				seq("fetch", [go("well"), once("PickUp_Table"), go("bench", "Carrying"), once("PickUp_Table"), brk(REST)]),
				seq("sell", [go("market"), run(["Idle_Talking", "Arguing"], 2, 3), run(["Nodding"], 1, 1), brk(LOOK)]),
			]
		"idler":
			return [
				seq("chat", [partner(), go("meet"), Talk.new(), brk(LOOK)]),
				seq("lounge", [go("bench"), run(["Sitting_Ground", "Sitting_Idle", "Sitting_Cross_Legged"], 1, 2), get_up(), brk(["Arm_Stretching", "Bored"])]),
				seq("watch", [go("market"), run(["Looking_Around", "Bored", "Thinking"], 1, 2), brk(REST)]),
				seq("nap", [go("home"), run(["Sitting_Cross_Legged"], 1, 1), get_up(), brk(["Arm_Stretching"])]),  # a doze against the house wall: nobody lies full length in the street by day (professional-feel audit)
			]
	return []


## Succeeds while the villager's town is in the state `mood` (the bridge's states, villagers.town_data:
## feast, riot, hunger).
class MoodIs extends BTCondition:
	@export var mood := ""

	func _tick(_delta: float) -> Status:
		# The town's states as the bridge decided them (Awareness.town_in / city_in: view.js townStates); the
		# villager_moods selector's order (feast, riot, hunger) with the bridge's joy dropped while a joyless one holds.
		if blackboard.get_parent() != null:  # the town's scope (awareness.gd): the one mirror
			return SUCCESS if Awareness.town_in(blackboard, mood) else FAILURE
		var a: Dictionary = blackboard.get_var(&"va")
		var v: Node = blackboard.get_var(&"vill")
		return SUCCESS if Awareness.city_in(v.town_data(a), mood) else FAILURE


static func plain(steps: Array) -> BTTask:
	var s := BTSequence.new()
	for t in steps:
		s.add_child(t)
	return s


## In rain or a storm, a steady share of the townsfolk (the same people for the whole shower: by who they
## are, not a roll each tick) are rained in. Children and the tavern's folk among them.
class RainedIn extends BTCondition:
	func _tick(_delta: float) -> Status:
		var w := String(blackboard.get_var(&"weather", "clear", false))
		var share := float(preload("res://scripts/data.gd").num("weather", "home." + w, 0.0)) if w in ["rain", "storm"] else 0.0
		if share <= 0.0 or not load("res://scripts/weather_fx.gd").dressed():  # load: weather_fx reaches main
			return FAILURE
		var a: Dictionary = blackboard.get_var(&"va", {}, false)
		var who := float(hash(int(a.get("i", 0)) * 31 + int(a.get("town", 0)))) / 2147483647.0
		return SUCCESS if absf(fmod(who, 1.0)) < share else FAILURE


## Succeeds in `season` (the realm scope's season).
class SeasonIs extends BTCondition:
	@export var season := ""

	func _tick(_delta: float) -> Status:
		return SUCCESS if String(blackboard.get_var(&"season", "", false)) == season else FAILURE


static func season_is(season: String) -> BTTask:
	var t := SeasonIs.new()
	t.season = season
	return t


static func mood_is(mood: String) -> BTTask:
	var t := MoodIs.new()
	t.mood = mood
	return t


static func flag(name: StringName) -> BTTask:
	var check := BTCheckVar.new()
	check.variable = name
	check.check_type = LimboUtility.CHECK_EQUAL
	var yes := BBVariant.new()
	yes.saved_value = true
	check.value = yes
	return check


## What the town's mood does to a villager's day, ahead of their calling: a
## feast pulls everyone to the bonfire; in a riot the angry ones shout in the
## square and the rest bar their doors and watch; hunger slumps the frail at
## their doors and the empty stalls.
static func villager_moods() -> Array:
	var DAY: Array = load("res://scripts/town_scenes.gd").daytime()  # the working day's parts: the director's rows (load: town_scenes preloads this file)
	# Round the feast's fire, on a place of their own in its ring (villagers "feast"; the square if it's full).
	var feast := plain([mood_is("feast"), block_is(DAY), go("feast"), run(["Dance", "Cheering", "Clapping", "Drinking"], 2, 3), brk(["Laughing"])])
	var angry := BTSelector.new()
	angry.add_child(plain([flag(&"moody"), go("well"), run(["Yelling", "Arguing"], 2, 4), once("Pointing_Forward"), brk(LOOK)]))
	angry.add_child(plain([go("home"), run(["Looking_Around", "Terrified"], 1, 2)]))
	var riot := plain([mood_is("riot"), block_is(DAY), angry])
	var hunger := plain([mood_is("hunger"), block_is(DAY), flag(&"moody"), go("home"), run(["Defeated", "Praying", "Looking_Around"], 1, 2), brk(["Crying", "Defeated"])])
	return [feast, riot, hunger]


## A villager's mind: at night and dawn they go home and rest; through the day
## their role's activities, one at a time and never the same twice running.
static func give_villager(person: Node3D, a: Dictionary, vill: Node) -> bool:
	var role := String(a.get("role", ""))
	var rng: RandomNumberGenerator = a["rng"]
	if role == "tavern" and int(a["i"]) % 4 == 0:
		role = "keeper"  # one in four of the tavern's folk keeps it
	var acts := villager_activities(role)
	if acts.is_empty():
		return false
	person.set_meta(&"post", role)  # their calling: how their moves sound (soundscape.gd, sounds.json posts)
	var life := BTDynamicSelector.new()
	life.add_child(danger_branch())
	life.add_child(villager_fire())
	life.add_child(react())
	life.add_child(answer())
	for m in villager_moods():
		life.add_child(m)
	var night := BTSequence.new()
	if role in ["tavern", "keeper"]:
		# The tavern keeps late: its folk are there till the night's end, home at dawn.
		night.add_child(block_is(["night"]))
		night.add_child(go("tavern"))
		night.add_child(run(["Drinking", "Idle_Talking", "Laughing"] if role == "tavern" else ["PickUp_Table", "Idle_Talking"], 1, 2))
		night.add_child(brk(["Drunk_Idle", "Weight_Shift"] if role == "tavern" else REST))
		life.add_child(night)
		night = BTSequence.new()
		night.add_child(block_is(["dawn"]))
	else:
		night.add_child(block_is(["night", "dawn"]))
	night.add_child(go("home"))
	night.add_child(brk(["Idle", "Breathing_Idle"]))
	life.add_child(night)
	# Rain or a storm: a share of those who'd be out stay home (Manor Lords, Foundation: a wet town empties;
	# data/weather.json home, read through the realm's weather in the mirror).
	life.add_child(plain([RainedIn.new(), go("home"), brk(["Idle", "Breathing_Idle"])]))
	if not role in ["tavern", "keeper"]:
		# Winter evenings are spent indoors: home early, the square left to the few.
		life.add_child(plain([season_is("winter"), block_is(["evening"]), go("home"), brk(["Idle", "Breathing_Idle"])]))
	life.add_child(weighed(acts + state_activities(), rng.randi()))
	var root := BTSequence.new()
	var first := BTRandomWait.new()
	first.min_duration = 0.5
	first.max_duration = 6.0
	root.add_child(first)
	var forever := BTRepeat.new()
	forever.forever = true
	forever.add_child(life)
	root.add_child(forever)
	var bt := BehaviorTree.new()
	bt.root_task = root
	var player := BTPlayer.new()
	player.name = "Mind"
	player.set_scene_root_hint(person)  # made at runtime, with no owner: LimboAI needs to be told its scene
	player.behavior_tree = bt
	# One in three is quick to anger or slow to cope: they shout in a riot and slump in a famine.
	Awareness.assign(player, {"moody": role != "child" and rng.randf() < 0.35, "va": a,
		"ground": func(q: Vector3) -> float: return vill.terrain.height_at(q.x, q.z), "vill": vill,
		"post": person.position, "face": person.rotation.y, "last_activity": "", "last_clip": "", "last_breaker": "",
		"alert": false, "at_post": true, "called": false, "called_at": 0, "talking": false, "talk_pool": [], "partner": null,
		"topic": "", "choices": acts.size(), "danger": false, "firefight": false})  # its starting state, through the store
	person.add_child(player)
	AnimLOD.add_mind(player)
	a["mind"] = player
	Danger.watch(person)  # within a threat's reach and near the camera, their Flee (danger.gd)
	_attach(player, int(a.get("town", -1)))
	return true
