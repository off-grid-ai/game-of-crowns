extends RefCounted
## How a person moves, as data: the one decider of every move anyone asks of a person (Mac 2026-12-04: "crowds on the
## GPU, nothing built on the main thread"). It holds no node: a townsman past the ring is this record and a copy in
## the GPU crowd (vat_crowd.gd reads his clip, pace and time straight off it), and only a man near the lens has a
## picture of it, motion.gd's AnimationTree (`view`), which applies what is decided here and decides nothing itself.
## The person keeps it as his meta "gait" (People.gait).
##
## The states, as motion.gd draws them (Godot's AnimationNodeStateMachine):
##   loop_a / loop_b   a move that repeats (idle, walk, work, talk)
##   once_a / once_b   a move played once (a cut, a parry, a reel, a cheer), which runs to its end and then returns to
##                     rest by itself (here: when its time on the realm's clock has run out)
##   hold_a / hold_b   a move played once that holds its last frame (a guard raised, a man knocked down)
##   rest              on their feet: stance, walk, run, by how fast they really cross the ground
##   dead              a death, held on its last frame. Nothing leads out of it.
## A repeating move asked while the person is on the move (work, talk) waits until they stop; the legs carry them.
## Two slots of each kind, used in turn, so the picture always cross-fades from one move into the next.

const Clock := preload("res://scripts/world_clock.gd")
const Weapons := preload("res://scripts/weapons.gd")
const Data := preload("res://scripts/data.gd")

static var SETTLE: float = Data.num("people", "motion.settle", 0.3)  # (people.json motion.settle) seconds moving, or still, before a standing move gives way or comes back
static var TURN_EASE: float = Data.num("people", "motion.turn_ease", 6.0)  # (people.json motion.turn_ease) how quickly a turn settles (per second)
static var STEP_FLOOR: float = Data.num("people", "motion.step_floor", 0.35)  # (people.json motion.step_floor) the slowest cadence a moving walk plays at, of its own speed
static var STEP_CEIL: float = Data.num("people", "motion.step_ceil", 1.35)  # (people.json motion.step_ceil) the quickest: past it the walk breaks into the run
# Moves that are one-off by nature. Everything else loops.
const ONCE := ["Sword_Attack", "SS_Slash", "SS_Attack", "SS_Kick", "SS_Block_1", "SS_Block_2", "SS_Impact",
	"GS_Attack", "GS_Slash", "GS_Kick", "GS_Block_1", "GS_Impact", "GS_Spin",
	"Axe_Down", "Axe_Horizontal", "Axe_Backhand", "Axe_Spin", "Axe_Kick", "Axe_Block_React", "Axe_Combo",
	"Punch_", "Kick_Front", "Shield_Block", "Spear_Thrust", "Bow_Shoot", "Bow_Draw", "Hit",
	"React_", "Head_Light", "Head_Big", "Body_Light", "Body_Big", "Side_", "Kidney_", "Groin_", "Legs_",
	"Stunned", "Dodge_", "Battlecry", "Salute", "Getting_Up", "Knocked_Down", "Back_Hit", "Back_Head",
	"Sit_To_Stand", "Stand_To_Sit", "Quick_Formal_Bow", "Left_Turn", "Right_Turn"]
const DEATHS := ["Death", "SS_Death", "GS_Death", "Sword_Death", "Fall_Back_Death"]
# Moves that are a way of going, played by the legs, not as a move.
const RUNS := ["Running", "Sprint"]
const WALKS := ["Walk", "SS_Walk", "GS_Walk", "Axe_Walk", "Injured_Walk", "Sneak"]
const WALK_PACE := 0.17  # world units a second the Walk clip covers (people.gd WALK_PACE)
const RUN_PACE := 0.45  # and Running (people.gd RUN_PACE)
const MOVING := WALK_PACE * 0.5  # steadier than this is going somewhere
const STATES := ["loop_a", "loop_b", "once_a", "once_b", "hold_a", "hold_b", "rest"]
## A load carried on the move: the arms from these clips over the legs' walk, so a sack or a crate shows while they walk.
const CARRIES := ["Carrying", "Box_Idle", "Carry_Walk"]
## Moves played low, on the knees, sat or lying (docs/review/first-principles-motion.md, stage 2): from one of these to
## a standing move the body rises (people.json rise), never a crossfade that pops.
const LOW := ["Fixing_Kneeling", "Interact", "Kneeling", "Praying", "Planting", "Dig_And_Plant", "Sitting_Ground", "Sitting_Cross_Legged",
	"Sitting_Idle", "Sitting_Drinking", "Sitting_Talking", "Sleeping_Idle", "Defeated", "Milking"]
