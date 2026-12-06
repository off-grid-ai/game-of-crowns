extends SceneTree
## Headless proof for proposal 15, the leaves' season as a shader parameter (forest.gd leaves, leaf_material.gd,
## leaf.gdshaderinc). It counts, over every leaf the nature set's models carry, made as the game makes them (the near
## crown's dither, realistic.gd fade_near, on one copy; forest.gd leaves on both):
##   - leaf materials made, and the shaders they are drawn by (a BaseMaterial3D's is its key, shader_warm.gd key_of;
##     a ShaderMaterial's is its shader file): the shaders a run compiles for leaves;
##   - textures each leaf owns for its turn (the old detail layer: two a leaf) and texture reads a leaf pixel makes;
##   - a summer -> autumn -> winter -> spring round through the one season pass (terrain.gd set_season): a leaf's
##     shader never changes (no new compile), turn textures redrawn, turn parameters written;
##   - every leaf drawn by a leaf shader (none refused by leaf_material.gd unsupported).
## It reads only what it makes, so the same file runs on a tree before the change (the counts "before") and after:
##   godot --headless --path realm -s tools/leaf_param_probe.gd
##   godot --headless --path <a checkout of main>/realm -s <this file>     (before; the after-only checks are skipped)
const ShaderWarm := preload("res://scripts/shader_warm.gd")
const Realistic := preload("res://scripts/realistic.gd")
const Bake := preload("res://tools/shader_variants_bake.gd")
var fails := 0


func check(what: String, ok: bool) -> void:
	print("%s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1


## The shader a leaf is drawn by: a BaseMaterial3D's key (materials of one key share one shader), else the shader file.
static func shader_of(m: Material) -> String:
	if m is BaseMaterial3D:
		return "base:" + ShaderWarm.key_id(ShaderWarm.key_of(m as BaseMaterial3D))
	return "file:" + (m as ShaderMaterial).shader.resource_path


## The textures a leaf holds for its season's turn (the old detail layer's colour and mask).
static func turn_textures(m: Material) -> int:
	if m is BaseMaterial3D:
		return int((m as BaseMaterial3D).detail_albedo != null) + int((m as BaseMaterial3D).detail_mask != null)
	return 0


## Texture reads a leaf pixel makes (Godot's generated StandardMaterial3D reads albedo, metallic and roughness, the
## normal and AO maps where it has them, and the detail layer two more; the leaf shader its own samplers).
static func reads(m: Material) -> int:
	if m is BaseMaterial3D:
		var b := m as BaseMaterial3D
		return 3 + int(b.normal_enabled) + int(b.ao_enabled) + (2 if b.detail_enabled else 0)
	var n := 0
	for u: Dictionary in (m as ShaderMaterial).shader.get_shader_uniform_list():
		if int(u["type"]) == TYPE_OBJECT:
			n += 1
	return n


func _initialize() -> void:
	await process_frame
	var Forest: GDScript = load("res://scripts/forest.gd")
	var after: bool = ResourceLoader.exists("res://scripts/leaf_material.gd")
	print("tree: %s" % ("after (leaf_material.gd)" if after else "before"))
	# 1. Every leaf the nature models carry, as the game makes it (its source file's own, never a baked copy).
	var paths: Array = Bake.model_paths().filter(func(p: String) -> bool: return p.begins_with("res://assets/") and ("nature" in p or "/nt_" in p or "realistic/pines/" in p))
	var sources := {}
	Bake.materials_of(paths, func(m: BaseMaterial3D, p: String) -> void:
		if Forest.is_leaf(m) and not m.has_meta("leaf") and not m.detail_enabled and m.distance_fade_mode == BaseMaterial3D.DISTANCE_FADE_DISABLED:
			sources[m] = p)
	var made: Array = []
	for src: BaseMaterial3D in sources:
		var p: String = sources[src]
		var near: BaseMaterial3D = src.duplicate()
		Realistic.fade_near(near, Realistic.TREE_GONE, Realistic.TREE_SOLID)
		for m: BaseMaterial3D in [near, src.duplicate()]:
			made.append(Forest.leaves(m, p, Forest.leaf_kind(p)))
	var shaders := {}
	var textures := 0
	var px_reads := {}
	for m: Material in made:
		shaders[shader_of(m)] = true
		textures += turn_textures(m)
		px_reads[reads(m)] = true
	print("COUNT leaf sources %d (%d files), leaf materials made %d, shaders they draw with %d %s" % [sources.size(), paths.size(), made.size(), shaders.size(), shaders.keys()])
	print("COUNT turn textures held %d, texture reads a leaf pixel %s" % [textures, px_reads.keys()])
	check("the nature models carry leaves (%d)" % sources.size(), sources.size() >= 4)
	check("every leaf made is marked for the season (%d of %d)" % [made.filter(func(m): return m.has_meta("leaf")).size(), made.size()], made.all(func(m): return m.has_meta("leaf")))
	if after:
		check("every leaf is a leaf material (none refused by leaf_material.gd unsupported)", made.all(func(m): return m is ShaderMaterial and m.get_script() == load("res://scripts/leaf_material.gd")))
		check("the leaves draw with at most the six leaf shaders (%d)" % shaders.size(), shaders.size() <= 6 and shaders.keys().all(func(k: String) -> bool: return k.begins_with("file:res://scripts/leaf")))
		check("no leaf holds a texture for its turn (%d)" % textures, textures == 0)
		var warm: Array = ShaderWarm.SHADERS
		check("the warm-up compiles every leaf shader at boot", shaders.keys().all(func(k: String) -> bool: return k.trim_prefix("file:") in warm))

	# 2. The seasons, through the one season pass: no leaf's shader changes; what is written each settle.
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	var by_leaf := {}
	for m: Material in made:
		by_leaf[m] = shader_of(m)
	var w0: int = Forest.turn_writes
	var changed := 0
	var new_shaders := {}
	for s: String in ["summer", "autumn", "winter", "spring"]:
		terrain.set_season(s, [], 0.2)
		await create_timer(0.5).timeout
		for m: Material in made:
			var k := shader_of(m)
			if k != by_leaf[m]:
				changed += 1
			if not shaders.has(k):
				new_shaders[k] = true
	var writes: int = Forest.turn_writes - w0
	print("COUNT over summer, autumn, winter, spring: leaves whose shader changed %d, new shaders %d, turn %s %d" % [changed, new_shaders.size(), "parameters written" if after else "textures redrawn", writes])
	check("a season change compiles nothing new: no leaf's shader changed (%d), no new shader (%d)" % [changed, new_shaders.size()], changed == 0 and new_shaders.is_empty())
	check("the round turned the leaves (%d turn writes)" % writes, writes > 0)
	if after:
		terrain.set_season("winter", [], 0.05)
		await create_timer(0.3).timeout
		var bare := made.filter(func(m): return m.cut and m.alpha_scissor_threshold > float(m.get_meta("scissor", 0.0)))
		var snowed := made.filter(func(m): return m.get_meta("leaf", "") != "grass" and m.next_pass != null)
		check("winter bares the cut-out broadleaves through the parameter (%d) and lays the leaves' snow pass (%d)" % [bare.size(), snowed.size()], not bare.is_empty() and not snowed.is_empty())
	print("leaf_param_probe: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(1 if fails else 0)
