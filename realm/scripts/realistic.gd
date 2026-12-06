extends RefCounted
const PerfTools := preload("res://scripts/perf_tools.gd")
## The realistic kit (Sketchfab downloads in assets/realistic): each model
## scaled to its real size in metres, then to game units, standing on y = 0.
## Each arrives at its own arbitrary scale, so the table gives its true length.

const Units := preload("res://scripts/world_units.gd")  # the world's one scale (Units.M)
const S := Units.M  # game units per metre, as in towns.gd

## The kit comes from the catalogue (realm/data/assets.json, through data.gd): each
## component's models, by the names placers have always used. The tables below keep
## their old shapes while placers move from model names to component ids.
const Data := preload("res://scripts/data.gd")
const Kept := preload("res://scripts/kept.gd")
# name -> [kind, longest horizontal side in metres], in the catalogue's order (the order placers pick in)
static var KIT := {}
# Parts a kit brings that our land supplies itself (a castle's raised platform and moat, a hall's ground sheet).
static var STRIP := {}
# Kits merged into one mesh can't have their ground stripped by name: their triangles at floor level
# (below this height, game units) are dropped, so the house stands in our land.
static var FLOOR_CUT := {}
static var STONE: Array = []  # stone models: no glow
static var BY_HEIGHT := {}  # name -> true height in metres, for a model scaled by its height rather than its length (assets.json variant height)
static var DYE := {}  # name -> {material name: [r, g, b]}: a cloth dyed (assets.json variant dye; a market stall's awning)
static var _model := {}  # name -> its file
static var _component := {}  # component id -> its model names, in order
# name -> {builder: house|castle, spec}: a model our builders raise from the Quaternius kit
# (house_builder.gd, castle_builder.gd) instead of a file; it is built in metres.
static var BUILT := {}
static var _read := _from_catalogue()


static func _from_catalogue() -> bool:
	var comps: Dictionary = Data.value("assets", "components", {})
	for id in comps:
		if not comps[id] is Dictionary:
			continue  # a note in the file ("_files")
		var c: Dictionary = comps[id]
		_component[id] = []
		var i := 0
		var vs: Array = c.get("variants", [])
		var meshy := _meshy_for(id)
		if not meshy.is_empty():
			vs = meshy  # an imported Meshy piece in this component's place (data/meshy.json)
		for v0: Dictionary in _expanded(vs):
			var v: Dictionary = v0
			# A kit model (it has a true length) is measured and scaled here; any other is a file its own placer loads.
			var n := String(v.get("name", id if i == 0 else "%s#%d" % [id, i]))
			i += 1
			if v.has("builder"):
				BUILT[n] = {"builder": String(v["builder"]), "spec": v.get("spec", {})}
				KIT[n] = [String(c.get("kind", "")), 0.0]
				_component[id].append(n)
				continue
			if v.has("length"):
				KIT[n] = [String(c.get("kind", "")), float(v["length"])]
			var m := String(v["model"])
			_model[n] = "res://assets/" + (m if m.ends_with(".gltf") or m.ends_with(".glb") else m + "/scene.gltf")
			if v.has("strip"):
				STRIP[n] = v["strip"]
			if v.has("floorCut"):
				FLOOR_CUT[n] = float(v["floorCut"])
			if v.get("stone", false):
				STONE.append(n)
			if v.get("dye") is Dictionary:
				DYE[n] = v["dye"]
			if v.has("height"):
				BY_HEIGHT[n] = float(v["height"])
			_component[id].append(n)
	return true


## A skinned figure (a Quaternius character: FBX2glTF, its armature turned and scaled to stand it up) made
## plain meshes in a pose, so it can be merged and batched like any model. Merged as it came, its meshes
## kept their bind data, which is Z-up: the king lay flat (74fe391f). The pose is one frame of one of its
## clips (assets.json poses: {path: [clip, seconds]}; else its rest pose), set straight on the skeleton
## from the clip's tracks, and each skinned mesh's vertices and normals moved by their bones on the CPU
## (no tree, no animation player, no GPU needed). Nothing happens to a model without a skeleton.
static func still(model: Node, path: String) -> void:
	var sks := model.find_children("*", "Skeleton3D", true, false)
	if sks.is_empty():
		return
	var sk: Skeleton3D = sks[0]
	var pose: Array = (Data.value("assets", "poses", {}) as Dictionary).get(path, [])
	var players := model.find_children("*", "AnimationPlayer", true, false)
	if pose.size() >= 1 and not players.is_empty():
		var ap: AnimationPlayer = players[0]
		if ap.has_animation(String(pose[0])):
			var anim := ap.get_animation(String(pose[0]))
			var t := float(pose[1]) if pose.size() > 1 else 0.0
			for tr in anim.get_track_count():
				var b := sk.find_bone(String(anim.track_get_path(tr).get_concatenated_subnames()))
				if b < 0:
					continue
				match anim.track_get_type(tr):
					Animation.TYPE_POSITION_3D:
						sk.set_bone_pose_position(b, anim.position_track_interpolate(tr, t))
					Animation.TYPE_ROTATION_3D:
						sk.set_bone_pose_rotation(b, anim.rotation_track_interpolate(tr, t))
					Animation.TYPE_SCALE_3D:
						sk.set_bone_pose_scale(b, anim.scale_track_interpolate(tr, t))
	sk.force_update_all_bone_transforms()
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		var m: MeshInstance3D = mi
		if m.skin == null or m.mesh == null:
			continue
		var skin := m.skin
		var mats: Array[Transform3D] = []
		for bi in skin.get_bind_count():
			var bone := skin.get_bind_bone(bi)
			if bone < 0:
				bone = sk.find_bone(String(skin.get_bind_name(bi)))
			mats.append(sk.get_bone_global_pose(maxi(bone, 0)) * skin.get_bind_pose(bi))
		var out := ArrayMesh.new()
		for s in m.mesh.get_surface_count():
			var arr: Array = m.mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
			var bones: PackedInt32Array = arr[Mesh.ARRAY_BONES] if arr[Mesh.ARRAY_BONES] != null else PackedInt32Array()
			var weights: PackedFloat32Array = arr[Mesh.ARRAY_WEIGHTS] if arr[Mesh.ARRAY_WEIGHTS] != null else PackedFloat32Array()
			var per := bones.size() / maxi(verts.size(), 1)
			if per > 0:
				for v in verts.size():
					var p := Vector3.ZERO
					var nn := Vector3.ZERO
					for k in per:
						var w := weights[v * per + k]
						if w <= 0.0 or bones[v * per + k] >= mats.size():
							continue
						var xf: Transform3D = mats[bones[v * per + k]]
						p += xf * verts[v] * w
						if not norms.is_empty():
							nn += xf.basis * norms[v] * w
					verts[v] = p
					if not norms.is_empty():
						norms[v] = nn.normalized()
			arr[Mesh.ARRAY_VERTEX] = verts
			if not norms.is_empty():
				arr[Mesh.ARRAY_NORMAL] = norms
			arr[Mesh.ARRAY_BONES] = null
			arr[Mesh.ARRAY_WEIGHTS] = null
			arr[Mesh.ARRAY_TANGENT] = null
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
			out.surface_set_material(s, m.get_active_material(s))
		m.mesh = out
		m.skin = null
		m.skeleton = NodePath()
		# Its vertices are now in the skeleton's frame: the mesh stands where the skeleton does.
		if m.get_parent() == sk:
			m.transform = Transform3D.IDENTITY