const TURN_RATE := deg_to_rad(300.0)  # how fast a person turns on the spot or mid-stride (about a full turn in 1.2 s)

var body: Node3D  # the person
var view: Object = null  # motion.gd, while he is whole: the picture of what is decided here
## Each way of going's stride on this body's own legs (people.gd strides_of), in skeleton units a second at speed 1.
var strides := {}
## His skeleton's size against his own (people.gd: slimmed, aged), for a man with no skeleton: his stride in the world
## is his own scale times this. 0 while a view measures the skeleton itself.
var rig_k := 0.0
var speed := 1.0  # how fast the current move plays
var errand_load := ""  # the errand's load's move ("Carrying", "Wheelbarrow"): while set the tool stays in hand whatever plays
var st := "rest"  # the state he is in (STATES, "dead")
var clip := ""  # the move now playing in it
var legs := {"stand": "Idle", "walk": "Walk", "run": "Running"}  # the rest state's clips
var carry := ""  # the arms' load over the walking legs
var carry_on := false  # the load is over the legs now
var feet := 0.0  # where the legs' blend stands (world units a second): stance, walk, run
var _turn := {"loop": false, "once": false, "hold": false}  # which slot of each kind is next
var _offset := 0.0  # where in its clip his state's move began (clip seconds)
var _t0 := 0.0  # Clock seconds his state began
var _pace := 0.0  # ground covered, world units a second, eased
var _last := Vector3.INF
var _for := 0.0  # how long the person has been moving (or still)
var _wish := ""  # a repeating move asked while on the move, for when they stop
var _held_for := ""  # the move whose tool is in hand now (weapons.gd)
var _sk_scale := 0.0  # his skeleton's size in the world when the legs' points were last set
var _yaw := INF  # the way the body faces now, in the world
var _yaw_set := 0.0  # the body's own rotation as _face last left it
var _yaw_wish := 0.0  # the way its mover wants it to face, in its holder's frame
var _libs := {}  # library name -> AnimationLibrary: the moves he knows ("" the shared one, "ride" a rider's seat)


## A person's moves, from the shared library; `stance` is his stance between one-off moves.
func setup(person: Node3D, lib: AnimationLibrary, stance: String) -> void:
	body = person
	_libs[""] = lib
	_assign("stand", stance, Animation.LOOP_LINEAR, randf())
	var phase := randf()
	_assign("walk", "Walk", Animation.LOOP_LINEAR, phase)
	_assign("run", "Running", Animation.LOOP_LINEAR, phase)
	clip = stance
	st = "rest"
	_t0 = Clock.seconds()


func has_animation(c: String) -> bool:
	return get_animation(c) != null


func get_animation(c: String) -> Animation:
	var i := c.find("/")
	var lib: AnimationLibrary = _libs.get("" if i < 0 else c.left(i))
	var n := StringName(c if i < 0 else c.substr(i + 1))
	return lib.get_animation(n) if lib and lib.has_animation(n) else null


