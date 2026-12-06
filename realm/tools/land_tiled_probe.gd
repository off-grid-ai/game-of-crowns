extends SceneTree
## Headless proof for W1 (land family, 2026-12-06): a field's tiled ground asked through terrain.tiled_soon (land_use.gd
## _ground_of, roadside.gd hamlets) is drawn on a worker, never on the main thread, and its pixels (mipmaps included)
## are byte for byte the ones tiled() draws in place (GAME_PRACTICES G4: a paced update keeps the same result).
##   cd realm && godot --headless --path . -s tools/land_tiled_probe.gd   -> "LAND-TILED fails=0"
func _init() -> void:
	var T: GDScript = load("res://scripts/terrain.gd")
	var t: Node3D = T.new()
	root.add_child(t)
	var src := "res://assets/ground/terrain3d/dirt-paint.png"
	var fails := 0
	for c in [[4, 6, "plaza"], [3, 5, "round"], [2, 9, "track"], [1, 7, "paved"], [2, 2, ""]]:
		var first: Texture2D = t.tiled_soon(src, c[0], c[1], c[2])  # the call a strip makes: returns at once
		var polls := 0
		var tex := first
		while tex == null and t.tiled_drawing(src, c[0], c[1], c[2]):
			OS.delay_msec(5)  # a frame
			polls += 1
			tex = t.tiled_soon(src, c[0], c[1], c[2])
		var here: Image = T._tiled_image(T._source_image(src), c[0], c[1], c[2], T._tiled_knobs())
		var same: bool = tex is ImageTexture and here.get_data() == (tex as ImageTexture).get_image().get_data()
		var ok: bool = first == null and polls > 0 and same
		print("LAND-TILED %s deferred=%s polls=%d same=%s" % [c, first == null, polls, same])
		fails += 0 if ok else 1
	print("LAND-TILED drawn_off=%d drawn_here=%d" % [t.tiled_drawn_off, t.tiled_drawn_here])
	if t.tiled_drawn_off != 5 or t.tiled_drawn_here != 0:
		fails += 1
	print("LAND-TILED fails=%d" % fails)
	t.queue_free()
	quit()
