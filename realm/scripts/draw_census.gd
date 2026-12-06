extends RefCounted
## What the frame draws, counted (Mac 2026-11-15, the fps round: "most of it isn't even seen"): every drawn mesh in its
## draw range and in the camera's frustum, its full triangles (before Godot's simpler versions) times its copies,
## summed by the part of the realm that made it. The one count: the frame-rate card (fps_meter.gd) shows it, the shot
## harness's budget check (--budget) holds the realm to it. A mesh's count is read from its index lengths, never the GPU.

## Triangles in view by part: {"by": part -> triangles, "all": the sum, "wide": batches too wide to be culled (a box
## over WIDE units with over WIDE_TRIS triangles: drawn whole whenever any corner is in view)}.
const WIDE := 70.0  # world units: wider than about two bulk.gd cells
const WIDE_TRIS := 50000
static func by_part(cam: Camera3D, main: Node) -> Dictionary:
	if cam == null or main == null:
		return {}
	var planes := cam.get_frustum()
	var by := {}
	var calls := {}  # part -> draw calls (a mesh's surfaces, once per instance node; a batch is one call a surface)
	var all := 0
	var wide: Array = []
	var drawn: Array = main.find_children("*", "GeometryInstance3D", true, false)
	var bulk := main.get_tree().root.get_node_or_null("Bulk")  # bulk.gd's batches stand under the tree's root
	if bulk:
		drawn.append_array(bulk.get_children())
	for g: GeometryInstance3D in drawn:
		if not g.is_visible_in_tree():
			continue
		var mesh: Mesh = null
		var count := 1
		if g is MultiMeshInstance3D:
			var mm := (g as MultiMeshInstance3D).multimesh
			if mm == null:
				continue
			mesh = mm.mesh
			count = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
		elif g is MeshInstance3D:
			mesh = (g as MeshInstance3D).mesh
		if mesh == null or count == 0:
			continue
		var box: AABB = g.global_transform * g.get_aabb()
		var d := cam.global_position.distance_to(box.get_center())
		if d < g.visibility_range_begin or (g.visibility_range_end > 0.0 and d > g.visibility_range_end):
			continue
		var inside := true
		for pl in planes:
			if pl.distance_to(box.get_support(-pl.normal)) > 0.0:
				inside = false
				break
		if not inside:
			continue
		var t := _tris_of(mesh) * count
		all += t
		var k := _part(g, main)
		by[k] = int(by.get(k, 0)) + t
		var kc := _where(g, main) if g is MeshInstance3D else k  # single meshes summed by who made them: many small draws show as one dear part
		calls[kc] = int(calls.get(kc, 0)) + maxi(1, mesh.get_surface_count())
		if t > WIDE_TRIS and maxf(box.size.x, box.size.z) > WIDE:
			wide.append("%s %.0f units %.1fM" % [k, maxf(box.size.x, box.size.z), t / 1000000.0])
	return {"by": by, "all": all, "wide": wide, "calls": calls}


## Draw calls summed into the realm's big parts (data/census.json groups: troops, vegetation, land, towns, sky_fx, in
## that order of claim; "other" for a key no group names), for the perf gate's DRAWS lines and the budget check
## (build 16). Pure: runs on the census worker. Returns {group -> calls, "other_keys": {key -> calls}}.
static var _groups: Array = []
static func groups(calls: Dictionary) -> Dictionary:
	if _groups.is_empty():
		_groups = preload("res://scripts/data.gd").value("census", "groups", [])
	var out := {}
	for g: Array in _groups:
		out[g[0]] = 0
	out["other"] = 0
	out["other_keys"] = {}
	for k: String in calls:
		var into := "other"
		for g: Array in _groups:
			for p: String in g[1]:
				if k.begins_with(p):
					into = g[0]
					break
			if into != "other":
				break
		out[into] = int(out[into]) + int(calls[k])
		if into == "other":
			out["other_keys"][k] = int(calls[k])
	return out


## The census as one line, the dearest eight parts (the frame-rate card; the shot harness's budget check).
static func line(cam: Camera3D, main: Node) -> String:
	return line_of(by_part(cam, main))


## A census (by_part's, or a Walk's counted on a worker) as the card's line.
static func line_of(c: Dictionary) -> String:
	if c.is_empty():
		return ""
	var by: Dictionary = c["by"]
	var keys := by.keys()
	keys.sort_custom(func(a, b): return by[a] > by[b])
	var out := PackedStringArray()
	for k in keys.slice(0, 8):
		out.append("%s %.1fM" % [k, by[k] / 1000000.0])
	# Draw calls by part, the dearest eight (Metal pays per call on the CPU: 1,200 calls is the frame at Kingsmere).
	var calls: Dictionary = c["calls"]
	var ck := calls.keys()
	ck.sort_custom(func(a, b): return calls[a] > calls[b])
	var co := PackedStringArray()
	var sum := 0
	for k in ck:
		sum += int(calls[k])
	for k in ck.slice(0, 8):
		co.append("%s %d" % [k, calls[k]])
	return "triangles: " + ", ".join(out) + "  (of %.1fM, full detail) | calls: " % (int(c["all"]) / 1000000.0) + ", ".join(co) + "  (of %d, no shadows)" % sum


