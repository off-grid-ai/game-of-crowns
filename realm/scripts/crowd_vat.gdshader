shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
// The far crowd (vat_crowd.gd): a townsman past people.json lod.vat drawn as one instance of his body's batch, his clip
// skinned here on the GPU from the body's baked bone animation (tools/crowd_vat_bake.gd). 2026-12-03, Mac: "the RTX
// PRO 6000 does the work; crowds must be cheap on the CPU without losing the look": no skeleton posed, no
// AnimationTree blended on the CPU, for anyone past that distance.
// 2026-12-03, second pass (144 fps on Finest, nobody may tell him from the near): the body's own mesh at full detail,
// skinned by its four strongest binds from a texture of bind matrices per frame (30 fps, frames interpolated), and a
// change of move crossfaded over people.json vat.xfade as the near state machine blends (the previous clip's numbers
// ride in the instance). What he holds or wears on a bone (a tool, a shield, the tabard) is the same shader on its
// own batch: bone_col names the bone's matrix and `rigid` the attachment's place on it.
// His cloth is dyed as near (cloth_dye.gdshader's maths and uniform names, copied from his own material).
// Per instance (vat_crowd.gd _put_inst):
//   INSTANCE_CUSTOM  x when the clip started (world_time), y frames a second (negative: played once, held at the end),
//                    z, w the same for the clip he is blending from
//   COLOR            r the clip's index + 256 x the previous clip's index, g when the blend began (world_time),
//                    b the dye's sRGB bytes packed (r * 65536 + g * 256 + b; exact in a float), a how much dye is laid on

global uniform float world_time;  // the realm's clock (world_clock.gd), stopped while paused
uniform sampler2D anim_map : filter_nearest, repeat_disable;  // RGBAH: a row a frame, three texels (matrix rows) a bind
uniform sampler2D clip_map : filter_nearest, repeat_disable;  // RGF: each clip's first frame and frames, by index
uniform int tall = 1;  // rows in a block of frames; more frames wrap into the next block of `width` columns
uniform int width = 3;
uniform int bone_col = -1;  // an attachment's bone column; -1: the skinned body (binds from CUSTOM0, weights CUSTOM1)
uniform mat4 rigid = mat4(1.0);  // an attachment's place in its bone's bind space
uniform float xfade = 0.2;  // seconds a change of move blends over (people.json vat.xfade)
uniform float seen_to = 0.0;  // > 0: not drawn past this from the lens (a hand's tool, people.json held_seen_to)
uniform float rollover = 3600.0;  // world_time wraps here (rendering/limits/time/time_rollover_secs)

