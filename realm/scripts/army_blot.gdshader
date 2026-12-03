shader_type spatial;
// A soft round shadow under each soldier (Warcraft III's unit shadow): the men past the sun's shadow reach still
// stand on the land, not pasted on it (Mac 2026-12-03: "they always run half inside the ground"). One quad a man,
// one draw a regiment (army.gd _blots); data/army.json blot.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

uniform float strength = 0.45;  // how dark the middle is
uniform float soft = 0.55;  // the share of the radius the edge fades over

void fragment() {
	float r = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = vec3(0.0);
	ALPHA = strength * (1.0 - smoothstep(1.0 - soft, 1.0, r));
}
