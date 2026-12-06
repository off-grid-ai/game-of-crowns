extends RefCounted
## The one drawer of repeated small things (Mac, 2026-11-14: "draw repeated things in bulk, one owner"; Godot's
## MultiMesh, one draw for many copies). A layer asks Bulk.add(mesh, place, owner) for each copy and gets a handle;
## Bulk.remove(handle) takes one away, Bulk.remove_owner(owner) all of a layer's. Copies of one mesh share one
## MultiMeshInstance3D per CELL of the land (so Godot culls them a cell at a time) and per draw distance (`reach`, game
## units from the lens; past it the cell isn't drawn). Where each copy stands is kept here (a MultiMesh is never read
## back: each read waits on the renderer). Nothing else makes its own MultiMesh for props.

const CELL := 32.0  # game units a side of a cell's batch
const ViewTier := preload("res://scripts/view_tier.gd")
const Fade := preload("res://scripts/fade.gd")
## The most a copy's simpler version may stray from it on screen, in pixels (ground.json bulk.lod_px). Godot picks a
## batch's detail level by the MultiMesh node's own scale, never its copies': a copy set down at the world's scale
## (Units.M, 0.12) was judged eight times its size, so a bush 4 px high 60 units off drew all 400 of its triangles (Mac's
## fps card 2026-11-16: "Bulk (400-tri mesh) 0.9M", everything "full detail"). Each batch's lod_bias carries its
## largest copy's scale, so the level is picked by the size it is drawn at, to this many pixels (vegetation.gd's bush
## patches and the towns' batches stand at about 4).
static var LOD_PX: float = preload("res://scripts/data.gd").num("ground", "bulk.lod_px", 4.0)
static var _lod_k: float = float(ProjectSettings.get_setting("rendering/mesh_lod/lod_change/threshold_pixels", 1.0)) / maxf(LOD_PX, 0.01)

static var _root: Node3D  # the batches' parent, under the scene tree's root
static var _sets := {}  # "mesh id:cell x:cell z:reach" -> {mmi, xfs: Array[Transform3D], handles: Array[int]}
static var _where := {}  # handle -> [set key, index in it, owner]
static var _owned := {}  # owner -> {handle: true}
static var _next := 1


## A copy of `mesh` standing at `place` (world), drawn out to `reach` from the lens (ViewTier.FAR_FROM when not given),
## for `owner` (any key: a layer, a site; a Node owner's copies go when it leaves the tree). Returns its handle.
static func add(mesh: Mesh, place: Transform3D, owner: Variant, reach := -1.0, shadows := false) -> int:
	if mesh == null:
		return 0
	var end := ViewTier.FAR_FROM if reach <= 0.0 else reach
	return _add_one(mesh, place, owner, 0.0, end, shadows)


## The cell a copy drawn out to `end` is batched by: CELL, or a wider one (FAR_CELL) for things drawn far past it (a
## camp's tents and trench, out to 1000). 2026-12-03, Kingsmere: 2445 draw calls a frame with the GPU 6% busy; a batch
## is a draw a surface a pass, and a camp of 32-unit cells drew one a mesh a cell. A 64 cell is a quarter of them. Only
## where the draw distance is FAR_CELL_FROM or more, so the cell's half-diagonal (45) is small beside it and nothing
## goes sooner; short-reach things (hedges, dressing, 30) keep CELL, where a wider box would hide near copies early.
const FAR_CELL := 64.0
const FAR_CELL_FROM := 200.0
static func _cell_size(end: float) -> float:
	return FAR_CELL if end >= FAR_CELL_FROM else CELL


