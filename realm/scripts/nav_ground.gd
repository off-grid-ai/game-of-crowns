extends RefCounted
## What stands in a town's way, read off the town itself (Mac: "the cart just moved through the well"; the walk map was
## cut from footprint lists every placer had to remember to fill, so anything set down without one wasn't there for
## paths). Every mesh and every batched instance under the town, sliced at the feet: the outline of what it has on the
## ground (a house's walls, a tree's trunk, a stall's legs and counter, a cart's wheels, the well's curb), turned and
## placed as it stands. Nothing registers: whatever is built is in the way. ground.gd lays them as its shapes.
##
## Left out: people and animals, anything with a skeleton (they step round each other), a cart that rolls (its rig carries meta "carter"),
## anything not standing on the ground (apples, banners, roofs, smoke) and anything lower than a shin (flowers and
## pebbles walked over). Knobs: realm/data/towns.json nav.

const Data := preload("res://scripts/data.gd")
const Batch := preload("res://scripts/batch.gd")
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's one staging pot (warm's node reads)
const PerfTools := preload("res://scripts/perf_tools.gd")
const Jobs := preload("res://scripts/jobs.gd")  # warm's mesh work on a worker, awaited (Jobs.off)

## On the one cache (cache.gd), each let go once what it describes is freed (stale), never by age: a town's outlines
## missed are walked again on the main thread (outlines), a mesh's foot and cells on a worker.
## town root instance id -> [signature, {"town": [...], "life": [...]}]
static var _cache: RefCounted = preload("res://scripts/cache.gd").make("town outlines", 0.0, preload("res://scripts/cache.gd").held_none, Callable(), preload("res://scripts/cache.gd").gone_id)
## [mesh instance id, slice] -> [the mesh-local foot box (Rect2, XZ), its lowest y, its height]
static var _foot: RefCounted = preload("res://scripts/cache.gd").make("mesh feet", 0.0, preload("res://scripts/cache.gd").held_none, Callable(), preload("res://scripts/cache.gd").gone_first_id)
static var _lock := Mutex.new()  # _foot and _cells: filled on Jobs' workers (ground.gd's reads) and the main thread


## The town's outlines in its own space (town-local XZ, PackedVector2Array each): "town" for what its builders set
## down, "life" for what its life puts up (the Life node: stalls, carts parked, a fire's ring, a building site).
static func outlines(root: Node3D, terrain: Node3D = null) -> Dictionary:
	if root == null or not is_instance_valid(root):
		return {"town": [], "life": [], "grid": {}}
	var life: Node3D = root.get_node_or_null("Life")
	var sig := layout(root)
	var kept: Array = _cache.get_or(root.get_instance_id(), [])
	if not kept.is_empty() and kept[0] == sig:
		return kept[1]
	var K: Dictionary = Data.value("towns", "nav", {})
	var out := {"town": [], "life": []}
	var to_town := root.global_transform.affine_inverse()
	# The town's own pieces are read again only when they change (built, rebuilt, a wall breached); the life's,
	# small, whenever it sets something down or takes it away.
	if _town_kept(kept, sig, life):
		out["town"] = kept[1]["town"]
		_walk(life, root, life, to_town, terrain, K, out)
	else:
		_walk(root, root, life, to_town, terrain, K, out)
	out["grid"] = _grid(out)
	_cache.put(root.get_instance_id(), [sig, out])
	return out


const CELL := 1.0  # the outlines' lookup grid, town units: a point is tested only against the outlines over its cell


