extends SceneTree
## Probe: the countryside's hedge and orchard trees come from the kept cache (kept.gd, kept_mesh.gd) with their detail
## levels, read on Jobs' loader threads and polled a frame at a time: no main-thread wait (2026-12-04 frame report: 268 ms
## at the King's road step, house_builder bake_path's gather and its wait for the levels). Where none is kept yet they
## are made once first (as the bake or a first run does), then a fresh countryside reads them back.
## Headless, no GPU:  godot --headless --path realm -s res://tools/farm_mesh_probe.gd

const Countryside := preload("res://scripts/countryside.gd")
const Kept := preload("res://scripts/kept.gd")
const KeptMesh := preload("res://scripts/kept_mesh.gd")
const STEP_MS := 8.0  # the most one main-thread step between frames may take while the meshes come


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 240.0)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	if root.get_node_or_null("Jobs") == null:
		print("FAIL farm meshes: no Jobs autoload")
		quit(1)
		return
	var ok := true
	# The source: nothing in the farm meshes' path bakes in the frame or waits on a worker.
	var src := FileAccess.get_file_as_string("res://scripts/countryside.gd")
	var path_src := src.substr(src.find("func _farm_meshes"), src.find("func _tick") - src.find("func _farm_meshes"))
	var clean := not path_src.contains("wait_for_task_completion") and not path_src.contains("bake_path") \
		and not src.contains("bake_path(Real.path_of(\"hedge") and not src.contains("bake_path(Real.path_of(\"orchard")
	print("%s source: no bake_path and no wait_for_task_completion on the farm meshes' path" % ("ok" if clean else "FAIL"))
	ok = ok and clean
	var models: Array = Countryside.farm_models()
	var missing := models.filter(func(m: Array) -> bool: return not Kept.has(m[1]))
	if not missing.is_empty():
		var maker: Node3D = Countryside.new()
		root.add_child(maker)
		await maker._farm_meshes()
		print("made %d farm meshes (none kept yet), worst step %.1f ms" % [maker.mesh_made, _worst(maker.mesh_steps_ms)])
		maker._hedge = null  # let go, so the next read is the kept file's, not the made mesh still in the cache
		maker._fruit = []
		maker.free()
		while Kept.pending():
			await process_frame
		# The read is proven in a fresh run, as a new game reads them (this one's cache still holds what it made).
		var out: Array = []
		var code := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
			"-s", "res://tools/farm_mesh_probe.gd"], out, true)
		for line in String("".join(out)).split("\n"):
			if line.begins_with("ok") or line.begins_with("FAIL") or line.begins_with("PASS") or line.begins_with("PROBE"):
				print(line)
		quit(code if ok else 1)
		return
	var land: Node3D = Countryside.new()
	root.add_child(land)  # _ready asks the loader threads for them (warm_farm_meshes)
	await land._farm_meshes()
	var meshes: Array = [land._hedge] + land._fruit
	var worst := _worst(land.mesh_steps_ms)
	var read_ok: bool = land.mesh_made == 0 and meshes.size() == models.size()
	print("%s read: %d of %d kept, %d made, %d frames, worst main-thread step %.2f ms (under %.0f)" % ["ok" if read_ok and worst < STEP_MS else "FAIL",
		meshes.size(), models.size(), land.mesh_made, land.mesh_steps_ms.size(), worst, STEP_MS])
	ok = ok and read_ok and worst < STEP_MS
	for i in meshes.size():
		var m: Mesh = meshes[i]
		var from_cache: bool = m != null and m.get_script() == KeptMesh and m.resource_path == String(models[i][1])
		var levels := _levels(m)
		var good := from_cache and levels > 0
		var note := "%d detail levels" % levels
		if models[i][2]:
			# The hedge is drawn at its lighter level (bulk.gd lighter_plain): fewer triangles than its whole bake, with
			# whatever coarser levels follow that one (none when it is the coarsest).
			var whole: int = _tris(preload("res://scripts/house_builder.gd").new().bake_path(models[i][0]))
			var drawn := _tris(m)
			good = from_cache and drawn > 0 and drawn < whole
			note = "lighter level %d of %d triangles, %d coarser levels after it" % [drawn, whole, levels]
		ok = ok and good
		print("%s %s: kept mesh %s, %s" % ["ok" if good else "FAIL", String(models[i][0]).get_file(), m.resource_path.get_file() if m else "none", note])
	print("PASS farm meshes: kept, with their levels, read with no main-thread wait" if ok else "FAIL farm meshes")
	land.queue_free()
	quit(0 if ok else 1)


static func _worst(steps: Array) -> float:
	var w := 0.0
	for s in steps:
		w = maxf(w, float(s))
	return w


static func _tris(m: Mesh) -> int:
	var n := 0
	for i in m.get_surface_count():
		var a := m.surface_get_arrays(i)
		n += ((a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() if a[Mesh.ARRAY_INDEX] != null else (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
	return n


## The detail levels of a mesh's first surface, as the renderer holds them.
static func _levels(m: Mesh) -> int:
	if m == null or m.get_surface_count() == 0:
		return 0
	return (RenderingServer.mesh_get_surface(m.get_rid(), 0).get("lods", []) as Array).size()
