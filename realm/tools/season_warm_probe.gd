extends SceneTree
## Headless proof for the season shader warm-up (H7, build 10; shader_warm.gd). The drawn half, that the first winter
## compiles no pipeline, is tools/season_warm_probe.sh.
##   godot --headless --path realm -s tools/season_warm_probe.gd [-- --models]
## 1. The season walk keeps one mesh of each vertex make a pass goes on: a leaf material (Forest.marked) takes the
##    leaves' snow (terrain.gd SNOW_LEAF), a town's building batch (WeatherFx.takes_roof) the roofs' (weather_fx.gd
##    SNOW); a plain mesh, a cut-out batch and a second mesh of a make already kept take nothing; the walk is paced on
##    the frame's budget (more than one frame for many nodes); a second walk adds nothing.
## 2. Each kept mesh is drawn with its pass, as a mesh and as a streamed batch from the one drawer (bulk.gd).
## 3. What the warm-up compiles stays compiled: after it frees itself, a material of every key it warmed is still held
##    (held), so its shader is never freed and compiled again at first sight; each model variant reads back to its key.
## 4. --models: every BaseMaterial3D shader key the game's models make (tools/shader_variants_bake.gd's own reading, the
##    code's changes on load included) is one the warm-up makes (slow: reads every model).
const ShaderWarm := preload("res://scripts/shader_warm.gd")
const Forest := preload("res://scripts/forest.gd")
const Bulk := preload("res://scripts/bulk.gd")
var fails := 0

func check(what: String, got: Variant, want: Variant) -> void:
	print("%s %s: %s" % ["ok  " if got == want else "FAIL", what, str(got)])
	if got != want:
		fails += 1


## An ArrayMesh of one quad with the given extra arrays (colour, uv2) and material: a vertex make of its own.
func _mesh(mat: Material, colour: bool, uv2: bool) -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	if colour:
		a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	if uv2:
		a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	m.surface_set_material(0, mat)
	return m


func _batch(parent: Node, mesh: Mesh, kind := "") -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = 1
	var b := MultiMeshInstance3D.new()
	b.multimesh = mm
	if kind != "":
		b.set_meta("kind", kind)
	parent.add_child(b)
	return b


