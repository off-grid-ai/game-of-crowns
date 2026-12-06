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
##  4. snow per region: winter's cover thins every stamp's mix once, by the share main thinned each registered decal
##     (terrain.gd paint_snow), so the snow showing through a street, a yard, a field and bare ground is the same share
##     region by region as the decals left it (a 2026-12-06 shot read as lost snow: it was the weather's haze, but the
##     share is held here);
##  5. vegetation inside paved footprints: every kept scene's plants and trees (woods, towns, farms, roadside, dressing,
##     grass) counted inside each kept town's square; with `--baseline=<dir>` (a bake before this change) the counts
##     must be equal, town by town; a baseline from another tree is its counts as JSON (the ground's paint never decides where anything grows).
##  6. W3, tiling in the paint: terrain.tiled() hands back a TiledGround (its art and numbers, no pixels), every edge a
##     caller asks for has its own way in the canvas shader (tiled_ground.gd EDGES, ground_paint.gd CANVAS), a stamp
##     holding one is painted with its art, and the census counts the bake's stamps whose ground is still an image
##     (a tiled image drawn and kept) against those holding a TiledGround: after W3, none an image.
##  7. snow in a frame pair: with `--snow-pair=<before.png>,<after.png>` (one held world, held_world.sh, shot by both
##     builds) the share of the before frame's snow (bright near-white: luma > 0.8, saturation < 0.15) that is not snow
##     in the after frame, the interface masked, over the whole frame and the lower-left quadrant, must stay under
##     SNOW_LOST. A mean cover can't see a drift lost in one place while snow is gained in another; the lost share can.
##   cd realm && godot --headless --path . -s tools/ground_paint_probe.gd [-- --baked=res://baked/ --baseline=<dir or counts.json>
##       --snow-pair=<before.png>,<after.png>]
##   -> "GROUND-PAINT fails=0"
const T := preload("res://scripts/terrain.gd")
const GroundPaint := preload("res://scripts/ground_paint.gd")
const PaintStamp := preload("res://scripts/paint_stamp.gd")
const TiledGround := preload("res://scripts/tiled_ground.gd")
const Land3D := preload("res://scripts/land3d.gd")
const Fields := preload("res://scripts/countryside.gd")

const SNOW_LOST := 0.05  # the share of a frame's snow another build may lose (two runs of one build: ~0.02)

var fails := 0


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("GROUND-PAINT %s %s" % ["ok" if ok else "FAIL", what])
	fails += 0 if ok else 1


