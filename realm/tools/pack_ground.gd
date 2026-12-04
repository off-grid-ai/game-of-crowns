extends SceneTree
## Packs the realm's ground from photoscans (Mac 2026-12-03: beside the castle and the houses the painted ground "looks
## really pathetic and poor ... like a joke"): each layer one Poly Haven CC0 scan (realm/data/ground.json
## layers.<layer>.scan, downloaded to assets/ground/pbr/<scan>/ at 2K: diff, disp, nor_gl, rough), packed by Terrain3D's
## own packer (Terrain3DUtil.pack_image, its Texture Prep) into the two textures Terrain3D reads per layer: albedo with
## the scan's height in alpha (layers blend by real height: grass between stones, mud in the ruts) and its OpenGL normal
## with roughness in alpha (the sun picks out every clump and stone). Writes assets/ground/terrain3d/<layer>-albedo-
## height.png and -normal-rough.png, and <layer>-paint.png (the albedo, opaque) for what is painted over the ground from
## a layer (the fields' strips, countryside.json field_ground), and the layer set the game reads (Land3D.LAYER_SET,
## layers.tres). Then run --import. tools/ground_check.gd fails a layer
## not packed from its scan.
##   godot --headless --path realm -s res://tools/pack_ground.gd
const SRC := "res://assets/ground/pbr"
const OUT := "res://assets/ground/terrain3d"
const Data := preload("res://scripts/data.gd")
const Land3D := preload("res://scripts/land3d.gd")
const SIZE := 2048  # every layer one size, format and mipmaps: Terrain3D takes a layer set only then


func _init() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var layers: Dictionary = Data.value("ground", "layers", {})
	var bad := 0
	for layer in layers:
		var scan := String((layers[layer] as Dictionary).get("scan", ""))
		var maps := {}
		for m in ["diff", "disp", "nor_gl", "rough"]:
			var img := Image.load_from_file(ProjectSettings.globalize_path(SRC.path_join("%s/%s_%s_2k.jpg" % [scan, scan, m])))
			if img == null:
				print("GROUND missing %s %s for %s" % [scan, m, layer])
				bad += 1
				break
			img.convert(Image.FORMAT_RGBA8)
			if img.get_size() != Vector2i(SIZE, SIZE):
				img.resize(SIZE, SIZE, Image.INTERPOLATE_LANCZOS)
			maps[m] = img
		if maps.size() < 4:
			continue
		var albedo: Image = Terrain3DUtil.pack_image(maps["diff"], maps["disp"], null, false, false, true, 0, 0)
		var normal: Image = Terrain3DUtil.pack_image(maps["nor_gl"], maps["rough"], null, false, false, false, 0, 0)
		var paint := (maps["diff"] as Image).duplicate() as Image
		albedo.save_png(ProjectSettings.globalize_path(OUT.path_join("%s-albedo-height.png" % layer)))
		normal.save_png(ProjectSettings.globalize_path(OUT.path_join("%s-normal-rough.png" % layer)))
		paint.save_png(ProjectSettings.globalize_path(OUT.path_join("%s-paint.png" % layer)))
		for kind in ["albedo-height", "normal-rough", "paint"]:
			_write_import(layer, kind)
		print("GROUND %s <- %s at %d" % [layer, scan, SIZE])
	_write_layer_set()
	quit(1 if bad else 0)


## The set the game reads (Land3D.LAYER_SET): Terrain3D's own texture assets, saved, one a layer in Land3D.LAYERS' order,
## each naming its two imported textures. land3d.gd reads it on Jobs' loader threads, so the textures arrive imported
## (VRAM-compressed, mipmapped) and the main thread only hands them over. Written as text naming the PNGs by path, so
## it needs no import to write.
func _write_layer_set() -> void:
	var ext := ""
	var subs := ""
	var ids: Array = []
	for i in Land3D.LAYERS.size():
		var paths: Array = Land3D.layer_textures(i)
		ext += "[ext_resource type=\"Texture2D\" path=\"%s\" id=\"a%d\"]\n" % [paths[0], i]
		ext += "[ext_resource type=\"Texture2D\" path=\"%s\" id=\"n%d\"]\n" % [paths[1], i]
		subs += "[sub_resource type=\"Terrain3DTextureAsset\" id=\"t%d\"]\nname = \"%s\"\nid = %d\nalbedo_texture = ExtResource(\"a%d\")\nnormal_texture = ExtResource(\"n%d\")\n\n" % [i, Land3D.LAYERS[i], i, i, i]
		ids.append("SubResource(\"t%d\")" % i)
	var out := FileAccess.open(ProjectSettings.globalize_path(Land3D.LAYER_SET), FileAccess.WRITE)
	out.store_string("[gd_resource type=\"Terrain3DAssets\" format=3]\n\n%s\n%s[resource]\ntexture_list = Array[Terrain3DTextureAsset]([%s])\n" % [ext, subs, ", ".join(ids)])
	out.close()
	print("GROUND set %s: %d layers" % [Land3D.LAYER_SET, Land3D.LAYERS.size()])


## The packed texture's .import: BPTC, high quality, mipmaps, the same for every layer, so Terrain3D accepts the set.
func _write_import(layer: String, kind: String) -> void:
	var dst := OUT.path_join("%s-%s.png" % [layer, kind])
	var uid := ""  # kept from the texture's last import, so a repack doesn't churn its uid
	var was := FileAccess.get_file_as_string(ProjectSettings.globalize_path(dst + ".import"))
	for line in was.split("\n"):
		if line.begins_with("uid="):
			uid = line + "\n"
	var out := FileAccess.open(ProjectSettings.globalize_path(dst + ".import"), FileAccess.WRITE)
	out.store_string("[remap]\n\nimporter=\"texture\"\ntype=\"CompressedTexture2D\"\n%s\n[deps]\n\nsource_file=\"%s\"\n\n%s" % [uid, dst, PARAMS])


const PARAMS := """[params]

compress/mode=2
compress/high_quality=true
compress/lossy_quality=0.7
compress/uastc_level=0
compress/rdo_quality_loss=0.0
compress/hdr_compression=1
compress/normal_map=0
compress/channel_pack=0
mipmaps/generate=true
mipmaps/limit=-1
roughness/mode=0
roughness/src_normal=""
process/channel_remap/red=0
process/channel_remap/green=1
process/channel_remap/blue=2
process/channel_remap/alpha=3
process/fix_alpha_border=true
process/premult_alpha=false
process/normal_map_invert_y=false
process/hdr_as_srgb=false
process/hdr_clamp_exposure=false
process/size_limit=0
detect_3d/compress_to=1
"""
