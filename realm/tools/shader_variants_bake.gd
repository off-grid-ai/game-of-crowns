extends SceneTree
## Bakes data/shader_variants.json (H7, build 10): one entry for each BaseMaterial3D shader the game's models make that
## shader_warm.gd's flag sets don't already make, so the warm-up compiles them behind the card instead of at first
## sight. A BaseMaterial3D's shader is keyed by its flags, features and modes (Godot's MaterialKey), never its colours or
## textures, and materials of one key share one shader: the bake writes each key once (ShaderWarm.key_of), and reads
## each back (ShaderWarm.from_key), which must make the same key.
##
## Which models: every model file the game loads (docs/art/assets-loaded.txt, tools/asset_manifest.py) and every scene
## and mesh baked under realm/baked; and each of their materials as the game's code changes it on load (realistic.gd
## fade_near: the near dither every realistic model and near tree crown takes; forest.gd leaves: a nature leaf's turn
## layer and cut-out, its bark made opaque).
##   godot --headless --path realm -s tools/shader_variants_bake.gd            # writes data/shader_variants.json
##   godot --headless --path realm -s tools/shader_variants_bake.gd -- --check # writes nothing; exit 1 if it would change
const ShaderWarm := preload("res://scripts/shader_warm.gd")
const Forest := preload("res://scripts/forest.gd")
const Realistic := preload("res://scripts/realistic.gd")
const OUT := "res://data/shader_variants.json"
const MODELS := ["glb", "gltf", "fbx", "obj", "blend", "tscn", "scn"]
const BAKED := ["scn", "tscn", "res", "tres"]



## The materials in `paths`, as the game holds them and as its code changes them (see the header).
static func materials_of(paths: Array, each: Callable) -> void:
	for p: String in paths:
		var res: Resource = ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_REUSE)
		var found: Array = []
		if res is PackedScene:
			var n: Node = (res as PackedScene).instantiate()
			if n == null:
				continue
			for g in n.find_children("*", "GeometryInstance3D", true, false):
				found.append_array(_of_geometry(g))
			if n is GeometryInstance3D:
				found.append_array(_of_geometry(n))
			n.free()
		elif res is Mesh:
			for s in (res as Mesh).get_surface_count():
				found.append((res as Mesh).surface_get_material(s))
		for m: Variant in found:
			var chain: Material = m
			while chain != null:
				if chain is BaseMaterial3D:
					for v in _as_game_makes(chain as BaseMaterial3D, p):
						each.call(v, p)
				chain = chain.next_pass


static func _of_geometry(g: Node) -> Array:
	var out: Array = []
	var gi := g as GeometryInstance3D
	out.append(gi.material_override)
	out.append(gi.material_overlay)
	var mesh: Mesh = null
	if g is MeshInstance3D:
		mesh = (g as MeshInstance3D).mesh
		if mesh:
			for s in mesh.get_surface_count():
				out.append((g as MeshInstance3D).get_surface_override_material(s))
	elif g is MultiMeshInstance3D and (g as MultiMeshInstance3D).multimesh:
		mesh = (g as MultiMeshInstance3D).multimesh.mesh
	if mesh:
		for s in mesh.get_surface_count():
			out.append(mesh.surface_get_material(s))
	return out.filter(func(m): return m != null)


## A model's material, then as the game's code makes it on load: the near dither (realistic.gd fade_near), and for a
## nature leaf or bark (forest.gd leaves) its marked copy, with and without the dither.
static func _as_game_makes(m: BaseMaterial3D, path: String) -> Array:
	var out: Array = [m]
	var d: BaseMaterial3D = m.duplicate()
	Realistic.fade_near(d)
	out.append(d)
	var l: Variant = Forest.leaves(m, path, Forest.leaf_kind(path))
	if l != m and l is BaseMaterial3D:
		out.append(l)
		var ld: BaseMaterial3D = (l as BaseMaterial3D).duplicate()
		Realistic.fade_near(ld)
		out.append(ld)
	return out


func _init() -> void:
	var check := "--check" in OS.get_cmdline_user_args()
	var known := {}  ## the keys the warm-up's own flag sets make
	for m in ShaderWarm.flag_sets():
		known[ShaderWarm.key_id(ShaderWarm.key_of(m))] = true
	var paths := model_paths()
	print("bake: %d files" % paths.size())
	var kept := {}  ## key id -> [key, the first file seen with it]
	var looked := [0]
	materials_of(paths, func(m: BaseMaterial3D, p: String) -> void:
		looked[0] += 1
		var k := ShaderWarm.key_of(m)
		var id := ShaderWarm.key_id(k)
		if not known.has(id) and not kept.has(id):
			kept[id] = [k, p])
	var out: Array = []
	var bad := 0
	for id: String in kept:
		var k: Dictionary = kept[id][0]
		# Read back as the warm-up will (through JSON, numbers as floats): the same key, or the entry is wrong.
		var back := ShaderWarm.from_key(JSON.parse_string(JSON.stringify(k)))
		if back == null or ShaderWarm.key_id(ShaderWarm.key_of(back)) != id:
			bad += 1
			print("MISMATCH %s %s" % [kept[id][1], id])
			continue
		var row := k.duplicate()
		row["seen"] = kept[id][1]
		out.append(row)
	out.sort_custom(func(a, b): return ShaderWarm.key_id(a) < ShaderWarm.key_id(b))
	var doc := {"_about": "One BaseMaterial3D shader key (shader_warm.gd key_of: class, feature and flag bits, the modes that differ from a new one) for every shader the game's models make beyond shader_warm.gd's flag sets (H7), with a file it was first seen in. Baked by realm/tools/shader_variants_bake.gd; never edited by hand.",
		"variants": out}
	var text := JSON.stringify(doc, "  ", false) + "\n"
	print("bake: %d materials looked at, %d shader keys beyond the flag sets, %d written, %d mismatched" % [looked[0], kept.size(), out.size(), bad])
	var same := FileAccess.get_file_as_string(OUT) == text
	if check:
		print("bake check: %s" % ("same" if same else "CHANGED"))
		quit(0 if same and bad == 0 else 1)
		return
	var f := FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	quit(0 if bad == 0 else 1)


## Every model file the game loads (the manifest) and every scene and mesh baked under realm/baked.
static func model_paths() -> Array:
	var paths: Array = []
	for l in FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join("../docs/art/assets-loaded.txt")).split("\n"):
		var p := l.get_slice("\t", 0).strip_edges()
		if p.get_extension().to_lower() in MODELS and ResourceLoader.exists(p):
			paths.append(p)
	_baked("res://baked", paths)
	return paths


static func _baked(dir: String, into: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_baked(dir.path_join(sub), into)
	for f in d.get_files():
		if f.get_extension() in BAKED:
			into.append(dir.path_join(f))