## Plays a move. One-off moves (a cut, a reel) run once and return to rest; `hold` keeps their last frame instead.
## Returns how long one pass takes at this speed. Asking anything of the dead does nothing: Dead is the end.
func play(c: String, rate := 1.0, hold := false, phase := -1.0, repeat := false) -> float:
	if dead() or not has_animation(c):
		return 0.0
	var length := get_animation(c).length / maxf(rate, 0.01)
	# Down low and asked a standing move: up first (people.json rise); the move waits (as a wish) until they stand.
	var rise := _rise_from(clip) if is_low() else ""
	if rise != "" and not c in LOW and not c in WALKS and not c in RUNS and c != rise \
			and not c.begins_with("Getting_Up") and not is_once(c):
		play(rise)
		_wish = c
		return length + get_animation(rise).length
	# A load on the move: the arms carry it over the walking legs.
	if _carried(c) and _pace > MOVING and not _mounted():
		if carry != c:
			_assign("carry", c, Animation.LOOP_LINEAR, randf())
		_carry(true)
		_wish = ""
		if _now() != "rest":
			_travel("rest")
		return length
	_carry(false)  # anything else: empty arms swing again
	# A way of going (a walk, a run): it becomes the legs' walk or run; how fast they go is how fast the person moves.
	if c in WALKS or c in RUNS:
		var leg := "run" if c in RUNS else "walk"
		if String(legs[leg]) != c:
			_assign(leg, c, Animation.LOOP_LINEAR, randf())
		_wish = ""
		if _now() != "rest":
			_travel("rest")
		clip = String(legs["stand"])
		return length
	# A repeating standing move asked on the move waits until they stop: a body still carried along walks, it never
	# glides in a standing pose.
	var on_move := _pace > MOVING and not _mounted()
	if not (hold or (is_once(c) and not repeat)) and on_move and (_now() == "rest" or _now().begins_with("loop")):
		_wish = c
		if _now() != "rest":
			_travel("rest")
		return length
	# `repeat` loops a move that is one-off by nature: a drill, a cut practised over and over.
	var once := hold or (is_once(c) and not repeat)
	speed = rate
	if not once and c == clip and _now().begins_with("loop"):
		return length  # already doing it
	# The same one-off asked again while it still runs carries on rather than starting over; a held pose stays held.
	if once and c == clip and (_now().begins_with("hold") or (_now().begins_with("once") and position() < get_animation(c).length - 0.05)):
		return length
	var kind := "hold" if hold else ("once" if once else "loop")
	_turn[kind] = not _turn[kind]
	var to: String = kind + ("_a" if _turn[kind] else "_b")
	_assign(to, c, Animation.LOOP_NONE if once else Animation.LOOP_LINEAR, randf() if phase < 0.0 and not once else maxf(phase, 0.0))
	clip = c
	_wish = ""
	_travel(to)
	return length


## Called as he is stepped (anim_lod.gd near, vat_crowd.gd far): how fast the person crosses the ground drives the
## legs. A standing repeating move gives way to the legs once they are clearly going somewhere, and comes back once
## they stop.
func track(delta: float) -> void:
	if body == null or delta <= 0.0 or dead():
		return
	if view:
		view._kneel(body, delta)
	var at := body.global_position
	var now_pace := 0.0  # the ground covered this very frame, uneased
	if _last != Vector3.INF and not _mounted():
		var flat := Vector2(at.x - _last.x, at.z - _last.z).length() / delta
		_refit()
		now_pace = flat
		# It eases quickly: a walk starting is in the legs within a few frames, not a third of a second.
		_pace = lerpf(_pace, flat, minf(1.0, delta * 20.0))
	_last = at
	if _mounted():
		_yaw = INF  # a rider faces as the horse does; picked up afresh on foot
	else:
		_face(delta)
	# Once moving, below walking pace the walk plays whole at a slower cadence (never half stance, half walk at full
	# cadence); past a brisk walk the run plays whole at a slower cadence, as the walk does below its pace (the two
	# clips' footfalls never meet and planted feet skate: Mac 2026-11-17).
	var walk := _leg_pace("walk")
	var run := _leg_pace("run")
	var slow := _pace > walk * 0.12 and _pace < walk * STEP_CEIL
	var jog := not slow and _pace >= walk * STEP_CEIL and _pace < run
	_feet(walk if slow else (run if jog else _pace))
	var now := _now()
	var going := _pace > MOVING or now_pace > MOVING
	if going and now.begins_with("loop"):
		# A body covering ground walks at once; a standing move never glides along.
		_wish = clip
		_for = 0.0
		_travel("rest")
		if _carried(_wish):
			# The load stays in the arms over the walking legs.
			if carry != _wish:
				_assign("carry", _wish, Animation.LOOP_LINEAR, randf())
			_carry(true)
	elif not going and now == "rest" and _wish != "":
		_for += delta
		if _for > SETTLE:
			var w := _wish
			_wish = ""
			_for = 0.0
			play(w, speed)
	else:
		_for = 0.0
	# Past a run's pace the legs go quicker to keep up.
	if now == "rest":
		speed = maxf(1.0, _pace / run)
		if slow:
			speed = maxf(STEP_FLOOR, _pace / walk)
		elif jog:
			speed = maxf(STEP_FLOOR, _pace / run)
	sync_held()


