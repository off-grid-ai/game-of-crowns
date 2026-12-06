// A nature-set leaf, cut out, near dither (leaf.gdshaderinc; leaf_material.gd picks the variant).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;
#define CUT
#define NEAR_DITHER
#include "res://scripts/leaf.gdshaderinc"
