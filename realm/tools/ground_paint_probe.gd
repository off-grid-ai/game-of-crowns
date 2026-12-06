extends SceneTree
## Headless proof for W2 (ground decals painted into the land, docs/perf/build-ground.md):
##  1. the path changed: a painted ground (terrain.gd paint) is a stamp no camera draws (layers 0), and the land's
##     painter holds one canvas item for each stamp shown, follows hide/show/free/change, and draws a town's worth on
##     the frame budget, not in one frame;
##  2. the look didn't: the land's mix of the painter's premultiplied layer (ALBEDO * (1 - a) + rgb) equals Godot's
##     decals mixed one after another (scene_forward_clustered.glsl: albedo = mix(albedo, d.rgb, d.a)) for random
##     stacks, and the paint is the last thing the land's shader does to ALBEDO (where decals were laid);
##  3. the census: every kept scene's ground under `--baked=<dir>` (towns, roads' paintings, hamlets, farms) counted as
##     Decals a camera draws and as stamps: before W2 the bake holds Decals, after it none.
##   cd realm && godot --headless --path . -s tools/ground_paint_probe.gd [-- --baked=res://baked/]
##   -> "GROUND-PAINT fails=0"
const T := preload("res://scripts/terrain.gd")
const GroundPaint := preload("res://scripts/ground_paint.gd")
const PaintStamp := preload("res://scripts/paint_stamp.gd")
const Land3D := preload("res://scripts/land3d.gd")

var fails := 0


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("GROUND-PAINT %s %s" % ["ok" if ok else "FAIL", what])
	fails += 0 if ok else 1


func _run() -> void:
	var baked := "res://baked/"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--baked="):
			baked = a.substr(8)
	var terrain: Node3D = T.new()
	root.add_child(terrain)
	var mat: Resource = ClassDB.instantiate("Terrain3DMaterial")
	var painter: Node = GroundPaint.new()
	root.add_child(painter)
	# 1. Stamps laid before the painter starts wait for it; then each shown stamp is one canvas item.
	var parent := Node3D.new()
	root.add_child(parent)
	var tex := ImageTexture.create_from_image(Image.create_empty(8, 8, true, Image.FORMAT_RGBA8))
	var n := 600  # about a town's worth (MEDIAN.md: ~1,000 a town)
	var stamps: Array = []
	for i in n:
		stamps.append(terrain.paint(parent, tex, Vector3(i * 0.5, 0.0, i * 0.25), Vector2(2.0, 6.0), i * 0.1, Color(0.8, 0.7, 0.5, 0.9), 1.5, 40.0))
	_check(stamps.all(func(d: Decal) -> bool: return d.get_script() == PaintStamp and d.layers == 0), "every painted ground is a stamp no camera draws (layers 0): decals drawn 0 of %d" % n)
	painter.attach(mat, terrain.height_at)
	var frames := 0
	while painter.waiting() > 0 and frames < 600:
		await process_frame
		frames += 1
	_check(painter.painted() == n and painter.waiting() == 0, "painted %d of %d stamps over %d frames on the budget" % [painter.painted(), n, frames])
	parent.visible = false
	await process_frame
	await process_frame
	_check(painter.painted() == 0, "a hidden parent hides its paint (%d painted)" % painter.painted())
	parent.visible = true
	while painter.waiting() > 0:
		await process_frame
	_check(painter.painted() == n, "shown again: %d painted" % painter.painted())
	(stamps[0] as Node).queue_free()
	await process_frame
	await process_frame
	_check(painter.painted() == n - 1, "a freed stamp's paint goes (%d painted)" % painter.painted())
	var d1: Decal = stamps[1]
	d1.modulate = Color(0.42, 0.33, 0.24)
	GroundPaint.changed(d1)
	_check(painter.waiting() == 1, "a changed stamp is drawn again (%d waiting)" % painter.waiting())
	while painter.waiting() > 0:
		await process_frame
	_check(painter.painted() == n - 1, "and keeps its one item (%d painted)" % painter.painted())
	# 1b. The finest level follows the zoom: its texels stay near the screen's pixels from the nearest zoom out.
	var fine: Array = GroundPaint.LEVELS[0]
	var spans: Array = [3.0, 4.5, 6.0, 9.0, 15.0, 40.0].map(func(h: float) -> float: return GroundPaint._span(fine, h))
	var rising := true
	for k in range(1, spans.size()):
		rising = rising and spans[k] >= spans[k - 1]
	_check(rising and spans[0] >= float(fine[2]) and spans[-1] <= float(fine[3]), "the finest level's span rises with the camera's height, within its bounds: %s" % [spans])
	_check(GroundPaint._span(fine, 4.0) == GroundPaint._span(fine, 4.05), "a span holds through a small ease of the zoom (no redraw each frame)")
	_check(GroundPaint._span(fine, INF) == float(fine[3]), "no height known: the widest span")
	# 2. The mix: premultiplied composite then one mix equals the decals mixed one after another.
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var worst := 0.0
	for trial in 2000:
		var base := Vector3(rng.randf(), rng.randf(), rng.randf())
		var seq := base
		var c := Vector3.ZERO  # premultiplied rgb
		var a := 0.0
		for k in rng.randi_range(1, 6):
			var col := Vector3(rng.randf(), rng.randf(), rng.randf())
			var al := rng.randf()
			seq = seq.lerp(col, al)  # Godot: albedo = mix(albedo, decal.rgb, decal.a * albedo_mix)
			c = col * al + c * (1.0 - al)  # blend_premul_alpha: src + dst * (1 - src.a)
			a = al + a * (1.0 - al)
		var land := base * (1.0 - a) + c  # land3d.gd PAINT_ALBEDO
		worst = maxf(worst, (land - seq).abs()[(land - seq).abs().max_axis_index()])
	_check(worst < 1e-5, "the land's mix equals the decals' one by one (worst %.8f over 2000 stacks)" % worst)
	_check(Land3D.PAINT_ALBEDO.contains("ALBEDO = ALBEDO * (1.0 - pc.a * pf) + pc.rgb * pf;"), "the land mixes the paint as decals did")
	var src: String = FileAccess.get_file_as_string("res://scripts/land3d.gd")
	_check(src.contains("SNOW_ALBEDO + REALM_WASH + PAINT_ALBEDO)"), "the paint is the last thing laid on ALBEDO (after snow, atlas and the houses' wash)")
	# 3. The census of the bake's kept ground.
	var drawn := 0
	var stamped := 0
	var files := 0
	for kind in ["towns", "painted", "roadside", "farms"]:
		var dir := baked.path_join(kind)
		if not DirAccess.dir_exists_absolute(dir):
			continue
		for f in DirAccess.get_files_at(dir):
			if not (f.ends_with(".scn") or f.ends_with(".tscn")):
				continue
			var ps := load(dir.path_join(f)) as PackedScene
			if ps == null:
				continue
			var node := ps.instantiate()
			files += 1
			for d in node.find_children("*", "Decal", true, false):
				if d.get_script() == PaintStamp:
					stamped += 1
				elif (d as Decal).layers != 0 and (d as Decal).cull_mask == T.GROUND_LAYER:
					drawn += 1
			node.free()
	print("GROUND-PAINT census %s: %d scenes, ground Decals drawn %d, stamps %d" % [baked, files, drawn, stamped])
	print("GROUND-PAINT fails=%d" % fails)
	quit()
