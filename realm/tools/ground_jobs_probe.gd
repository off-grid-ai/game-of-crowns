extends SceneTree
## Guard for ground.gd's reads on Jobs (2026-12-04 frame report: ground.stand read every piece's outlines on the main
## thread, ground.land copied the whole heightmap there and asked terrain.is_land at every corner of a changed block).
## No realm: terrain.gd over small images (occupancy_probe.gd's land), a place of a few hundred pieces. It proves:
##   1. NavGround's outlines (now snapped on the main thread, read anywhere: snap + outline_from) equal the old one-pass
##      reader's (kept here only, as it was) for every piece: turned, scaled, batched, a long wall, hung up, too low;
##   2. a place read on the frame's budget (pieces binned on Jobs, laid when they land) stands as the same shapes as
##      the same place read at once for an ask (all on the main thread), and the main thread's share of the budgeted
##      read (snaps, shapes made, bins filled) is under MAIN_SHARE_STAND of the whole read done on it;
##   3. the land's mask, a ford laid and the land levelled under the sea in two places after it was made, read again
##      on Jobs, equals the old main-thread reader's (terrain.is_land, walkable and dry_rect at every corner) cell for
##      cell, and the main thread's share (blocks listed, results swapped in) is under MAIN_SHARE_LAND of the old read;
##   4. a place read while baking keeps its pieces' outlines; read again as a load reads it, it works out none.
## Prints CHECK lines; exits 1 on a fail.   godot --headless --path realm -s res://tools/ground_jobs_probe.gd

const Ground := preload("res://scripts/ground.gd")
const NavGround := preload("res://scripts/nav_ground.gd")
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
const Data := preload("res://scripts/data.gd")
const Batch := preload("res://scripts/batch.gd")

## The main thread's most of the whole read. A place keeps making its shapes and filling its bodies on the main thread
## (the physics server's), so its share stays well above the land's, which only swaps finished cells in.
const MAIN_SHARE_STAND := 0.75
const MAIN_SHARE_LAND := 0.25

const LAND := """extends "res://scripts/terrain.gd"
func is_land(wx: float, wz: float) -> bool:
	if wx < 0.0 or wz < 0.0 or wx > 48.0 or wz > 48.0:
		return false  # the sea round the realm
	return super(wx, wz)
"""

var fail := 0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 240.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		fail += 1


func _run() -> void:
	var land: Node3D = _script(LAND).new()
	_stub_land(land)
	root.add_child(land)
	Ground.terrain = land
	land.ford(Vector3(10.3, 0, 29.9), Vector3(10.3, 0, 31.6), 0.3)  # laid as the mask is made: read again after
	var place := _place(land)
	_outlines(place, land)
	await _stand(place)
	await _baked(place)
	await _land(land)
	print("GROUND JOBS %s (%d failed)" % ["PASS" if fail == 0 else "FAIL", fail])
	quit(1 if fail else 0)


# --- the scene ---------------------------------------------------------------------------------------------------------

func _script(src: String) -> GDScript:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	return s


## occupancy_probe.gd's land: 12 x 12 tiles (48 units) at 4 samples a unit, dry at 1.0 but a lake round (40, 8), a
## river across z 30-31.5 with banks, a Lake tile at (11, 0).
func _stub_land(land: Node3D) -> void:
	var per := 4
	var n := 48 * per
	var hs := PackedFloat32Array()
	hs.resize(n * n)
	var river := Image.create(n, n, false, Image.FORMAT_R8)
	for z in n:
		for x in n:
			var m := Vector2((x + 0.5) / per, (z + 0.5) / per)
			hs[z * n + x] = -1.0 if m.distance_to(Vector2(40, 8)) < 4.0 else 1.0
		var v := 255 if z >= 120 and z <= 125 else (200 if z >= 118 and z <= 127 else 0)
		for x in n:
			river.set_pixel(x, z, Color8(v, 0, 0))
	land.set("land", Image.create_from_data(n, n, false, Image.FORMAT_RF, hs.to_byte_array()))
	land.set("land_per_unit", per)
	land.set("river_mask", river)
	land.set("width", 12)
	land.set("height", 12)
	var tiles: Array = []
	for i in 144:
		tiles.append("Lake" if i == 11 else "Grassland")
	land.set("terrain", tiles)
	land.set("built", true)
	# terrain.gd's own state as build() leaves it: its tiles and river bytes known (is_land asks them).
	land.set("_tiles", PackedStringArray(tiles))
	land.set("_w1", 11)
	land.set("_h1", 11)
	land.call("_pack_rivers")
	land.call("_wet_bytes")


