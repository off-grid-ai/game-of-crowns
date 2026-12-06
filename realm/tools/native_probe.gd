extends SceneTree
## Headless guard for goc_native (realm/native: the hot pure math as a GDExtension on godot-cpp). Feeds the same seeded
## random inputs to nav_world.gd's GDScript functions and to GocNative's native ones, checks the outputs agree and
## prints the timings. No realm, no bridge:
##   godot --headless --path realm -s res://tools/native_probe.gd
## Checks: ways_faces, _lift, _split (walk, wide, water), _ford (nav_world.gd's _in_order is gone: its outlines are no longer sorted). Floats agree to 1e-4 (the engine's own
## math in float; GDScript sums some of it in double); counts and order exactly.
## Prints "NATIVE PROBE …" lines and "NATIVE PROBE PASS" or "NATIVE PROBE FAIL n"; quits with 0 or 1.

const NavWorld := preload("res://scripts/nav_world.gd")
const Data := preload("res://scripts/data.gd")
const EXT := "res://native/goc_native.gdextension"
const EPS := 1e-4

var _fails := 0
var _rng := RandomNumberGenerator.new()


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("NATIVE PROBE %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _native(method: StringName, args: Array) -> Variant:
	return ClassDB.class_call_static.callv([&"GocNative", method] + args)


func _run() -> void:
	_rng.seed = 20261203
	var st := GDExtensionManager.load_extension(EXT)
	_check(ClassDB.class_exists(&"GocNative"), "GocNative loaded (load status %d)" % st)
	if not ClassDB.class_exists(&"GocNative"):
		_finish()
		return
	_probe_lift()
	_probe_ford()
	_probe_ways_faces()
	_probe_split()
	_finish()


func _finish() -> void:
	print("NATIVE PROBE %s" % ("PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)


# --- inputs ----------------------------------------------------------------------------------------------------------

func _v2(span: float) -> Vector2:
	return Vector2(_rng.randf_range(-span, span), _rng.randf_range(-span, span))


func _v3(span: float) -> Vector3:
	return Vector3(_rng.randf_range(-span, span), _rng.randf_range(-1.0, 2.0), _rng.randf_range(-span, span))


## A chunk's land as Terrain3D gives it: a grid of two triangles a cell, at random heights (around the sea, -0.15).
func _land(origin: Vector2, size: int, step: float) -> PackedVector3Array:
	var h := {}
	for x in size + 1:
		for z in size + 1:
			h[Vector2i(x, z)] = _rng.randf_range(-0.6, 1.4)
	var out := PackedVector3Array()
	for x in size:
		for z in size:
			var p := func(i: int, j: int) -> Vector3: return Vector3(origin.x + i * step, h[Vector2i(i, j)], origin.y + j * step)
			out.append_array([p.call(x, z), p.call(x + 1, z), p.call(x, z + 1)])
			out.append_array([p.call(x + 1, z), p.call(x + 1, z + 1), p.call(x, z + 1)])
	return out


## Lanes, paths and doorsteps: rotated strips and small random outlines over the chunk.
func _ways(origin: Vector2, span: float, n: int) -> Array:
	var out: Array = []
	for k in n:
		var c := origin + Vector2(_rng.randf() * span, _rng.randf() * span)
		if k % 3 == 0:
			var poly := PackedVector2Array()
			var m := _rng.randi_range(3, 7)
			for i in m:
				var ang := TAU * i / m + _rng.randf_range(-0.3, 0.3)
				poly.append(c + Vector2.from_angle(ang) * _rng.randf_range(0.3, 1.5))
			out.append(poly)
		else:
			var d := Vector2.from_angle(_rng.randf() * TAU)
			var along := d * _rng.randf_range(0.5, 5.0)
			var across := d.orthogonal() * _rng.randf_range(0.2, 1.0)
			out.append(PackedVector2Array([c - along - across, c + along - across, c + along + across, c - along + across]))
	return out


func _fords(n: int, span: float) -> Array:
	var out: Array = []
	for i in n:
		out.append([_v2(span), _v2(span), _rng.randf_range(0.2, 3.0)])
	return out


# --- comparisons -----------------------------------------------------------------------------------------------------

func _same_v3s(a: PackedVector3Array, b: PackedVector3Array) -> float:
	if a.size() != b.size():
		return INF
	var worst := 0.0
	for i in a.size():
		worst = maxf(worst, (a[i] - b[i]).abs()[(a[i] - b[i]).abs().max_axis_index()])
	return worst


func _ms(t0: int) -> float:
	return (Time.get_ticks_usec() - t0) / 1000.0


func _report(what: String, gd_ms: float, nat_ms: float) -> void:
	print("NATIVE PROBE time %-11s gdscript %8.2f ms  native %8.2f ms  x%.1f" % [what, gd_ms, nat_ms, gd_ms / maxf(nat_ms, 0.001)])


# --- probes ----------------------------------------------------------------------------------------------------------

func _probe_lift() -> void:
	var cases: Array = []
	for i in 20000:
		cases.append([_v2(8.0), _v3(8.0), _v3(8.0), _v3(8.0)])
	cases.append([Vector2(1, 1), Vector3(0, 1, 0), Vector3(0, 2, 0), Vector3(0, 3, 0)])  # degenerate triangle
	var gd: Array = []
	var t0 := Time.get_ticks_usec()
	for c: Array in cases:
		gd.append(NavWorld._lift(c[0], c[1], c[2], c[3]))
	var gd_ms := _ms(t0)
	var nat: Array = []
	t0 = Time.get_ticks_usec()
	for c: Array in cases:
		nat.append(_native(&"lift", c))
	var nat_ms := _ms(t0)
	var worst := 0.0
	for i in gd.size():
		var d: Vector3 = (gd[i] - nat[i]).abs()
		worst = maxf(worst, d[d.max_axis_index()] / maxf(1.0, absf((gd[i] as Vector3).y)))
	_check(worst <= EPS, "_lift: %d points, worst relative difference %s" % [cases.size(), worst])
	_report("_lift", gd_ms, nat_ms)


func _probe_ford() -> void:
	var cases: Array = []
	for i in 5000:
		cases.append([_v2(10.0), _fords(_rng.randi_range(0, 12), 10.0)])
	var gd := PackedByteArray()
	var t0 := Time.get_ticks_usec()
	for c: Array in cases:
		gd.append(int(NavWorld._ford(c[0], c[1])))
	var gd_ms := _ms(t0)
	var nat := PackedByteArray()
	t0 = Time.get_ticks_usec()
	for c: Array in cases:
		nat.append(int(_native(&"ford", c)))
	var nat_ms := _ms(t0)
	var hits := 0
	for v in gd:
		hits += v
	_check(gd == nat, "_ford: %d points, %d in a ford, all alike" % [cases.size(), hits])
	_report("_ford", gd_ms, nat_ms)


func _probe_ways_faces() -> void:
	var gd_ms := 0.0
	var nat_ms := 0.0
	var worst := 0.0
	var faces := 0
	var counts_ok := true
	for chunk in 6:
		var origin := Vector2(chunk * 16.0 - 40.0, chunk * 7.0 - 20.0)
		var open := _land(origin, 16, 1.0)
		var ways := _ways(origin, 16.0, 300)
		var t0 := Time.get_ticks_usec()
		var gd: PackedVector3Array = NavWorld.ways_faces(open, ways)
		gd_ms += _ms(t0)
		t0 = Time.get_ticks_usec()
		var nat: PackedVector3Array = _native(&"ways_faces", [open, ways])
		nat_ms += _ms(t0)
		counts_ok = counts_ok and gd.size() == nat.size()
		worst = maxf(worst, _same_v3s(gd, nat))
		faces += gd.size() / 3
	_check(counts_ok and worst <= EPS, "ways_faces: 6 chunks of 512 triangles and 300 ways, %d faces out, worst difference %s" % [faces, worst])
	_check(_native(&"ways_faces", [PackedVector3Array(), []]).is_empty(), "ways_faces: no ways, no faces")
	_report("ways_faces", gd_ms, nat_ms)
	_cores()


## The native function is stateless: many chunks at once over the WorkerThreadPool, every core.
func _cores() -> void:
	var jobs: Array = []
	for chunk in 64:
		var origin := Vector2(chunk * 16.0, 0.0)
		jobs.append([_land(origin, 16, 1.0), _ways(origin, 16.0, 300)])
	var one := Time.get_ticks_usec()
	var serial: Array = []
	for j: Array in jobs:
		serial.append(_native(&"ways_faces", j))
	var serial_ms := _ms(one)
	var results: Array = []
	results.resize(jobs.size())
	var t0 := Time.get_ticks_usec()
	var task := WorkerThreadPool.add_group_task(func(i: int) -> void: results[i] = _native(&"ways_faces", jobs[i]), jobs.size())
	WorkerThreadPool.wait_for_group_task_completion(task)
	var par_ms := _ms(t0)
	var alike := true
	for i in jobs.size():
		alike = alike and results[i] == serial[i]
	_check(alike, "ways_faces on the WorkerThreadPool: 64 chunks, same faces as one by one")
	print("NATIVE PROBE time ways_faces 64 chunks: one thread %.1f ms, %d cores %.1f ms (x%.1f)" % [serial_ms, OS.get_processor_count(), par_ms, serial_ms / maxf(par_ms, 0.001)])


func _probe_split() -> void:
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	var tw := 40
	var th := 30
	var tiles := PackedStringArray()
	for i in tw * th:
		tiles.append(["Grassland", "Plains", "Lake", "Forest", "Hills"][_rng.randi() % 5])
	terrain.set("_tiles", tiles)
	terrain.set("width", tw)
	terrain.set("height", th)
	terrain.set("_w1", tw - 1)
	terrain.set("_h1", th - 1)
	terrain.set("land_per_unit", 4)
	var rw := 4 * int(tw * terrain.TILE)
	var rh := 4 * int(th * terrain.TILE)
	var river := PackedByteArray()
	river.resize(rw * rh)
	for i in river.size():
		river[i] = 255 if _rng.randf() < 0.25 else _rng.randi() % 230
	terrain.set("_river", river)
	terrain.set("_rw", rw)
	terrain.set("_rh", rh)
	terrain.set("_wet_from", 230)
	var kept: Node3D = NavWorld.terrain
	NavWorld.terrain = terrain
	var deep: float = terrain.SEA_LEVEL - Data.num("ground", "nav.water.draft", 0.12)
	var gd_ms := 0.0
	var nat_ms := 0.0
	for kind: StringName in [&"walk", &"wide", &"host", NavWorld.WATER]:
		var worst := 0.0
		var sizes := []
		for chunk in 4:
			var origin := Vector2(_rng.randf_range(-10.0, 150.0), _rng.randf_range(-10.0, 110.0))
			var faces := _land(origin, 32, 0.5)
			var fords := _fords(6, 60.0)
			for f: Array in fords:
				f[0] += origin
				f[1] += origin
			var t0 := Time.get_ticks_usec()
			var gd: Dictionary = NavWorld._split(kind, faces, fords, NavWorld._water_of(terrain))
			gd_ms += _ms(t0)
			t0 = Time.get_ticks_usec()
			var nat: Dictionary = _native(&"split", [kind, faces, fords, terrain, deep])
			nat_ms += _ms(t0)
			if gd.keys() != nat.keys():
				worst = INF
				continue
			for k in gd:
				worst = maxf(worst, _same_v3s(gd[k], nat[k]))
				sizes.append("%s %d" % [k, (gd[k] as PackedVector3Array).size() / 3])
		_check(worst <= EPS, "_split %s: 4 chunks of 2,048 triangles (%s), worst difference %s" % [kind, ", ".join(sizes.slice(0, 3)), worst])
	NavWorld.terrain = kept
	terrain.free()
	_report("_split", gd_ms, nat_ms)
