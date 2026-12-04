extends SceneTree
## Guard: play's makers never read a model on the main thread (the rule: the main thread never loads; it only applies
## finished results). Mac's new chronicle, 2026-12-04 (GOC_PERF_PROBE): town_scenes.body 202 ms for one body,
## army.raise.baggage 352 ms for four carts, army.raise.scouts 116 ms, life.works 555 ms, each a first load() of a
## character, horse, cart, carter or prop mid-frame.
## SceneCache.warm() (as main does under the loading card), waited until done(); then every path it names is taken
## and instanced, and every maker play uses is run once (the cast's and the crowd's bodies, every role, the horse with
## a rider and lance, every beast, every weapon and tool in hand): none may find its file unread (SceneCache.cold),
## and no take of a held file may cost a read (TAKE_MS). Also: a body's skeleton read off its packed node list
## (people.gd has_skeleton, no instance) says what an instance of it says.
##   arch -arm64 godot --headless --path realm -s res://tools/scene_cache_probe.gd            (after: PASS)
##   arch -arm64 godot --headless --path realm -s res://tools/scene_cache_probe.gd -- --cold  (no warm-up: FAIL)

const SceneCache := preload("res://scripts/scene_cache.gd")
const TAKE_MS := 1.0  # a held file handed over is a lookup; a read from disk is tens of ms
const WAIT_S := 240.0

var fail := 0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, WAIT_S + 60.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		fail += 1


func _run() -> void:
	var cold_run := OS.get_cmdline_user_args().has("--cold")
	var paths := SceneCache.paths()
	_check(paths.size() > 40, "the warm-up names play's models (%d paths)" % paths.size())
	if not cold_run:
		var t0 := Time.get_ticks_msec()
		SceneCache.warm()
		while not SceneCache.done() and Time.get_ticks_msec() - t0 < WAIT_S * 1000.0:
			await process_frame
		_check(SceneCache.done(), "every read finished on the loader threads (%d ms)" % (Time.get_ticks_msec() - t0))
	# Every path: handed over without a read.
	var worst := 0.0
	var worst_at := ""
	var scenes := 0
	for p in paths:
		var t := Time.get_ticks_usec()
		var res := SceneCache.of(p)
		var ms := (Time.get_ticks_usec() - t) / 1000.0
		if ms > worst:
			worst = ms
			worst_at = p
		if res is PackedScene:
			scenes += 1
			(res as PackedScene).instantiate().free()
	_check(worst < TAKE_MS, "every held file handed over in under %.1f ms (worst %.2f ms, %s; %d scenes instanced)" % [TAKE_MS, worst, worst_at, scenes])
	# Every maker play uses, once.
	var people: Object = load("res://scripts/people.gd").new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var made := []
	var timed := {}
	var bodies: Array = load("res://scripts/people.gd").all_bodies()
	for b in bodies:
		if String(b) in load("res://scripts/people.gd").NEVER:
			continue
		var scene := SceneCache.of(load("res://scripts/people.gd")._path(String(b))) as PackedScene
		var inst: Node = scene.instantiate() if scene else null
		var by_instance := inst != null and inst.find_child("GeneralSkeleton", true, false) != null
		if inst:
			inst.free()
		_check(load("res://scripts/people.gd").has_skeleton(scene) == by_instance, "%s: the skeleton read off its node list agrees with an instance (%s)" % [b, by_instance])
		if by_instance:
			made.append(_timed(timed, "make_body " + String(b), func(): return people.make_body(rng, String(b), Color.RED, "adult", "average", "townsfolk")))
	for role in ["peasant", "townsfolk", "soldier", "archer", "noble", "knight", "clergy"]:
		for age in ["child", "adult", "elder"]:
			made.append(_timed(timed, "make %s %s" % [role, age], func(): return people.make(rng, role, Color.WHITE, age)))
	var Horse: GDScript = load("res://scripts/horse.gd")
	var horse: Node3D = _timed(timed, "horse", func(): return Horse.new(1))
	horse.mount(people.make(rng, "knight", Color.BLUE, "adult"))
	horse.bear_lance()
	made.append(horse)
	for kind in (preload("res://scripts/data.gd").value("animals", "kinds", {}) as Dictionary).keys():
		made.append(_timed(timed, "beast " + String(kind), func(): return load("res://scripts/animals.gd").make(String(kind), rng)))
	var W: GDScript = load("res://scripts/weapons.gd")
	for kind in (W.KINDS as Dictionary).keys():
		_timed(timed, "fitted " + String(kind), func(): return W._fitted(String(kind)))
	for n in made:
		if n is Node and is_instance_valid(n):
			(n as Node).free()
	var slow := timed.keys()
	slow.sort_custom(func(a, b): return float(timed[a]) > float(timed[b]))
	for k in slow.slice(0, 8):
		print("  maker %-32s %7.1f ms" % [k, float(timed[k])])
	var cold: Dictionary = SceneCache.cold
	_check(cold.is_empty(), "no maker found its file unread (%d read cold%s)" % [cold.size(), (": " + ", ".join(PackedStringArray(cold.keys().slice(0, 6)))) if not cold.is_empty() else ""])
	print("SCENE CACHE PROBE: %s" % ("PASS" if fail == 0 else "FAIL (%d)" % fail))
	quit(1 if fail else 0)


func _timed(timed: Dictionary, what: String, f: Callable) -> Variant:
	var t := Time.get_ticks_usec()
	var out: Variant = f.call()
	timed[what] = (Time.get_ticks_usec() - t) / 1000.0
	return out
