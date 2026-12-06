// A nature-set leaf, near dither (leaf.gdshaderinc; leaf_material.gd picks the variant).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;
#define NEAR_DITHER
#include "res://scripts/leaf.gdshaderinc"