## A judged Meshy piece that stands in for something no catalogue component names (meshy.json replaces: say,
## "square_cart"), made to our scale (its file is in metres, stood and centred by the import), once it's
## imported; else null (the caller keeps its own).
static func meshy_piece(role: String) -> Node3D:
	var pieces: Dictionary = Data.value("meshy", "pieces", {})
	for name in pieces:
		var r = (pieces[name] as Dictionary).get("replaces", "")
		if not ((r is Array and role in r) or (r is String and r == role)):
			continue
		var path := "res://assets/meshy/%s/%s.glb" % [name, name]
		if not ResourceLoader.exists(path):
			return null
		var n: Node3D = (load(path) as PackedScene).instantiate()
		n.scale = Vector3.ONE * S
		return n
	return null


## The variants of a Meshy piece that replaces `component`, once its file is
## imported (realm/tools/meshy_import.py -> assets/meshy/<name>/<name>.glb): stood by its true height.
## Else [] (the component as it was).
## A piece's replaces may name one component or several ([..]), and a component may take several pieces (the town
## houses: each hovel, cottage or townhouse one of the set's houses, by its seed), each its own variant.
static func _meshy_for(component: String) -> Array:
	var pieces: Dictionary = Data.value("meshy", "pieces", {})
	var defaults: Dictionary = Data.value("meshy", "defaults", {})
	var out := []
	for name in pieces:
		var p: Dictionary = pieces[name]
		var r = p.get("replaces", "")
		if not ((r is Array and component in r) or (r is String and r == component)):
			continue
		var rel := "meshy/%s/%s.glb" % [name, name]
		if not ResourceLoader.exists("res://assets/" + rel):
			continue
		var h := float(p.get("height_m", defaults.get("height_m", 8.0)))
		out.append({"model": rel, "name": "meshy_" + String(name), "length": h, "height": h})
	return out


## A builder variant with a count stands for that many: name_1..name_n, each its own seed (spec seed + i),
## so a tier of houses is one line of data (assets.json house tiers).
static func _expanded(vs: Array) -> Array:
	var out: Array = []
	for v: Dictionary in vs:
		if not v.has("builder") or int(v.get("count", 1)) <= 1:
			out.append(v)
			continue
		for i in int(v["count"]):
			var one := v.duplicate(true)
			one.erase("count")
			one["name"] = "%s_%d" % [String(v.get("name", "kit")), i + 1]
			var spec: Dictionary = one.get("spec", {})
			spec["seed"] = int(spec.get("seed", 1)) + i
			one["spec"] = spec
			out.append(one)
	return out


## A component's models (catalogue order), by the names make/footprint/parts take.
static func variants(component: String) -> Array:
	return _component.get(component, [])


## The component a model name belongs to (the first that lists it), "" for none.
static func component_of(name: String) -> String:
	for c in _component:
		if (_component[c] as Array).has(name):
			return String(c)
	return ""


## A component's file (its first variant's, or the i-th), "" when the catalogue has none.
static func path_of(component: String, i := 0) -> String:
	var v := variants(component)
	return _path(String(v[i])) if i < v.size() else ""


## A component's first model (its main one), or "" when the catalogue has none.
static func one(component: String) -> String:
	var v := variants(component)
	return String(v[0]) if not v.is_empty() else ""

const Cache := preload("res://scripts/cache.gd")
const Assets := preload("res://scripts/assets.gd")  # the one pipeline: a model's source file read on the loader threads
## The made models (cache.gd: the one cache and eviction): name -> {root | scene, foot, top, parts}. A model no one has
## asked for in towns.json model_evict_after seconds, whose meshes nothing outside holds (no town's batch, no made
## instance), is let go; its size and height stay (_dims) and the next town that asks reads its kept file back.
static var models: RefCounted = Cache.make("models", Data.num("towns", "model_evict_after", 90.0), _model_parts, _model_dropped)
## The materials made over a kit's (dyed like another piece, striped cloth), by their recipe.
static var looks: RefCounted = Cache.make("model looks", Data.num("towns", "model_evict_after", 90.0))
static var _dims := {}  # name -> [footprint, height]: kept past a model's eviction (layout of a far town reads it)


## What a model entry is made of, for the cache's rule: its whole mesh (held by the parts list and by its template
## node or packed scene: 2) and its low mesh (the parts list: 1).
static func _model_parts(t: Dictionary) -> Array:
	var parts: Array = t.get("parts", [])
	if parts.is_empty():
		return []
	var p: Array = parts[0]
	return [[p[0], 2 if (t.has("root") or t.has("scene")) else 1], [p[2] if p.size() > 2 else null, 1]]


## A model let go: its template node freed, its meshes' plain arrays let go (mesh_cpu.gd).
static func _model_dropped(_name: Variant, t: Dictionary) -> void:
	for pt in t.get("parts", []):
		for m in [pt[0], pt[2] if (pt as Array).size() > 2 else null]:
			if m:
				MeshCpu.forget(m)
	if t.get("root") is Node and is_instance_valid(t["root"]):
		(t["root"] as Node).free()


## A fresh instance of a kit model at real scale, or null if it isn't there.
static func make(name: String) -> Node3D:
	var t := _template(name)
	if not t:
		return null
	return _scene(t).instantiate()


## A model's scene, packed from its kept root the first time one is made (_finish keeps the root unpacked).
static func _scene(t: Dictionary) -> PackedScene:
	if not t.has("scene"):
		var scene := PackedScene.new()
		scene.pack(t["root"])
		(t["root"] as Node).free()
		t.erase("root")
		t["scene"] = scene
	return t["scene"]


