// A nature-set leaf (forest.gd leaves, leaf_material.gd): the leaf StandardMaterial3D Godot generates for these
// materials (scene/resources/material.cpp, 4.7.2), with the season's turn as one parameter instead of its detail
// layer's two one-colour textures (proposal 15, 2026-12-06). Each variant (leaf*.gdshader) sets its render_mode and
// the defines below; the uniforms carry the source material's values (leaf_material.gd from_source).
//   CUT          the leaf's alpha cut-out (TRANSPARENCY_ALPHA_SCISSOR), raised in winter to bare the crown
//   NEAR_DITHER  a crown right at the lens dissolves (realistic.gd fade_near: Godot's pixel dither distance fade)
//   MAPS         the leaf's normal and ambient occlusion maps (the woods' big pines, realistic/pines)
// What the game's leaves use and nothing more: leaf_material.gd unsupported() refuses any other leaf, and
// tools/leaf_param_probe.gd checks every leaf the game loads.
uniform vec4 albedo : source_color = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform vec4 turn : source_color = vec4(0.0);  // rgb the season's turn colour, a how much of it lies over the leaves
uniform float alpha_scissor_threshold = 0.5;
uniform float roughness : hint_range(0.0, 1.0) = 1.0;
uniform sampler2D texture_roughness : hint_roughness_r, filter_linear_mipmap, repeat_enable;
uniform vec4 roughness_texture_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float specular : hint_range(0.0, 1.0) = 0.5;
uniform sampler2D texture_metallic : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform vec4 metallic_texture_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
#ifdef MAPS
uniform sampler2D texture_normal : hint_roughness_normal, filter_linear_mipmap, repeat_enable;
uniform float normal_scale : hint_range(-16.0, 16.0) = 1.0;
uniform sampler2D texture_ambient_occlusion : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform vec4 ao_texture_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float ao_light_affect : hint_range(0.0, 1.0) = 0.0;
#endif
#ifdef NEAR_DITHER
uniform float distance_fade_min = 0.0;
uniform float distance_fade_max = 0.0;
#endif

void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy;
}

void fragment() {
	vec2 base_uv = UV;
	vec4 albedo_tex = texture(texture_albedo, base_uv);
	albedo_tex *= COLOR;  // the shade a wood's tree carries (forest.gd shade_at); a lone tree's is white
	ALBEDO = albedo.rgb * albedo_tex.rgb;
	float metallic_tex = dot(texture(texture_metallic, base_uv), metallic_texture_channel);
	METALLIC = metallic_tex * metallic;
	SPECULAR = specular;
	float roughness_tex = dot(texture(texture_roughness, base_uv), roughness_texture_channel);
	ROUGHNESS = roughness_tex * roughness;
#ifdef MAPS
	NORMAL_MAP = texture(texture_normal, base_uv).rgb;
	NORMAL_MAP_DEPTH = normal_scale;
#endif
#ifdef CUT
	ALPHA *= albedo.a * albedo_tex.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;
#endif
#ifdef NEAR_DITHER
	{
		float fade_distance = length(VERTEX);
		const vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
		float fade = clamp(smoothstep(distance_fade_min, distance_fade_max, fade_distance), 0.0, 1.0);
		if (fade < 0.001 || fade < fract(magic.z * fract(dot(FRAGCOORD.xy, magic.xy)))) {
			discard;
		}
	}
#endif
#ifdef MAPS
	AO = dot(texture(texture_ambient_occlusion, base_uv), ao_texture_channel);
	AO_LIGHT_AFFECT = ao_light_affect;
#endif
	// The season's turn, where the detail layer's MIX laid it: over everything above, by its amount.
	ALBEDO = mix(ALBEDO, turn.rgb, turn.a);
}