## The tool in hand matches the move now (weapons.gd CLIP_TOOLS), so a hand is never empty while the move that needs
## it plays.
func sync_held() -> void:
	var moving := errand_load if errand_load != "" else held_clip()  # the errand's load, whatever the body plays
	if moving != _held_for and body != null:
		_held_for = moving
		Weapons.hold_for(body, moving)


func _carried(c: String) -> bool:
	return c in CARRIES or c == "Wheelbarrow"


## The move whose hands count: a load carried over walking legs, or the move now playing.
func held_clip() -> String:
	var now := _now()
	if now == "rest" and carry_on:
		return carry
	return current(now)


## Test aid (the motion probe's empty-hand line): the state behind what held_clip() reads.
func held_state() -> String:
	return "now=%s carry_on=%s %s clip=%s carry=%s wish=%s held_for=%s" % [_now(), carry_on, "moving" if _pace > MOVING else "still",
		clip, carry if carry != "" else "-", _wish, _held_for]


## The move that brings the body up from low move `last` (people.json rise), "" for none or none on hand.
func _rise_from(last: String) -> String:
	var R: Dictionary = Data.value("people", "rise", {})
	var c := ""
	if not bool(R.get("on", true)):
		c = "Getting_Up"
	elif last in (R.get("lying", ["Sleeping_Idle"]) as Array):
		c = String(R.get("from_lying", "Getting_Up"))
	elif last in (R.get("seated", []) as Array):
		c = String(R.get("from_seat", "Sitting_Exit"))
	return c if c != "" and has_animation(c) else ""


## Whether the body is down low now (LOW).
func is_low() -> bool:
	return _now() != "rest" and clip in LOW


func _travel(to: String) -> void:
	st = to
	_t0 = Clock.seconds()
	if view:
		view._show_travel(to)


## Where in its clip his state's move is now (clip seconds; a loop wraps, a one-off stops at its end).
func position() -> float:
	var a := get_animation(clip) if st != "rest" else null
	var p := _offset + (Clock.seconds() - _t0) * speed
	if a == null:
		return p
	return fposmod(p, a.length) if not (st.begins_with("once") or st.begins_with("hold") or st == "dead") else minf(p, a.length)


## The body turns toward where its mover set it facing, at a person's rate. Movers keep setting rotation.y; that's the
## wish. Facing is kept in the world, so whatever turns the body (its mover, or what carries it) it turns at that rate.
func _face(delta: float) -> void:
	var holder := body.get_parent() as Node3D
	var carried := holder.global_rotation.y if holder else 0.0
	var y := body.rotation.y
	if _yaw == INF:
		_yaw = carried + y
		_yaw_wish = y
		_yaw_set = y
		return
	if not is_equal_approx(y, _yaw_set):
		_yaw_wish = y  # the mover asked for a new facing since last frame (in its holder's frame)
	# Eased toward the wish, never faster than TURN_RATE: a mover's small jitter is settled gently, never chased.
	var off := angle_difference(_yaw, carried + _yaw_wish)
	_yaw += clampf(off * (1.0 - exp(-TURN_EASE * delta)), -TURN_RATE * delta, TURN_RATE * delta)
	_yaw_set = _yaw - carried
	body.rotation.y = _yaw_set


