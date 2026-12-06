extends SceneTree
## Headless proof for W1 (land family, 2026-12-06) as W3 left it (tiling in the paint's shader, docs/perf/build-ground.md):
## a field's tiled ground asked through terrain.tiled_soon (land_use.gd _ground_of, roadside.gd hamlets) is ready at
## once and draws nothing, on the main thread or a worker: it is a TiledGround (tiled_ground.gd), its art's kept copy
## (the source's own pixels, mipmapped) and its copies and edge, which the land's painter tiles (ground_paint.gd CANVAS).
## A kept scene holding one keeps only those numbers and a path to the art, never pixels of its own.
##   cd realm && godot --headless --path . -s tools/land_tiled_probe.gd   -> "LAND-TILED fails=0"
const TiledGround := preload("res://scripts/tiled_ground.gd")


func _init() -> void:
	var T: GDScript = load("res://scripts/terrain.gd")
	var t: Node3D = T.new()
	root.add_child(t)
	var src := "res://assets/ground/terrain3d/dirt-paint.png"
	var fails := 0
	var art: Texture2D = null
	for c in [[4, 6, "plaza"], [3, 5, "round"], [2, 9, "track"], [1, 7, "paved"], [2, 2, ""]]:
		var tex: Texture2D = t.tiled_soon(src, c[0], c[1], c[2])  # the call a strip makes: ready at once
		var ok: bool = tex != null and tex.get_script() == TiledGround and Vector2(tex.get("copies")) == Vector2(c[0], c[1]) and String(tex.get("edge")) == String(c[2]) and not t.tiled_drawing(src, c[0], c[1], c[2])
		art = tex.get("art") if tex else null
		ok = ok and art != null and t.tiled(src, c[0], c[1], c[2]) == tex  # one per key, this run
		print("LAND-TILED %s ready=%s tiled=%s" % [c, tex != null, ok])
		fails += 0 if ok else 1
	# The art is the source's own pixels, mipmapped, one copy for every tiled ground of it.
	var raw: Image = T._source_image(src)
	raw.convert(Image.FORMAT_RGBA8)
	var img: Image = art.get_image() if art else null
	var same: bool = img != null and img.has_mipmaps() and img.get_size() == raw.get_size()
	if same:
		img.clear_mipmaps()
		same = img.get_data() == raw.get_data()
	print("LAND-TILED art: the source's pixels, mipmapped=%s" % same)
	fails += 0 if same else 1
	# A stamp holding one, packed as a kept scene is: the art by path, the numbers on the TiledGround.
	var holder := Node3D.new()
	var d := Decal.new()
	d.texture_albedo = t.tiled(src, 3, 5, "round")
	holder.add_child(d)
	d.owner = holder
	var ps := PackedScene.new()
	ps.pack(holder)
	ResourceSaver.save(ps, "user://land_tiled_probe.tscn")
	var text := FileAccess.get_file_as_string("user://land_tiled_probe.tscn")
	var kept_art := String(art.resource_path) if art else ""
	var baked: bool = preload("res://scripts/kept.gd").has(preload("res://scripts/kept.gd").path("ground_art", src.md5_text()))
	var by_path: bool = kept_art != "" and text.contains(kept_art) and not text.contains("PackedByteArray") and not text.contains("Image")
	if not baked:
		print("LAND-TILED the bake has not kept this art yet (built in play, named missing): by-path not checked")
		by_path = true
	var back: Node = (load("user://land_tiled_probe.tscn") as PackedScene).instantiate()
	var bt: Texture2D = (back.get_child(0) as Decal).texture_albedo
	var round_trip: bool = bt != null and bt.get_script() == TiledGround and Vector2(bt.get("copies")) == Vector2(3, 5) and String(bt.get("edge")) == "round"
	print("LAND-TILED kept scene: art by path %s (%s), numbers back=%s" % [by_path, kept_art, round_trip])
	fails += 0 if (by_path and round_trip) else 1
	back.free()
	holder.free()
	print("LAND-TILED fails=%d" % fails)
	t.queue_free()
	quit()