static func _add_one(mesh: Mesh, place: Transform3D, owner: Variant, begin: float, end: float, shadows: bool) -> int:
	var size := _cell_size(end)
	var cell := Vector2i(floori(place.origin.x / size), floori(place.origin.z / size))
	var key := "%d:%d:%d:%d:%d:%d" % [mesh.get_instance_id(), cell.x, cell.y, roundi(begin * 10.0), roundi(end * 10.0), int(shadows)]
	var s: Dictionary = _sets.get(key, {})
	if s.is_empty():
		s = _make(mesh, begin, end, shadows, cell, size)
		(s["mmi"] as Node).set_meta("layer", _layer(owner))  # who it draws for, on the fps card (draw_census.gd)
		_sets[key] = s
	var xfs: Array = s["xfs"]
	var mm: MultiMesh = (s["mmi"] as MultiMeshInstance3D).multimesh
	if xfs.size() == mm.instance_count:
		_grow(s, maxi(8, mm.instance_count * 2))
	var h := _next
	_next += 1
	var i := xfs.size()
	xfs.append(place)
	(s["handles"] as Array).append(h)
	mm.set_instance_transform(i, place)
	mm.visible_instance_count = xfs.size()
	_hold(s, mesh, place)
	_where[h] = [key, i, owner]
	if not _owned.has(owner):
		_owned[owner] = {}
		var gone := remove_owner.bind(owner)
		if owner is Node and not (owner as Node).tree_exiting.is_connected(gone):  # a node owner takes its copies with it when it leaves the tree (once, though its copies may all go and come back)
			(owner as Node).tree_exiting.connect(gone, CONNECT_ONE_SHOT)
	_owned[owner][h] = true
	return h


## A batch's layer as the fps card names it: its first owner's script (vegetation, countryside, roads), else its name.
static func _layer(owner: Variant) -> String:
	if owner is Node:
		var n := owner as Node
		while n:
			if n.get_script() and (n.get_script() as Script).resource_path != "":
				return (n.get_script() as Script).resource_path.get_file().get_basename()
			n = n.get_parent()
		return String((owner as Node).name)
	return str(owner)


## Takes one copy away (the last of its batch moves into its place).
static func remove(handle: int) -> void:
	var w: Array = _where.get(handle, [])
	if w.is_empty():
		return
	_where.erase(handle)
	(_owned.get(w[2], {}) as Dictionary).erase(handle)
	var s: Dictionary = _sets[w[0]]
	var xfs: Array = s["xfs"]
	var hs: Array = s["handles"]
	var i: int = w[1]
	var last := xfs.size() - 1
	var mm: MultiMesh = (s["mmi"] as MultiMeshInstance3D).multimesh
	if i != last:
		xfs[i] = xfs[last]
		hs[i] = hs[last]
		(_where[hs[i]] as Array)[1] = i
		mm.set_instance_transform(i, xfs[i])
	xfs.pop_back()
	hs.pop_back()
	mm.visible_instance_count = xfs.size()
	if xfs.is_empty():
		(s["mmi"] as Node).queue_free()
		_sets.erase(w[0])


## Takes away every copy `owner` added.
static func remove_owner(owner: Variant) -> void:
	for h in (_owned.get(owner, {}) as Dictionary).keys():
		remove(h)
	_owned.erase(owner)


## Moves one copy (a stand-in walking, a cart turning).
static func move(handle: int, place: Transform3D) -> void:
	var w: Array = _where.get(handle, [])
	if w.is_empty():
		return
	var s: Dictionary = _sets[w[0]]
	var xfs: Array = s["xfs"]
	xfs[w[1]] = place
	var mm := (s["mmi"] as MultiMeshInstance3D).multimesh
	mm.set_instance_transform(w[1], place)
	_hold(s, mm.mesh, place)
	# A batch that moves (a march's blots, carts) has its box fitted again to where its copies stand once they have
	# moved about twice each (audit M10: the box only grew along the march, so it was never culled); the refit's walk
	# over the copies is shared out over those moves.
	s["moves"] = int(s.get("moves", 0)) + 1
	if int(s["moves"]) >= maxi(32, xfs.size() * 2):
		s["moves"] = 0
		var mesh_box := mm.mesh.get_aabb()
		var box := AABB()
		for j in xfs.size():
			var x: Transform3D = xfs[j]
			var b: AABB = (x * mesh_box).expand(x.origin)
			box = b if j == 0 else box.merge(b)
		s["box"] = box
		mm.custom_aabb = box