func _mounted() -> bool:
	return body != null and body.has_meta("mounted")


## A man goes down and stays down.
func die(c: String, rate := 1.0) -> void:
	if dead():
		return
	if not has_animation(c):
		c = "Death01"
	_assign("dead", c, Animation.LOOP_NONE, 0.0)
	clip = c
	speed = rate
	_travel("dead")


## The stance between one-off moves (Sword_Idle for a soldier at the ready).
func set_ready(c: String) -> void:
	if not dead() and has_animation(c):
		_assign("stand", c, Animation.LOOP_LINEAR, randf())


func dead() -> bool:
	return st == "dead"


## The move now playing (a one-off that has finished reads as the rest stance).
func current(at := "") -> String:
	if (at if at != "" else _now()) == "rest":
		if _pace > MOVING:
			return String(legs["run" if _pace > (_leg_pace("walk") + _leg_pace("run")) * 0.5 else "walk"])
		return String(legs["stand"])
	return clip


static func is_once(c: String) -> bool:
	if c == "Bow":
		return true  # the courtly bow, once (not Bow_Aim or Bow_Idle, which hold)
	for p in ONCE + DEATHS:
		if c.begins_with(p):
			return true
	return false


## The state now: a one-off whose time has run out has gone back to rest by itself (as the picture's AT_END does).
func _now() -> String:
	if st.begins_with("once"):
		var a := get_animation(clip)
		if a == null or _offset + (Clock.seconds() - _t0) * speed >= a.length:
			st = "rest"
			_t0 = Clock.seconds()
	return st


## Adds a set of moves (a rider's seat) under its own name: "ride/Seat".
func add_moves(lib_name: String, lib: AnimationLibrary) -> void:
	if not _libs.has(lib_name):
		_libs[lib_name] = lib
	if view:
		view._show_moves(lib_name, lib)


## A slot given its move: the legs' (stand, walk, run), the arms' load (carry), or a state's; the picture told.
func _assign(slot: String, c: String, loop: int, phase: float) -> void:
	if legs.has(slot):
		legs[slot] = c
	elif slot == "carry":
		carry = c
	else:
		var a := get_animation(c)
		_offset = clampf(phase, 0.0, 1.0) * a.length * 0.999 if a else 0.0
	if view:
		view._show(slot, c, loop, phase)


func _carry(on: bool) -> void:
	if carry_on == on:
		return
	carry_on = on
	if view:
		view._show_carry(on)


func _feet(at: float) -> void:
	feet = at
	if view:
		view._show_feet(at)


## The pace the legs' walk or run plays at speed 1, in world units a second: its clip's stride on this body's legs
## (strides) at the skeleton's size in the world.
func _leg_pace(leg: String) -> float:
	return float(strides.get(String(legs[leg]), strides.get("Walk" if leg == "walk" else "Running", 0.0))) * _sk_scale


## The legs' walk and run points at this body's own stride in the world, set again whenever the skeleton's size there
## changes (made, grown, carried by a scaled holder).
func _refit() -> void:
	var sc := 0.0
	if view:
		sc = float(view._sk_size())
	elif rig_k > 0.0 and body:
		sc = body.global_transform.basis.z.length() * rig_k
	if sc <= 0.0 or is_equal_approx(sc, _sk_scale):
		return
	_sk_scale = sc
	if view:
		view._show_fit()


## A gesture (a nod, a wave) over whatever the legs are doing, the upper body only, once: drawn only by a picture, so
## 0.0 (it doesn't play) for a man with none, the dead, a rider, or while a blow, a held pose or a fall owns the body.
func gesture(c: String, rate := 1.0) -> float:
	if view == null or not has_animation(c) or dead() or _mounted() or body_busy():
		return 0.0
	return float(view._show_gesture(c, rate))


## True while a one-off, a held pose or death plays: the whole body is taken.
func body_busy() -> bool:
	var now := _now()
	return now.begins_with("once") or now.begins_with("hold") or now == "dead"