func _run() -> void:
	var baked := "res://baked/"
	var baseline := ""
	var pair := PackedStringArray()
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--baked="):
			baked = a.substr(8)
		elif a.begins_with("--baseline="):
			baseline = a.substr(11)
		elif a.begins_with("--snow-pair="):
			pair = a.substr(12).split(",")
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
	var tiled_n := 0  # stamps whose ground is a TiledGround (W3)
	var imaged := 0  # stamps whose ground is an image (a tiled image drawn and kept before W3)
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
				var dt: Texture2D = (d as Decal).texture_albedo
				if dt and dt.get_script() == TiledGround:
					tiled_n += 1
				elif dt and dt.get_width() > 8:
					imaged += 1
				if d.get_script() == PaintStamp:
					stamped += 1
				elif (d as Decal).layers != 0 and (d as Decal).cull_mask == T.GROUND_LAYER:
					drawn += 1
			node.free()
	print("GROUND-PAINT census %s: %d scenes, ground Decals drawn %d, stamps %d; grounds tiled in the paint %d, as images %d" % [baked, files, drawn, stamped, tiled_n, imaged])
	# 6. W3: the tiled ground is numbers, tiled in the canvas shader.
	var tg: Texture2D = terrain.tiled("res://assets/ground/terrain3d/dirt-paint.png", 3.0, 7.5, "track")
	_check(tg != null and tg.get_script() == TiledGround and tg.get("art") != null and Vector2(tg.get("copies")) == Vector2(3.0, 7.5), "terrain.tiled is a TiledGround: its art and its copies, no image drawn")
	var asked := {}
	var re := RegEx.create_from_string("tiled(?:_ready|_soon)?\\([^\\n]*?,\\s*\"(\\w+)\"\\)")  # an edge given as a call's own argument
	for f in DirAccess.get_files_at("res://scripts"):
		if f.ends_with(".gd"):
			for m in re.search_all(FileAccess.get_file_as_string("res://scripts/" + f)):
				asked[m.get_string(1)] = f
	for e in ["round", "setts", "plaza", "sides", "track", "paved", preload("res://scripts/land_use.gd").field_edge()]:
		asked[e] = asked.get(e, "data")
	for e in asked:
		_check(TiledGround.EDGES.has(e) and (TiledGround.EDGES[e] == 0 or GroundPaint.CANVAS.contains("mode == %d.0" % TiledGround.EDGES[e]) or (TiledGround.EDGES[e] >= 4 and GroundPaint.CANVAS.contains("mode >= 4.0"))), "edge \"%s\" (%s) has its way in the canvas shader" % [e, asked[e]])
	var tparent := Node3D.new()
	root.add_child(tparent)
	var ts: Decal = terrain.paint(tparent, tg, Vector3(5, 0, 5), Vector2(1.0, 2.5))
	while painter.waiting() > 0:
		await process_frame
	_check(painter.painted() == n, "a stamp holding a tiled ground is painted (%d painted, %d before it)" % [painter.painted(), n - 1])
	ts.queue_free()
	await process_frame
	# 4. Snow per region. The decals' way (main 99013177): each registered decal's mix times k, laid one by one over the
	# snowy land; the painter's: each stamp's alpha times the one `snow` uniform (CANVAS), composited, laid once.
	terrain.paint_snow(1.0)
	var k := 1.0 - T.PAINT_SNOW
	_check(is_equal_approx(GroundPaint._snow, k), "winter's full cover thins the paint by %.2f (terrain.paint_snow -> GroundPaint.snow): %.2f" % [k, GroundPaint._snow])
	_check(GroundPaint.CANVAS.count("* snow") == 1 and GroundPaint.CANVAS.contains("t.a * f * snow;"), "the canvas thins each stamp's mix by the snow once (no second thinning, none missed)")
	terrain.paint_snow(0.0)
	_check(is_equal_approx(GroundPaint._snow, 1.0), "no snow lying: the paint at its own mix")
	var regions := {  # region -> the stamps' mixes stacked over it (street over verge, a yard's fallow, a field's strip)
		"street": [1.0, 0.6], "yard": [Fields.FIELD_MIX], "field": [Fields.FIELD_MIX, 0.3], "square": [1.0, 1.0, 0.8], "bare": []}
	var snow_rgb := Vector3(0.74, 0.78, 0.86)
	var paint_rgb := Vector3(0.36, 0.3, 0.24)
	for cover in [0.25, 0.55, 1.0]:
		var kk: float = 1.0 - T.PAINT_SNOW * float(cover)
		for r in regions:
			var under := 0  # samples where the snow shows more than the paint
			var under_p := 0
			for i in 64:  # the snow's own depth over the region, as the land lays it (patches): 0..1
				var depth := (i + 0.5) / 64.0
				var land := Vector3(0.3, 0.35, 0.2).lerp(snow_rgb, depth * float(cover))
				var dec := land
				var c := Vector3.ZERO
				var a := 0.0
				for m in regions[r]:
					dec = dec.lerp(paint_rgb, float(m) * kk)
					var al: float = float(m) * kk
					c = paint_rgb * al + c * (1.0 - al)
					a = al + a * (1.0 - al)
				var pnt := land * (1.0 - a) + c
				under += 1 if dec.distance_to(snow_rgb) < dec.distance_to(paint_rgb) else 0
				under_p += 1 if pnt.distance_to(snow_rgb) < pnt.distance_to(paint_rgb) else 0
			_check(under == under_p, "snow cover %.2f, %s: snow showing on %d of 64 as decals, %d of 64 painted" % [cover, r, under, under_p])
	# 5. Vegetation inside each kept town's square, this bake against `--baseline`.
	var here := _plants_in_squares(baked)
	print("GROUND-PAINT plants in squares %s: %s" % [baked, here])
	_check(int(here.get("_scanned", 0)) > 0, "the count reads the bake's plants (%d scanned)" % int(here.get("_scanned", 0)))
	here.erase("_scanned")
	if baseline != "":
		# A bake before this change is counted in its own tree (its kept files name each other under res://baked/):
		# its counts as JSON (town tile key -> plants inside its square), or a bake dir this tree can read.
		var before: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(baseline)) if baseline.ends_with(".json") else _plants_in_squares(baseline)
		print("GROUND-PAINT plants in squares %s: %s" % [baseline, before])
		before.erase("_scanned")
		for t in before:
			_check(here.has(t) and int(here[t]) == int(before[t]), "town %s: plants inside its square %d, baseline %d" % [t, int(here.get(t, -1)), int(before[t])])
	# 7. Snow lost between a frame pair of one held world.
	if pair.size() == 2:
		_snow_pair(pair[0], pair[1])
	print("GROUND-PAINT fails=%d" % fails)
	quit()


