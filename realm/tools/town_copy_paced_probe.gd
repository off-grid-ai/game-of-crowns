extends SceneTree
## Headless proof for STUDIO_BAR.md S3 (town_store.gd save, a standing town's layout copied off the tree): a piece is
## copied a node a step on the frame's pot (_copy_paced, ViewTier.pace), and the copy is the one copy_piece makes in
## one go: the same classes, names, transforms, metas, groups, meshes and children (GAME_PRACTICES G1, G4). An edit
## while it waits lets the copy go.
##   cd realm && godot --headless --path . -s tools/town_copy_paced_probe.gd   -> "TOWN-COPY fails=0"
const TownStore := preload("res://scripts/town_store.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
var fails := 0


func _init() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool) -> void:
	print("TOWN-COPY %s %s" % [what, "ok" if ok else "FAIL"])
	fails += 0 if ok else 1


## A layout piece like a grown town's row: 300 posts, each with a cap, a few with meshes, and a fire never kept.
func _piece() -> Node3D:
	var p := Node3D.new()
	p.name = "Row"
	p.set_meta("_layout", true)
	p.set_meta("lots", [[1, 2], [3, 4]])
	p.add_to_group("houses")
	for i in 300:
		var post := MeshInstance3D.new()
		post.name = "Post%d" % i
		post.mesh = BoxMesh.new() if i % 50 == 0 else null
		post.transform = Transform3D(Basis(Vector3.UP, i * 0.1), Vector3(i, 0.5, -i))
		post.set_meta("kind", "post")
		var cap := Node3D.new()
		cap.name = "Cap"
		cap.position = Vector3(0, 1, 0)
		post.add_child(cap)
		p.add_child(post)
	p.add_child(GPUParticles3D.new())
	return p


func _same(a: Node, b: Node) -> bool:
	if a.get_class() != b.get_class() or a.name != b.name or a.get_child_count() != b.get_child_count():
		return false
	if a is Node3D and (a as Node3D).transform != (b as Node3D).transform:
		return false
	if a.get_meta_list() != b.get_meta_list() or a.get_groups() != b.get_groups():
		return false
	for m in a.get_meta_list():
		if a.get_meta(m) != b.get_meta(m):
			return false
	if a is MeshInstance3D and (a as MeshInstance3D).mesh != (b as MeshInstance3D).mesh:
		return false
	for i in a.get_child_count():
		if not _same(a.get_child(i), b.get_child(i)):
			return false
	return true


func _run() -> void:
	var town := Node3D.new()
	town.set_meta("edition", 3)
	root.add_child(town)
	var piece := _piece()
	town.add_child(piece)
	var whole: Node = TownStore.copy_piece(piece)
	# A pot of 0.05 ms a frame: the copy has to wait between nodes, as a busy turn's frame makes it.
	var pot: float = ViewTier.STAGE_MS
	ViewTier.STAGE_MS = 0.05
	var clock := {"us": 0}
	var frames0 := Engine.get_process_frames()
	var paced: Node = await TownStore._copy_paced(piece, town, 3, clock)
	var frames := Engine.get_process_frames() - frames0
	_check("same copy as copy_piece (%d nodes)" % TownStore.copied_nodes, paced != null and _same(whole, paced))
	_check("over %d frames, %d waits, copying %.1f ms in all" % [frames, TownStore.copy_waits, int(clock["us"]) / 1000.0],
		TownStore.copy_waits > 10 and frames > 10)
	var box := {}
	var go := func() -> void:
		box["copy"] = await TownStore._copy_paced(piece, town, 3, {"us": 0})
		box["done"] = true
	go.call()  # runs to its first wait
	await process_frame
	town.set_meta("edition", 4)  # edited while it waits
	while not box.has("done"):
		await process_frame
	_check("an edit while it waits lets the copy go", box["copy"] == null)
	ViewTier.STAGE_MS = pot
	whole.free()
	paced.free()
	print("TOWN-COPY fails=%d" % fails)
	quit(1 if fails > 0 else 0)
