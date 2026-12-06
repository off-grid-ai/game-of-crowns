extends RefCounted
## The army's look (the army layer's Visual LOD, split from army.gd by the integration audit #12): every unit's
## baked soldier (antzGames' VAT plugin, MIT: tools/vat_bake.py's soldier.glb, offsets.exr, normals.png,
## tracks.json, its paint and mask) read once per folder for every host, its painted finish and house colour
## (army_vat.gdshader), the house's arms on shield and tabard, its lighter levels (Godot's own generated LODs over
## the same vertices), and which regiments cast shadows. Numbers in data/army.json (meshes, team, look, emblem,
## lod, shadows.near).

const Data := preload("res://scripts/data.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")  # the baked soldiers' files read ahead and held
const MeshLods := preload("res://scripts/mesh_lods.gd")  # the one way detail levels are made
const Kept := preload("res://scripts/kept.gd")  # what is made once and kept (the baked soldiers' meshes)
const Heraldry := preload("res://scripts/heraldry.gd")
const KNIGHT := "armies/meshy_knight"  # the fallback a regiment wears when its folder is not baked yet (the Meshy knight, docs/art/army)

## asset dir -> {asset, mesh, mat, tracks, index, height, tall, roles}, on the one cache (cache.gd): a soldier let go
## once no regiment draws his mesh or wears his material and no host has asked in 120 s (his mesh reads back from its
## kept file, his textures from SceneCache).
static var _cache: RefCounted = preload("res://scripts/cache.gd").make("army soldiers", 120.0, _soldier_parts)


## What a soldier entry is made of, for the cache's rule: his mesh (held by the entry) and his material (held by the
## entry and by each of the mesh's surfaces).
static func _soldier_parts(e: Dictionary) -> Array:
	var mesh: Mesh = e.get("mesh")
	return [[mesh, 1], [e.get("mat"), 1 + (mesh.get_surface_count() if mesh else 0)]]


## A unit's baked soldier (res://assets/<asset>/: soldier.glb, offsets.exr, normals.png, tracks.json, its paint
## and, for an image-made unit, mask.png), read once per folder: {asset, mesh, mat, tracks, index (clip name ->
## track), height, roles (its clips by role)}. A folder not baked yet falls back to the knight, so a unit row can name its mesh before it lands.
static func soldier(asset: String, row: Dictionary, quiet := false) -> Dictionary:
	if not ResourceLoader.exists("res://assets/%s/soldier.glb" % asset) and asset != KNIGHT:
		push_warning("ARMY %s is not baked yet; its regiments wear the knight" % asset)
		asset = KNIGHT
		row = row_for_mesh(asset, row)
	var had: Variant = _cache.get_or(asset)
	if had is Dictionary:
		return had
	var dir := "res://assets/%s/" % asset
	var mesh := _soldier_mesh(dir, quiet)
	if mesh == null:
		push_error("ARMY no soldier mesh at " + dir)
		return {}
	var tracks := _tracks(dir)
	var index := {}
	for i in tracks.size():
		index[tracks[i].name] = i
	var mat := ShaderMaterial.new()
	mat.shader = load("res://scripts/army_vat.gdshader")
	mat.set_shader_parameter("offset_map", SceneCache.of(dir + "offsets.exr"))
	mat.set_shader_parameter("normal_map", SceneCache.of(dir + "normals.png"))
	mat.set_shader_parameter("albedo_texture", SceneCache.of(dir + String(row.get("albedo", "albedo.png"))))
	var a := Data.num("army", "albedo", 0.85)
	mat.set_shader_parameter("albedo", Color(a, a, a))
	if String(row.get("team", "rects")) == "mask" and ResourceLoader.exists(dir + "mask.png"):
		mat.set_shader_parameter("team_by_mask", true)
		mat.set_shader_parameter("team_mask", SceneCache.of(dir + "mask.png"))
		var edge: Array = Data.value("army", "team.mask_edge", [0.15, 0.4])
		mat.set_shader_parameter("team_mask_edge", Vector2(float(edge[0]), float(edge[1])))
	else:
		var rects: Array = Data.value("army", "team.rects", [])
		var mix := Vector4.ONE
		for k in mini(rects.size(), 4):
			var q: Array = rects[k]
			mat.set_shader_parameter("team_rect_" + "abcd"[k], Vector4(float(q[0]), float(q[1]), float(q[2]), float(q[3])))
			mix[k] = float(q[4]) if q.size() > 4 else 1.0  # how much of the cell takes the colour
		mat.set_shader_parameter("team_mix", mix)
	mat.set_shader_parameter("team_shade", Data.num("army", "team.shade", 1.1))
	_finish(mat, row, mesh)
	# Where this soldier wears the arms (his rest pose; tools/emblem_probe.gd measures it): up to two places.
	var places: Array = row.get("emblem", [])
	for k in mini(places.size(), 2):
		var b: Dictionary = places[k]
		var v3 := func(key: String, fb: Array) -> Vector3:
			var q: Array = b.get(key, fb)
			return Vector3(float(q[0]), float(q[1]), float(q[2]))
		var at: Vector3 = v3.call("center", [0, -99, 0])
		var sz: Vector3 = v3.call("size", [0, 0, 0])
		mat.set_shader_parameter("emblem_%s_center" % "ab"[k], Vector4(at.x, at.y, at.z, 1.0 if b.get("round", false) else 0.0))
		mat.set_shader_parameter("emblem_%s_size" % "ab"[k], Vector4(sz.x, sz.y, sz.z, float(b.get("facingMin", 0.3))))
		mat.set_shader_parameter("emblem_%s_facing" % "ab"[k], v3.call("facing", [0, 0, 1]))
		mat.set_shader_parameter("emblem_%s_up" % "ab"[k], v3.call("up", [0, 1, 0]))
	for i in mesh.get_surface_count():
		mesh.surface_set_material(i, mat)
	# A body's own height: the model's, or meshes.<dir>.body where a carried prop stands above the man (the pikeman's
	# upright pike made the model 3.9 tall to his 1.6, and drew every pikeman at 40% size: group render g5, host5.jpg).
	var entry := {"asset": asset, "mesh": mesh, "mat": mat, "tracks": tracks, "index": index, "height": maxf(float(row.get("body", mesh.get_aabb().size.y)), 0.01), "tall": float(row.get("tall", Data.num("army", "man", 0.22))),
		"roles": row.get("tracks", {})}
	_cache.put(asset, entry)
	return entry