## A town's outlines made ready before a stage asks them many times (town_scenes.gd: the square's census, its open
## spots): nothing when the kept ones still hold; else the node reads here, a piece at a time on the frame's pot, and
## the mesh work (feet, cells, outlines, the lookup grid) on a worker, the caller waiting a frame at a time. Read in
## the ask's frame instead, a town just arrived walked whole on the main thread (gate r6: town_scenes.square 93-189 ms,
## anchor.stops 111 ms in towns.read; ISSUES T5). The same outlines as outlines() reads.
static var _warming := PackedInt64Array()  # town root instance ids whose outlines are being read for warm()
static func warm(root: Node3D, terrain: Node3D = null) -> void:
	if root == null or not is_instance_valid(root) or not root.visible:
		return
	var id := root.get_instance_id()
	while id in _warming:  # another stage is reading this town: its read serves both
		await PerfTools.next_frame(&"nav_ground.warm")
		if not is_instance_valid(root):
			return
	var sig := layout(root)
	var kept: Array = _cache.get_or(id, [])
	if not kept.is_empty() and kept[0] == sig:
		return
	_warming.append(id)
	var life: Node3D = root.get_node_or_null("Life")
	var K: Dictionary = Data.value("towns", "nav", {})
	var to_town := root.global_transform.affine_inverse()
	var entries: Array = []
	var meshes := {}
	var out := {"town": [], "life": []}
	var todo: Array = []
	var life_shown := is_instance_valid(life) and life.visible  # snap leaves out a hidden piece and all under it
	if _town_kept(kept, sig, life):
		out["town"] = kept[1]["town"]  # the town's own pieces unchanged: only its life read again
		if life_shown:
			snap(life, root, life, terrain, K, entries, meshes, false)
			todo.append_array(life.get_children())
	else:
		snap(root, root, life, terrain, K, entries, meshes, false)
		for c in root.get_children():
			if c == life:
				if life_shown:
					snap(life, root, life, terrain, K, entries, meshes, false)
					todo.append_array(life.get_children())
			else:
				todo.append(c)
	for n in todo:
		await ViewTier.pace(&"nav_ground", &"nav_ground.warm")
		if not is_instance_valid(root):
			_warming.remove_at(_warming.find(id))
			return
		if is_instance_valid(n):
			snap(n, root, life, terrain, K, entries, meshes)
	await Jobs.off("nav_ground", _outline_all.bind(entries, meshes, to_town, K, out), "town outlines", &"nav_ground.warm")
	_warming.remove_at(_warming.find(id))
	if is_instance_valid(root):
		_cache.put(id, [sig, out])


## Whether a town's kept outlines still hold for its own pieces (only its Life changed): outlines() and warm() alike.
static func _town_kept(kept: Array, sig: Array, life: Variant) -> bool:
	return not kept.is_empty() and kept[0][0] == sig[0] and kept[0][2] == sig[2] and is_instance_valid(life)


## warm()'s worker half: the outlines from the snapped entries, and their lookup grid (any thread).
static func _outline_all(entries: Array, meshes: Dictionary, to_town: Transform3D, K: Dictionary, out: Dictionary) -> void:
	outline_from(entries, meshes, to_town, K, out)
	out["grid"] = _grid(out)


## The outlines by the grid cells their bounds cover: cell -> [[key, outline]]. A placer asks for thousands of points
## while a town is dressed; each now tests the few outlines near it, not every one in the town (FPS: towns.life).
static func _grid(out: Dictionary) -> Dictionary:
	var g := {}
	for key in ["town", "life"]:
		for fp: PackedVector2Array in out[key]:
			if fp.size() < 3:
				continue
			var lo := fp[0]
			var hi := fp[0]
			for v in fp:
				lo = lo.min(v)
				hi = hi.max(v)
			for x in range(floori(lo.x / CELL), floori(hi.x / CELL) + 1):
				for y in range(floori(lo.y / CELL), floori(hi.y / CELL) + 1):
					var c := Vector2i(x, y)
					if not g.has(c):
						g[c] = []
					g[c].append([key, fp])
	return g


## What the town's layout is made of, cheaply: its own pieces and its life's that stand still (people, animals and
## rolling carts come and go without changing it). It changes when a building, a stall or a site is added or taken
## away, or a stone wall is breached.
## town root instance id -> [frame, layout, child counts]: read at most once a frame unless something was set down
static var _layout: RefCounted = preload("res://scripts/cache.gd").make("town layouts", 0.0, preload("res://scripts/cache.gd").held_none, Callable(), preload("res://scripts/cache.gd").gone_id)
static func layout(root: Node3D) -> Array:
	var now := Engine.get_process_frames()
	var life: Node3D = root.get_node_or_null("Life")
	# A piece set down this very frame (a stall, then the keeper placed beside it) is in the way at once.
	var counts := [root.get_child_count(), life.get_child_count() if life else -1]
	var kept: Array = _layout.get_or(root.get_instance_id(), [])
	if not kept.is_empty() and int(kept[0]) == now and kept[2] == counts:
		return kept[1]
	var still := 0
	if life:
		for c in life.get_children():
			if c.is_in_group("people") or c.has_meta("carter") or c is Skeleton3D:
				continue
			if not c.find_children("*", "Skeleton3D", true, false).is_empty():
				continue  # an animal, a horse
			still += 1
	# The town's own pieces counted without its Life: a Life made, read back or put in place of another changes only
	# the life's outlines, and counted with it every new Life walked the whole town again (gate r6, towns.read).
	var out := [root.get_child_count() - (1 if life else 0), still, int(root.get_meta("stone_walls_rev", 0))]
	_layout.put(root.get_instance_id(), [now, out, counts])
	return out