uniform vec4 albedo : source_color = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D texture_mask : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D texture_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float normal_scale = 1.0;
uniform bool use_normal = false;
uniform sampler2D texture_roughness : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 roughness_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float roughness : hint_range(0.0, 1.0) = 1.0;
uniform sampler2D texture_metallic : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 metallic_channel = vec4(1.0, 0.0, 0.0, 0.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float specular : hint_range(0.0, 1.0) = 0.5;
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
uniform float alpha_cut = 0.0;
uniform bool dye_mul = false;

varying flat vec4 dye;

void rows_at(int col, int f, out vec4 r0, out vec4 r1, out vec4 r2) {
	ivec2 p = ivec2(col + (f / tall) * width, f % tall);
	r0 = texelFetch(anim_map, p, 0);
	r1 = texelFetch(anim_map, p + ivec2(1, 0), 0);
	r2 = texelFetch(anim_map, p + ivec2(2, 0), 0);
}

// The blend of a clip's matrices for these columns and weights at this moment: the two baked frames either side of it
// mixed, the influences summed.
void pose(int clip, float start, float rate, vec4 cols, vec4 weights, out vec4 r0, out vec4 r1, out vec4 r2) {
	vec2 cf = texelFetch(clip_map, ivec2(clip, 0), 0).xy;
	float count = max(cf.y, 1.0);
	float since = world_time - start;
	if (since < 0.0) {
		since += rollover;
	}
	bool loop = rate >= 0.0;
	float t = since * abs(rate);
	float f = loop ? mod(t, count) : min(t, count - 1.0);
	float fl = floor(f);
	float nx = loop ? mod(fl + 1.0, count) : min(fl + 1.0, count - 1.0);
	int f0 = int(cf.x + fl);
	int f1 = int(cf.x + nx);
	float a = f - fl;
	r0 = vec4(0.0);
	r1 = vec4(0.0);
	r2 = vec4(0.0);
	for (int k = 0; k < 4; k++) {
		float w = weights[k];
		if (w <= 0.0) {
			continue;
		}
		int col = int(cols[k] + 0.5);
		vec4 a0; vec4 a1; vec4 a2; vec4 b0; vec4 b1; vec4 b2;
		rows_at(col, f0, a0, a1, a2);
		rows_at(col, f1, b0, b1, b2);
		r0 += w * mix(a0, b0, a);
		r1 += w * mix(a1, b1, a);
		r2 += w * mix(a2, b2, a);
	}
}

vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

void vertex() {
	if (seen_to > 0.0 && distance(MODEL_MATRIX[3].xyz, INV_VIEW_MATRIX[3].xyz) > seen_to) {
		VERTEX = vec3(0.0);  // every vertex on one point: nothing drawn
	} else {
		vec4 c = INSTANCE_CUSTOM;
		int both = int(COLOR.r + 0.5);
		vec4 cols = bone_col >= 0 ? vec4(float(bone_col), 0.0, 0.0, 0.0) : CUSTOM0 * 3.0;
		vec4 weights = bone_col >= 0 ? vec4(1.0, 0.0, 0.0, 0.0) : CUSTOM1;
		vec4 r0; vec4 r1; vec4 r2;
		pose(both % 256, c.x, c.y, cols, weights, r0, r1, r2);
		float since = world_time - COLOR.g;
		if (since < 0.0) {
			since += rollover;
		}
		float w = xfade > 0.0 ? clamp(since / xfade, 0.0, 1.0) : 1.0;
		if (w < 1.0) {
			vec4 p0; vec4 p1; vec4 p2;
			pose(both / 256, c.z, c.w, cols, weights, p0, p1, p2);
			w = w * w * (3.0 - 2.0 * w);  // eased, as the state machine's blend reads
			r0 = mix(p0, r0, w);
			r1 = mix(p1, r1, w);
			r2 = mix(p2, r2, w);
		}
		vec4 v = rigid * vec4(VERTEX, 1.0);
		vec3 n = mat3(rigid) * NORMAL;
		vec3 tg = mat3(rigid) * TANGENT;
		VERTEX = vec3(dot(r0, v), dot(r1, v), dot(r2, v));
		NORMAL = normalize(vec3(dot(r0.xyz, n), dot(r1.xyz, n), dot(r2.xyz, n)));
		TANGENT = normalize(vec3(dot(r0.xyz, tg), dot(r1.xyz, tg), dot(r2.xyz, tg)));
		vec3 bn = mat3(rigid) * BINORMAL;
		BINORMAL = normalize(vec3(dot(r0.xyz, bn), dot(r1.xyz, bn), dot(r2.xyz, bn)));
	}
	UV = UV * uv1_scale.xy + uv1_offset.xy;
	int p = int(COLOR.b + 0.5);
	dye = vec4(srgb_to_linear(vec3(float((p >> 16) & 255), float((p >> 8) & 255), float(p & 255)) / 255.0), COLOR.a);
}

void fragment() {
	vec4 base = albedo * texture(texture_albedo, UV);
	if (alpha_cut > 0.0 && base.a < alpha_cut) {
		discard;
	}
	vec3 laid = dye_mul ? mix(base.rgb, base.rgb * dye.rgb, dye.a) : mix(base.rgb, dye.rgb, dye.a);
	ALBEDO = mix(base.rgb, laid, texture(texture_mask, UV).r);
	ROUGHNESS = dot(texture(texture_roughness, UV), roughness_channel) * roughness;
	METALLIC = dot(texture(texture_metallic, UV), metallic_channel) * metallic;
	SPECULAR = specular;
	if (use_normal) {
		NORMAL_MAP = texture(texture_normal, UV).rgb;
		NORMAL_MAP_DEPTH = normal_scale;
	}
}
