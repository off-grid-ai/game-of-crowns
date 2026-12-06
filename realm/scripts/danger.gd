extends RefCounted
## Danger: the one answer to "is something here worth running from" (docs/review/duplication/REPORT.md M1). Every
## source posts here (raise): a house catching (fire.gd), a man struck in the street (villagers.gd), raiders at a town
## or a battle beside it (villagers.gd, army_field.gd), a rout, a riot, any hostile news on the bus (town_scenes.gd).
## Every body asks here (should_flee), and every body runs the same way: a mind's one Flee (npc_mind.gd Flee), or for a
## body with no mind (a plough team, a flock, a cart on the road, a castle's servant) bolt(), which runs the same
## distance at the same pace, cowers as long, then walks back to what it was doing.
##
## Cheap by construction:
##   - nothing at all runs while no threat lives: the watcher registers on the one tick (ticker.gd) with the first
##     threat and leaves it with the last;
##   - threats sit in a grid of cells (towns.json panic.cell), so a question reads one cell; a threat too wide for
##     the grid (panic.wide_cells) is kept on a short list read by every question;
##   - a question allocates nothing but its answer;
##   - the watcher (panic.look seconds a look) asks only for bodies the camera has NOW or NEAR (relevance.gd).
## Every radius, distance, lifetime and pace is data: towns.json panic (and its kinds), gait.json.

const Data := preload("res://scripts/data.gd")
const WorldClock := preload("res://scripts/world_clock.gd")
const Relevance := preload("res://scripts/relevance.gd")
const Ticker := preload("res://scripts/ticker.gd")
const Mover := preload("res://scripts/mover.gd")
const People := preload("res://scripts/people.gd")
const Animals := preload("res://scripts/animals.gd")
const Ground := preload("res://scripts/ground.gd")
const Awareness := preload("res://scripts/awareness.gd")

const CLIPS_RUN := ["Running_A", "Running", "Walk"]  # the first a body has, for the run
const CLIPS_COWER := ["Terrified", "Looking_Around", "Crouch_And_Point"]  # one of these, looking back at it


class Threat:
	var kind := ""
	var at := Vector3.ZERO
	var reach := 0.0
	var power := 1.0
	var source := ""
	var until := 0  # WorldClock msec
	var wide := false  # on the wide list, not in the cells


class Watch:
	var body: Object  # untyped: a freed node is found by is_instance_valid, never touched
	var react := Callable()  # (body, flee) -> void; none: the body's mind takes it (npc_mind Flee)
	var nerve := 0.5
	var next := 0  # WorldClock msec before which it isn't asked again (it is running already)


## The cells: a threat in every cell its widest reach touches (cell -> Array[Threat]). Rebuilt from _threats only.
class Index:
	var cells := {}
	var wide: Array = []


static var _threats: Array = []  # Array[Threat], the live ones (and the just expired, until the next sweep)
static var _index := Index.new()
static var _watched: Array = []  # Array[Watch]
static var _compacted := 0  # how many were watched at the last compaction (watch() compacts as the list doubles)
static var _ticking := false


# --- data ---------------------------------------------------------------------------------------------------

static func _p(key: String, fallback: float) -> float:
	return Data.num("towns", "panic." + key, fallback)


## A number for a kind (towns.json panic.kinds.<kind>.<key>), else panic.<key>.
static func kind_num(kind: String, key: String, fallback: float) -> float:
	return Data.num("towns", "panic.kinds.%s.%s" % [kind, key], _p(key, fallback))


## Whether a kind sends a townsman home and indoors rather than just away (towns.json panic.kinds.<kind>.indoors).
static func indoors(kind: String) -> bool:
	return bool(Data.value("towns", "panic.kinds.%s.indoors" % kind, false))


## A body class's pace (gait.json <body>.<how>: walk, run, panic), world units a second.
static func speed(body := "person", how := "panic") -> float:
	return Data.num("gait", "%s.%s" % [body, how], Data.num("gait", "person." + how, 0.42))


## Seconds a body cowers where its run ends.
static func cower_s() -> float:
	return randf_range(_p("cower_min", 4.0), _p("cower_max", 8.0))


## The reach that frightens a body of `nerve` (0 jumpy, 1 steady; 0.5 the plain reach).
static func _reach_for(reach: float, nerve: float) -> float:
	return reach * maxf(0.0, 1.0 + (0.5 - nerve) * _p("nerve", 1.0))


# --- the service -------------------------------------------------------------------------------------------