## Every outline in the town, its builders' and its life's.
static func all(root: Node3D, terrain: Node3D = null) -> Array:
	var o := outlines(root, terrain)
	return (o["town"] as Array) + (o["life"] as Array)


## The one answer to "is `p` (world) inside something standing in this town": the outline it is in, or an empty one.
## Anything the town has on the ground counts, its builders' (a house, a wall, the well's curb) and its life's (a
## stall, a parked cart, a fire's ring); a castle's open bailey (towns.gd meta "yards": inside its walls' foot, but
## open ground) is not. Every check and placer asks this through ground.gd (is_clear, inside, nearest_clear), so
## they can't disagree.
## `keys`: "town" for what its builders set down, "life" for what its life puts up.
static func inside_something(root: Node3D, p: Vector3, terrain: Node3D = null, keys: Array = ["town", "life"]) -> PackedVector2Array:
	if root == null or not is_instance_valid(root):
		return PackedVector2Array()
	var l := root.global_transform.affine_inverse() * p  # its own frame, turned as it stands (a countryside patch is)
	var q := Vector2(l.x, l.z)
	for y in root.get_meta("yards", []):
		if Geometry2D.is_point_in_polygon(q, y[0]):
			return PackedVector2Array()
	var o := outlines(root, terrain)  # kept per town until its layout changes: no copy made per ask
	for e in (o["grid"] as Dictionary).get(Vector2i(floori(q.x / CELL), floori(q.y / CELL)), []):
		if String(e[0]) in keys and Geometry2D.is_point_in_polygon(q, e[1]):
			return e[1]
	return PackedVector2Array()


## One piece's outlines in its town's space (town-local XZ): what `n` set down under `root` (or its Life) has on the
## ground, and, `deep`, everything under it. ground.gd reads a town a piece at a time as each is set down or taken
## away, never the whole town again for each piece (Mac 2026-11-15, the fps round: is_clear 32 us an ask while towns
## were built, every ask after a new piece walking the whole town).
static func piece(n: Node, root: Node3D, terrain: Node3D = null, deep := true) -> Array:
	var out := {"town": [], "life": []}
	_walk(n, root, root.get_node_or_null("Life"), root.global_transform.affine_inverse(), terrain, Data.value("towns", "nav", {}), out, deep)
	return (out["town"] as Array) + (out["life"] as Array)


static func _walk(n: Node, root: Node3D, life: Node3D, to_town: Transform3D, terrain: Node3D, K: Dictionary, out: Dictionary, deep := true) -> void:
	var entries: Array = []
	var meshes := {}
	snap(n, root, life, terrain, K, entries, meshes, deep)
	outline_from(entries, meshes, to_town, K, out)


## The main thread's share of a piece's read (ground.gd hands the rest to Jobs, 2026-12-04 frame report): what `n`
## (and, `deep`, all under it) has that may stand on the ground, node reads only. Appends [key ("town" or "life"),
## mesh instance id, its place (Transform3D, world), the ground's height under its foot] to `entries`, and each mesh's
## [aabb, its surfaces' arrays] to `meshes` (by mesh instance id): plain data a worker reads (outline_from), never a
## node or a Mesh. A mesh whose foot is known to be empty or under a shin is left out here (no height asked for it).
static func snap(n: Node, root: Node3D, life: Node3D, terrain: Node3D, K: Dictionary, entries: Array, meshes: Dictionary, deep := true) -> void:
	for g in K.get("skip_groups", ["people", "animals", "horses", "crops"]):
		if n.is_in_group(String(g)):
			return
	if n is Skeleton3D:
		return  # anything with a skeleton moves (people, hens, pigs, horses): they step round each other
	var sc: Variant = n.get_script()
	if sc is Script and String((sc as Script).resource_path) == "res://scripts/horse.gd":
		return
	if n.has_meta("carter"):
		return  # a cart on the move: its own way, not a wall
	if String(n.name) in (K.get("skip_names", ["Fields", "Crops"]) as Array):
		return  # fields and kitchen beds: walked into by those who work them
	if n is Node3D and not (n as Node3D).visible:
		return
	var key := "life" if life and (n == life or life.is_ancestor_of(n)) else "town"
	if n.has_meta("bulk"):  # what it draws through bulk.gd (a town's dressing): [mesh, place in the town's frame, ...]
		for e in n.get_meta("bulk"):
			_snap_one(key, e[0], root.global_transform * (e[1] as Transform3D), terrain, K, entries, meshes)
	if n is MeshInstance3D and (n as MeshInstance3D).mesh:
		var mi := n as MeshInstance3D
		_snap_one(key, mi.mesh, mi.global_transform, terrain, K, entries, meshes)
	elif n is MultiMeshInstance3D and (n as MultiMeshInstance3D).multimesh and (n as MultiMeshInstance3D).multimesh.mesh:
		var mm := (n as MultiMeshInstance3D).multimesh
		var base := (n as MultiMeshInstance3D).global_transform
		for xf: Transform3D in instances(n as MultiMeshInstance3D):
			_snap_one(key, mm.mesh, base * xf, terrain, K, entries, meshes)
	if not deep:
		return
	for c in n.get_children():
		snap(c, root, life, terrain, K, entries, meshes)