## The before frame's snow pixels that are not snow in the after frame, as a share, the interface masked (top bar, left
## edge, bottom panel, town card), over the whole frame and the lower-left quadrant on its own.
func _snow_pair(before_path: String, after_path: String) -> void:
	var b := Image.load_from_file(before_path)
	var a := Image.load_from_file(after_path)
	if b == null or a == null or b.get_size() != a.get_size():
		_check(false, "snow pair %s, %s: two frames of one size" % [before_path, after_path])
		return
	var w := b.get_width()
	var h := b.get_height()
	var nb := [0, 0]
	var lost := [0, 0]
	for y in range(0, h, 2):
		var fy := float(y) / h
		if fy < 0.07 or fy > 0.84:
			continue
		for x in range(0, w, 2):
			var fx := float(x) / w
			if fx < 0.08 or (fx > 0.61 and fx < 0.86 and fy > 0.32 and fy < 0.55):
				continue
			if not _snow(b.get_pixel(x, y)):
				continue
			var ll := 1 if fx < 0.5 and fy >= 0.5 else 0
			nb[0] += 1
			nb[1] += ll
			if not _snow(a.get_pixel(x, y)):
				lost[0] += 1
				lost[1] += ll
	for i in 2:
		var share := float(lost[i]) / maxf(float(nb[i]), 1.0)
		_check(share < SNOW_LOST, "snow pair, %s: %.3f of the before frame's snow lost (%d px), under %.2f" % [["whole frame", "lower-left"][i], share, nb[i], SNOW_LOST])


static func _snow(c: Color) -> bool:
	var mx := maxf(c.r, maxf(c.g, c.b))
	return c.r * 0.299 + c.g * 0.587 + c.b * 0.114 > 0.8 and (mx - minf(c.r, minf(c.g, c.b))) / maxf(mx, 1e-6) < 0.15


## Each kept town (its tile key) -> how many plants and trees of every kept scene stand inside its square (towns.gd
## square_r round its centre): woods, towns, farms, roadside, dressing, grass. Transforms walked by hand (out of the tree).
func _plants_in_squares(dir: String) -> Dictionary:
	var squares := {}
	var tdir := dir.path_join("towns")
	if DirAccess.dir_exists_absolute(tdir):
		for f in DirAccess.get_files_at(tdir):
			if not f.ends_with(".scn"):
				continue
			var ps := load(tdir.path_join(f)) as PackedScene
			if ps == null:
				continue
			var n := ps.instantiate() as Node3D
			squares[f.get_slice("_", 0) + "_" + f.get_slice("_", 1)] = [n.transform.origin, float(n.get_meta("square_r", 0.75))]
			n.free()
	var counts := {}
	for t in squares:
		counts[t] = 0
	for sub in ["realm", "towns", "farms", "roadside", "dressing", "dressed", "grass"]:
		var d := dir.path_join(sub)
		if not DirAccess.dir_exists_absolute(d):
			continue
		for f in DirAccess.get_files_at(d):
			if not f.ends_with(".scn"):
				continue
			var ps := load(d.path_join(f)) as PackedScene
			if ps == null:
				continue
			var root := ps.instantiate()
			for mm in root.find_children("*", "MultiMeshInstance3D", true, false):
				# A batch (batch.gd) keeps its copies in xfs and packs an empty MultiMesh: read the list, never the renderer's.
				var copies: Array = []
				if mm.get("xfs") is Array and not (mm.get("xfs") as Array).is_empty():
					copies = mm.get("xfs")
				elif (mm as MultiMeshInstance3D).multimesh and (mm as MultiMeshInstance3D).multimesh.transform_format == MultiMesh.TRANSFORM_3D:
					var m: MultiMesh = (mm as MultiMeshInstance3D).multimesh
					for i in m.instance_count:
						copies.append(m.get_instance_transform(i))
				if copies.is_empty():
					continue
				var g := Transform3D.IDENTITY
				var at: Node = mm
				while at != null:
					if at is Node3D:
						g = (at as Node3D).transform * g
					at = at.get_parent()
				counts["_scanned"] = int(counts.get("_scanned", 0)) + copies.size()
				for xf: Transform3D in copies:
					var p: Vector3 = g * xf.origin
					for t in squares:
						var c: Vector3 = squares[t][0]
						if Vector2(p.x - c.x, p.z - c.z).length() < float(squares[t][1]):
							counts[t] += 1
			root.free()
	return counts
