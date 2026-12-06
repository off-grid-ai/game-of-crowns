extends ShaderMaterial
## A tree's or plant's leaves (forest.gd leaves, the one maker): the nature set's leaf StandardMaterial3D drawn by one
## of a few leaf shaders (leaf*.gdshader, leaf.gdshaderinc), with the season's turn as a shader parameter (proposal 15,
## Mac 2026-12-06) instead of the detail layer's two one-colour textures that were redrawn on the render thread as the
## season settled. A season changes only parameters, never the shader, so it compiles nothing.
## The season pass (terrain.gd set_season) and the snow on the leaves (_leaf_snow) read and write the same three
## things a StandardMaterial3D had: albedo_color, alpha_scissor_threshold, albedo_texture; plus the turn (set_turn).

## The variants, by cut-out, near dither and maps (leaf.gdshaderinc), only those the game's leaves make (the nature
## set's are cut out or opaque, the big pines' cut out with maps). Each is a shader file so the warm-up compiles it
## (shader_warm.gd SHADERS).
const SHADERS := {
	"": preload("res://scripts/leaf.gdshader"),
	"cut": preload("res://scripts/leaf_cut.gdshader"),
	"near": preload("res://scripts/leaf_near.gdshader"),
	"cut near": preload("res://scripts/leaf_cut_near.gdshader"),
	"cut maps": preload("res://scripts/leaf_cut_maps.gdshader"),
	"cut near maps": preload("res://scripts/leaf_cut_near_maps.gdshader"),
}

## Whether its leaves are cut out (the source's TRANSPARENCY_ALPHA_SCISSOR): the winter scissor applies only then.
@export var cut := false

var albedo_color: Color:
	get:
		return get_shader_parameter("albedo")
	set(v):
		set_shader_parameter("albedo", v)

var alpha_scissor_threshold: float:
	get:
		return get_shader_parameter("alpha_scissor_threshold")
	set(v):
		set_shader_parameter("alpha_scissor_threshold", v)

var albedo_texture: Texture2D:
	get:
		return get_shader_parameter("texture_albedo")


## The leaf material for `src` (a nature leaf StandardMaterial3D as the game has made it: its cut-out and near dither
## already set), its turn none. Null, with an error, if `src` uses a feature the leaf shaders don't draw: the probe
## (tools/leaf_param_probe.gd) checks every leaf the game loads.
static func from_source(src: BaseMaterial3D) -> ShaderMaterial:
	var odd := unsupported(src)
	if odd != "":
		push_error("LEAF %s: %s is not drawn by the leaf shaders" % [src.resource_name, odd])
		return null
	var m: ShaderMaterial = (load("res://scripts/leaf_material.gd") as GDScript).new()
	m.cut = src.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	var near := src.distance_fade_mode == BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
	var maps := src.normal_enabled
	m.shader = SHADERS[" ".join(PackedStringArray((["cut"] if m.cut else []) + (["near"] if near else []) + (["maps"] if maps else [])))]
	m.resource_name = src.resource_name
	var ch := [Vector4(1, 0, 0, 0), Vector4(0, 1, 0, 0), Vector4(0, 0, 1, 0), Vector4(0, 0, 0, 1), Vector4(0.333333, 0.333333, 0.333333, 0)]
	m.set_shader_parameter("albedo", src.albedo_color)
	m.set_shader_parameter("texture_albedo", src.albedo_texture)
	m.set_shader_parameter("turn", Color(0, 0, 0, 0))
	m.set_shader_parameter("alpha_scissor_threshold", src.alpha_scissor_threshold)
	m.set_shader_parameter("roughness", src.roughness)
	m.set_shader_parameter("texture_roughness", src.roughness_texture)
	m.set_shader_parameter("roughness_texture_channel", ch[src.roughness_texture_channel])
	m.set_shader_parameter("metallic", src.metallic)
	m.set_shader_parameter("specular", src.metallic_specular)
	m.set_shader_parameter("texture_metallic", src.metallic_texture)
	m.set_shader_parameter("metallic_texture_channel", ch[src.metallic_texture_channel])
	m.set_shader_parameter("uv1_scale", src.uv1_scale)
	m.set_shader_parameter("uv1_offset", src.uv1_offset)
	if maps:
		m.set_shader_parameter("texture_normal", src.normal_texture)
		m.set_shader_parameter("normal_scale", src.normal_scale)
		m.set_shader_parameter("texture_ambient_occlusion", src.ao_texture)
		m.set_shader_parameter("ao_texture_channel", ch[src.ao_texture_channel])
		m.set_shader_parameter("ao_light_affect", src.ao_light_affect)
	if near:
		m.set_shader_parameter("distance_fade_min", src.distance_fade_min_distance)
		m.set_shader_parameter("distance_fade_max", src.distance_fade_max_distance)
	m.next_pass = src.next_pass
	m.render_priority = src.render_priority
	for k in src.get_meta_list():
		m.set_meta(k, src.get_meta(k))
	return m


