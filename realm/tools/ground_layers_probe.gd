extends SceneTree
## Guards "the ground's layers are built ahead, never on the main thread" (frame report 2026-12-04: resume.land3d:layers,
## one 622 ms frame at load, the twenty 2K layer textures decoded, converted to RGBA8, mipmapped and uploaded at run
## time). Passes when land3d.gd's build() reads the prebuilt layer set (Land3D.LAYER_SET, written by
## tools/pack_ground.gd) on Jobs' loader threads and does no image work of its own; the set is Terrain3D's texture
## assets, one a layer in LAYERS' order, each naming two imported textures that Godot compresses for the GPU with
## mipmaps; and the set reads on a loader thread, the main thread only asking and taking it. Headless.
##   godot --headless --path realm -s res://tools/ground_layers_probe.gd [-- --src=<another land3d.gd, for a before-run>]

const Jobs := preload("res://scripts/jobs.gd")
const SRC := "res://scripts/land3d.gd"
## Image work that belongs in the packer, never in the game's load.
const BANNED := ["Image.load_from_file", ".convert(", "generate_mipmaps", "ImageTexture.create_from_image",
	"_layer_image", "_layer_texture", "ResourceLoader.load("]

var bad := 0


func _fail(msg: String) -> void:
	print("GROUND_LAYERS FAIL " + msg)
	bad += 1


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 120.0)
	var src_path := SRC
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--src="):
			src_path = a.trim_prefix("--src=")
	var src := FileAccess.get_file_as_string(src_path)
	var at := src.find("\nfunc build(")
	var next := RegEx.create_from_string("\\n(static )?func ").search(src, at + 1) if at >= 0 else null
	var body := src.substr(at, (next.get_start() if next else src.length()) - at) if at >= 0 else ""
	if body == "":
		_fail("land3d.gd has no build()")
	for b in BANNED:
		if b in body:
			_fail("land3d.gd build() does image work on the main thread: %s" % b)
	var plain_load := RegEx.create_from_string("(?<![A-Za-z_.])load\\(")  # a blocking read of its own (preload is the compiler's)
	if plain_load.search(body):
		_fail("land3d.gd build() reads a resource on the main thread: %s" % plain_load.search(body).get_string())
	for b in ["_layer_image", "_layer_texture"]:
		if ("func " + b) in src:
			_fail("land3d.gd still has the run-time path %s" % b)
	if not ("Jobs.request(LAYER_SET)" in body and "Jobs.take(LAYER_SET)" in body):
		_fail("land3d.gd build() does not read the layer set on Jobs' loader threads")
	var Land3D: Script = load(src_path)
	var path := String(Land3D.get("LAYER_SET")) if "LAYER_SET" in Land3D.get_script_constant_map() else ""
	if path == "" or not FileAccess.file_exists(path):
		_fail("no prebuilt layer set (Land3D.LAYER_SET '%s'; run tools/pack_ground.gd)" % path)
		_done()
		return
	# The set read the game's way: asked on the main thread, read on a loader thread, taken when it is there.
	var t0 := Time.get_ticks_usec()
	Jobs.request(path)
	var ask_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var waited := 0
	while Jobs.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS and waited < 6000:
		OS.delay_msec(5)
		waited += 5
	t0 = Time.get_ticks_usec()
	var res := Jobs.take(path)
	var take_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var set_res := res as Terrain3DAssets
	if set_res == null:
		_fail("%s is not Terrain3D's texture assets (%s)" % [path, res])
		_done()
		return
	var layers: Array = Land3D.get("LAYERS")
	if set_res.get_texture_count() != layers.size():
		_fail("the set has %d layers, LAYERS %d" % [set_res.get_texture_count(), layers.size()])
	for i in layers.size():
		var ta := set_res.get_texture_asset(i)
		if ta == null or ta.name != layers[i]:
			_fail("layer %d is %s, not %s" % [i, ta.name if ta else "missing", layers[i]])
			continue
		for tex: Texture2D in [ta.albedo_texture, ta.normal_texture]:
			if not tex is CompressedTexture2D:
				_fail("%s: %s is not an imported texture" % [layers[i], tex])
				continue
			var imp := ConfigFile.new()
			imp.load(tex.resource_path + ".import")
			if int(imp.get_value("params", "compress/mode", 0)) != 2 or not bool(imp.get_value("params", "mipmaps/generate", false)) \
					or not bool((imp.get_value("remap", "metadata", {}) as Dictionary).get("vram_texture", false)):
				_fail("%s: %s is not imported VRAM-compressed with mipmaps" % [layers[i], tex.resource_path])
	if ask_ms > 5.0 or take_ms > 5.0:
		_fail("the main thread spent %.1f ms asking, %.1f ms taking (the read belongs on the loader)" % [ask_ms, take_ms])
	print("GROUND_LAYERS set %s: %d layers, asked in %.2f ms, taken in %.2f ms on the main thread" % [path, set_res.get_texture_count(), ask_ms, take_ms])
	_done()


func _done() -> void:
	print("GROUND_LAYERS %s: %d problems" % ["PASS" if bad == 0 else "FAIL", bad])
	quit(1 if bad else 0)
