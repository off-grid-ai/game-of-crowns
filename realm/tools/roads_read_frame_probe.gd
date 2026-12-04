extends SceneTree
## Probe: reading the roads' kept paintings back costs no frame more than a few milliseconds (new chronicle 2026-12-04
## 18:16: roads.read_back 2.4 s over 12 frames, one frame at 1.58 s). On the kept-roads probe's small land (roads_kept_probe.gd
## ProbeLand), headless: ROADS long roads are painted live and kept (keep_painted, as tools/bake.gd does), then asked
## again all at once on a fresh roads node (ROUNDS times, the best round judged), as a new chronicle asks the baked network. While they are read back, every
## frame the roads' own main-thread time is summed (perf_tools.gd: roads._process and every roads coroutine's laps),
## and so is the most roads.read_back says it spent in any one frame (the frame report's own count, which counted a
## read's whole wait on the loader). Both must stay under MOST_MS, every painting read back (none painted) with all
## its decals and beds. `-- --each` prints every frame's costs.
##   godot --headless --path realm -s res://tools/roads_read_frame_probe.gd
## Prints "ROADS READ FRAME PASS" or "ROADS READ FRAME FAIL ..."; quits 0/1 (2 on the watchdog).

const Roads := preload("res://scripts/roads.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const KeptProbe := preload("res://tools/roads_kept_probe.gd")

const ROADS := 40
const ROUNDS := 3
const POINTS := 90
const MOST_MS := 10.0  # the frame's staging pot (camera.json view_tier.stage_ms, 4) and a piece over, with room for a busy box

var _land_key := "roads-read-frame-probe-%d" % Time.get_unix_time_from_system()


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 400.0)
	_run.call_deferred()


func _run() -> void:
	Roads.keeping = true
	var land_a := _land()
	var a := _roads(land_a)
	if not await _laid(a, 240000):
		_end(["the live roads never stood"])
		return
	var decals_a := a.find_children("*", "Decal", true, false).size()
	var beds_a := _beds(a)
	var kept := a.keep_painted() as int
	for n in [a, land_a]:
		root.remove_child(n)
		n.free()
	await process_frame
	await process_frame
	var fails: Array = []
	if kept != ROADS:
		fails.append("kept %d of %d" % [kept, ROADS])
	PerfTools.probing = true
	var best := {}
	for round in ROUNDS:  # the best of a few rounds: a busy box stalls one now and then, a slow apply stalls them all
		var got: Dictionary = await _read_back(decals_a, beds_a, fails)
		print("ROADS READ FRAME round %d: %d paintings, %d frames: roads' main thread worst %.1f ms a frame, roads.read_back worst %.1f ms; whole frame worst %.1f ms" % [round + 1, ROADS, got["frames"], got["own"], got["said"], got["frame"]])
		if best.is_empty() or float(got["own"]) < float(best["own"]):
			best = got
	if float(best["own"]) > MOST_MS:
		fails.append("the roads' main thread took %.1f ms in one frame" % best["own"])
	if float(best["said"]) > MOST_MS:
		fails.append("roads.read_back said %.1f ms in one frame" % best["said"])
	_end(fails)


## The kept paintings asked again all at once on a fresh land and roads node, and read back: the worst frame's costs.
func _read_back(decals_a: int, beds_a: int, fails: Array) -> Dictionary:
	var live := Roads.painted_live
	var read := Roads.painted_read
	var land_b := _land()
	var b := _roads(land_b)
	var worst := 0.0
	var worst_said := 0.0
	var worst_own := 0.0
	var frames := 0
	var at := Time.get_ticks_usec()
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 120000:
		PerfTools._frame_cost.clear()
		await process_frame
		var now := Time.get_ticks_usec()
		worst = maxf(worst, (now - at) / 1000.0)
		if OS.get_cmdline_user_args().has("--each"):
			print("FRAME %d %.1f ms %s" % [frames, (now - at) / 1000.0, str(PerfTools._frame_cost)])
		at = now
		worst_said = maxf(worst_said, int(PerfTools._frame_cost.get("roads.read_back", 0)) / 1000.0)
		var own := 0
		for k in PerfTools._frame_cost:
			if String(k) == "roads" or String(k).begins_with("resume.roads:"):
				own += int(PerfTools._frame_cost[k])
		worst_own = maxf(worst_own, own / 1000.0)
		frames += 1
		if b.laid():
			break
	if Roads.painted_read - read != ROADS:
		fails.append("read back %d of %d" % [Roads.painted_read - read, ROADS])
	if Roads.painted_live != live:
		fails.append("%d stretches painted again" % (Roads.painted_live - live))
	var decals_b := b.find_children("*", "Decal", true, false).size()
	if decals_b != decals_a or _beds(b) != beds_a:
		fails.append("decals %d / %d, beds %d / %d" % [decals_a, decals_b, beds_a, _beds(b)])
	for n in [b, land_b]:
		root.remove_child(n)
		n.free()
	await process_frame
	return {"own": worst_own, "said": worst_said, "frame": worst, "frames": frames}


func _end(fails: Array) -> void:
	print("ROADS READ FRAME PASS" if fails.is_empty() else "ROADS READ FRAME FAIL %s" % ", ".join(fails))
	quit(0 if fails.is_empty() else 1)


func _land() -> Node3D:
	var land: Node3D = KeptProbe.ProbeLand.new()
	land.key = _land_key
	root.add_child(land)
	return land


func _beds(r: Node3D) -> int:
	var n := 0
	for owner in r.get("_paths"):
		n += (r.get("_paths")[owner] as Array).size()
	return n


## ROADS roads asked at once, each its own node and key as the network's edges are (one crossing the river: fords).
func _roads(land: Node3D) -> Node3D:
	var r: Node3D = Roads.new()
	r.terrain = land
	root.add_child(r)
	r.set("_kings_sig", "probe")
	r.clear_in(Vector2(6.0, 40.0), 1.2)
	for k in ROADS:
		var node := Node3D.new()
		r.add_child(node)
		var route := PackedVector3Array()
		for i in POINTS:
			route.append(Vector3(i * 0.3, 0.0, k * 2.0 + sin(i * 0.4) * 0.5))
		r._job("net:%d" % k, node, route, Roads.WIDTH, "roads", func() -> Variant: return node)
	return r


func _laid(r: Node3D, ms: int) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < ms:
		await process_frame
		if r.laid():
			return true
	return false