## The model's footprint in game units (x across, y deep) at real scale.
static func footprint(name: String) -> Vector2:
	if _dims.has(name) and models.peek(name) == null:
		return _dims[name][0]  # evicted: its size kept, its meshes not read back for it
	var t := _template(name)
	return t["foot"] if t else Vector2.ZERO


## The model's height in game units at real scale (its roof's peak).
static func height(name: String) -> float:
	if _dims.has(name) and models.peek(name) == null:
		return _dims[name][1]
	var t := _template(name)
	return t["top"] if t else 0.0


## A copy of `src` dyed `rgb` (its colour multiplied: a kit cloth's pale weave takes the dye), renamed
## Dyed_<name>_<dye> (one surface per dye where a baker merges by name) so team colour (look.json
## team.materials, by name) leaves a dyed cloth its own colour:
## a market's awnings red, blue, ochre and green, not all the holder's (art target town-b).
static func dyed(src: Material, rgb) -> Material:
	# {"like": "<a village kit piece>", "triplanar": scale}: the material of another kit piece in its place, laid on
	# in world-free triplanar so it needs none of this mesh's UVs (the Kenney fountain's basin pointed its UVs
	# at a palette's cells: flat lavender plastic, batch 8 review; now the village kit's stone).
	if rgb is Dictionary and (rgb as Dictionary).has("like"):
		var key := "like:%s:%s:%s:%s" % [rgb["like"], rgb.get("triplanar", 0.5), str(rgb.get("tint", "")), str(rgb.get("material", ""))]
		if looks.has(key):
			return looks.get_or(key)
		var path := "res://assets/village/%s.gltf" % String(rgb["like"])
		var n: Node = (load(path) as PackedScene).instantiate() if ResourceLoader.exists(path) else null
		var got: BaseMaterial3D = null
		# "material": that piece's material by name (a roof piece's tiles, not its timber trim); else its first.
		var want := String((rgb as Dictionary).get("material", ""))
		for mi in (n.find_children("*", "MeshInstance3D", true, false) if n else []):
			for si in ((mi as MeshInstance3D).mesh.get_surface_count() if (mi as MeshInstance3D).mesh else 0):
				var m := (mi as MeshInstance3D).get_active_material(si)
				if m is BaseMaterial3D and (want == "" or m.resource_name == want):
					got = (m as BaseMaterial3D).duplicate()
					break
			if got != null:
				break
		if n:
			n.free()
		if got == null:
			return src
		got.uv1_triplanar = true
		got.uv1_scale = Vector3.ONE * float(rgb.get("triplanar", 0.5))
		got.resource_name = "Like_%s" % got.resource_name
		# "tint": [r, g, b], that stone warmed or cooled (the King's monument's warm plinth).
		if (rgb as Dictionary).get("tint") is Array:
			var t: Array = rgb["tint"]
			got.albedo_color = Color(float(t[0]), float(t[1]), float(t[2]))
			got.resource_name += "_" + got.albedo_color.to_html(false)
		looks.put(key, got)
		return got
	# {"water": {colour, alpha, roughness}}: still water that reads as water: dark and deep, a little see-through,
	# glossy enough to catch the sky (it was a flat 60% sky-blue sheet).
	if rgb is Dictionary and (rgb as Dictionary).get("water") is Dictionary:
		var w: Dictionary = rgb["water"]
		var c: Array = w.get("colour", [0.1, 0.2, 0.22])
		var wm := StandardMaterial3D.new()
		wm.albedo_color = Color(float(c[0]), float(c[1]), float(c[2]), float(w.get("alpha", 0.85)))
		wm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		wm.roughness = float(w.get("roughness", 0.05))
		wm.metallic_specular = 0.9
		wm.resource_name = "Water_still"
		return wm
	# {"paint": [r, g, b]}: the cloth repainted in its own colour, its weave kept in the normal map. A multiply
	# can't make linen of a red cloth (the yard washing was red banner cloth times 1.35: flat salmon, batch 7).
	if src is BaseMaterial3D and rgb is Dictionary and (rgb as Dictionary).get("paint") is Array:
		var paint: Array = rgb["paint"]
		var p: BaseMaterial3D = src.duplicate()
		p.albedo_texture = null
		p.albedo_color = Color(float(paint[0]), float(paint[1]), float(paint[2]), p.albedo_color.a)
		p.roughness = maxf(p.roughness, 0.85)
		# "metallic" and "roughness": a gilt that catches the light (the monument's crown), not a matte cloth.
		if (rgb as Dictionary).has("metallic"):
			p.metallic = float(rgb["metallic"])
			p.roughness = float(rgb.get("roughness", 0.35))
		p.resource_name = "Painted_%s_%s" % [src.resource_name, p.albedo_color.to_html(false)]
		return p
	# {"stripes": [[r, g, b], [r, g, b], count, across]}: the cloth woven in two-colour stripes (art target 01-town: the
	# stalls' red-and-white and yellow-and-white awnings; the kit cloth has none), `count` stripes over its texture's
	# width, or its height when `across`; its weave kept in the normal map.
	if src is BaseMaterial3D and rgb is Dictionary and (rgb as Dictionary).get("stripes") is Array:
		var st: Array = rgb["stripes"]
		var key := "stripes:%s:%s" % [src.resource_name, str(st)]
		if not looks.has(key):
			var a: Array = st[0]
			var b: Array = st[1]
			var n := maxi(2, int(st[2]) if st.size() > 2 else 16)
			var across: bool = st.size() > 3 and bool(st[3])
			var img := Image.create(256, 256, false, Image.FORMAT_RGB8)
			for y in 256:
				for x in 256:
					var t := float(y if across else x) / 256.0 * n
					img.set_pixel(x, y, Color(float(a[0]), float(a[1]), float(a[2])) if int(t) % 2 == 0 else Color(float(b[0]), float(b[1]), float(b[2])))
			img.generate_mipmaps()
			var s: BaseMaterial3D = src.duplicate()
			s.albedo_texture = preload("res://scripts/kept_texture.gd").new().paint(img)  # its pixels kept: a kept model's file holds them, never read back
			s.albedo_color = Color(1, 1, 1, s.albedo_color.a)
			s.vertex_color_use_as_albedo = false  # the kit cloth's vertex colours (dark orange and red) dulled the stripes to maroon and the white to orange (round 4)
			s.roughness = maxf(s.roughness, 0.85)
			s.resource_name = "Striped_%s_%d" % [src.resource_name, hash(key)]
			looks.put(key, s)
		return looks.get_or(key)
	if not src is BaseMaterial3D or not rgb is Array or (rgb as Array).size() < 3:
		return src
	var m: BaseMaterial3D = src.duplicate()
	m.albedo_color = Color(m.albedo_color.r * float(rgb[0]), m.albedo_color.g * float(rgb[1]), m.albedo_color.b * float(rgb[2]), m.albedo_color.a)
	m.resource_name = "Dyed_%s_%s" % [src.resource_name, Color(float(rgb[0]) * 0.5, float(rgb[1]) * 0.5, float(rgb[2]) * 0.5).to_html(false)]
	return m