## Posts a danger: `kind` (fire, struck, raid, battle, rout, riot, or any hostile news), where, how far it frightens
## (world units; 0 or less: the kind's own reach from data), how strongly (ranks threats; 0..1), and who posts it.
## A source posting again (the same kind and source) moves and renews its one entry. It lasts its kind's life.
static func raise(kind: String, at: Vector3, reach: float, power := 1.0, source := "") -> void:
	if reach <= 0.0:
		reach = kind_num(kind, "reach", 1.0)
	var until := WorldClock.msec() + int(1000.0 * kind_num(kind, "life", 10.0))
	var t: Threat = null
	if source != "":
		for o: Threat in _threats:
			if o.kind == kind and o.source == source:
				t = o
				break
	var fresh := t == null
	if fresh:
		t = Threat.new()
		t.kind = kind
		t.source = source
		_threats.append(t)
	var moved := fresh or not t.at.is_equal_approx(at) or not is_equal_approx(t.reach, reach)
	t.at = at
	t.reach = reach
	t.power = power
	t.until = until
	if moved:
		_reindex()
	_start()


## A key for a danger at a place, so two posters of the same thing (a fire's own alarm and the news of it) renew one
## entry instead of making two.
static func key(kind: String, at: Vector3) -> String:
	return "%s@%d,%d" % [kind, roundi(at.x * 2.0), roundi(at.z * 2.0)]


## Every live threat whose reach takes in `p`: [{kind, at, reach, power}].
static func threats_near(p: Vector3) -> Array:
	var out: Array = []
	if _threats.is_empty():
		return out
	var now := WorldClock.msec()
	for list in [_index.cells.get(_cell(p), []), _index.wide]:
		for t: Threat in list:
			if t.until > now and _flat(p, t.at) <= t.reach:
				out.append({"kind": t.kind, "at": t.at, "reach": t.reach, "power": t.power})
	return out


## Whether a body of `nerve` at `p` should run: {} for no, else {from, dist, kind}: the threat to run from (the
## strongest by nearness times power), and how far (towns.json panic.flee_min..flee_max, further the nearer it is,
## times the kind's own flee share).
static func should_flee(p: Vector3, nerve := 0.5) -> Dictionary:
	if _threats.is_empty():
		return {}
	var now := WorldClock.msec()
	var best: Threat = null
	var best_score := 0.0
	var best_near := 0.0
	for i in 2:
		var list: Array = _index.cells.get(_cell(p), []) if i == 0 else _index.wide
		for t: Threat in list:
			if t.until <= now:
				continue
			var r := _reach_for(t.reach, nerve)
			var d := _flat(p, t.at)
			if r <= 0.0 or d >= r:
				continue
			var near := 1.0 - d / r
			var score := near * maxf(t.power, 0.01)
			if score > best_score:
				best_score = score
				best_near = near
				best = t
	if best == null:
		return {}
	var dist := lerpf(_p("flee_min", 2.0), _p("flee_max", 3.5), clampf(best_near, 0.0, 1.0)) * kind_num(best.kind, "flee", 1.0)
	return {"from": best.at, "dist": dist, "kind": best.kind}


## No threat lives: nothing to ask.
static func quiet() -> bool:
	return _threats.is_empty()


## Drops the threats whose time is up (on the one tick while any lives; a tool may call it). With the last gone,
## the watcher leaves the tick.
static func sweep(_dt := 0.0) -> void:
	var now := WorldClock.msec()
	var n := _threats.size()
	_threats = _threats.filter(func(t: Threat) -> bool: return t.until > now)
	if _threats.size() != n:
		_reindex()
	if _threats.is_empty():
		_stop()


## Lets go of every watch and threat at quit (jobs.gd _exit_tree): a Watch holds its caller's lambda (traffic,
## field_work, castle_life, roadside), and one left in the static _watched until GDScriptLanguage::finish outlived its
## script: the quit abort in field_clash, mind and villagers_spawn (ASan: ~UpdatableFuncPtr on a freed list).
static func release() -> void:
	_watched.clear()
	_compacted = 0
	clear()


## Forgets every threat (a new realm, a tool between cases).
static func clear() -> void:
	_threats.clear()
	_reindex()
	_stop()