## The census for the frame-rate card, walked a slice a frame on the frame's budget (ViewTier.spend_ok) and counted on
## a worker (Jobs): the whole tree walked and every box tested on one frame was 150-340 ms every two seconds in
## Kingsmere (Mac's screen, 2026-12-04). The main thread only reads each drawn thing's box, range, triangles and part
## (step); count() is pure and runs on a worker. A hidden branch is never walked into.
class Walk extends RefCounted:
	const Census := preload("res://scripts/draw_census.gd")
	static var _parts := {}  # a drawn thing's instance id -> its part (Census._part), named once
	# A batch with no box of its own (batch.gd, e.g. the woods' and wild plants' chunks, realm_chunks.gd batch): its
	# copies' box, worked out on the census worker from the batch's own list of places (batch.gd xfs, which it publishes
	# for whoever needs them) the first time it is seen, and kept. Its mesh's box at the batch's origin was a tree's
	# size where the chunk's corner stands, so the whole cover read as out of range: 0 vegetation calls (build 16 gate).
	static var _boxed := {}  # main thread: batch instance id -> its copies' count when handed to the worker
	static var _boxes := {}  # census worker: batch instance id -> its copies' box, in the batch's frame
	static var _forget := false  # set on the main thread when _boxed is cleared, so the worker clears _boxes too
	var stack: Array = []
	var rows: Array = []  # [world box, range begin, range end, triangles, part, calls key, surfaces, batch copies]
	var main: Node

	func _init(m: Node) -> void:
		main = m
		if _parts.size() > 50000:
			_parts.clear()  # things long freed: named afresh
			_boxed.clear()
			_forget = true
		stack = [m]
		var bulk := m.get_tree().root.get_node_or_null("Bulk")  # bulk.gd's batches stand under the tree's root
		if bulk:
			stack.append(bulk)

	## Walks on while the frame's pot lasts; true once every branch is read.
	func step() -> bool:
		while not stack.is_empty() and preload("res://scripts/view_tier.gd").spend_ok(&"census"):
			for i in 64:
				if stack.is_empty():
					break
				# Read untyped first: a node freed since it was stacked errors on a typed read before any check can run.
				var held: Variant = stack.pop_back()
				if not is_instance_valid(held):
					continue
				var n: Node = held
				if n is Node3D and not (n as Node3D).visible:
					continue
				if n is GeometryInstance3D:
					_read(n as GeometryInstance3D)
				stack.append_array(n.get_children())
		return stack.is_empty()

	func _read(g: GeometryInstance3D) -> void:
		var mesh: Mesh = null
		var count := 1
		if g is MultiMeshInstance3D:
			var mm := (g as MultiMeshInstance3D).multimesh
			if mm == null:
				return
			mesh = mm.mesh
			count = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
		elif g is MeshInstance3D:
			mesh = (g as MeshInstance3D).mesh
		if mesh == null or count == 0:
			return
		var k: String = _parts.get(g.get_instance_id(), "")
		if k == "":
			k = Census._part(g, main)
			_parts[g.get_instance_id()] = k
		# A batch's box from its own custom box, else its copies' (batch.gd: boxed on the worker, _boxes), else its
		# mesh's: MultiMeshInstance3D.get_aabb asks the render thread.
		var box: AABB = g.get_aabb() if not g is MultiMeshInstance3D else ((g as MultiMeshInstance3D).multimesh.custom_aabb if (g as MultiMeshInstance3D).multimesh.custom_aabb.has_volume() else mesh.get_aabb())
		var copies: Array = []  # [batch id, its transform, its places (a copy, or null: boxed already), its mesh's box]
		if g is MultiMeshInstance3D and not (g as MultiMeshInstance3D).multimesh.custom_aabb.has_volume() and "xfs" in g:
			var xfs: Array = g.get("xfs")
			var id := g.get_instance_id()
			var known := int(_boxed.get(id, -1)) == xfs.size()
			_boxed[id] = xfs.size()
			copies = [id, g.global_transform, null if known else xfs.duplicate(), mesh.get_aabb()]  # one copy of the list, once
		rows.append([g.global_transform * box, g.visibility_range_begin, g.visibility_range_end, Census._tris_of(mesh) * count,
			k, Census._where(g, main) if g is MeshInstance3D else k, maxi(1, mesh.get_surface_count()), copies])

	## The rows against the lens (its planes and place, read on the main thread when the walk ended): by_part's census.
	static func count(rows: Array, planes: Array, eye: Vector3) -> Dictionary:
		var by := {}
		var calls := {}
		var all := 0
		var wide: Array = []
		if _forget:
			_forget = false
			_boxes.clear()
		for r: Array in rows:
			var box: AABB = r[0] if (r[7] as Array).is_empty() else _copies_box(r[7], r[0])
			var d := eye.distance_to(box.get_center())
			if d < float(r[1]) or (float(r[2]) > 0.0 and d > float(r[2])):
				continue
			var inside := true
			for pl: Plane in planes:
				if pl.distance_to(box.get_support(-pl.normal)) > 0.0:
					inside = false
					break
			if not inside:
				continue
			var t: int = r[3]
			all += t
			by[r[4]] = int(by.get(r[4], 0)) + t
			calls[r[5]] = int(calls.get(r[5], 0)) + int(r[6])
			if t > Census.WIDE_TRIS and maxf(box.size.x, box.size.z) > Census.WIDE:
				wide.append("%s %.0f units %.1fM" % [r[4], maxf(box.size.x, box.size.z), t / 1000000.0])
		return {"by": by, "all": all, "wide": wide, "calls": calls}

	## A batch's copies' box in the world (count's worker only): from its places when handed over, else as kept. The
	## places' corners grown by the mesh's longest side, so a copy turned or leaning still falls inside.
	static func _copies_box(c: Array, mesh_box: AABB) -> AABB:
		var local: Variant = _boxes.get(c[0])
		if c[2] != null:
			var xs: Array = c[2]
			if xs.is_empty():
				return mesh_box
			var lo: Vector3 = (xs[0] as Transform3D).origin
			var hi := lo
			for t: Transform3D in xs:
				lo = lo.min(t.origin)
				hi = hi.max(t.origin)
			local = AABB(lo, hi - lo).grow((c[3] as AABB).get_longest_axis_size())
			_boxes[c[0]] = local
		if local == null:
			return mesh_box  # forgotten since it was handed over: the next walk hands it over again
		return (c[1] as Transform3D) * (local as AABB)


