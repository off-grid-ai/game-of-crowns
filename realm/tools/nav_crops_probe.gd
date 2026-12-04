extends SceneTree
## Guard: a sown crop never stands in the navigation's way, whatever the season shows (2026-12-04 load gate: a worked
## strip's wheat (land_use.gd, countryside.gd sow: a MultiMesh named "Crop") was read as an obstacle per plant, and
## countryside.gd _ripen shows or hides it by season, so the bake (one season) and a new chronicle (another) carved
## different maps round every working town and the opening baked them again). A crop sown into a strip's node, shown
## as a ripe season shows it, is read by nav_ground.gd snap with the realm's own rules (towns.json nav): nothing may come
## of it, while a plain post beside it still stands in the way.
##   godot --headless --path realm -s res://tools/nav_crops_probe.gd     (exit 0 pass, 1 fail)

const NavGround := preload("res://scripts/nav_ground.gd")
const Countryside := preload("res://scripts/countryside.gd")
const Data := preload("res://scripts/data.gd")


class Land extends Node3D:
	var season := "summer"
	func is_land(_x: float, _z: float) -> bool:
		return true
	func height_at(_x: float, _z: float) -> float:
		return 0.0


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var land := Land.new()
	root.add_child(land)
	var tile := Node3D.new()
	tile.name = "Tile_1_1"
	root.add_child(tile)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	Countryside.sow(tile, land, Vector3.ZERO, "wheat", Vector3(2, 0, 2), Vector2(1.6, 3.0), 0.3, rng)
	var crops := tile.get_children().filter(func(n: Node) -> bool: return n is MultiMeshInstance3D)
	var fails := 0
	if crops.is_empty():
		print("CROPS FAIL no crop sown")
		quit(1)
		return
	for c: Node3D in crops:
		c.visible = true  # the season shows it (countryside.gd _ripen)
	var K: Dictionary = Data.value("towns", "nav", {})
	var entries: Array = []
	NavGround.snap(tile, tile, null, land, K, entries, {})
	print("CROPS sown crop read as %d obstacle pieces (want 0)" % entries.size())
	if not entries.is_empty():
		fails += 1
	var post := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(0.2, 1.0, 0.2)
	post.mesh = box
	post.position = Vector3(0, 0.5, 0)
	tile.add_child(post)
	entries.clear()
	NavGround.snap(tile, tile, null, land, K, entries, {})
	print("CROPS a post beside it read as %d obstacle pieces (want 1)" % entries.size())
	if entries.size() != 1:
		fails += 1
	print("CROPS %s" % ("PASS" if fails == 0 else "FAIL %d" % fails))
	quit(0 if fails == 0 else 1)