static func _flat(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


static func _cell(p: Vector3) -> Vector2i:
	var c := maxf(_p("cell", 4.0), 0.5)
	return Vector2i(floori(p.x / c), floori(p.z / c))


## The cells made again from the live threats: each in every cell its widest reach (the jumpiest nerve's) touches.
static func _reindex() -> void:
	_index.cells.clear()
	_index.wide.clear()
	var c := maxf(_p("cell", 4.0), 0.5)
	var most := int(_p("wide_cells", 256.0))
	for t: Threat in _threats:
		var r := _reach_for(t.reach, 0.0)
		var lo := Vector2i(floori((t.at.x - r) / c), floori((t.at.z - r) / c))
		var hi := Vector2i(floori((t.at.x + r) / c), floori((t.at.z + r) / c))
		t.wide = (hi.x - lo.x + 1) * (hi.y - lo.y + 1) > most
		if t.wide:
			_index.wide.append(t)
			continue
		for cx in range(lo.x, hi.x + 1):
			for cz in range(lo.y, hi.y + 1):
				var k := Vector2i(cx, cz)
				if not _index.cells.has(k):
					_index.cells[k] = []
				(_index.cells[k] as Array).append(t)


# --- the watcher: every body asks while a threat lives ------------------------------------------------------

## Watches a body for danger: while any threat lives, a body the camera has NOW or NEAR is asked every panic.look
## seconds and, frightened, runs: `react(body, flee)` for a body with its own way (bolt with a resume, a cart turning
## back), else its mind's Flee (npc_mind.gd). Watching again only changes its reaction and nerve. Off-screen bodies
## and a quiet realm cost nothing.
static func watch(body: Node3D, react := Callable(), nerve := 0.5) -> void:
	if body == null:
		return
	var w: Watch = body.get_meta(&"danger_watch") if body.has_meta(&"danger_watch") else null
	if w == null:
		w = Watch.new()
		w.body = body
		body.set_meta(&"danger_watch", w)
		_watched.append(w)
		if _watched.size() > 2 * _compacted + 64:
			_compact()
	w.react = react
	w.nerve = nerve


static func unwatch(body: Node3D) -> void:
	if body == null or not body.has_meta(&"danger_watch"):
		return
	var w: Watch = body.get_meta(&"danger_watch")
	w.body = null
	body.remove_meta(&"danger_watch")


## Frightens one body now, whatever the cells say (the man struck himself): its reaction, run from `from` the
## furthest its kind runs.
static func scare(body: Node3D, from: Vector3, kind := "struck") -> void:
	if body == null or not is_instance_valid(body):
		return
	var f := {"from": from, "dist": _p("flee_max", 3.5) * kind_num(kind, "flee", 1.0), "kind": kind}
	var w: Watch = body.get_meta(&"danger_watch") if body.has_meta(&"danger_watch") else null
	_react(body, w.react if w else Callable(), f)
	if w:
		w.next = WorldClock.msec() + int(1000.0 * _p("again", 2.0))


static func _compact() -> void:
	_watched = _watched.filter(func(w: Watch) -> bool: return is_instance_valid(w.body))
	_compacted = _watched.size()


static func _start() -> void:
	if _ticking:
		return
	_ticking = true
	var look := _p("look", 0.25)
	Ticker.add(Ticker.get_one(), _tick, [look, look, look, look], null, "danger")  # rates as seconds: the same at every tier


static func _stop() -> void:
	if not _ticking:
		return
	_ticking = false
	if Ticker._me != null and is_instance_valid(Ticker._me):
		Ticker.remove(Ticker._me, _tick)


## The watcher's look (the one tick, panic.look seconds apart while a threat lives): expiry first, then each watched
## body near the camera and near a threat is asked.
static func _tick(dt := 0.0) -> void:
	sweep(dt)
	if _threats.is_empty():
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree and tree.paused:
		return
	var now := WorldClock.msec()
	var again := int(1000.0 * _p("again", 2.0))
	var dead := 0
	for w: Watch in _watched:
		if not is_instance_valid(w.body):
			dead += 1
			continue
		if w.next > now:
			continue
		var b := w.body as Node3D
		if not b.is_inside_tree() or not b.is_visible_in_tree():
			continue
		var p := b.global_position
		if _index.wide.is_empty() and not _index.cells.has(_cell(p)):
			continue  # no threat's cell: the cheapest no
		if Relevance.tier(p) > Relevance.NEAR:
			continue  # FAR or HIDDEN: nobody sees them run
		var f := should_flee(p, w.nerve)
		if f.is_empty():
			continue
		w.next = now + again
		_react(b, w.react, f)
	if dead > _watched.size() / 4:
		_compact()


static func _react(body: Node3D, react: Callable, f: Dictionary) -> void:
	if react.is_valid():
		react.call(body, f)
	else:
		mind_react(body, f)


## A body with a mind (npc_mind.gd): its danger set, with what to run from, through the minds' one reducer; its
## Flee takes it from there. Skipped while it already runs, fights a fire, or its mind is put away.
static func mind_react(body: Node3D, f: Dictionary) -> void:
	var mind := body.get_node_or_null("Mind") as BTPlayer
	if mind == null or not mind.active or mind.blackboard == null:
		return
	var bb := mind.blackboard
	if bool(bb.get_var(&"danger", false, false)) or bool(bb.get_var(&"firefight", false, false)):
		return
	Awareness.assign(mind, {"danger": true, "flee": f})


# --- the run for a body with no mind ---------------------------------------------------------------------------

## Where a run of `dist` from `at`, away from `from`, ends (a little off straight away, so a crowd fans out).
static func flee_goal(at: Vector3, from: Vector3, dist: float) -> Vector3:
	var away := Vector2(at.x - from.x, at.z - from.z)
	if away.length() < 0.05:
		away = Vector2.from_angle(randf() * TAU)
	away = away.normalized().rotated(randf_range(-0.6, 0.6))
	return at + Vector3(away.x, 0.0, away.y) * dist


## The first of `clips` the body can play ("" for none).
static func clip_of(body: Node, clips: Array) -> String:
	var ap: AnimationPlayer = body.get_node_or_null("Anim")
	for c in clips:
		if ap and ap.has_animation(c):
			return c
	return ""


## Whether a body is running from danger now (bolt): its own system leaves it be until it is back.
static func fleeing(body: Node) -> bool:
	return is_instance_valid(body) and body.has_meta(&"fleeing")


## The run for a body with no mind, the same as a mind's Flee: by its Mover at its class's panic pace (gait.json),
## `f.dist` away from `f.from`, a cower where it ends (a person looks back at it, terrified), then back at its
## walk to where it was, and `then` (its system's way of taking up what it was doing). `cls`: person, beast, horse.
static func bolt(body: Node3D, f: Dictionary, then := Callable(), cls := "person") -> void:
	if body == null or not is_instance_valid(body) or f.is_empty() or fleeing(body) or not body.is_inside_tree():
		return
	var m: Node = Mover.of(body)
	var was := [m.speed, m.clip]
	var back := body.global_position
	var from: Vector3 = f.get("from", back)
	var dist := float(f.get("dist", _p("flee_min", 2.0)))
	var token := randi() % 1000000
	body.set_meta(&"fleeing", token)
	m.stop()
	m.speed = speed(cls, "panic")
	m.clip = ""
	if cls == "person":
		var c := clip_of(body, CLIPS_RUN)
		if c != "":
			People.play(body, c)
	else:
		Animals.walk(body, true)
	var cower := func() -> void:
		if is_instance_valid(body) and body.get_meta(&"fleeing", -1) == token:
			body.set_meta(&"fleeing", token + 1)  # the run is over: the arrival and the timer cower once between them
			_cower(body, from, back, was, then, cls, token + 1)
	m.go(flee_goal(back, from, dist), cower)
	WorldClock.timer(dist / maxf(m.speed, 0.01) + 1.5).timeout.connect(cower)  # a run the ground can't give ends anyway


static func _cower(body: Node3D, from: Vector3, back: Vector3, was: Array, then: Callable, cls: String, token: int) -> void:
	var m: Node = Mover.of(body)
	m.stop()
	var to := Vector2(from.x - body.global_position.x, from.z - body.global_position.z)
	if to.length() > 0.01:
		body.rotation.y = atan2(to.x, to.y)  # looking back at it
	if cls == "person":
		var c := clip_of(body, [CLIPS_COWER[randi() % CLIPS_COWER.size()]] + CLIPS_COWER)
		if c != "":
			People.play(body, c)
	else:
		Animals.walk(body, false)
	var home := func() -> void:  # back where they were: their own system takes them on
		if not is_instance_valid(body) or body.get_meta(&"fleeing", -1) != token + 1:
			return
		m.clip = String(was[1])
		if cls != "person":
			Animals.walk(body, false)
		body.remove_meta(&"fleeing")
		if then.is_valid():
			then.call()
	WorldClock.timer(cower_s()).timeout.connect(func() -> void:
		if not is_instance_valid(body) or body.get_meta(&"fleeing", -1) != token:
			return
		body.set_meta(&"fleeing", token + 1)
		m.speed = float(was[0])
		m.clip = String(was[1]) if String(was[1]) != "" or cls != "person" else "Walk"
		if cls != "person":
			Animals.walk(body, true)
		m.go(back, home)
		var secs := back.distance_to(body.global_position) / maxf(m.speed, 0.01) + 6.0
		WorldClock.timer(secs).timeout.connect(home))  # a way back the ground can't give: home all the same