static func names_of(kind: String) -> Array:
	return KIT.keys().filter(func(n): return KIT[n][0] == kind and (BUILT.has(n) or ResourceLoader.exists(_path(n))))


static var _builders := {}


## A model our builders raise from the kit, as a scene node (metres).
static func _built(name: String) -> Node3D:
	var b: Dictionary = BUILT[name]
	var kind := String(b["builder"])
	if not _builders.has(kind):
		_builders[kind] = (preload("res://scripts/castle_builder.gd") if kind == "castle" else preload("res://scripts/house_builder.gd")).new()
	var spec: Dictionary = b["spec"]
	var mi := MeshInstance3D.new()
	mi.name = "Model"
	mi.mesh = _builders[kind].build_castle(spec) if kind == "castle" else _builders[kind].build(spec)
	if kind == "castle":
		# Its own copies of the kit's materials: a castle wall dissolves sooner at the lens than a
		# house does (camera.json near_fade.castle), and the houses share the kit's materials.
		var mesh: ArrayMesh = mi.mesh
		for i in mesh.get_surface_count():
			var m := mesh.surface_get_material(i)
			if m:
				mesh.surface_set_material(i, m.duplicate())
	var root := Node3D.new()
	root.add_child(mi)
	mi.owner = root
	return root


## A kit house raised from its tier (house_tiers.gd) stands at assets.json house_kit.scale of the kit's metres
## (scale_kinds: the components it applies to): the kit's 3 m storeys and steep roofs put a townhouse's ridge at
## 9.7 m and a merchant's at 12-15 m beside 1.7 m townsfolk; a medieval storey was nearer 2.5 m. Trades keep
## the kit's size (their work spots are in its metres: works.gd) unless their tier is in scale_tiers (one storey
## height round the square: a forge or an armoury at the houses' 2.55 m storeys, their work spots scaled with them,
## town_trades.gd). A mill keeps the kit's size: its sails and wheel are
## hung in the kit's metres (towns.gd _rotor).
static func _built_scale(name: String) -> float:
	var spec: Dictionary = BUILT[name].get("spec", {})
	var hk: Dictionary = Data.value("assets", "house_kit", {})
	if not spec.has("tier"):
		return 1.0
	if String(KIT[name][0]) in (hk.get("scale_kinds", []) as Array):
		return float(hk.get("scale", 1.0))
	if String(spec["tier"]) in (hk.get("scale_tiers", []) as Array):
		return float(hk.get("scale", 1.0))
	return 1.0


## The share of the kit's metres a model our builders raise stands at (1 for any other model).
static func built_scale(name: String) -> float:
	return _built_scale(name) if BUILT.has(name) and KIT.has(name) else 1.0


## Every model file the catalogue names starts loading on Godot's own background loader (ResourceLoader's threaded
## loading) as the realm boots, so the first town to stand one finds it read and doesn't wait on the disk mid-build
## (FPS: fps1.log, the first plaza 1.8 s, the first landmark 4.1 s, later ones tens of ms). A model asked for
## before its load is done waits for that load, never reads it twice.
static func warm() -> void:
	# A model kept with its frame (_kept_ahead) is read from its kept merge alone: its source file is never opened (the
	# boot loaded every source glb, 6-9 MB each, on the loader's threads, and a site's model waited behind them).
	for n in KIT.keys():
		if not (models.peek(n) != null or _pending.has(n)) and _is_kept(n):
			_begin(n)  # file checks and a threaded load request: cheap
	for n in _model:
		if _pending.has(n) or models.peek(n) != null:
			continue
		var path := String(_model[n])
		if ResourceLoader.exists(path) and not ResourceLoader.has_cached(path):
			Loader.request(path)
	_merge_ahead()


## Whether `name` is kept with its frame, so it loads without its build or its source file.
static func _is_kept(name: String) -> bool:
	return FileAccess.file_exists(_kept(name)) and FileAccess.file_exists(_kept_meta(name))


## Whether a kept model's files are read on the loader's threads (its whole and its low), so _finish never blocks.
static func _kept_loaded(name: String) -> bool:
	for path in [_kept(name), _kept(name, "low")]:
		if FileAccess.file_exists(path) and Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return false
	return true


## Each catalogue model, once read, set up on the main thread one a frame and its merge and detail levels started on
## Godot's worker threads (WorkerThreadPool), so a town that stands it later finds its mesh made: the merge and
## meshoptimizer's detail levels were the first landmark's and plaza's seconds (FPS, Mac: "something that should be
## run on threads but its not"). A model asked for before its merge is done waits for that merge, never makes it twice.
static func _merge_ahead() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	for n in _model.keys():
		var path := String(_model[n])
		if models.peek(n) != null or _pending.has(n) or not KIT.has(n):
			continue
		if not BUILT.has(n):
			if not ResourceLoader.exists(path):
				continue
			while Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				await PerfTools.next_frame(&"realistic:435")
		if not (models.peek(n) != null or _pending.has(n)):
			_begin(n)
		await PerfTools.next_frame(&"realistic:438")
		_finish_done()


## Every model whose merge a worker has finished, made ready (its scene packed) on the main thread.
static func _finish_done() -> void:
	for n in _pending.keys():
		var task: Jobs.Ticket = _pending[n]["task"]
		if _pending[n]["root"] == null and not _kept_loaded(n):
			continue  # its kept merge still on the loader's threads: finishing now would wait for it here
		if task == null or task.done():
			_finish(n)


static func _path(name: String) -> String:
	return String(_model.get(name, ""))


## Whether a model can be had now without waiting on its merge (a staged build asks before it stands one, and waits a
## frame while this is false): made, or its merge done on its worker. A model not yet begun is begun (its merge started).
static func ready(name: String) -> bool:
	if models.has(name):
		return true
	if not _pending.has(name) and not _source_in(name):
		return false  # its source file on the pipeline's loader threads: begun once it is in, never read here
	if not _pending.has(name) and not _begin(name):
		return true  # the catalogue can't make it: nothing to wait for
	if _pending[name]["root"] == null:
		return _kept_loaded(name)  # read back from its kept merge: ready once the loader has it (2.5 s blocked, 2026-11-20)
	var task: Jobs.Ticket = _pending[name]["task"]
	return task == null or task.done()