func _box(parent: Node3D, at: Vector3, size: Vector3) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	var b := BoxMesh.new()
	b.size = size
	m.mesh = b
	m.position = at + Vector3(0, size.y * 0.5, 0)
	parent.add_child(m)
	return m


## A place of a few hundred pieces, turned, with an open yard: houses (some turned and scaled, a cylinder's well),
## a stall row with goods under it, a long wall (one mesh bigger than any building: read as cells), apples hung up,
## flowers too low to be in the way, a batch of posts (Batch).
func _place(land: Node3D) -> Node3D:
	var p := Node3D.new()
	p.name = "Place"
	root.add_child(p)
	p.position = Vector3(16, 1.0, 12)
	p.rotation.y = 0.37
	var rng := RandomNumberGenerator.new()
	rng.seed = 1204
	var life := Node3D.new()
	life.name = "Life"
	p.add_child(life)
	for i in 160:
		var h := Node3D.new()
		h.name = "House%d" % i
		p.add_child(h)
		h.position = Vector3(rng.randf_range(-9, 9), 0, rng.randf_range(-9, 9))
		h.rotation.y = rng.randf_range(0, TAU)
		h.scale = Vector3.ONE * rng.randf_range(0.7, 1.4)
		_box(h, Vector3.ZERO, Vector3(rng.randf_range(0.3, 1.2), rng.randf_range(0.3, 1.0), rng.randf_range(0.3, 1.0)))
		_box(h, Vector3(0.6, 0, 0.2), Vector3(0.2, 0.3, 0.2)).rotation.y = 0.7  # a lean-to
		if i % 7 == 0:
			var well := MeshInstance3D.new()
			var c := CylinderMesh.new()
			c.top_radius = 0.25
			c.bottom_radius = 0.3
			c.height = 0.4
			well.mesh = c
			well.position = Vector3(-0.7, 0.2, -0.4)
			h.add_child(well)
		if i % 11 == 0:
			_box(h, Vector3(0, 1.5, 0), Vector3(0.1, 0.1, 0.1))  # an apple hung up in a crown: off the ground
		if i % 5 == 0:
			_box(h, Vector3(0.3, 0, -0.5), Vector3(0.2, 0.02, 0.2))  # flowers: lower than a shin
	for i in 60:
		var s := _box(life, Vector3(rng.randf_range(-8, 8), 0, rng.randf_range(-8, 8)), Vector3(0.5, 0.4, 0.3))
		s.rotation.y = rng.randf_range(0, TAU)
		_box(s, Vector3(0.1, -0.2, 0), Vector3(0.1, 0.1, 0.1))
	var wall := _box(p, Vector3(0, 0, -9.5), Vector3(14.0, 0.8, 0.3))  # a long wall: one mesh bigger than a building
	wall.name = "Wall"
	var posts := Batch.new()
	posts.name = "Posts"
	var pm := MultiMesh.new()
	pm.transform_format = MultiMesh.TRANSFORM_3D
	var pb := BoxMesh.new()
	pb.size = Vector3(0.12, 0.6, 0.12)
	pm.mesh = pb
	posts.multimesh = pm
	p.add_child(posts)
	var xfs: Array = []
	for i in 40:
		xfs.append(Transform3D(Basis(Vector3.UP, i * 0.3), Vector3(-8 + i * 0.4, 0.3, 8.5)))
	posts.set("xfs", xfs)
	p.set_meta("yards", [[PackedVector2Array([Vector2(-2, -2), Vector2(2, -2), Vector2(2, 2), Vector2(-2, 2)])]])
	return p


# --- 1. outlines -------------------------------------------------------------------------------------------------------

func _outlines(place: Node3D, land: Node3D) -> void:
	var K: Dictionary = Data.value("towns", "nav", {})
	var pieces: Array = [place] + place.get_children() + (place.get_node("Life") as Node).get_children()
	var same := 0
	var total := 0
	var polys := 0
	for c: Node in pieces:
		var deep := c != place
		var got := NavGround.piece(c, place, land, deep)
		var want := _ref_piece(c, place, land, K, deep)
		total += 1
		polys += want.size()
		if var_to_str(got) == var_to_str(want):
			same += 1
		elif total - same <= 3:
			print("  differs: %s (%d outlines, reference %d)" % [c.name, got.size(), want.size()])
	_check(same == total and polys > 300, "every piece's outlines equal the old reader's (%d of %d pieces, %d outlines)" % [same, total, polys])


