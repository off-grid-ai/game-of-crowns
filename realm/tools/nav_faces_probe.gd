extends SceneTree
## Headless guard: the navigation's land triangles made off the main thread (nav_world.gd LandFaces: a copy of
## Terrain3D's height and control maps over a chunk, its triangles made on a worker) are the very triangles Terrain3D's
## own generate_nav_mesh_source_geometry(box, false) makes on the main thread (2026-12-04 frame report: nav_world.faces
## up to 18 ms a frame). The starting realm's land built (terrain.gd); for chunks across it (land, coast, sea, the
## realm's edge): the same triangles, the same corners in the same order, heights to 1e-5. Then the main thread's part
## (LandFaces.copy) timed against Terrain3D's. Exit 1 on any difference.
##   perl -e 'alarm shift; exec @ARGV' 600 godot --headless --path realm -s res://tools/nav_faces_probe.gd

const NavWorld := preload("res://scripts/nav_world.gd")
const Bake := preload("res://tools/bake.gd")


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 540.0)
	_run.call_deferred()


func _run() -> void:
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	await terrain.build(Bake.opening_map("aldmere"))
	var land: Variant = terrain.land3d.land
	var chunk := float(NavWorld._chunk_size())
	var span := Vector2(float(terrain.width) * terrain.TILE, float(terrain.height) * terrain.TILE)
	var nx := ceili(span.x / chunk)
	var nz := ceili(span.y / chunk)
	var bad := 0
	var n := 0
	var t_engine := 0
	var t_copy := 0
	var t_make := 0
	var tris := 0
	for cz in range(-1, nz + 1, 3):
		for cx in range(-1, nx + 1, 3):
			var box := Rect2(cx * chunk - 1.0, cz * chunk - 1.0, chunk + 2.0, chunk + 2.0)
			var e0 := Time.get_ticks_usec()
			var want: PackedVector3Array = land.generate_nav_mesh_source_geometry(AABB(Vector3(box.position.x, -50.0, box.position.y), Vector3(box.size.x, 100.0, box.size.y)), false)
			var e1 := Time.get_ticks_usec()
			var lf := NavWorld.LandFaces.copy(land, box)
			var e2 := Time.get_ticks_usec()
			var got := lf.faces()
			var e3 := Time.get_ticks_usec()
			t_engine += e1 - e0
			t_copy += e2 - e1
			t_make += e3 - e2
			n += 1
			tris += want.size() / 3
			var same := want.size() == got.size()
			var worst := 0.0
			if same:
				for i in want.size():
					worst = maxf(worst, (want[i] - got[i]).length())
				same = worst <= 1e-5
			if not same:
				bad += 1
				if bad <= 5:
					print("FACES chunk (%d, %d): Terrain3D %d corners over %s, ours %d over %s, worst %.6f" % [cx, cz, want.size(), _span(want), got.size(), _span(got), worst])
	print("FACES %d chunks, %d triangles: %d differ" % [n, tris, bad])
	print("FACES main thread: Terrain3D %.2f ms a chunk, the copy %.2f ms a chunk; the worker's make %.2f ms a chunk" % [t_engine / 1000.0 / n, t_copy / 1000.0 / n, t_make / 1000.0 / n])
	quit(1 if bad > 0 or n == 0 else 0)


static func _span(v: PackedVector3Array) -> String:
	if v.is_empty():
		return "nothing"
	var lo := v[0]
	var hi := v[0]
	for p in v:
		lo = lo.min(p)
		hi = hi.max(p)
	return "x %.2f..%.2f z %.2f..%.2f" % [lo.x, hi.x, lo.z, hi.z]