static func _template(name: String) -> Dictionary:
	var t: Variant = models.get_or(name)
	if t != null:
		return t
	if not _pending.has(name) and not _begin(name):
		return {}
	return _finish(name)


static var _pending := {}  # name -> a model set up whose merge a worker is making (_begin), until _finish packs it
static var _source := {}  # name -> its source file's ticket (assets.gd), held until _begin has set it up


## Whether `name`'s source file is in for _begin (a built or kept model needs none): asked of the pipeline (assets.gd)
## the first time, its ticket held until _begin has made the model from it; after that the store lets the file go
## (the model's own meshes are held by `models`). A staged build waits on this (ready), frame by frame.
static func _source_in(name: String) -> bool:
	var path := _path(name)
	if BUILT.has(name) or not KIT.has(name) or _is_kept(name) or not ResourceLoader.exists(path):
		return true
	if not _source.has(name):
		_source[name] = Assets.want(PackedStringArray([path]), true)
	var t: RefCounted = _source[name]
	return t.done()


## A model set up on the main thread (its scene, stripped, dyed, scaled, as plain parts) and its merge started on a
## worker thread. False if the catalogue can't make it.
static func _begin(name: String, whole := false) -> bool:
	var path := _path(name)
	if not KIT.has(name) or not (BUILT.has(name) or ResourceLoader.exists(path)):
		return false
	# Build once, load only: a model whose merge is kept with its frame (_kept meta: its scale, bounds, builder's frame)
	# is read back on the loader's threads and never built or opened again (a castle or hall raised by our builder on
	# the main thread was 1.8-4.8 s the first time a town's building site asked it, 2026-11-20).
	if not whole and FileAccess.file_exists(_kept(name)) and FileAccess.file_exists(_kept_meta(name)):
		var m: Variant = bytes_to_var(FileAccess.get_file_as_bytes(_kept_meta(name)))
		if m is Array and (m as Array).size() == 3:
			Loader.request(_kept(name))
			if FileAccess.file_exists(_kept(name, "low")):
				Loader.request(_kept(name, "low"))
			_pending[name] = {"task": null, "out": ["kept"], "root": null, "parts": [], "k": float(m[0]), "box": m[1], "frame": m[2]}
			return true
	if not whole and preload("res://scripts/world_store.gd").missing("models", name):  # the bake's copy is missing: nothing merged in play
		return false
	# Its source from the pipeline's store when a ticket read it (ready, _source_in); else read here as before (a caller
	# that asked footprint or make before ready: a cold read on the main thread).
	var source: PackedScene = null if BUILT.has(name) else Assets.peek(path) as PackedScene
	if source == null and not BUILT.has(name):
		source = load(path) as PackedScene
	var model: Node3D = _built(name) if BUILT.has(name) else source.instantiate()
	_source.erase(name)  # set up: its ticket let go
	still(model, path)  # a skinned figure stood in its pose as plain meshes (assets.json poses)
	# Some kits carry things that don't belong in this age (cannon and shot).
	# (A match can sit inside another match, so check each is still there before freeing it.)
	var unwanted: Array = model.find_children("*Cannon*", "", true, false)
	for part in STRIP.get(name, []):
		unwanted.append_array(model.find_children(part, "", true, false))
	for n in unwanted:
		if is_instance_valid(n):
			n.get_parent().remove_child(n)
			n.free()
	if DYE.has(name):
		for mi in model.find_children("*", "MeshInstance3D", true, false):
			var m: MeshInstance3D = mi
			for i in (m.mesh.get_surface_count() if m.mesh else 0):
				var src := m.get_active_material(i)
				if src and DYE[name].has(src.resource_name):
					m.set_surface_override_material(i, dyed(src, DYE[name][src.resource_name]))
	var box := _bounds(model)
	var longest := maxf(box.size.x, box.size.z)
	var k: float = 1.0 if longest <= 0.0 else float(KIT[name][1]) * S / longest
	if BUILT.has(name):
		k = S * _built_scale(name)  # built in metres
	if BY_HEIGHT.has(name) and box.size.y > 0.0:
		k = float(BY_HEIGHT[name]) * S / box.size.y  # a model whose length misleads (a tall stack, a lying cluster): by its true height
	# Wrap so the model is scaled, centred on its footprint and standing on the ground.
	var root := Node3D.new()
	root.name = name
	root.add_child(model)
	model.owner = root
	model.scale = Vector3.ONE * k
	model.position = -Vector3(box.get_center().x, box.position.y, box.get_center().z) * k
	_own(model, root)
	_no_glow(root, name in STONE, KIT[name][0] == "castle")
	_leaves(root, path)
	# The same model as plain meshes, for drawing many copies in one batch.
	var parts := []
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		var m: MeshInstance3D = mi
		if m.mesh == null or not _shown(m, root):
			continue
		var mesh: Mesh = m.mesh
		var custom := m.material_override != null
		for i in m.get_surface_override_material_count():
			custom = custom or m.get_surface_override_material(i) != null
		if custom:
			mesh = mesh.duplicate()
			for i in mesh.get_surface_count():
				mesh.surface_set_material(i, m.get_active_material(i))
		parts.append([mesh, _local(m, root)])
	# One mesh, one surface per material: a model authored in hundreds of
	# pieces (the longhall is 352) costs a draw call for every piece, and on
	# Metal those calls, not triangles, were what held the frame.
	var built_frame := Transform3D(Basis.from_scale(Vector3.ONE * k), model.position)  # the builder's metres -> this model (read before the merge frees it)
	var by_mat: Variant = _gather(parts)
	var out := [null]
	var task: Jobs.Ticket = null
	if by_mat != null:
		var cut: float = FLOOR_CUT.get(name, -INF)
		var budget: int = BUDGET.get(KIT[name][0], 0)
		var hlod: Dictionary = (Data.value("towns", "hlod", {}) as Dictionary).duplicate()  # read here: the data's cache is the main thread's
		# The most a low level may stray from the whole (game units): error_px pixels on a screen_px-high screen at the
		# handover (view_tier.near_below), through the lens's 45-degree field (camera_rig.gd).
		hlod["max_error"] = float(hlod.get("error_px", 1.0)) * 2.0 * tan(deg_to_rad(22.5)) * Data.num("camera", "view_tier.near_below", 18.0) / float(hlod.get("screen_px", 1600.0))
		if FileAccess.file_exists(_kept(name)):
			out = ["kept"]  # made in an earlier game: read on the loader's threads, never merged again
			Loader.request(_kept(name))
			if FileAccess.file_exists(_kept(name, "low")):
				Loader.request(_kept(name, "low"))
		else:
			task = Jobs.start("realistic", func():
				out[0] = _lods(by_mat, cut, budget)
				out.append(_low(out[0], hlod)), "merge " + name)
	_pending[name] = {"task": task, "out": out, "root": root, "parts": parts, "k": k, "box": box, "frame": built_frame}
	return true