static var _mesh_tris := {}  # mesh instance id -> its triangles (read once from its index counts)
static func _tris_of(mesh: Mesh) -> int:
	var id := mesh.get_instance_id()
	if _mesh_tris.has(id):
		return _mesh_tris[id]
	var t := 0
	if mesh is ArrayMesh:
		var am := mesh as ArrayMesh
		for si in am.get_surface_count():
			var n := am.surface_get_array_index_len(si)
			t += (n if n > 0 else am.surface_get_array_len(si)) / 3
	elif mesh is PrimitiveMesh:
		t = 2  # a quad or card
	_mesh_tris[id] = t
	return t


## Where a drawn thing sits, as a reader would name it: the realm's child it is under, then the nearest builder below
## it (a node with a script, or a name of its own), so a batch with a made-up name still says who made it.
## A batch of copies adds its mesh's name (a bush, a wheat sheaf), so the card says which model is dear.
static func _part(g: Node, main: Node) -> String:
	var mm := (g as MultiMeshInstance3D).multimesh if g is MultiMeshInstance3D else null
	var what := (" " + _mesh_name(mm.mesh)) if mm and mm.mesh else ""
	return _where(g, main) + what


## A mesh's name: its own, else its file's, else its weight (a mesh made in code has neither).
static func _mesh_name(mesh: Mesh) -> String:
	if mesh.resource_name != "":
		return mesh.resource_name
	if mesh.resource_path != "" and not mesh.resource_path.contains("::"):
		return mesh.resource_path.get_file().get_basename()
	if mesh.has_meta("path"):  # a model baked in code (house_builder.gd bake_path) keeps its file's path
		return "%s (%d-tri)" % [String(mesh.get_meta("path")).get_file().get_basename(), _tris_of(mesh)]
	return "(%d-tri mesh)" % _tris_of(mesh)


static func _where(g: Node, main: Node) -> String:
	if g.get_parent() and g.get_parent().name == "Bulk":
		return "Bulk/" + String(g.get_meta("layer", "?"))  # the layer that set its first copy down (bulk.gd)
	var top := g
	while top.get_parent() and top.get_parent() != main:
		top = top.get_parent()
	var head := String(top.name) if not String(top.name).begins_with("@") else (String(top.get_script().resource_path.get_file().get_basename()) if top.get_script() else top.get_class())
	var n := g.get_parent()
	while n and n != top:
		var nm := String(n.name)
		if n.get_script() and n.get_script().resource_path != "":
			return "%s/%s" % [head, n.get_script().resource_path.get_file().get_basename()]
		if not nm.begins_with("@") and not nm.begins_with("_") and not nm.begins_with("Tile_"):
			return "%s/%s" % [head, nm]
		n = n.get_parent()
	var own := String(g.name)
	return "%s/%s" % [head, own if not own.begins_with("@") else g.get_class()]
