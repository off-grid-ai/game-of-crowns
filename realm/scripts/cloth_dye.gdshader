shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
// A cast body's cloth dyed through its mask, on the GPU (2026-12-03, Mac: "everything that can go to the GPU goes
// there; nothing heavy on the main thread; the look must not drop"). people._mask_dye cost 19 ms a frame in play:
// it made a StandardMaterial3D, a 4x4 Image and an ImageTexture per dye, so every colour was its own material and
// nothing batched. Now one material per (body material, mask) is shared by everyone wearing that body, and a man's
// dye is a per-instance value (GeometryInstance3D.set_instance_shader_parameter("dye", ...)).
// The maths copies the StandardMaterial3D it replaces: albedo = albedo_color (lifted) * albedo map; the detail
// layer's MIX or MUL blend with the dye's alpha as its strength; laid on where the mask (on UV) is white; normal,
// roughness and metallic maps as the source material had them; the near fade dithered as Realistic.fade_near did.

uniform vec4 albedo : source_color = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D texture_mask : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D texture_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float normal_scale = 1.0;
uniform sampler2D texture_roughness : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 roughness_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float roughness : hint_range(0.0, 1.0) = 1.0;
uniform sampler2D texture_metallic : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 metallic_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float specular : hint_range(0.0, 1.0) = 0.5;
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
uniform float alpha_cut = 0.0;  // the source's alpha scissor threshold; 0: drawn solid
uniform bool dye_mul = false;  // people.json cloth.cast_dye mode "mul": the dye multiplied into the cloth, not laid over it
uniform float fade_gone = 0.08;  // people.json near_fade: within this of the lens the body is gone
uniform float fade_solid = 0.18;  // ...and beyond this fully there

// rgb: the dye; a: how much of it is laid on (cast_dye strength or livery_strength).
instance uniform vec4 dye : source_color = vec4(1.0, 1.0, 1.0, 0.0);

void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy;
}

void fragment() {
	vec4 base = albedo * texture(texture_albedo, UV);
	if (alpha_cut > 0.0 && base.a < alpha_cut) {
		discard;
	}
	vec3 laid = dye_mul ? mix(base.rgb, base.rgb * dye.rgb, dye.a) : mix(base.rgb, dye.rgb, dye.a);
	ALBEDO = mix(base.rgb, laid, texture(texture_mask, UV).r);
	NORMAL_MAP = texture(texture_normal, UV).rgb;
	NORMAL_MAP_DEPTH = normal_scale;
	ROUGHNESS = dot(texture(texture_roughness, UV), roughness_channel) * roughness;
	METALLIC = dot(texture(texture_metallic, UV), metallic_channel) * metallic;
	SPECULAR = specular;
	// The near fade, dithered as BaseMaterial3D's DISTANCE_FADE_PIXEL_DITHER (interleaved gradient noise).
	const vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
	float fade = clamp(smoothstep(fade_gone, fade_solid, length(VERTEX)), 0.0, 1.0);
	if (fade < 0.001 || fade < fract(magic.z * fract(dot(FRAGCOORD.xy, magic.xy)))) {
		discard;
	}
}
