extends SceneTree
## A guard for Jobs (scripts/jobs.gd), the one way work leaves the main thread (Mac 2026-12-03: "can't you create
## some singleton that just uses multithreading and delegates to the GPU?"). Checks: 1,000 run() jobs all finish and
## every result is applied on the main thread; latest() drops the stale results; group() returns every item in order;
## the GPU heights match the CPU reading within 1e-4. Prints CHECK lines; exits 1 on a fail.
## The GPU check needs a real device (no local RenderingDevice headless), so run it windowed on the virtual screen:
##   DISPLAY=:99 timeout 90 godot --path realm -s res://tools/jobs_probe.gd
## Headless, the GPU check says SKIP and the rest still runs.

var fail := 0


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 80.0)
	_go.call_deferred()


func _check(name: String, ok: bool, detail := "") -> void:
	print("CHECK %s: %s%s" % [name, "PASS" if ok else "FAIL", (" (" + detail + ")") if detail != "" else ""])
	if not ok:
		fail += 1


func _go() -> void:
	var jobs: Node = root.get_node_or_null("Jobs")
	if jobs == null:
		jobs = load("res://scripts/jobs.gd").new()
		jobs.name = "Jobs"
		root.add_child(jobs)
	var main_id := OS.get_thread_caller_id()

	# 1,000 run() jobs: each works on a worker, each result applied on the main thread.
	var got := {"n": 0, "sum": 0, "off_main": 0, "on_main": true}
	for i in 1000:
		jobs.run(func() -> int:  # a worker writes nothing shared: where it ran rides in its result's sign
			return i * 2 if OS.get_thread_caller_id() == main_id else -(i * 2 + 1),
			func(r: int) -> void:
				got["n"] += 1
				got["sum"] += r
				if r < 0:
					got["off_main"] += 1
				got["on_main"] = got["on_main"] and OS.get_thread_caller_id() == main_id)
	var frames := 0
	while got["n"] < 1000 and frames < 600:
		await process_frame
		frames += 1
	_check("1000 run jobs applied", got["n"] == 1000, "%d in %d frames" % [got["n"], frames])
	_check("run work off the main thread", got["off_main"] == 1000, "%d of 1000" % got["off_main"])
	_check("run results applied on the main thread", got["on_main"])
	var want := 0
	for i in 1000:
		want -= i * 2 + 1
	_check("run results intact", got["sum"] == want)

	# latest(): five requests under one tag, the slow early ones finish last; only the newest is applied.
	var seen: Array = []
	for k in 5:
		jobs.latest("probe-path", func() -> int:
			OS.delay_msec(40 - k * 8)
			return k,
			func(r: int) -> void: seen.append(r))
	jobs.run(func() -> int: return 7, func(r: int) -> void: seen.append(r * 100), "probe-cancel")
	jobs.cancel("probe-cancel")
	frames = 0
	while frames < 30:
		await process_frame
		frames += 1
	_check("latest drops stale results", seen == [4], "applied %s" % [seen])

	# group(): every item across the cores, the results in order, applied once.
	var items: Array = range(2000)
	var all: Array = []
	jobs.group(items, func(x: int) -> int: return x * x, func(r: Array) -> void: all.append(r))
	frames = 0
	while all.is_empty() and frames < 300:
		await process_frame
		frames += 1
	var ordered: bool = all.size() == 1 and (all[0] as Array).size() == 2000
	if ordered:
		for i in 2000:
			ordered = ordered and int(all[0][i]) == i * i
	_check("group results in order", ordered)

	# GPU heights vs the CPU reading.
	var w := 64
	var h := 48
	var per_unit := 2.0
	var grid := PackedFloat32Array()
	grid.resize(w * h)
	for z in h:
		for x in w:
			grid[z * w + x] = sin(x * 0.31) * cos(z * 0.17) * 3.0 + x * 0.01
	var pts := PackedVector2Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 12
	for i in 5000:
		pts.append(Vector2(rng.randf_range(-2.0, w / per_unit + 2.0), rng.randf_range(-2.0, h / per_unit + 2.0)))
	var cpu: PackedFloat32Array = jobs.sample_heights(grid, w, h, per_unit, pts)
	var has_gpu := DisplayServer.get_name() != "headless"
	jobs.height_grid(grid, w, h, per_unit)
	var raw: Array = []
	jobs.gpu("res://scripts/compute/heights.glsl", {0: PackedFloat32Array([w, h, per_unit, pts.size()]),
		1: grid, 2: pts, 3: PackedFloat32Array(Array(range(pts.size())).map(func(_i): return 0.0))},
		Vector3i(ceili(pts.size() / 64.0), 1, 1), func(out: Dictionary) -> void: raw.append(out))
	var res: Array = []
	jobs.heights(pts, func(hs: PackedFloat32Array) -> void: res.append(hs))
	frames = 0
	while (res.is_empty() or raw.is_empty()) and frames < 600:
		await process_frame
		frames += 1
	var on_gpu: bool = not raw.is_empty() and (raw[0] as Dictionary).has(3)
	if not has_gpu or not on_gpu:
		print("CHECK gpu heights: SKIP (no local RenderingDevice on %s; run on DISPLAY=:99)" % DisplayServer.get_name())
		if not has_gpu:
			_check("heights without a GPU match the CPU", not res.is_empty() and _worst(res[0], cpu) < 1e-4)
		else:
			_check("gpu device on a windowed run", false, "create_local_rendering_device gave none")
	else:
		var worst := _worst(res[0], cpu) if not res.is_empty() else INF
		_check("gpu heights match cpu within 1e-4", worst < 1e-4, "%d points, worst %.7f, %d frames" % [pts.size(), worst, frames])
	var st: Dictionary = jobs.stats()
	_check("stats readable", st.has("queued") and st.has("running") and st.has("applied") and st.has("apply_ms"), str(st))
	print("JOBS PROBE: %s" % ("PASS" if fail == 0 else "FAIL (%d)" % fail))
	quit(1 if fail else 0)


func _worst(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	if a.size() != b.size():
		return INF
	var worst := 0.0
	for i in a.size():
		worst = maxf(worst, absf(a[i] - b[i]))
	return worst