## What of `src` the leaf shaders would not draw as Godot does, or "" (the render modes are each variant's: cull off,
## Burley diffuse, Schlick-GGX specular, per-pixel, vertex colour as albedo, opaque or scissored; normal and AO maps
## together on cut-out leaves only).
static func unsupported(src: BaseMaterial3D) -> String:
	if src.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED and src.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		return "transparency %d" % src.transparency
	if src.cull_mode != BaseMaterial3D.CULL_DISABLED:
		return "cull %d" % src.cull_mode
	if src.diffuse_mode != BaseMaterial3D.DIFFUSE_BURLEY or src.specular_mode != BaseMaterial3D.SPECULAR_SCHLICK_GGX:
		return "diffuse %d / specular %d" % [src.diffuse_mode, src.specular_mode]
	if src.shading_mode != BaseMaterial3D.SHADING_MODE_PER_PIXEL or src.blend_mode != BaseMaterial3D.BLEND_MODE_MIX:
		return "shading %d / blend %d" % [src.shading_mode, src.blend_mode]
	if src.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_DISABLED and src.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER:
		return "distance fade %d" % src.distance_fade_mode
	if src.texture_filter != BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS:
		return "texture filter %d" % src.texture_filter
	if not src.vertex_color_use_as_albedo or src.vertex_color_is_srgb:
		return "vertex colour as albedo off, or sRGB"
	if src.normal_enabled != src.ao_enabled or (src.normal_enabled and src.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR):
		return "normal map %s with AO %s, cut %d (only cut-out leaves with both have a variant)" % [src.normal_enabled, src.ao_enabled, src.transparency]
	if src.ao_enabled and src.get_flag(BaseMaterial3D.FLAG_AO_ON_UV2):
		return "AO on UV2"
	for f: int in [BaseMaterial3D.FEATURE_EMISSION, BaseMaterial3D.FEATURE_RIM,
			BaseMaterial3D.FEATURE_CLEARCOAT, BaseMaterial3D.FEATURE_ANISOTROPY,
			BaseMaterial3D.FEATURE_HEIGHT_MAPPING, BaseMaterial3D.FEATURE_SUBSURFACE_SCATTERING,
			BaseMaterial3D.FEATURE_SUBSURFACE_TRANSMITTANCE, BaseMaterial3D.FEATURE_BACKLIGHT,
			BaseMaterial3D.FEATURE_REFRACTION, BaseMaterial3D.FEATURE_DETAIL, BaseMaterial3D.FEATURE_BENT_NORMAL_MAPPING]:
		if src.get_feature(f):
			return "feature %d" % f
	for f: int in BaseMaterial3D.FLAG_MAX:
		if src.get_flag(f) and f not in [BaseMaterial3D.FLAG_ALBEDO_FROM_VERTEX_COLOR, BaseMaterial3D.FLAG_USE_TEXTURE_REPEAT]:
			return "flag %d" % f
	if not src.get_flag(BaseMaterial3D.FLAG_USE_TEXTURE_REPEAT):
		return "texture repeat off"
	return ""