## The old one-pass reader (nav_ground.gd before 2026-12-04), kept here only: walk, foot, cells, placed.
func _ref_piece(n: Node, root_: Node3D, terrain: Node3D, K: Dictionary, deep: bool) -> Array:
	var out := {"town": [], "life": []}
	_ref_walk(n, root_, root_.get_node_or_null("Life"), root_.global_transform.affine_inverse(), terrain, K, out, deep)
	return (out["town"] as Array) + (out["life"] as Array)


func _ref_walk(n: Node, root_: Node3D, life: Node3D, to_town: Transform3D, terrain: Node3D, K: Dictionary, out: Dictionary, deep := true) -> void:
	for g in K.get("skip_groups", ["people", "animals", "horses"]):
		if n.is_in_group(String(g)):
			return
	if n is Skeleton3D or n.has_meta("carter") or String(n.name) in (K.get("skip_names", ["Fields", "Crops"]) as Array):
		return
	if n is Node3D and not (n as Node3D).visible:
		return
	var key := "life" if life and (n == life or life.is_ancestor_of(n)) else "town"
	if n.has_meta("bulk"):
		for e in n.get_meta("bulk"):
			_ref_add(e[0], root_.global_transform * (e[1] as Transform3D), to_town, terrain, K, out[key])
	if n is MeshInstance3D and (n as MeshInstance3D).mesh:
		_ref_add((n as MeshInstance3D).mesh, (n as MeshInstance3D).global_transform, to_town, terrain, K, out[key])
	elif n is MultiMeshInstance3D and (n as MultiMeshInstance3D).multimesh and (n as MultiMeshInstance3D).multimesh.mesh:
		var base := (n as MultiMeshInstance3D).global_transform
		for xf: Transform3D in NavGround.instances(n as MultiMeshInstance3D):
			_ref_add((n as MultiMeshInstance3D).multimesh.mesh, base * xf, to_town, terrain, K, out[key])
	if not deep:
		return
	for c in n.get_children():
		_ref_walk(c, root_, life, to_town, terrain, K, out)


func _ref_add(mesh: Mesh, xf: Transform3D, to_town: Transform3D, terrain: Node3D, K: Dictionary, into: Array) -> void:
	var up := maxf(xf.basis.y.length(), 0.0001)
	var foot := _ref_foot(mesh, float(K.get("slice", 0.12)) / up)
	if foot.is_empty() or float(foot[2]) * up < float(K.get("tall", 0.04)):
		return
	var bottom: Vector3 = xf * Vector3(0, float(foot[1]), 0)
	var ground: float = terrain.height_at(bottom.x, bottom.z) if terrain and terrain.has_method("height_at") else bottom.y
	if bottom.y - ground > float(K.get("off_ground", 0.05)):
		return
	var poly := NavGround._placed(foot[0], float(foot[1]), xf, to_town)
	var area := absf(NavGround._area(poly))
	if area < float(K.get("least", 0.0004)):
		return
	if area <= float(K.get("big", 1.5)):
		into.append(poly)
		return
	var cell := float(K.get("cell", 0.08)) / maxf(xf.basis.x.length(), 0.0001)
	for c: Vector2 in _ref_cells(mesh, float(K.get("slice", 0.12)) / up, cell):
		into.append(NavGround._placed(Rect2(c, Vector2(cell, cell)), float(foot[1]), xf, to_town))


func _ref_foot(mesh: Mesh, slice: float) -> Array:
	var aabb := mesh.get_aabb()
	var cut := aabb.position.y + slice
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for s in mesh.get_surface_count():
		for v: Vector3 in MeshCpu.arrays(mesh, s)[Mesh.ARRAY_VERTEX]:
			if v.y <= cut:
				lo = Vector2(minf(lo.x, v.x), minf(lo.y, v.z))
				hi = Vector2(maxf(hi.x, v.x), maxf(hi.y, v.z))
	return [] if lo.x == INF else [Rect2(lo, hi - lo), aabb.position.y, aabb.size.y]


func _ref_cells(mesh: Mesh, slice: float, cell: float) -> Array:
	var cut := mesh.get_aabb().position.y + slice
	var seen := {}
	for s in mesh.get_surface_count():
		var arrays := MeshCpu.arrays(mesh, s)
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
	return out


# --- 2. a place read on Jobs and read at once ---------------------------------------------------------------------------