## A model set up by _begin made ready once its merge is done (waiting for it if not): its parts as the one merged
## mesh, its scene packed into the cache.
## Its kept merge stays a Jobs read, not a ticket (assets.gd): the merged mesh is held by `models` (_model_parts counts
## its own holds); held in the pipeline's store too, each cache would see the other's hold and neither would let it go.
static func _finish(name: String) -> Dictionary:
	var p: Dictionary = _pending[name]
	_pending.erase(name)
	if p["task"] != null:
		(p["task"] as Jobs.Ticket).wait()
	var root: Node3D = p["root"]
	if root == null:
		# Read back from its kept merge alone (_begin): built after all if the file would not load.
		var got := Loader.take(_kept(name)) as ArrayMesh
		if got == null:
			_begin(name, true)
			return _finish(name)
		p["out"] = [got, Loader.take(_kept(name, "low")) if FileAccess.file_exists(_kept(name, "low")) else null]
		root = Node3D.new()
	var parts: Array = p["parts"]
	var k: float = p["k"]
	var box: AABB = p["box"]
	var built_frame: Transform3D = p["frame"]
	var merged: ArrayMesh = null
	var low: ArrayMesh = null
	var made := false  # merged in this game (else read back): kept on disk below
	var plain: Array = [null, null]  # the merge's plain arrays (whole, low): what is kept, never read back
	if p["out"][0] is ArrayMesh:
		merged = p["out"][0]
		low = p["out"][1] as ArrayMesh
	elif p["out"][0] is String:
		merged = Loader.take(_kept(name)) as ArrayMesh
		if FileAccess.file_exists(_kept(name, "low")):
			low = Loader.take(_kept(name, "low")) as ArrayMesh
	else:
		var im: ImporterMesh = p["out"][0]
		merged = im.get_mesh() if im else null  # the mesh handed to the renderer on the main thread
		var low_im: ImporterMesh = p["out"][1] if (p["out"] as Array).size() > 1 else null
		low = low_im.get_mesh() if low_im else null
		made = merged != null
		plain = [im, low_im]
		if merged:
			MeshCpu.keep(merged, im)  # measured from its plain arrays (nav_ground), never read back from the renderer
	if merged:
		if not BUILT.has(name):
			merged.set_meta("path", _path(name))  # its model's file: the one drawer (bulk.gd) draws its impostor far off
		parts = [[merged, Transform3D.IDENTITY, low]]  # [mesh, place, its low mesh past NEAR]
		var whole := Node3D.new()
		whole.name = name
		var mi := MeshInstance3D.new()
		mi.name = "Model"
		mi.mesh = merged
		whole.add_child(mi)
		mi.owner = whole
		root.free()
		root = whole
	if BUILT.has(name) and String(BUILT[name]["builder"]) == "castle":
		# A castle our builder raised carries its spec and its builder's frame (metres -> this model), which the merge
		# above bakes away: castle_life.gd hangs its arms, standards, guards and torches from them (g3: read off the
		# merged mesh, they were gone and the towers' cloth hung cream).
		root.set_meta("castle_spec", BUILT[name]["spec"])
		root.set_meta("castle_frame", built_frame)
	if name.begins_with("meshy_"):
		# Which Meshy piece its meshes are (the merge drops the glb's path): team_colour.gd finds its team mask by it.
		for pt in parts:
			(pt[0] as Mesh).set_meta("meshy_piece", name.substr(6))
			if (pt as Array).size() > 2 and pt[2] != null:
				(pt[2] as Mesh).set_meta("meshy_piece", name.substr(6))  # its low mesh takes the same team mask
		for g in root.find_children("*", "MeshInstance3D", true, false):
			if (g as MeshInstance3D).mesh:
				(g as MeshInstance3D).mesh.set_meta("meshy_piece", name.substr(6))
	if made:
		Kept.keep(merged, _kept(name), plain[0])
		if low:
			Kept.keep(low, _kept(name, "low"), plain[1])
	if merged and not FileAccess.file_exists(_kept_meta(name)):
		Kept.keep_bytes(_kept_meta(name), var_to_bytes([k, box, built_frame]))  # what a launch needs to skip the build
	# Packed only when make() first asks (_scene): PackedScene.pack lists every mesh node's instance uniforms, a wait
	# on the render thread for each part (2026-12-04 fl.log, towns._flush -> parts -> here); towns use parts alone.
	var made_entry := {"root": root, "foot": Vector2(box.size.x, box.size.z) * k, "top": box.size.y * k, "parts": parts}
	models.put(name, made_entry)
	_dims[name] = [made_entry["foot"], made_entry["top"]]
	return made_entry


## A model's merged mesh (or its low mesh, `which`), kept in a file of its own once (kept.gd: the game's baked copy,
## else the player's): towns kept on disk point at it rather than each holding a copy, and a later game reads it back
## instead of merging again.
static func _kept(name: String, which := "whole") -> String:
	return Kept.path("models", "%s_%s" % [name, which])


## Where a kept model's frame is (its scale, bounds and builder's frame: [k, AABB, Transform3D]), beside its merge.
static func _kept_meta(name: String) -> String:
	return Kept.path("models", "%s_meta" % name, "bin")



## Kits whose walls are stone but whose file never says how metallic it is, so
## glTF's default (fully metal) made the castle near black, its tops glaring
## with the sky.


