extends SceneTree
## Guards "the separate render thread drops glyph uploads" (2026-12-03, rendering/driver/threads/thread_model=2: 32
## "p_image is empty" errors in _texture_2d_update, no GDScript backtrace). Godot's text server writes each new glyph
## into its atlas Image in place and hands that same Image to ImageTexture.update; with rendering on its own thread
## the upload runs later, and a glyph written meanwhile copies the atlas (copy-on-write), the Image reading empty
## for the copy's span, so the render thread drops that upload (a letter missing until the atlas changes again).
## With mipmaps on, the text server hands the render thread a fresh copy it never writes to again: no race.
## Windowed, on the virtual screen:
##   DISPLAY=:99 godot --path realm --render-thread separate -s res://tools/glyph_upload_probe.gd
## Prints the font's generate_mipmaps (MIPS=0|1 in the environment picks it) and how many atlas uploads failed, read
## from Godot's own log, so a run with MIPS=0 shows the race and MIPS=1 its absence.

func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 80.0)
	_run.call_deferred()


func _run() -> void:
	var mips := OS.get_environment("MIPS") != "0"
	var font := (load("res://assets/fonts/Geist.ttf") as FontFile).duplicate() as FontFile
	font.generate_mipmaps = mips
	var box := VBoxContainer.new()
	root.add_child(box)
	var labels: Array[Label] = []
	for i in 30:
		var l := Label.new()
		l.add_theme_font_override("font", font)
		l.add_theme_font_size_override("font_size", 12 + i)
		box.add_child(l)
		labels.append(l)
	# New glyphs every frame in thirty sizes: each draw dirties an atlas the render thread may still be uploading.
	for f in 200:
		for i in labels.size():
			var s := ""
			for k in 12:
				s += char(0x41 + ((f * 13 + i * 7 + k * 31) % 900))
			labels[i].text = s
		await process_frame
	print("GLYPHS mipmaps=%s render thread %d: count the _texture_2d_update errors above (0 expected with mipmaps)" % [mips, ProjectSettings.get_setting("rendering/driver/threads/thread_model")])
	quit(0)