func _stand(place: Node3D) -> void:
	var area := Rect2(2, -2, 28, 28)
	var tick := Callable(Ground, "_tick")
	Ground.stands(place, area)
	if process_frame.is_connected(tick):
		process_frame.disconnect(tick)  # the probe ticks it, to time the main thread's share
	var iid := place.get_instance_id()
	var main_us := 0
	var frames := 0
	while frames < 600 and (Ground._dirty.has(iid) or Ground._flying.has(iid) or (Ground._roots[iid] as Dictionary).has("reading")):
		var t0 := Time.get_ticks_usec()
		Ground._tick()
		main_us += Time.get_ticks_usec() - t0
		await process_frame
		main_us += int(float(root.get_node("Jobs").call("stats")["apply_ms"]) * 1000.0)  # the batches laid as they landed
		frames += 1
	var budgeted := _shapes_of(iid)
	# The same place read at once, for an ask (no frame between: all of it on the main thread).
	Ground.gone(place)
	Ground.stands(place, area)
	var t1 := Time.get_ticks_usec()
	Ground.obstacle_shapes(area)
	var at_once_us := Time.get_ticks_usec() - t1
	var asked := _shapes_of(iid)
	process_frame.connect(tick)
	_check(budgeted.size() > 300 and budgeted == asked, "the place read on Jobs stands as the same shapes as read at once (%d shapes, %d frames)" % [budgeted.size(), frames])
	_check(main_us < at_once_us * MAIN_SHARE_STAND, "the main thread's share of the read on Jobs is small: %.1f ms of %.1f ms read at once (%.0f%%)" % [main_us / 1000.0, at_once_us / 1000.0, 100.0 * main_us / maxf(at_once_us, 1.0)])
	# An ask while its pieces are still out on Jobs reads them at once (none missed, none twice).
	Ground.gone(place)
	Ground.stands(place, area)
	Ground._tick()  # a frame's worth snapped and handed out
	Ground.obstacle_shapes(area)
	_check(_shapes_of(iid) == asked, "an ask while pieces are out on Jobs reads them at once (%d shapes)" % _shapes_of(iid).size())
	for i in 30:
		await process_frame  # the dropped batches land and are let go
	_check(_shapes_of(iid) == asked, "the dropped batches change nothing when they land")


## 4. Baked (Mac 2026-12-04: "bake all of it, nothing built at load"): the place read while baking keeps every piece's
## outlines (in memory here: keep_outlines writes them into the game); read again as a load reads it, on the frame's
## budget and for an ask, it works out 0 outlines and stands as the same shapes.
func _baked(place: Node3D) -> void:
	var Kept := preload("res://scripts/kept.gd")
	var area := Rect2(2, -2, 28, 28)
	var iid := place.get_instance_id()
	Ground.gone(place)
	Kept.baking = true
	Ground.stands(place, area)
	Ground.obstacle_shapes(area)
	Kept.baking = false
	var want := _shapes_of(iid)
	var kept: int = Ground._outl.size()
	var built0 := Ground.outlines_built()
	Ground.gone(place)
	Ground.stands(place, area)
	var frames := 0
	while frames < 600 and (Ground._dirty.has(iid) or Ground._flying.has(iid) or (Ground._roots[iid] as Dictionary).has("reading")):
		await process_frame
		frames += 1
	var on_budget := _shapes_of(iid)
	Ground.gone(place)
	Ground.stands(place, area)
	Ground.obstacle_shapes(area)
	var asked := _shapes_of(iid)
	var built := Ground.outlines_built() - built0
	_check(kept > 200 and built == 0, "a load after the bake works out no outlines (%d of %d pieces kept by the bake read back)" % [built, kept])
	_check(on_budget == want and asked == want, "and stands as the same shapes, on the budget and for an ask (%d shapes)" % want.size())


## Every shape a root's bins hold: its bin, piece, place, kind, data and bounds, sorted (shape RIDs differ per read).
func _shapes_of(iid: int) -> Array:
	var out: Array = []
	var rec: Dictionary = Ground._roots.get(iid, {})
	for bk: Vector3i in rec.get("bins", {}):
		var pieces: Dictionary = rec["bins"][bk]["pieces"]
		for k in pieces:
			for s: Array in pieces[k]:
				out.append(var_to_str([bk, k, s[0], Ground.shape_info(s[1]), s[2]]))
	out.sort()
	return out


# --- 3. the land ---------------------------------------------------------------------------------------------------------