## The files a unit row's soldier is made from (soldier, as it falls back to the knight when its folder is not baked):
## his mesh, his vertex offsets and normals, his paint and, worn by mask, his team mask (P12: a host's ticket names
## its own units' files, never every baked soldier).
static func uses(asset: String, row: Dictionary) -> PackedStringArray:
	if not ResourceLoader.exists("res://assets/%s/soldier.glb" % asset) and asset != KNIGHT:
		asset = KNIGHT
		row = row_for_mesh(asset, row)
	var dir := "res://assets/%s/" % asset
	var out := PackedStringArray([dir + "soldier.glb", dir + "offsets.exr", dir + "normals.png", dir + String(row.get("albedo", "albedo.png"))])
	if String(row.get("team", "rects")) == "mask" and ResourceLoader.exists(dir + "mask.png"):
		out.append(dir + "mask.png")
	return out


## A unit row put on another mesh: that mesh's paint, colour and clips, the unit's role and numbers kept.
static func row_for_mesh(asset: String, row: Dictionary) -> Dictionary:
	var out := row.duplicate(true)
	var mesh: Dictionary = (Data.value("army", "meshes", {}) as Dictionary).get(asset, {})
	for k in mesh:
		out[k] = mesh[k]
	return out


## The baked soldier as one plain mesh: the import's arrays laid into a fresh ArrayMesh, uncompressed, without
## the importer's shadow mesh. The VAT shader reads each vertex's frame by its UV2 column, so the vertices must
## stay the ones baked (the plugin's import guide: compression off). Its lighter levels (lod.on) are Godot's own
## (ImporterMesh.generate_lods, meshoptimizer): a level is only a shorter index list over the same vertices, so
## every vertex keeps its column; they are kept only when the vertices came back untouched, and Godot picks the
## level per regiment by its size on screen (lod.bias), one draw per regiment as before.
## Made once and kept (kept.gd, folder troops: the game's baked copy, made by bake(), else the player's): the same
## soldier.glb gives the same mesh every launch, so its arrays and levels are read back, never welded and simplified
## again. Its file is named by the import's own shape (its box, each surface's vertex and index counts) and the level
## numbers (lod.least, lod.mergeAngle), so a soldier baked again by tools/vat_bake.py is made afresh.
static func _soldier_mesh(dir: String, quiet: bool) -> ArrayMesh:
	var scene := SceneCache.of(dir + "soldier.glb") as PackedScene
	if scene == null:
		return null
	var root := scene.instantiate()
	var mi := root.find_children("*", "MeshInstance3D", true, false)
	if mi.is_empty():
		root.free()
		return null
	var src: Mesh = (mi[0] as MeshInstance3D).mesh
	root.free()
	var lod := bool(Data.value("army", "lod.on", true)) and not OS.get_cmdline_user_args().has("--army-lod=off")
	var shape: Array = [src.get_aabb(), lod, Data.num("army", "lod.least", 400.0), Data.num("army", "lod.mergeAngle", 25.0)]
	for i in src.get_surface_count():
		shape.append([(src as ArrayMesh).surface_get_array_len(i), (src as ArrayMesh).surface_get_array_index_len(i)] if src is ArrayMesh else i)
	var kept := Kept.path("troops", "%s_%s" % [dir.trim_prefix("res://assets/").trim_suffix("/").replace("/", "~"), str(shape).md5_text().substr(0, 12)])
	if Kept.has(kept):
		var was := load(kept) as ArrayMesh
		if was and was.get_surface_count() > 0:
			return was
	if preload("res://scripts/world_store.gd").missing("troops", kept.get_file()):  # the bake's copy is missing: nothing merged in play
		return null
	var mesh := ArrayMesh.new()
	var plain := ImporterMesh.new()  # the same surfaces as plain arrays: what the kept file is written from (kept_mesh.gd)
	var tris: Array = []
	for i in src.get_surface_count():
		var arrays := src.surface_get_arrays(i)
		if arrays[Mesh.ARRAY_TEX_UV2] == null or arrays[Mesh.ARRAY_TEX_UV] == null:
			push_error("ARMY the soldier's mesh has lost its UVs (the VAT column or the palette)")
			return null
		arrays[Mesh.ARRAY_TANGENT] = null  # the shader rebuilds its own frame from the baked normals
		var lods := _lods(arrays) if lod else {}
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], lods)
		plain.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays, [], lods)
		var n: Array = [(arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3 if arrays[Mesh.ARRAY_INDEX] != null else (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3]
		for k in lods:
			n.append((lods[k] as PackedInt32Array).size() / 3)
		tris.append(n)
	if not quiet:
		print("ARMY %s triangles by level %s" % [dir.get_base_dir().get_file(), str(tris)])
	Kept.keep(mesh, kept, plain)  # before its material goes on (soldier()): the file holds the arrays alone
	return mesh


## Every unit's baked soldier made and kept into the game (tools/bake.gd, Kept.baking on): army.json units' meshes
## and every mesh row, each folder once. The number made.
static func bake() -> int:
	var dirs := {}
	for row in (Data.value("army", "units", {}) as Dictionary).values():
		dirs[String((row as Dictionary).get("asset", KNIGHT))] = true
	for asset in (Data.value("army", "meshes", {}) as Dictionary).keys():
		dirs[String(asset)] = true
	var made := 0
	for asset in dirs:
		if ResourceLoader.exists("res://assets/%s/soldier.glb" % asset) and _soldier_mesh("res://assets/%s/" % asset, true) != null:
			made += 1
	return made


## A surface's lighter levels ({screen size: indices}, mesh_lods.gd: welded at its seams, so every vertex keeps its
## motion column), down to lod.least triangles.
static func _lods(arrays: Array) -> Dictionary:
	var least := int(Data.num("army", "lod.least", 400.0))
	var out := {}
	var all := MeshLods.levels(arrays, Data.num("army", "lod.mergeAngle", 25.0))
	for k in all:
		if (all[k] as PackedInt32Array).size() / 3 < least:
			break
		out[k] = all[k]
	return out


## The baked clips (tracks.json, written by tools/vat_bake.py) as the plugin's tracks.
static func _tracks(dir: String) -> Array[VATAnimationTrack]:
	var out: Array[VATAnimationTrack] = []
	var f := FileAccess.open(dir + "tracks.json", FileAccess.READ)
	for t in JSON.parse_string(f.get_as_text()) if f else []:
		var v := VATAnimationTrack.new()
		v.name = String(t["name"])
		v.startFrame = int(t["startFrame"])
		v.endFrame = int(t["endFrame"])
		v.isLooping = bool(t["isLooping"])
		v.isBlended = bool(t.get("isBlended", true))
		v.framerate = int(t.get("framerate", 24))
		out.append(v)
	return out


## The painted finish on a soldier's material (army_vat.gdshader's look; data/army.json look, meshes.<dir>.trim):
## steel that reads as steel, the cloth's trim band, grounded feet, each man a little off his fellows. Every
## soldier wears it.
static func _finish(mat: ShaderMaterial, row: Dictionary, mesh: Mesh) -> void:
	# The man's own height (meshes.<dir>.body where a carried prop stands above him, the pikeman's upright pike), so
	# the cloth band, trim and feet are measured on him, not on his pike (g37 muster).
	mat.set_shader_parameter("mesh_height", maxf(float(row.get("body", mesh.get_aabb().size.y)), 0.01))
	for pair in [["steel_sat", "steelSat", 0.14], ["steel_metal", "steelMetal", 0.65], ["steel_rough", "steelRough", 0.38], ["steel_lift", "steelLift", 1.12],
			["steel_glow", "steelGlow", 0.05], ["rim", "rim", 0.35], ["rim_tint", "rimTint", 0.6], ["foot_dark", "footDark", 0.55], ["foot_height", "footHeight", 0.14],
			["trim_dark", "trimDark", 0.62], ["vary_value", "varyValue", 0.08], ["vary_tint", "varyTint", 0.06]]:
		mat.set_shader_parameter(pair[0], Data.num("army", "look." + String(pair[1]), float(pair[2])))
	var bands: Array = row.get("trim", [])
	for k in mini(bands.size(), 2):
		mat.set_shader_parameter("trim_" + "ab"[k], Vector2(float(bands[k][0]), float(bands[k][1])))


## A regiment wears its house's arms on the shield's face and the tabard's front (army_vat.gdshader's
## emblem; data/army.json emblem and meshes.<dir>.emblem): the top of the house's banner, the picture its
## standard flies (heraldry.gd). A house with no banner drawn, or a mesh with no places for them, wears its
## colour alone.
static func wear_arms(mat: ShaderMaterial, house: Dictionary) -> void:
	var arms := Heraldry.arms(house)
	if not bool(Data.value("army", "emblem.on", true)) or arms == null:
		mat.set_shader_parameter("emblem_on", false)
		return
	var rect: Array = Data.value("army", "emblem.rect", [0.0, 0.06, 1.0, 0.56])
	mat.set_shader_parameter("emblem_texture", arms)
	mat.set_shader_parameter("emblem_rect", Vector4(float(rect[0]), float(rect[1]), float(rect[2]), float(rect[3])))
	mat.set_shader_parameter("emblem_light", Data.num("army", "emblem.light", 0.9))
	mat.set_shader_parameter("emblem_on", true)


## Only the regiments near the lens cast shadows (shadows.near, units from the camera; every cascade draws its
## casters again, so 6,000 men cast into each was most of the frame's triangles); further off the ground mark
## and the men's own shading carry them. shadows.near 0 keeps every regiment casting.
## Looked at twice a second (cast_near's caller keeps the time).
static func cast_near(rows: Array, cam: Camera3D) -> void:
	var near := Data.num("army", "shadows.near", 18.0)
	if cam == null:
		return
	for r in rows:
		var far := near > 0.0 and (r["node"] as Node3D).global_position.distance_to(cam.global_position) > near
		r["vat"].casts(not far)  # its own draw's, or its rows' in its side's draw (Slice)


# --- One draw a battle side and kit (ISSUES B9) ----------------------------------------------------------------------
# A field battle's troops are many and small (a few men each: field_host.gd), and each was a VAT draw of its own: a
# draw, and its shadow passes, a troop. Every troop of a side wearing one kit is drawn by that side's Batch, one
# VATMultiMeshInstance3D in world space; a troop holds its rows of it (Slice) and makes the same calls of them as a
# realm host's regiment makes of its own draw. What was each regiment's material is each troop's row of the batch's
# dye (army_vat.gdshader by_troop): its house colour, its undyed cloth and band, its arms (a layer of the side's arms
# array), whether it is drawn and whether it casts. Each man's own variation keeps his index in his troop.

## A battle side's draw of one kit: its troops' rows (Slice), their places kept here (a MultiMesh is never read back),
## the rows sent again whole when it grows (Bulk.room, Bulk.pack, Bulk.send).
class Batch extends RefCounted:
	const Bulk := preload("res://scripts/bulk.gd")
	const Heraldry := preload("res://scripts/heraldry.gd")
	const Data := preload("res://scripts/data.gd")
	const VAT := preload("res://addons/godot_vat/vat_multi_mesh_instance_3d.gd")
	const DYE_TEXELS := 3  # a troop's dye row: colour (a: drawn), undyed (a: casts), band (x, y), arms layer, arms worn
	var vat: VATMultiMeshInstance3D
	var mat: ShaderMaterial
	var cap := 0  # rows of men the MultiMesh holds
	var used := 0  # rows given out
	var xfs: Array[Transform3D] = []  # every man's place (world) as written
	var mesh_box := AABB()
	var box := AABB()
	var boxed := false
	var dye: Image
	var dye_tex: ImageTexture
	var troops := 0
	var arms: Array[Image] = []  # the side's houses' worn arms, a layer each
	var layer := {}  # house slug -> its layer

	## The batch of `kit` (army_visual.gd soldier) drawn for `holder` (a battle side), a child of it in world space.
	func _init(holder: Node3D, kit: Dictionary) -> void:
		mat = (kit["mat"] as ShaderMaterial).duplicate() as ShaderMaterial
		mat.set_shader_parameter("by_troop", true)
		var rect: Array = Data.value("army", "emblem.rect", [0.0, 0.06, 1.0, 0.56])
		mat.set_shader_parameter("emblem_rect", Vector4(float(rect[0]), float(rect[1]), float(rect[2]), float(rect[3])))
		mat.set_shader_parameter("emblem_light", Data.num("army", "emblem.light", 0.9))
		vat = VAT.new()
		vat.exported_mesh = kit["mesh"]
		vat.material_override = mat
		vat.instance_count = 0
		vat.rand_anim_offset = true
		vat.vat_animation_tracks = kit["tracks"]
		vat.lod_bias = Data.num("army", "lod.bias", 1.0)
		vat.top_level = true
		vat.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		vat.set_meta("layer", "army_troops")  # who it draws for, on the fps card (draw_census.gd)
		holder.add_child(vat)
		vat.global_transform = Transform3D.IDENTITY
		mesh_box = (kit["mesh"] as Mesh).get_aabb()

	func live() -> bool:
		return is_instance_valid(vat)

	## A troop of `count` men wearing `worn` (its house's colour), `house`'s arms and `dress` (army.json units.<kind>.cloth:
	## its band and undyed cloth) on `node`: its rows.
	func slice(node: Node3D, count: int, worn: Color, house: Dictionary, dress: Dictionary) -> RefCounted:
		var base := used
		used += count
		var room := Bulk.room(cap, used)
		if room != cap:
			_grow(room)
		var row := troops
		troops += 1
		_dye_room()
		var band: Array = dress.get("band", [-1.0, 9.0])
		var undyed := Data.colour(dress.get("undyed"), Color(0.52, 0.45, 0.35)) if not dress.is_empty() else Color(0.52, 0.45, 0.35, 1.0)
		var at := _arms(house)
		# As the regiment's own material had them: its colours as the renderer takes a source colour (to linear).
		dye.set_pixel(0, row, Color(worn.srgb_to_linear(), 1.0))
		dye.set_pixel(1, row, Color(undyed.srgb_to_linear(), 1.0))
		dye.set_pixel(2, row, Color(float(band[0]), float(band[1]), float(maxi(at, 0)), 1.0 if at >= 0 else 0.0))
		dye_tex.update(dye)
		for s in count:
			vat.mark(base + s, float(row), float(s))  # his troop's dye row and his index in it (r, g stay his clip's)
		vat.multimesh.visible_instance_count = used
		return Slice.new(self, node, base, count, row)

	## Room for `room` men: the MultiMesh made that large and every man written again (resizing clears it).
	func _grow(room: int) -> void:
		var had := cap
		cap = room
		xfs.resize(cap)
		var zero := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
		for i in range(had, cap):
			xfs[i] = zero  # a row not given out yet draws nothing
		var buf := PackedFloat32Array()
		buf.resize(cap * Bulk.STREAM_FLOATS)
		for i in cap:
			Bulk.pack(buf, i, xfs[i], vat.color_of(i), vat.custom_of(i))
		vat.instance_count = cap
		Bulk.send(vat, buf, cap, used, box)

	## Room for one more troop's dye row (its texture as large as the rows it holds, Bulk.room's rule).
	func _dye_room() -> void:
		var rows := Bulk.room(dye.get_height() if dye else 0, troops)
		if dye != null and rows == dye.get_height():
			return
		var was := dye
		dye = Image.create_empty(DYE_TEXELS, rows, false, Image.FORMAT_RGBAF)
		if was != null:
			dye.blit_rect(was, Rect2i(0, 0, DYE_TEXELS, was.get_height()), Vector2i.ZERO)
		dye_tex = ImageTexture.create_from_image(dye)
		mat.set_shader_parameter("troop_dye", dye_tex)

	## The layer `house`'s worn arms take in the side's arms array (made again with a new house), -1 for none.
	func _arms(house: Dictionary) -> int:
		if house.is_empty() or not bool(Data.value("army", "emblem.on", true)):
			return -1
		var key := Heraldry.slug(house)
		if layer.has(key):
			return int(layer[key])
		var im := Heraldry.worn_image(key)
		if im == null:
			layer[key] = -1
			return -1
		if not arms.is_empty() and (im.get_size() != arms[0].get_size() or im.get_format() != arms[0].get_format()):
			im.clear_mipmaps()
			im.convert(arms[0].get_format())
			im.resize(arms[0].get_width(), arms[0].get_height())
			im.generate_mipmaps()
		layer[key] = arms.size()
		arms.append(im)
		var tex := Texture2DArray.new()
		tex.create_from_images(arms)
		mat.set_shader_parameter("troop_arms", tex)
		return int(layer[key])

	## Man `i` placed at `xf` (world); the batch's box grown to hold him.
	func place(i: int, xf: Transform3D) -> void:
		if not live():
			return
		xfs[i] = xf
		vat.multimesh.set_instance_transform(i, xf)
		if boxed and box.has_point(xf.origin):
			return
		var b := (xf * mesh_box).expand(xf.origin)
		box = box.merge(b) if boxed else b
		boxed = true
		vat.multimesh.custom_aabb = box

	## A troop's dye row's flag `texel` (0 drawn, 1 casts) set.
	func flag(row: int, texel: int, on: bool) -> void:
		var c := dye.get_pixel(texel, row)
		if (c.a > 0.5) == on:
			return
		c.a = 1.0 if on else 0.0
		dye.set_pixel(texel, row, c)
		dye_tex.update(dye)


## A troop's rows of its side's draw (Batch): the calls a regiment makes of its own VAT draw
## (vat_multi_mesh_instance_3d.gd count, set_place, place_of, custom_of, shown, casts, its clip and fade calls), for
## its men `base`.. of the batch. A man's place is kept in his troop's space and written in the world's; when the
## troop's node has moved, all its men are written again (keep_up).
class Slice extends RefCounted:
	var batch: Batch
	var node: Node3D
	var base := 0
	var size := 0
	var row := 0
	var local: Array[Transform3D] = []  # each man's place in the troop, as last set
	var _xf := Transform3D.IDENTITY  # the troop's node as its men were written

	func _init(b: Batch, n: Node3D, first: int, count: int, dye_row: int) -> void:
		batch = b
		node = n
		base = first
		size = count
		row = dye_row
		local.resize(count)
		local.fill(Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO))  # unplaced: nothing drawn, as a new MultiMesh's
		if node.is_inside_tree():
			_xf = node.global_transform

	func count() -> int:
		return size

	func set_place(s: int, xf: Transform3D) -> void:
		local[s] = xf
		batch.place(base + s, _xf * xf)

	func place_of(s: int) -> Transform3D:
		return local[s]

	func custom_of(s: int) -> Color:
		return batch.vat.custom_of(base + s) if batch.live() else Color(0, 0, 0, 0)

	func shown(on: bool) -> void:
		if batch.live():
			batch.flag(row, 0, on)

	func casts(on: bool) -> void:
		if batch.live():
			batch.flag(row, 1, on)

	func update_instance_track(s: int, track: int) -> void:
		if batch.live():
			batch.vat.update_instance_track(base + s, track)

	func update_instance_animation_offset(s: int, offset: float) -> void:
		if batch.live():
			batch.vat.update_instance_animation_offset(base + s, offset)

	func update_instance_alpha(s: int, alpha: float) -> void:
		if batch.live():
			batch.vat.update_instance_alpha(base + s, alpha)

	func fade_out_instance(s: int, time := 1.0, delay := 0.0) -> void:
		if batch.live():
			batch.vat.fade_out_instance(base + s, time, delay)

	## Its men written again where its node has moved since they were (each in the world: the batch is the side's).
	func keep_up() -> void:
		if not node.is_inside_tree() or not batch.live():
			return
		var xf := node.global_transform
		if xf == _xf:
			return
		_xf = xf
		for s in size:
			batch.place(base + s, xf * local[s])