func _initialize() -> void:
	await process_frame
	var host := Node3D.new()
	host.name = "Host"
	root.add_child(host)
	var cam := Camera3D.new()
	host.add_child(cam)
	cam.make_current()
	# 1. A realm in small: leaves of two makes (one twice), a building batch, a cut-out batch, a plain mesh.
	var leaf := Forest.leaves(_leaf_material(), "res://assets/nature/probe.glb", "leaves")
	var leaf_a := _mesh(leaf, true, false)
	var leaf_a2 := _mesh(leaf, true, false)  # the same make as leaf_a
	var leaf_b := _mesh(leaf, false, true)
	var wall := _mesh(StandardMaterial3D.new(), false, false)
	var card_mat := StandardMaterial3D.new()
	card_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	var card := _mesh(card_mat, true, true)
	var town := Node3D.new()
	host.add_child(town)
	_batch(town, leaf_a)
	_batch(town, leaf_a2)
	var mi := MeshInstance3D.new()
	mi.mesh = leaf_b
	town.add_child(mi)
	_batch(town, wall, "house_1")  # a building: roofed
	_batch(town, card, "hedge")  # cut-out cards: never roofed
	var plain := MeshInstance3D.new()
	plain.mesh = _mesh(StandardMaterial3D.new(), true, true)
	town.add_child(plain)
	for i in 3000:  # enough nodes that the walk spans frames on the budget
		town.add_child(Node3D.new())
	var f0 := Engine.get_process_frames()
	ShaderWarm.season(host)
	var w := host.get_node("ShaderWarmSeason")
	var drawn_mesh := {}
	var drawn_stream := {}
	while is_instance_valid(w):
		if w.get("_walked") and w.get_node_or_null("ShaderWarmQuads"):
			for c in w.get_node("ShaderWarmQuads").get_children():
				drawn_mesh[[ShaderWarm._make_of((c as MeshInstance3D).mesh, 0), (c as MeshInstance3D).material_override.shader]] = true
			for s: MultiMeshInstance3D in w.get("_streams"):
				drawn_stream[[ShaderWarm._make_of(s.multimesh.mesh, 0), s.material_override.shader]] = true
		await process_frame
	var frames := Engine.get_process_frames() - f0
	var snow_leaf: Shader = ShaderWarm.SEASON_PASSES["leaf"]
	var roof: Shader = ShaderWarm.SEASON_PASSES["roof"]
	check("the leaves' pass is terrain.gd's", snow_leaf == preload("res://scripts/terrain.gd").SNOW_LEAF, true)
	check("the roofs' pass is weather_fx.gd's", roof == preload("res://scripts/weather_fx.gd").SNOW, true)
	check("vertex makes kept by pass", ShaderWarm.season_drawn, {"leaf": 2, "roof": 1})
	print("     walk and draw took %d frames" % frames)
	# 2. Drawn: each kept mesh with its pass, as a mesh and as the one drawer's streamed batch.
	var want := [[ShaderWarm._make_of(leaf_a, 0), snow_leaf], [ShaderWarm._make_of(leaf_b, 0), snow_leaf], [ShaderWarm._make_of(wall, 0), roof]]
	for k in want:
		check("drawn as a mesh: %s" % _name(k), drawn_mesh.has(k), true)
		check("drawn as a streamed batch: %s" % _name(k), drawn_stream.has(k), true)
	check("nothing else drawn", drawn_mesh.size(), 3)
	check("streams given back to the one drawer", Bulk._streams.size(), 0)
	# A second walk over the same realm: nothing new to draw.
	ShaderWarm.season(host)
	while is_instance_valid(host.get_node_or_null("ShaderWarmSeason")):
		await process_frame
	check("a second walk adds nothing", ShaderWarm.season_drawn, {"leaf": 2, "roof": 1})
	# 3. Boot's warm-up: once it has freed itself, a material of every key it warmed is still held (a BaseMaterial3D
	# frees its shader with its last user: scene/resources/material.cpp), and the model variants read back to their keys.
	ShaderWarm.start(host)
	while is_instance_valid(host.get_node_or_null("ShaderWarm")):
		await process_frame
	var held := {}
	for h in ShaderWarm.held:
		if h is BaseMaterial3D:
			held[ShaderWarm.key_id(ShaderWarm.key_of(h))] = true
	var warmed: Array = ShaderWarm.flag_sets() + ShaderWarm.model_variants()
	var kept := 0
	for m in warmed:
		kept += 1 if held.has(ShaderWarm.key_id(ShaderWarm.key_of(m))) else 0
	check("warmed keys still held after the warm-up (%d)" % warmed.size(), kept, warmed.size())
	var rows: Array = preload("res://scripts/data.gd").value("shader_variants", "variants", [])
	var back := 0
	for r: Dictionary in rows:
		back += 1 if ShaderWarm.key_id(ShaderWarm.key_of(ShaderWarm.from_key(r))) == ShaderWarm.key_id(r) else 0
	check("model variants read back to their keys (%d)" % rows.size(), back, rows.size())
	# 4. Every model variant the game makes is warmed.
	if "--models" in OS.get_cmdline_user_args():
		var Bake := load("res://tools/shader_variants_bake.gd")
		var paths: Array = Bake.model_paths()
		var cold := {}
		var looked := [0]
		Bake.materials_of(paths, func(m: BaseMaterial3D, p: String) -> void:
			looked[0] += 1
			var id := ShaderWarm.key_id(ShaderWarm.key_of(m))
			if not held.has(id) and not cold.has(id):
				cold[id] = p)
		print("     %d model materials read from %d files" % [looked[0], paths.size()])
		for id in cold:
			print("     cold: %s %s" % [cold[id], id])
		check("model shader keys the warm-up doesn't make", cold.size(), 0)
	print("season_warm_probe: %d failures" % fails)
	quit(1 if fails else 0)


func _leaf_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.resource_name = Forest.LEAF_NAMES[0] + "_probe"
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.cull_mode = BaseMaterial3D.CULL_DISABLED  # as the nature set's leaves are (leaf_material.gd draws only those)
	return m


func _name(k: Array) -> String:
	return "make %s with %s" % [k[0], (k[1] as Shader).resource_path.get_file()]