static func _snap_one(key: String, mesh: Mesh, xf: Transform3D, terrain: Node3D, K: Dictionary, entries: Array, meshes: Dictionary) -> void:
	var id := mesh.get_instance_id()
	var m: Array = meshes.get(id, [])
	if m.is_empty():
		m = [mesh.get_aabb(), _surfs(mesh)]
		meshes[id] = m
	var up := maxf(xf.basis.y.length(), 0.0001)
	var aabb: AABB = m[0]
	_lock.lock()
	var known: Variant = _foot.get_or([id, snappedf(float(K.get("slice", 0.12)) / up, 0.001)])
	_lock.unlock()
	if known is Array and ((known as Array).is_empty() or float(known[2]) * up < float(K.get("tall", 0.04))):
		return  # nothing on the ground, or lower than a shin: _add leaves it out before asking the height
	var bottom: Vector3 = xf * Vector3(0, aabb.position.y, 0)
	var ground: float = terrain.height_at(bottom.x, bottom.z) if terrain and terrain.has_method("height_at") else bottom.y
	entries.append([key, id, xf, ground])


## The rest of a piece's read, on any thread: each entry snap() took turned into its outline on the ground (town-local
## XZ, appended to out["town"] or out["life"] by its key), as _walk always read them.
static func outline_from(entries: Array, meshes: Dictionary, to_town: Transform3D, K: Dictionary, out: Dictionary) -> void:
	for e: Array in entries:
		var m: Array = meshes[e[1]]
		_add(int(e[1]), m[0], m[1], e[2], float(e[3]), to_town, K, out[e[0]])


## Where a batch's copies stand, in its own frame: a Batch (batch.gd) owns them; any other MultiMesh is read back from
## the renderer, which keeps none headless (every copy there reads as standing at the batch's origin). The town's
## other batchers move to Batch with their owners (towns.gd, stone_wall.gd).
static func instances(mmi: MultiMeshInstance3D) -> Array:
	if mmi.get_script() == Batch:
		return mmi.get("xfs")
	var mm := mmi.multimesh
	var out: Array = []
	for i in mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count:
		out.append(mm.get_instance_transform(i))
	return out


## One placed mesh's outline on the ground, if it stands there and is tall enough to be in the way. `ground`: the
## land's height under its foot (snap). Any thread: the mesh is read from its arrays (`surfs`), never the Mesh.
static func _add(id: int, aabb: AABB, surfs: Array, xf: Transform3D, ground: float, to_town: Transform3D, K: Dictionary, into: Array) -> void:
	var up := maxf(xf.basis.y.length(), 0.0001)
	var foot := _foot_from(id, aabb, surfs, float(K.get("slice", 0.12)) / up)  # the lowest metre or so, in the mesh's own units
	if foot.is_empty():
		return
	if float(foot[2]) * up < float(K.get("tall", 0.04)):
		return  # lower than a shin: walked over
	var bottom: Vector3 = xf * Vector3(0, float(foot[1]), 0)
	if bottom.y - ground > float(K.get("off_ground", 0.05)):
		return  # hung up in the air: apples in a crown, a banner on a wall
	var r: Rect2 = foot[0]
	var poly := _placed(r, float(foot[1]), xf, to_town)
	var area := absf(_area(poly))
	if area < float(K.get("least", 0.0004)):
		return
	if area <= float(K.get("big", 1.5)):
		into.append(poly)
		return
	# Bigger than any one building (a town wall's whole ring built as one mesh): its foot traced as the cells its low
	# edges run through, so the ground inside the ring stays open.
	var cell := float(K.get("cell", 0.08)) / maxf(xf.basis.x.length(), 0.0001)
	for c: Vector2 in _cells_of(id, aabb, surfs, float(K.get("slice", 0.12)) / up, cell):
		into.append(_placed(Rect2(c, Vector2(cell, cell)), float(foot[1]), xf, to_town))