func _land(land: Node3D) -> void:
	var waited := 0
	while not Ground.land_ready() and waited < 600:
		await process_frame
		waited += 1
	_check(Ground.land_ready(), "the land's mask is held and the ford read again (%d frames)" % waited)
	if not _mask_matches(land, "with the ford laid"):
		fail += 1
	# Levelled under the sea in two places after the mask was made (terrain.flatten's own writes), each said changed.
	var img: Image = land.get("land")
	for a: Rect2 in [Rect2(6, 6, 3, 2), Rect2(30, 14, 2, 4)]:
		for z in range(int(a.position.y * 4), int(a.end.y * 4)):
			for x in range(int(a.position.x * 4), int(a.end.x * 4)):
				img.set_pixel(x, z, Color(-0.5, 0, 0, 1))
		land.emit_signal("ground_changed", a.grow(0.5))
	var t0 := Time.get_ticks_usec()
	Ground.land_ready()  # hands the re-reads out
	var main_us := Time.get_ticks_usec() - t0
	waited = 0
	while not Ground.land_ready() and waited < 600:
		await process_frame
		main_us += int(float(root.get_node("Jobs").call("stats")["apply_ms"]) * 1000.0)
		waited += 1
	if not _mask_matches(land, "levelled in two places"):
		fail += 1
	# The old main-thread read of the same blocks, timed.
	var bw := ceili(float(Ground._lw) / Ground._lb)
	var cells := Ground._land.duplicate()
	var t1 := Time.get_ticks_usec()
	var blocks := 0
	for a: Rect2 in [Rect2(6, 6, 3, 2).grow(0.5), Rect2(30, 14, 2, 4).grow(0.5)]:
		var bs := Ground._lb * Ground._lc
		for bz in range(floori(a.position.y / bs), floori(a.end.y / bs) + 1):
			for bx in range(floori(a.position.x / bs), mini(bw - 1, floori(a.end.x / bs)) + 1):
				_ref_block(land, cells, bx, bz)
				blocks += 1
	var old_us := Time.get_ticks_usec() - t1
	_check(main_us < old_us * MAIN_SHARE_LAND, "the main thread's share of re-reading %d blocks is small: %.2f ms against %.2f ms asked of the terrain (%.0f%%)" % [blocks, main_us / 1000.0, old_us / 1000.0, 100.0 * main_us / maxf(old_us, 1.0)])


## Whether the mask equals the old reader's over every block (terrain.is_land, walkable, dry_rect at every corner).
func _mask_matches(land: Node3D, what: String) -> bool:
	var cells := PackedByteArray()
	cells.resize(Ground._lw * Ground._lh)
	var bw := ceili(float(Ground._lw) / Ground._lb)
	var bh := ceili(float(Ground._lh) / Ground._lb)
	var bits_same := true
	for bz in bh:
		for bx in bw:
			if _ref_block(land, cells, bx, bz) != Ground._lblocks[bz * bw + bx]:
				bits_same = false
	var differ := 0
	var lo := Vector2i(99999, 99999)
	var hi := Vector2i(-1, -1)
	var kinds := {}
	for i in cells.size():
		if cells[i] != Ground._land[i]:
			differ += 1
			var c := Vector2i(i % Ground._lw, i / Ground._lw)
			lo = lo.min(c)
			hi = hi.max(c)
			var kk := "%d->%d" % [cells[i], Ground._land[i]]
			kinds[kk] = int(kinds.get(kk, 0)) + 1
	if differ > 0:
		print("  differ: cells %s..%s, old -> new %s" % [lo, hi, kinds])
	var ok := differ == 0 and bits_same
	print("CHECK %s the land's mask %s equals the old reader's (%d of %d cells differ, blocks' bits %s)" % ["PASS" if ok else "FAIL", what, differ, cells.size(), "the same" if bits_same else "differ"])
	return ok


## ground.gd's old _land_block (before 2026-12-04), kept here only.
func _ref_block(land: Node3D, cells: PackedByteArray, bx: int, bz: int) -> int:
	var lb: int = Ground._lb
	var lc: float = Ground._lc
	var lw: int = Ground._lw
	var x0 := bx * lb
	var z0 := bz * lb
	var w := mini(lb, lw - x0)
	var h := mini(lb, Ground._lh - z0)
	if land.dry_rect(x0 * lc, z0 * lc, w * lc, h * lc):
		for j in h:
			for i in w:
				cells[(z0 + j) * lw + x0 + i] = Ground.DRY | Ground.WALK
		return Ground.DRY | Ground.WALK
	var corner := PackedByteArray()
	corner.resize((w + 1) * (h + 1))
	for j in h + 1:
		for i in w + 1:
			var x := (x0 + i) * lc
			var z := (z0 + j) * lc
			var c := Ground.DRY | Ground.WALK
			if not land.is_land(x, z):
				c = Ground.WALK if land.walkable(x, z) else 0
			corner[j * (w + 1) + i] = c
	var all := Ground.DRY | Ground.WALK
	for j in h:
		for i in w:
			var c := corner[j * (w + 1) + i] & corner[j * (w + 1) + i + 1] & corner[(j + 1) * (w + 1) + i] & corner[(j + 1) * (w + 1) + i + 1]
			cells[(z0 + j) * lw + x0 + i] = c
			all &= c
	return all
