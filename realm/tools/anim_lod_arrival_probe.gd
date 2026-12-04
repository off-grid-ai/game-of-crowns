extends SceneTree
## A town's people arriving (2026-12-04 frame log, a new chronicle: anim_lod single frames of 4289, 1772, 1743 ms as
## towns and townsfolk came in): N townsfolk made and handed to anim_lod.gd in one frame, some near the lens (whole,
## skeletons posed) and some past VatCrowd.AT (the GPU crowd). Each frame's anim_lod cost is read (PerfTools tally,
## with its sub-tags: .cold first poses, .lane, .track, .vat) and the worst frame must stay a sliver.
## Headless: cd realm && godot --headless --path . -s res://tools/anim_lod_arrival_probe.gd [-- --count=120]

const AnimLod := preload("res://scripts/anim_lod.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const MAX_MS := 12.0  # the worst frame anim_lod may take while a town's people arrive
const FRAMES := 90


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 600.0)
	_run.call_deferred()


func _run() -> void:
	var count := 120
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--count="):
			count = int(a.substr(8))
	PerfTools.probing = true
	AnimLod.use_graphics(false)  # Finest's reach (lod_rich), as the run that was measured
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.global_position = Vector3(0, 4, 6)
	cam.look_at(Vector3.ZERO, Vector3.UP)
	var lod := AnimLod.new()
	root.add_child(lod)
	var people = load("res://scripts/people.gd").new()
	root.add_child(people)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var t0 := Time.get_ticks_msec()
	var folk: Array[Node3D] = []
	for i in count:
		folk.append(people.make(rng, "townsfolk"))
	print("ARRIVAL made %d townsfolk in %d ms (not timed: the towns' own build)" % [count, Time.get_ticks_msec() - t0])
	await process_frame
	await process_frame
	# All in one frame, a spread from under the lens out past the VAT reach, in view.
	for i in count:
		var p := folk[i]
		root.add_child(p)
		var r := 0.5 + 6.0 * float(i) / count
		var a := (float(i) * 2.399)
		p.global_position = Vector3(cos(a) * r * 0.8, 0, -sin(absf(a)) * r)
	var worst := 0.0
	var worst_at := -1
	var sums := {}
	for f in FRAMES:
		var before := {}
		for k in PerfTools.tally:
			before[k] = int(PerfTools.tally[k][0])
		await process_frame
		var ms := 0.0
		var parts := []
		for k in PerfTools.tally:
			if not String(k).begins_with("anim_lod"):
				continue
			var d := (int(PerfTools.tally[k][0]) - int(before.get(k, 0))) / 1000.0
			sums[k] = float(sums.get(k, 0.0)) + d
			if k == "anim_lod":
				ms = d
			elif d > 0.5:
				parts.append("%s %.1f" % [k, d])
		if ms > 2.0:
			print("FRAME %d anim_lod %.1f ms (%s)" % [f, ms, ", ".join(parts)])
		if ms > worst:
			worst = ms
			worst_at = f
	print("TOTALS %s" % ", ".join(sums.keys().map(func(k): return "%s %.0f ms" % [k, sums[k]])))
	var whole: int = lod._lanes.size()
	print("ARRIVAL %d townsfolk: %d posed whole, worst anim_lod frame %.1f ms (frame %d), limit %.0f" % [count, whole, worst, worst_at, MAX_MS])
	var ok := worst <= MAX_MS and whole > 0
	print("ANIM_LOD_ARRIVAL %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)