## A mesh's foot box: the XZ bounds of its vertices within `slice` (mesh units) of its lowest point (a tree's trunk,
## a house's walls, a stall's legs), its lowest y and its height, mesh-local; [] for a mesh with no triangles.
## Kept per mesh and slice under _lock (read on Jobs' workers and the main thread alike).
static func _foot_of(mesh: Mesh, slice: float) -> Array:
	return _foot_from(mesh.get_instance_id(), mesh.get_aabb(), _surfs(mesh), slice)


## A mesh's surfaces' arrays (main thread: MeshCpu), for the readers that run anywhere.
static func _surfs(mesh: Mesh) -> Array:
	var out: Array = []
	for s in mesh.get_surface_count():
		out.append(MeshCpu.arrays(mesh, s))
	return out


## _foot_of off the mesh's own arrays (`surfs`): any thread.
static func _foot_from(id: int, aabb: AABB, surfs: Array, slice: float) -> Array:
	var key := [id, snappedf(slice, 0.001)]
	_lock.lock()
	var kept: Variant = _foot.get_or(key)
	_lock.unlock()
	if kept is Array:
		return kept
	var cut := aabb.position.y + slice
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for arrays: Array in surfs:
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for v in verts:
			if v.y <= cut:
				lo = Vector2(minf(lo.x, v.x), minf(lo.y, v.z))
				hi = Vector2(maxf(hi.x, v.x), maxf(hi.y, v.z))
	var out: Array = [] if lo.x == INF else [Rect2(lo, hi - lo), aabb.position.y, aabb.size.y]
	_lock.lock()
	_foot.put(key, out)
	_lock.unlock()
	return out


## A mesh-local rectangle on the mesh's floor, placed: its four corners in town-local XZ.
static func _placed(r: Rect2, y: float, xf: Transform3D, to_town: Transform3D) -> PackedVector2Array:
	var poly := PackedVector2Array()
	for c in [r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]:
		var w: Vector3 = to_town * (xf * Vector3(c.x, y, c.y))
		poly.append(Vector2(w.x, w.z))
	return poly


## [mesh instance id, slice, cell] -> the mesh-local cells (corners) its low edges run through
static var _cells: RefCounted = preload("res://scripts/cache.gd").make("mesh cells", 0.0, preload("res://scripts/cache.gd").held_none, Callable(), preload("res://scripts/cache.gd").gone_first_id)
## The grid cells (mesh-local XZ, each `cell` square, by its lower corner) that the edges of a mesh's triangles near
## its floor run through: a long wall's foot as a chain of cells, not one box over all it encloses.
static func _cells_of(id: int, aabb: AABB, surfs: Array, slice: float, cell: float) -> Array:
	var key := [id, snappedf(slice, 0.001), snappedf(cell, 0.0001)]
	_lock.lock()
	var kept: Variant = _cells.get_or(key)
	_lock.unlock()
	if kept is Array:
		return kept
	var cut := aabb.position.y + slice
	var seen := {}
	for arrays: Array in surfs:
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var count := idx.size() if idx.size() > 0 else verts.size()
		for t in range(0, count - 2, 3):
			var tri := [verts[idx[t] if idx.size() > 0 else t], verts[idx[t + 1] if idx.size() > 0 else t + 1], verts[idx[t + 2] if idx.size() > 0 else t + 2]]
			if (tri[0] as Vector3).y > cut and (tri[1] as Vector3).y > cut and (tri[2] as Vector3).y > cut:
				continue
			for e in 3:
				var a: Vector3 = tri[e]
				var b: Vector3 = tri[(e + 1) % 3]
				var steps := maxi(1, ceili(Vector2(b.x - a.x, b.z - a.z).length() / (cell * 0.5)))
				for k in steps + 1:
					var q := a.lerp(b, float(k) / steps)
					if q.y <= cut:
						seen[Vector2i(floori(q.x / cell), floori(q.z / cell))] = true
	var out: Array = []
	for c: Vector2i in seen:
		out.append(Vector2(c.x * cell, c.y * cell))
	_lock.lock()
	_cells.put(key, out)
	_lock.unlock()
	return out


static func _area(p: PackedVector2Array) -> float:
	var a := 0.0
	for i in p.size():
		a += p[i].x * p[(i + 1) % p.size()].y - p[(i + 1) % p.size()].x * p[i].y
	return a * 0.5