## The batch's box and detail made to hold a copy at `place`: its box only as large as its copies (with the land's
## height under each; the spare copies past visible_instance_count stand at the origin and must not stretch it, or the
## batch is never culled), and its lod_bias its largest copy's scale (LOD_PX; never over 1, Godot's own pick). A box
## the height of every hill (-20 to 40) held the lens in each batch round it, and Godot draws a batch whose box holds
## the lens at full detail; its middle, where the draw distance is measured from, stood 10 units up. Never shrinks: a
## copy taken away leaves it.
static func _hold(s: Dictionary, mesh: Mesh, place: Transform3D) -> void:
	var mmi: MultiMeshInstance3D = s["mmi"]
	var b: AABB = (place * mesh.get_aabb()).expand(place.origin)
	var box: AABB = s["box"] if s.has("box") else b
	if not s.has("box") or not box.encloses(b):
		box = box.merge(b)
		s["box"] = box
		mmi.multimesh.custom_aabb = box
	var k := place.basis.get_scale()
	var big := maxf(absf(k.x), maxf(absf(k.y), absf(k.z)))
	if big > float(s.get("scale", 0.0)):
		s["scale"] = big
		mmi.lod_bias = minf(big * _lod_k, 1.0)  # never finer than Godot's own pick


static func _make(mesh: Mesh, begin: float, end: float, shadows: bool, cell: Vector2i, size := CELL) -> Dictionary:
	if _root == null or not is_instance_valid(_root):
		_root = Node3D.new()
		_root.name = "Bulk"
		(Engine.get_main_loop() as SceneTree).root.add_child(_root)
		preload("res://scripts/perf_tools.gd").live("bulk", _root)  # the load inventory: what its callers set down, each its own line
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = lighter(mesh)
	mm.instance_count = 8
	mm.visible_instance_count = 0
	mm.custom_aabb = AABB(Vector3(cell.x * size, 0.0, cell.y * size), Vector3.ZERO)  # set to its copies' (_hold) as each comes
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	Fade.out(mmi, end)  # fades out at the end of its reach, never pops (fade.gd)
	mmi.visibility_range_begin = begin
	mmi.visibility_range_begin_margin = begin * Fade.SHARE
	mmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_root.add_child(mmi)
	return {"mmi": mmi, "xfs": [], "handles": []}


## A small plant drawn from its own coarser level (ground.json bulk.lighter: a word of its model's path -> the share of
## its triangles kept). Godot picks a batch's detail level by the batch's nearest corner, so every copy in a cell by the
## lens drew all of a wildflower's 999 triangles (Mac's fps at Kingsmere 2026-11-16: flowers 0.5M, bushes 0.5M of
## 1.9M on screen). The level is the mesh's own (meshoptimizer's, made when it was baked: house_builder.gd, kept.gd),
## made the finest of a copy that keeps the coarser ones after it; one per mesh, kept here. Anything else as it is.
## mesh instance id -> its lighter copy, on the one cache (cache.gd): let go when its source mesh is freed, or when no
## batch has drawn it for a while (idle and held by nothing else).
static var _light: RefCounted = preload("res://scripts/cache.gd").make("lighter meshes", 120.0, Callable(), Callable(),
	preload("res://scripts/cache.gd").gone_id)
static var LIGHTER: Dictionary = preload("res://scripts/data.gd").value("ground", "bulk.lighter", {})


## The share of its triangles a plant named by `path` (its model's path, its name) is drawn with: -1 for whole.
static func share(path: String) -> float:
	var keep := -1.0
	for word in LIGHTER:
		if path.contains(String(word)):
			keep = float(LIGHTER[word])
	return keep


## lighter() made from a bake's plain arrays (an ImporterMesh with its detail levels: house_builder.gd _lods_of): the
## same level picked, read from the arrays the maker holds, never the renderer's copy. Plain data only, so it runs on a
## worker and its result is kept in a file (countryside.gd's hedge, kept.gd): nothing picked on the main thread in play.
static func lighter_plain(im: ImporterMesh, path: String) -> ImporterMesh:
	var keep := share(path)
	if im == null or keep <= 0.0 or keep >= 1.0:
		return im
	var out := ImporterMesh.new()
	for s in im.get_surface_count():
		var arrays := im.get_surface_arrays(s)
		var base: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var levels := im.get_surface_lod_count(s)
		var pick := levels - 1  # none that light: its coarsest
		for j in levels:
			if im.get_surface_lod_indices(s, j).size() <= int(base.size() * keep):
				pick = j
				break
		var after := {}
		if not base.is_empty() and pick >= 0:
			arrays[Mesh.ARRAY_INDEX] = im.get_surface_lod_indices(s, pick)
			for j in range(pick + 1, levels):
				after[im.get_surface_lod_size(s, j)] = im.get_surface_lod_indices(s, j)
		out.add_surface(im.get_surface_primitive_type(s), arrays, [], after, im.get_surface_material(s), im.get_surface_name(s))
	return out
