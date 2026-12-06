extends SceneTree
## Headless check of build 16, the draw calls by part (draw_census.gd groups, perf_tools.gd DRAWS lines, the gate's
## evaluate.py table): census keys as the 2026-12-06 runs named them each land in their part, nothing is lost (the
## parts sum to the census), a key no group names counts as "other" and is named on the line, and the gate's evaluate.py
## reads the line back into the same numbers. And the census walk (draw_census.gd Walk) boxes a batch that keeps no box
## of its own (batch.gd: the woods' and wild plants' chunks) by its copies, not by its mesh at the batch's origin: so
## boxed, the whole cover read as out of range and the 2026-12-06 gate counted 0 vegetation calls.
##   godot --headless --path realm -s tools/draws_part_probe.gd
const Census := preload("res://scripts/draw_census.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
var fails := 0

func check(what: String, got: Variant, want: Variant) -> void:
	print("%s %s: %s" % ["ok  " if got == want else "FAIL", what, str(got)])
	if got != want:
		fails += 1

func _initialize() -> void:
	# Keys as the census named them in the 2026-12-06 perf.log (fps_meter METER lines), with the part each belongs to.
	var keys := {
		"FieldBattle/field_host": "troops", "army_field/army": "troops", "units/GeneralSkeleton": "troops",
		"scenes/Siege": "troops", "scenes/army": "troops", "Bulk/army": "troops",
		"terrain/forest": "vegetation", "terrain/vegetation": "vegetation", "terrain/woods_far_2_5": "vegetation",
		"terrain/wild_3_5": "vegetation", "Bulk/vegetation": "vegetation",
		"terrain/ocean": "land", "terrain/river_manager": "land", "terrain/SeaFloor": "land", "Bulk/land_use": "land",
		"roads/MeshInstance3D": "land", "Bulk/roads": "land", "LandUse/MeshInstance3D": "land", "Roadside/x": "land",
		"towns/MeshInstance3D": "towns", "towns/MultiMeshInstance3D orchard_tree_2_whole_bea09102756b": "towns",
		"CastleLife/MeshInstance3D": "towns", "Bulk/vat_crowd": "towns", "Bulk/Dressing": "towns",
		"villagers/Body": "towns", "StoneWalls/wall": "towns",
		"Bulk/castle:2116596828058_castle_cypress_whole_bea09102756b": "towns",
		"Sky3D/SkyDome": "sky_fx", "weather_fx/GPUParticles3D": "sky_fx",
		"Nowhere/odd thing": "other",
	}
	var calls := {}
	var want := {}
	var n := 1
	for k in keys:
		calls[k] = n
		want[keys[k]] = int(want.get(keys[k], 0)) + n
		n += 1
	var g := Census.groups(calls)
	for part in ["troops", "vegetation", "land", "towns", "sky_fx", "other"]:
		check("calls in %s" % part, int(g.get(part, 0)), int(want.get(part, 0)))
	var sum := 0
	for part in g:
		if part != "other_keys":
			sum += int(g[part])
	var all := 0
	for k in calls:
		all += int(calls[k])
	check("the parts sum to the census", sum, all)
	check("the key no group names is listed", (g["other_keys"] as Dictionary).keys(), ["Nowhere/odd thing"])
	var line := PerfTools.draws_line(g)
	print("line: ", line)
	check("the line names the other key", line.contains("other_keys=Nowhere/odd_thing:%d" % calls["Nowhere/odd thing"]), true)
	check("the line carries the sum", line.contains("all=%d" % all), true)
	# The gate reads the line back (evaluate.py draws_by_part): one DRAWS sample in a scratch run log.
	var dir := OS.get_cache_dir().path_join("goc_draws_part_probe")
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir.path_join("game.log"), FileAccess.WRITE)
	f.store_line("DRAWS t=1.0 %s engine=%d" % [line, all * 2])
	f.close()
	var py := ProjectSettings.globalize_path("res://tools/perf_gate/evaluate.py")
	var code := "import json,sys; sys.path.insert(0, '%s'); import evaluate; print(json.dumps(evaluate.draws_by_part(open('%s').read().splitlines())))" % [
		py.get_base_dir(), dir.path_join("game.log")]
	var out: Array = []
	var rc := OS.execute("python3", ["-I", "-c", code], out)
	if rc != 0:
		print("evaluate.py: exit %d: %s" % [rc, "".join(out)])
	var read: Variant = JSON.parse_string(String(out[0]) if not out.is_empty() else "")
	check("the gate reads one sample", read.get("samples") if read is Dictionary else null, 1.0)
	if read is Dictionary:
		for part in ["troops", "vegetation", "land", "towns", "sky_fx", "other"]:
			check("the gate's %s" % part, int(read["max"][part]), int(g[part]))
		check("the gate's engine count", int(read["max"]["engine"]), all * 2)
	_batch_box.call_deferred()  # once the tree stands: the walk reads nodes in it


## A woods chunk as realm_chunks.gd makes one (batch.gd, no custom box): 50 copies 500-990 m along x from the batch's
## origin, seen from among them with a 300 m range. Its calls count; boxed by its mesh at its origin they did not.
func _batch_box() -> void:
	var main := Node3D.new()
	root.add_child(main)
	var terrain := Node3D.new()
	terrain.name = "terrain"
	main.add_child(terrain)
	var chunk := Node3D.new()
	chunk.name = "woods_9_9"
	terrain.add_child(chunk)
	var xfs: Array = []
	for i in 50:
		xfs.append(Transform3D(Basis(), Vector3(500.0 + i * 10.0, 0.0, 0.0)))
	var b: MultiMeshInstance3D = preload("res://scripts/batch.gd").make("", BoxMesh.new(), xfs)
	b.visibility_range_end = 300.0
	chunk.add_child(b)
	check("the batch keeps no box of its own", b.multimesh.custom_aabb.has_volume(), false)
	for pass_ in 2:  # twice: the second walk reads the copies' box as the worker kept it
		var w := Census.Walk.new(main)
		var done := false
		for i in 100:
			if w.step():
				done = true
				break
		check("walk %d read the tree" % pass_, done, true)
		var c := Census.Walk.count(w.rows, [], Vector3(745.0, 10.0, 0.0))
		var g := Census.groups(c["calls"])
		check("walk %d: the chunk's call counts as vegetation" % pass_, int(g.get("vegetation", 0)), 1)
	main.queue_free()
	print("draws_part_probe: %d failures" % fails)
	quit(1 if fails else 0)