## A building is lit by the sun and the moon, never by itself: some kits come
## out of their exporter with emission on at full white (the thatched cottages
## glowed in daylight colours all night). Their surfaces take a copy without it.
## A stone kit's surfaces also lose the metal its file never meant.
## What stands right in front of the lens (a roof, a wall, a tree's crown)
## dissolves so the view sees past it: Godot's own distance fade, dithered, on
## the material. Distances in game units from the camera.
# At the roof-height floor a roof edge or a tower 1-3 units off the lens fills the view; the
# distances are data (realm/data/camera.json near_fade; docs/TUNING.md).
static var NEAR_GONE: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.buildings.gone", 1.2)
static var NEAR_SOLID: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.buildings.solid", 2.6)
static var TREE_GONE: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.trees.gone", 1.5)
static var TREE_SOLID: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.trees.solid", 3.0)
# A castle's walls are wide and tall: at roof height they would fill the foreground, so they go sooner.
static var CASTLE_GONE: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.castle.gone", 1.2)
static var CASTLE_SOLID: float = preload("res://scripts/camera_rig.gd").fade_knob("near_fade.castle.solid", 2.6)


static func fade_near(mat: BaseMaterial3D, gone := -1.0, solid := -1.0) -> void:
	if mat == null:
		return
	gone = NEAR_GONE if gone < 0.0 else gone
	solid = NEAR_SOLID if solid < 0.0 else solid
	mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
	mat.distance_fade_min_distance = gone
	mat.distance_fade_max_distance = solid


static func _no_glow(root: Node, stone := false, castle := false) -> void:
	var gone := CASTLE_GONE if castle else -1.0
	var solid := CASTLE_SOLID if castle else -1.0
	var lit_of := {}  # one copy per material, so merged surfaces still share it
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		var m: MeshInstance3D = mi
		if m.mesh == null:
			continue
		for i in m.mesh.get_surface_count():
			var mat := m.get_active_material(i) as BaseMaterial3D
			fade_near(mat, gone, solid)  # the shared material: every copy of the model, batched or not
			if mat and (mat.emission_enabled or (stone and mat.metallic > 0.0)):
				if not lit_of.has(mat):
					var lit: BaseMaterial3D = mat.duplicate()
					lit.emission_enabled = false
					if stone:
						lit.metallic = 0.0
						lit.metallic_texture = null
					fade_near(lit, gone, solid)
					lit_of[mat] = lit
				m.set_surface_override_material(i, lit_of[mat])


## A nature-set model's leaves (a town's yard and orchard trees, its hedges and shrubs) marked to turn with the land's
## season, as the woods' do: the one marker, forest.gd leaves (g28 seasons: the towns' oaks stayed summer green in autumn).
static func _leaves(root: Node, path: String) -> void:
	var Forest: GDScript = load("res://scripts/forest.gd")  # at run time: forest.gd preloads this catalogue
	var made := {}  # one copy per material, so merged surfaces still share it
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		var m: MeshInstance3D = mi
		for i in (m.mesh.get_surface_count() if m.mesh else 0):
			var mat := m.get_active_material(i)
			if not Forest.is_leaf(mat):
				continue
			if not made.has(mat):
				made[mat] = Forest.leaves(mat, path, Forest.leaf_kind(path))
			m.set_surface_override_material(i, made[mat])


## The model as [mesh, transform] pairs relative to its foot, for batching.
## The parts' surfaces gathered by material into one mesh, each vertex moved by
## its part's place in the model. Null if a part can't be merged (skinned or
## morphing meshes keep their pieces).
# The most triangles a kind may stand at, near or far: a prop is not a hero. Godot's
# own generated detail levels are the source: the first one under the budget becomes
# the mesh placed (and gets its own lighter levels in turn).
static var BUDGET: Dictionary = Data.value("towns", "kind_tris", {})  # towns.json kind_tris (Mac 2026-11-15, the fps round: a barrel at 33k triangles)


## The parts' surfaces read out by material on the main thread (a mesh's arrays come from the renderer): material ->
## [[arrays, transform], ...]. Null if a part can't be merged.
static func _gather(parts: Array) -> Variant:
	var by_mat := {}  # material -> [arrays list]
	for part in parts:
		var mesh: Mesh = part[0]
		var xf: Transform3D = part[1]
		if mesh.get_blend_shape_count() > 0:
			return null
		for si in mesh.get_surface_count():
			if mesh.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES:
				return null
			var a := mesh.surface_get_arrays(si)
			if a[Mesh.ARRAY_BONES] != null:
				return null
			var mat: Material = mesh.surface_get_material(si)
			if not by_mat.has(mat):
				by_mat[mat] = []
			by_mat[mat].append([a, xf])
	return by_mat


## The gathered surfaces merged into one mesh, one surface per material, each vertex moved by its part's place, with
## Godot's generated detail levels (meshoptimizer): plain arrays only, so it runs on a worker thread; the caller
## hands the result to the renderer (get_mesh) on the main thread.
static func _lods(by_mat: Dictionary, floor_cut: float, budget: int) -> ImporterMesh:
	# Built through the importer's own mesh so the engine can make it lighter
	# versions for distance, as it did for the pieces on import.
	var im := ImporterMesh.new()
	for mat in by_mat:
		var verts := PackedVector3Array()
		var norms := PackedVector3Array()
		var tans := PackedFloat32Array()
		var uvs := PackedVector2Array()
		var uv2s := PackedVector2Array()
		var cols := PackedColorArray()
		var idx := PackedInt32Array()
		var has_tan := true
		var has_uv2 := true
		var has_col := true
		for entry in by_mat[mat]:
			var a: Array = entry[0]
			var xf: Transform3D = entry[1]
			var base := verts.size()
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var n = a[Mesh.ARRAY_NORMAL]
			var t = a[Mesh.ARRAY_TANGENT]
			var u = a[Mesh.ARRAY_TEX_UV]
			var u2 = a[Mesh.ARRAY_TEX_UV2]
			var c = a[Mesh.ARRAY_COLOR]
			var nb := xf.basis.inverse().transposed()
			for i in v.size():
				verts.append(xf * v[i])
				norms.append((nb * n[i]).normalized() if n != null else Vector3.UP)
			if t != null and has_tan:
				for i in v.size():
					var tv: Vector3 = (xf.basis * Vector3(t[i * 4], t[i * 4 + 1], t[i * 4 + 2])).normalized()
					tans.append_array([tv.x, tv.y, tv.z, t[i * 4 + 3]])
			else:
				has_tan = false
			if u != null:
				uvs.append_array(u)
			else:
				uvs.resize(verts.size())
			if u2 != null and has_uv2:
				uv2s.append_array(u2)
			else:
				has_uv2 = false
			if c != null and has_col:
				cols.append_array(c)
			else:
				has_col = false
			var ind = a[Mesh.ARRAY_INDEX]
			if ind == null:
				ind = PackedInt32Array(range(v.size()))
			for i in range(0, ind.size(), 3):
				var y0: float = verts[base + ind[i]].y
				var y1: float = verts[base + ind[i + 1]].y
				var y2: float = verts[base + ind[i + 2]].y
				if maxf(y0, maxf(y1, y2)) < floor_cut:
					continue  # the kit's own ground: ours shows instead
				idx.append_array([base + ind[i], base + ind[i + 1], base + ind[i + 2]])
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = verts
		arr[Mesh.ARRAY_NORMAL] = norms
		if has_tan and tans.size() == verts.size() * 4:
			arr[Mesh.ARRAY_TANGENT] = tans
		arr[Mesh.ARRAY_TEX_UV] = uvs
		if has_uv2 and uv2s.size() == verts.size():
			arr[Mesh.ARRAY_TEX_UV2] = uv2s
		if has_col and cols.size() == verts.size():
			arr[Mesh.ARRAY_COLOR] = cols
		arr[Mesh.ARRAY_INDEX] = idx
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, mat)
	im = _lodded(im)
	if budget > 0:
		im = _within(im, budget)
	return im


