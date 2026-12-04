#[compute]
#version 450
// Jobs.heights (2026-12-03, Mac: "can't you create some singleton that just uses multithreading and delegates to the
// GPU?"): the land's height at many world points in one dispatch, so no frame walks a terrain.height_at loop.
// The same bilinear read as terrain.gd _land_height and Jobs.sample_heights (a cell's value sits at its centre).
// local_size_x matches data/jobs.json gpu_group (64).

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, std430) restrict readonly buffer Params { float p[]; } params;  // w, h, per_unit, count
layout(set = 0, binding = 1, std430) restrict readonly buffer Grid { float v[]; } grid;  // w * h, row-major
layout(set = 0, binding = 2, std430) restrict readonly buffer Points { vec2 xz[]; } points;  // world x, z
layout(set = 0, binding = 3, std430) restrict writeonly buffer Heights { float h[]; } heights;

void main() {
	uint i = gl_GlobalInvocationID.x;
	uint n = uint(params.p[3]);
	if (i >= n) {
		return;
	}
	int w = int(params.p[0]);
	int hh = int(params.p[1]);
	float per_unit = params.p[2];
	vec2 at = points.xz[i];
	float x = clamp(at.x * per_unit - 0.5, 0.0, float(w) - 1.001);
	float z = clamp(at.y * per_unit - 0.5, 0.0, float(hh) - 1.001);
	int x0 = int(x);
	int z0 = int(z);
	float fx = x - float(x0);
	float fz = z - float(z0);
	float top = mix(grid.v[z0 * w + x0], grid.v[z0 * w + x0 + 1], fx);
	float bottom = mix(grid.v[(z0 + 1) * w + x0], grid.v[(z0 + 1) * w + x0 + 1], fx);
	heights.h[i] = mix(top, bottom, fz);
}