static func lighter(mesh: Mesh) -> Mesh:
	if not (mesh is ArrayMesh) or LIGHTER.is_empty():
		return mesh
	var keep := share(String(mesh.get_meta("path", "")) + " " + mesh.resource_path + " " + mesh.resource_name)
	if keep <= 0.0 or keep >= 1.0:
		return mesh
	var id := mesh.get_instance_id()
	var had: Variant = _light.get_or(id)
	if had != null:
		return had
	var am := mesh as ArrayMesh
	var out := ArrayMesh.new()
	for i in am.get_surface_count():
		var arrays := am.surface_get_arrays(i)
		var base: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var d: Dictionary = RenderingServer.mesh_get_surface(am.get_rid(), i)
		var levels: Array = d.get("lods", [])
		var width := 4 if int(d.get("vertex_count", 0)) > 65535 else 2  # Godot's index size: 16 bits under 65,536 vertices
		var pick := levels.size() - 1  # none that light: its coarsest (a wildflower's petals keep their open edges)
		for j in levels.size():
			if _count((levels[j] as Dictionary)["index_data"], width) <= int(base.size() * keep):
				pick = j
				break
		if base.is_empty() or pick < 0:
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)  # no levels at all: as it was
		else:
			arrays[Mesh.ARRAY_INDEX] = _indices((levels[pick] as Dictionary)["index_data"], width)
			var after := {}
			for j in range(pick + 1, levels.size()):
				after[float((levels[j] as Dictionary)["edge_length"])] = _indices((levels[j] as Dictionary)["index_data"], width)
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], after)
		out.surface_set_material(i, am.surface_get_material(i))
	for k in mesh.get_meta_list():
		out.set_meta(k, mesh.get_meta(k))
	_light.put(id, out)
	return out


static func _count(data: PackedByteArray, width: int) -> int:
	return data.size() / width


static func _indices(data: PackedByteArray, width: int) -> PackedInt32Array:
	if width == 4:
		return data.to_int32_array()
	var out := PackedInt32Array()
	out.resize(data.size() / 2)
	for k in out.size():
		out[k] = data.decode_u16(k * 2)
	return out


## Room for more copies: the batch's MultiMesh made larger and refilled from the kept places (never read back).
static func _grow(s: Dictionary, count: int) -> void:
	var mm: MultiMesh = (s["mmi"] as MultiMeshInstance3D).multimesh
	mm.instance_count = count  # resizing clears it
	var xfs: Array = s["xfs"]
	for i in xfs.size():
		mm.set_instance_transform(i, xfs[i])
	mm.visible_instance_count = xfs.size()


## Streamed batches (2026-12-03, the far crowd, vat_crowd.gd): copies that move every frame and carry per-copy colour
## and custom data (a clip, its start, a dye) for a shader that animates them. The caller keeps the whole buffer (12
## transform floats, 4 colour, 4 custom a copy) and sends it once a frame with send(): one call for all of them, never a
## call a copy, never read back. Not cut by cell: its copies walk the whole town, so its box is theirs (send's `box`).
static var _streams := {}  # MultiMeshInstance3D instance id -> owner
static func stream(mesh: Mesh, owner: Variant, shadows := false) -> MultiMeshInstance3D:
	if _root == null or not is_instance_valid(_root):
		_root = Node3D.new()
		_root.name = "Bulk"
		(Engine.get_main_loop() as SceneTree).root.add_child(_root)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = 0
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF  # never interpolate the shader's numbers
	mmi.set_meta("layer", _layer(owner))  # who it draws for, on the fps card (draw_census.gd)
	_root.add_child(mmi)
	_streams[mmi.get_instance_id()] = owner
	return mmi