## A mesh with Godot's generated detail levels (meshoptimizer), as the renderer will take it: each surface keeps only
## the levels with fewer indices than the one before (the renderer refuses a whole surface whose level is not lighter
## than it: "index_count >= index_array_len", 201 times in Mac's game, and the surface was gone, a tavern's walls with
## it), and a surface the floor cut left empty is dropped. Plain arrays: a worker.
static func _lodded(im: ImporterMesh) -> ImporterMesh:
	im.generate_lods(25.0, 60.0, [])
	var out := ImporterMesh.new()
	for s in im.get_surface_count():
		var arr: Array = im.get_surface_arrays(s)
		var last := (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() if arr[Mesh.ARRAY_INDEX] != null else 0
		if last == 0:
			continue
		var lods := {}
		for l in im.get_surface_lod_count(s):
			var idx := im.get_surface_lod_indices(s, l)
			if idx.size() > 0 and idx.size() < last:
				lods[im.get_surface_lod_size(s, l)] = idx
				last = idx.size()
		out.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], lods, im.get_surface_material(s), im.get_surface_name(s))
	return out


## A merged model's low mesh, drawn past NEAR in place of the whole one (towns.gd _flush: Godot's visibility ranges,
## its built-in HLOD; a batch's own LOD is judged by the whole town's box, so it never got lighter): the lightest of
## Godot's generated levels whose error (get_surface_lod_size: how far, in game units, it strays from the whole) stays
## under hlod.max_error, a pixel at the handover, on every surface. A level picked by its triangle count alone tore
## thin-walled kit buildings into floating planks and slabs at play zoom (the roadside inn, Mac 14 Nov). Null when no
## level is under hlod.worth of the whole's triangles (not worth a second batch). Plain arrays: a worker.
static func _low(im: ImporterMesh, H: Dictionary) -> ImporterMesh:
	if im == null:
		return null
	var full := 0
	var most := 0
	for s in im.get_surface_count():
		full += (im.get_surface_arrays(s)[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		most = maxi(most, im.get_surface_lod_count(s))
	var max_error := float(H.get("max_error", 0.0))
	var pick := -1
	for level in most:
		var fits := true
		for s in im.get_surface_count():
			if level < im.get_surface_lod_count(s) and im.get_surface_lod_size(s, level) > max_error:
				fits = false
		if not fits:
			break
		pick = level
	if pick < 0:
		return null
	var out := ImporterMesh.new()
	var n := 0
	for s in im.get_surface_count():
		var arr: Array = im.get_surface_arrays(s).duplicate()  # its own: the surface's arrays come by reference, and a level
		# written into them was the whole model's own (c27f8136's errors; the whole drew its torn low level)
		if im.get_surface_lod_count(s) > 0:
			arr[Mesh.ARRAY_INDEX] = im.get_surface_lod_indices(s, mini(pick, im.get_surface_lod_count(s) - 1))
		n += (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		out.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, im.get_surface_material(s))
	if n > full * float(H.get("worth", 0.5)):
		return null
	# Its own lighter levels in turn, as _within's: without them the low mesh drew all its triangles at any distance,
	# more than Godot's own levels of the whole model had drawn far out (fps9: 22.3M -> 26.4M at lens 63).
	return _lodded(out)


## The first of Godot's generated detail levels whose triangles fit the budget, as
## a mesh of its own (with its own lighter levels); the mesh as it is if none fits. A surface with fewer levels than
## `level` stands at its own lightest, as _low's (the barrels: their small third surface had a fourth level, the two
## big ones three, and at that fourth level both stood whole, 22.5k triangles against a 1500 budget).
static func _within(im: ImporterMesh, budget: int) -> ImporterMesh:
	var tris := func(level: int) -> int:
		var n := 0
		for s in im.get_surface_count():
			if level < 0 or im.get_surface_lod_count(s) == 0:
				n += (im.get_surface_arrays(s)[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
			else:
				n += im.get_surface_lod_indices(s, mini(level, im.get_surface_lod_count(s) - 1)).size() / 3
		return n
	if tris.call(-1) <= budget:
		return im
	var most := 0
	for s in im.get_surface_count():
		most = maxi(most, im.get_surface_lod_count(s))
	for level in most:
		if tris.call(level) > budget and level < most - 1:
			continue
		var out := ImporterMesh.new()
		for s in im.get_surface_count():
			var arr: Array = im.get_surface_arrays(s).duplicate()  # its own, as _low's
			if im.get_surface_lod_count(s) > 0:
				arr[Mesh.ARRAY_INDEX] = im.get_surface_lod_indices(s, mini(level, im.get_surface_lod_count(s) - 1))
			out.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, im.get_surface_material(s))
		return _lodded(out)
	return im


static func parts(name: String) -> Array:
	var t := _template(name)
	return t["parts"] if t else []


static func _shown(n: Node, top: Node) -> bool:
	var p: Node = n
	while p != null and p != top:
		if p is Node3D and not (p as Node3D).visible:
			return false
		p = p.get_parent()
	return true


static func _local(n: Node, top: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var p: Node = n
	while p != null and p != top:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


static func _own(n: Node, owner: Node) -> void:
	for c in n.get_children():
		c.owner = owner
		_own(c, owner)


static func _bounds(n: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var xf := Transform3D.IDENTITY
		var p: Node = mi
		while p != null and p != n:
			if p is Node3D:
				xf = (p as Node3D).transform * xf
			p = p.get_parent()
		var b: AABB = xf * (mi as MeshInstance3D).get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads (never the pool)
const Jobs := preload("res://scripts/jobs.gd")  # a model's merge on a worker (Jobs.start)
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
