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