## A streamed copy's floats in a caller-kept buffer (send's `buf`): its transform (3 rows of 4), colour, custom data.
const STREAM_FLOATS := 20


## Copy `i` of a caller-kept buffer written: its place, its colour and its custom data, as send() hands them on.
static func pack(buf: PackedFloat32Array, i: int, xf: Transform3D, colour: Color, custom: Color) -> void:
	var k := i * STREAM_FLOATS
	var b := xf.basis
	buf[k] = b.x.x
	buf[k + 1] = b.y.x
	buf[k + 2] = b.z.x
	buf[k + 3] = xf.origin.x
	buf[k + 4] = b.x.y
	buf[k + 5] = b.y.y
	buf[k + 6] = b.z.y
	buf[k + 7] = xf.origin.y
	buf[k + 8] = b.x.z
	buf[k + 9] = b.y.z
	buf[k + 10] = b.z.z
	buf[k + 11] = xf.origin.z
	buf[k + 12] = colour.r
	buf[k + 13] = colour.g
	buf[k + 14] = colour.b
	buf[k + 15] = colour.a
	buf[k + 16] = custom.r
	buf[k + 17] = custom.g
	buf[k + 18] = custom.b
	buf[k + 19] = custom.a


## Room for `want` copies in a caller-kept buffer sent by send() (its `cap`): `cap` as it is while they fit, else
## doubled from ROOM_FIRST until they do, never past `most` (0: no ceiling). Grown, never shrunk, so a buffer that
## swells and empties is resized a few times at most; send() then resizes the MultiMesh with it.
const ROOM_FIRST := 64
static func room(cap: int, want: int, most := 0) -> int:
	if want <= cap or (most > 0 and cap >= most):
		return cap
	var r := maxi(ROOM_FIRST, cap)
	while r < want:
		r *= 2
	return mini(r, most) if most > 0 else r


## A streamed batch's copies: `buf` holds room for `cap` (20 floats each), the first `used` drawn, inside `box`.
static func send(mmi: MultiMeshInstance3D, buf: PackedFloat32Array, cap: int, used: int, box: AABB) -> void:
	var mm := mmi.multimesh
	if mm.instance_count != cap:
		mm.instance_count = cap  # resizing clears it: the whole buffer follows
	if cap > 0:
		RenderingServer.multimesh_set_buffer(mm.get_rid(), buf)
	mm.visible_instance_count = used
	mm.custom_aabb = box


static func unstream(mmi: MultiMeshInstance3D) -> void:
	if is_instance_valid(mmi):
		_streams.erase(mmi.get_instance_id())
		mmi.queue_free()


## The test aid for torn frames (perf_tools.torn_check, --torn): every batch whose drawn copies, as the renderer
## holds them, differ from the places kept here, or whose box doesn't hold them. One line each.
static func torn() -> PackedStringArray:
	var out := PackedStringArray()
	for key in _sets:
		var s: Dictionary = _sets[key]
		var mm: MultiMesh = (s["mmi"] as MultiMeshInstance3D).multimesh
		var xfs: Array = s["xfs"]
		var buf := RenderingServer.multimesh_get_buffer(mm.get_rid())
		var box: AABB = mm.custom_aabb.grow(1.0)
		if mm.visible_instance_count != xfs.size() or buf.size() < xfs.size() * 12:
			out.append("%s: %d copies kept, %d drawn, buffer %d floats of %d" % [key, xfs.size(), mm.visible_instance_count, buf.size(), mm.instance_count * 12])
			continue
		for i in xfs.size():
			var t: Transform3D = xfs[i]
			var o := Vector3(buf[i * 12 + 3], buf[i * 12 + 7], buf[i * 12 + 11])
			if not o.is_equal_approx(t.origin) or not box.has_point(t.origin):
				out.append("%s: copy %d of %d drawn at %s, kept at %s, box %s (buffer %d floats, %d copies room)" % [key, i, xfs.size(), str(o), str(t.origin), str(mm.custom_aabb), buf.size(), mm.instance_count])
				break
	return out
