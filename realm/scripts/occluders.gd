extends RefCounted
## What a castle hides behind its walls (rendering/occlusion_culling; towns.gd _occlude, the town's one
## OccluderInstance3D). The towns' prisms leave the castle out: its ground is an open bailey, and a prism over it hid
## the yard's folk. But its curtain, towers and keep are the tallest solid stone in the realm, and at the low oblique
## (Mac 2026-12-04: "I don't want to render anything that's not visible on the screen") they hide the town, the camp
## and the woods behind them. So each gets a box of its own, inside its stone (castle.json occlude: drawn in by inset,
## up to height of its stone), never over the yard: nothing pops, and what stands in the bailey is hidden only where
## a wall truly stands between it and the lens. Read from the plan castle_builder.gd raised it by (its runs, towers
## and keep, in its own metres) and set in the town's frame, so it is kept in the town's file with the rest.

const Castle := preload("res://scripts/castle_builder.gd")
const Data := preload("res://scripts/data.gd")


## The castle `castle`'s boxes (a child of the town root the occluder is made for), in that root's frame:
## [PackedVector3Array verts, PackedInt32Array indices], the indices counted from `base` (the vertices already in the
## town's occluder). Empty when our builder didn't raise it (no castle_spec).
static func castle(castle: Node3D, base: int) -> Array:
	var out := [PackedVector3Array(), PackedInt32Array()]
	var spec: Dictionary = castle.get_meta("castle_spec", {})
	if spec.is_empty():
		return out
	var k: Dictionary = Data.value("castle", "occlude", {})
	var inset := float(k.get("inset", 0.15))
	var share := float(k.get("height", 0.75))
	var to_town: Transform3D = castle.transform * (castle.get_meta("castle_frame", Transform3D()) as Transform3D)
	var m: Dictionary = Castle._meshy()
	# The curtain: a slab inside each run's stretches, its outer face on the run's line, the wall's depth inward.
	var wall: Dictionary = m.get("wall", {})
	if Castle._meshy_file(String(wall.get("piece", "ck_wall_stretch"))) != "":
		var depth := float(wall.get("depth", 3.0))
		var tall := (int(spec.get("wall_storeys", 2)) * Castle.STOREY + float(wall.get("over", 1.5))) * share
		for run in Castle.curtain_runs(spec):
			var a: Vector3 = run["a"]
			var b: Vector3 = run["b"]
			var o: Vector3 = run["out"]
			var mid := (a + b) * 0.5 - o * depth * 0.5 + Vector3.UP * tall * 0.5
			_box(out, base, to_town, mid, (b - a) * 0.5 * (1.0 - inset), o * depth * 0.5 * (1.0 - inset), Vector3.UP * tall * 0.5)
	# The towers: the square inside each round one's stone, up to its stone storeys (never its cone).
	var tw: Dictionary = m.get("tower", {})
	var half := float(tw.get("width", 6.0)) * 0.5 * float(k.get("round_in", 0.7)) * (1.0 - inset)
	for t in Castle.towers(spec):
		if t.get("gate", false) and Castle.meshy_gatehouse() == "":
			continue  # the gate's towers stand only with Meshy's gatehouse (castle_builder.build_castle)
		if Castle._meshy_file(String(tw.get(String(t["kind"]), "ck_wall_tower"))) == "":
			continue
		var h := int(t["storeys"]) * Castle.STOREY * share
		_box(out, base, to_town, (t["at"] as Vector3) + Vector3.UP * h * 0.5, Vector3(half, 0, 0), Vector3(0, 0, half), Vector3.UP * h * 0.5)
	# The keep: a box well inside its imported size (its steps, turrets and roofs stand outside it).
	if Castle._meshy_file("ck_keep") != "":
		var sz: Array = Castle._meshy_size("ck_keep")
		var ki := float(k.get("keep_inset", 0.35))
		var kh := float(sz[2]) * float(k.get("keep_height", 0.5))
		var kx := Castle.keep_xform(spec)
		_box(out, base, to_town * kx, Vector3(0, kh * 0.5, 0), Vector3(float(sz[0]) * 0.5 * (1.0 - ki), 0, 0), Vector3(0, 0, float(sz[1]) * 0.5 * (1.0 - ki)), Vector3(0, kh * 0.5, 0))
	return out


## A box at `c` with half-axes `x`, `y`, `z` (its own frame), set through `xf`, added to `out` (indices from `base`).
static func _box(out: Array, base: int, xf: Transform3D, c: Vector3, x: Vector3, z: Vector3, y: Vector3) -> void:
	var verts: PackedVector3Array = out[0]
	var idx: PackedInt32Array = out[1]
	var first := base + verts.size()
	for sy in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			for sx in [-1.0, 1.0]:
				verts.append(xf * (c + x * sx + y * sy + z * sz))
	# corners: bit 0 x, bit 1 z, bit 2 y
	for f in [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1], [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]]:
		idx.append_array(PackedInt32Array([first + f[0], first + f[1], first + f[2], first + f[0], first + f[2], first + f[3]]))
	out[0] = verts
	out[1] = idx


## What a hill hides behind it (culling audit item 2; Unreal's HZB and Godot's own occlusion docs: the land is the
## biggest occluder there is). At the low oblique a ridge stands between the lens and the woods, towns and camps
## behind it, and all of them drew. One occluder for the realm chunk `cell` (realm_chunks.gd keep: kept with the far
## woods' chunk, a layer that always stands): a grid every ground.json occlude.step game units, each corner the
## lowest ground near it (sampled every half step out to a step round it) sunk occlude.sink under it, so it lies inside
## the hill everywhere and only hides what truly stands behind one: never a body on the ground, never a town graded
## up to occlude.sink lower after the woods were kept. `ground` is terrain.gd (height_at; its width and height in
## tiles of TILE units). In world units: a chunk's root stands at the origin.
static func land(ground: Node3D, cell: Vector2i, size: float) -> OccluderInstance3D:
	var k: Dictionary = Data.value("ground", "occlude", {})
	var step := maxf(float(k.get("step", 4.0)), 0.5)
	var sink := float(k.get("sink", 2.0))
	var n := maxi(1, ceili(size / step))
	var half := step * 0.5
	var o := Vector2(cell.x * size, cell.y * size)
	# the ground every half step, out to a step past the chunk's edges
	var m := n * 2 + 5
	var hs := PackedFloat32Array()
	hs.resize(m * m)
	for j in m:
		for i in m:
			hs[j * m + i] = float(ground.height_at(o.x + (i - 2) * half, o.y + (j - 2) * half))
	var verts := PackedVector3Array()
	for j in n + 1:
		for i in n + 1:
			var low := INF
			for dj in 5:
				for di in 5:
					low = minf(low, hs[(j * 2 + dj) * m + (i * 2 + di)])
			verts.append(Vector3(o.x + i * step, low - sink, o.y + j * step))
	var idx := PackedInt32Array()
	for j in n:
		for i in n:
			var a := j * (n + 1) + i
			idx.append_array(PackedInt32Array([a, a + 1, a + n + 1, a + 1, a + n + 2, a + n + 1]))
	var occ := ArrayOccluder3D.new()
	occ.set_arrays(verts, idx)
	var oi := OccluderInstance3D.new()
	oi.name = "Land"
	oi.occluder = occ
	oi.set_meta("cell", cell)  # realm_chunks.gd lays it again where the ground is graded (_regrade)
	return oi
