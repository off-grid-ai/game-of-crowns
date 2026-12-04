#include "goc_native.h"

#include <godot_cpp/classes/geometry2d.hpp>
#include <godot_cpp/classes/script.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <unordered_map>
#include <utility>
#include <vector>

using namespace godot;

namespace {

const double WAYS_GRID = 1.0; // nav_world.gd WAYS_GRID

inline int floori_d(double v) { return (int)std::floor(v); }

inline uint64_t cell_key(int x, int z) { return ((uint64_t)(uint32_t)x << 32) | (uint32_t)z; }

// Geometry2D.get_closest_point_to_segment, as the engine has it (core/math/geometry_2d.h).
inline Vector2 closest_on_segment(const Vector2 &q, const Vector2 &s0, const Vector2 &s1) {
	Vector2 p = q - s0;
	Vector2 n = s1 - s0;
	real_t l2 = n.length_squared();
	if (l2 < 1e-20f) {
		return s0;
	}
	real_t d = n.dot(p) / l2;
	if (d <= 0.0f) {
		return s0;
	} else if (d >= 1.0f) {
		return s1;
	}
	return s0 + n * d;
}

// Geometry3D.get_triangle_barycentric_coords, as the engine has it (core/math/geometry_3d.h).
inline Vector3 barycentric(const Vector3 &a, const Vector3 &b, const Vector3 &c, const Vector3 &pos) {
	const Vector3 v0 = b - a;
	const Vector3 v1 = c - a;
	const Vector3 v2 = pos - a;
	const real_t d00 = v0.dot(v0);
	const real_t d01 = v0.dot(v1);
	const real_t d11 = v1.dot(v1);
	const real_t d20 = v2.dot(v0);
	const real_t d21 = v2.dot(v1);
	const real_t denom = (d00 * d11 - d01 * d01);
	if (denom == 0) {
		return Vector3();
	}
	const real_t v = (d11 * d20 - d01 * d21) / denom;
	const real_t w = (d00 * d21 - d01 * d20) / denom;
	const real_t u = 1.0f - v - w;
	return Vector3(u, v, w);
}

} // namespace

void GocNative::_bind_methods() {
	ClassDB::bind_static_method("GocNative", D_METHOD("ways_faces", "open", "ways"), &GocNative::ways_faces);
	ClassDB::bind_static_method("GocNative", D_METHOD("lift", "q", "a", "b", "c"), &GocNative::lift);
	ClassDB::bind_static_method("GocNative", D_METHOD("ford", "q", "fords"), &GocNative::ford);
	ClassDB::bind_static_method("GocNative", D_METHOD("in_order", "polys"), &GocNative::in_order);
	ClassDB::bind_static_method("GocNative", D_METHOD("split", "kind", "faces", "fords", "terrain", "deep"), &GocNative::split);
}

// NavWorld._lift: GDScript's floats are doubles, so the height is summed in double and stored as the Vector3's float.
Vector3 GocNative::lift(const Vector2 &q, const Vector3 &a, const Vector3 &b, const Vector3 &c) {
	Vector3 w = barycentric(Vector3(a.x, 0, a.z), Vector3(b.x, 0, b.z), Vector3(c.x, 0, c.z), Vector3(q.x, 0, q.y));
	double y = (double)a.y * (double)w.x + (double)b.y * (double)w.y + (double)c.y * (double)w.z;
	return Vector3(q.x, (real_t)y, q.y);
}

// NavWorld._ford.
bool GocNative::ford(const Vector2 &q, const Array &fords) {
	const int64_t n = fords.size();
	for (int64_t i = 0; i < n; i++) {
		const Array f = fords[i];
		const Vector2 s0 = f[0];
		const Vector2 s1 = f[1];
		if ((double)q.distance_to(closest_on_segment(q, s0, s1)) <= (double)f[2]) {
			return true;
		}
	}
	return false;
}

// NavWorld._in_order: snapped to the centimetre, sorted by var_to_str of each outline (the engine's own text).
Array GocNative::in_order(const Array &polys) {
	std::vector<std::pair<String, PackedVector2Array>> keyed;
	keyed.reserve(polys.size());
	const int64_t n = polys.size();
	for (int64_t k = 0; k < n; k++) {
		const PackedVector2Array poly = polys[k];
		PackedVector2Array snapped;
		snapped.resize(poly.size());
		const Vector2 *src = poly.ptr();
		Vector2 *dst = snapped.ptrw();
		for (int64_t i = 0; i < poly.size(); i++) {
			dst[i] = src[i].snapped(Vector2(0.01, 0.01));
		}
		keyed.emplace_back(UtilityFunctions::var_to_str(snapped), snapped);
	}
	std::sort(keyed.begin(), keyed.end(), [](const auto &a, const auto &b) { return a.first < b.first; });
	Array out;
	for (const auto &e : keyed) {
		out.append(e.second);
	}
	return out;
}

// NavWorld.ways_faces: the land's triangles cut to the ways' outlines (the engine's Clipper via Geometry2D), each
// piece lifted onto its triangle, wound as Recast wants. Same grid, same visiting order, same output order.
PackedVector3Array GocNative::ways_faces(const PackedVector3Array &open, const Array &ways) {
	PackedVector3Array out;
	const int64_t nw = ways.size();
	if (nw == 0) {
		return out;
	}
	Geometry2D *geo = Geometry2D::get_singleton();
	std::vector<PackedVector2Array> polys(nw);
	std::vector<Rect2> boxes(nw);
	std::unordered_map<uint64_t, std::vector<int32_t>> grid;
	for (int64_t k = 0; k < nw; k++) {
		polys[k] = ways[k];
		const PackedVector2Array &w = polys[k];
		if (w.is_empty()) {
			continue;
		}
		Vector2 lo = w[0];
		Vector2 hi = w[0];
		const Vector2 *p = w.ptr();
		for (int64_t i = 0; i < w.size(); i++) {
			lo = lo.min(p[i]);
			hi = hi.max(p[i]);
		}
		boxes[k] = Rect2(lo, hi - lo);
		const int x0 = floori_d((double)lo.x / WAYS_GRID), x1 = floori_d((double)hi.x / WAYS_GRID);
		const int z0 = floori_d((double)lo.y / WAYS_GRID), z1 = floori_d((double)hi.y / WAYS_GRID);
		for (int x = x0; x <= x1; x++) {
			for (int z = z0; z <= z1; z++) {
				grid[cell_key(x, z)].push_back((int32_t)k);
			}
		}
	}
	std::vector<int64_t> seen(nw, -1);
	const Vector3 *f = open.ptr();
	const int64_t nf = open.size();
	for (int64_t i = 0; i < nf - 2; i += 3) {
		const Vector3 a = f[i];
		const Vector3 b = f[i + 1];
		const Vector3 c = f[i + 2];
		PackedVector2Array tri;
		tri.resize(3);
		tri.set(0, Vector2(a.x, a.z));
		tri.set(1, Vector2(b.x, b.z));
		tri.set(2, Vector2(c.x, c.z));
		const Rect2 tb = Rect2(tri[0], Vector2()).expand(tri[1]).expand(tri[2]);
		const Vector2 end = tb.get_end();
		const int x0 = floori_d((double)tb.position.x / WAYS_GRID), x1 = floori_d((double)end.x / WAYS_GRID);
		const int z0 = floori_d((double)tb.position.y / WAYS_GRID), z1 = floori_d((double)end.y / WAYS_GRID);
		for (int x = x0; x <= x1; x++) {
			for (int z = z0; z <= z1; z++) {
				auto at = grid.find(cell_key(x, z));
				if (at == grid.end()) {
					continue;
				}
				for (int32_t k : at->second) {
					if (seen[k] == i) {
						continue;
					}
					seen[k] = i;
					if (!boxes[k].intersects(tb)) {
						continue;
					}
					TypedArray<PackedVector2Array> pieces = geo->intersect_polygons(tri, polys[k]);
					for (int64_t pi = 0; pi < pieces.size(); pi++) {
						const PackedVector2Array piece = pieces[pi];
						const PackedInt32Array idx = geo->triangulate_polygon(piece);
						const int32_t *ix = idx.ptr();
						const Vector2 *pp = piece.ptr();
						for (int64_t t = 0; t < idx.size() - 2; t += 3) {
							const Vector3 p0 = lift(pp[ix[t]], a, b, c);
							const Vector3 p1 = lift(pp[ix[t + 1]], a, b, c);
							const Vector3 p2 = lift(pp[ix[t + 2]], a, b, c);
							// Clockwise seen from above (Godot's source-face winding), or Recast bakes a ceiling.
							if ((p1 - p0).cross(p2 - p0).y > 0.0f) {
								out.push_back(p0);
								out.push_back(p2);
								out.push_back(p1);
							} else {
								out.push_back(p0);
								out.push_back(p1);
								out.push_back(p2);
							}
						}
					}
				}
			}
		}
	}
	return out;
}

// NavWorld._split, with terrain.gd's tile_at and in_river read natively from its arrays (taken once per call).
Dictionary GocNative::split(const StringName &kind, const PackedVector3Array &faces, const Array &fords, Object *terrain, double deep) {
	ERR_FAIL_NULL_V(terrain, Dictionary());
	Ref<Script> script = terrain->get_script();
	ERR_FAIL_COND_V(script.is_null(), Dictionary());
	const Dictionary consts = script->get_script_constant_map();
	const double sea = consts["SEA_LEVEL"];
	const double dry = sea + (double)consts["DRY_ABOVE"];
	const double tile = consts["TILE"];
	const PackedStringArray tiles = terrain->get("_tiles");
	const int64_t width = terrain->get("width");
	const int64_t w1 = terrain->get("_w1");
	const int64_t h1 = terrain->get("_h1");
	const PackedByteArray river = terrain->get("_river");
	const int64_t lpu = terrain->get("land_per_unit");
	const int64_t rw = terrain->get("_rw");
	const int64_t rh = terrain->get("_rh");
	const int64_t wet_from = terrain->get("_wet_from");
	const String lake_name = "Lake";
	const StringName water_kind = "water";
	const StringName walk_kind = "walk";
	const bool is_water = kind == water_kind;
	const uint8_t *rv = river.ptr();
	const String *tv = tiles.ptr();

	PackedVector3Array open;
	PackedVector3Array river_faces;
	PackedVector3Array water;
	const Vector3 *f = faces.ptr();
	const int64_t nf = faces.size();
	for (int64_t i = 0; i < nf - 2; i += 3) {
		const Vector3 a = f[i];
		const Vector3 b = f[i + 1];
		const Vector3 c = f[i + 2];
		const Vector3 m = (a + b + c) / 3.0f;
		if (is_water) {
			if (a.y < deep && b.y < deep && c.y < deep) {
				water.push_back(Vector3(a.x, sea, a.z));
				water.push_back(Vector3(b.x, sea, b.z));
				water.push_back(Vector3(c.x, sea, c.z));
			}
			continue;
		}
		bool lake = false;
		if (!tiles.is_empty()) {
			int64_t tx = floori_d((double)m.x / tile);
			int64_t ty = floori_d((double)m.z / tile);
			tx = tx < 0 ? 0 : (tx > w1 ? w1 : tx);
			ty = ty < 0 ? 0 : (ty > h1 ? h1 : ty);
			lake = tv[ty * width + tx] == lake_name;
		}
		if (a.y <= dry || b.y <= dry || c.y <= dry || lake) {
			continue; // the sea or a lake
		}
		bool in_river = false;
		if (!river.is_empty()) {
			int64_t x = (int64_t)((double)m.x * (double)lpu);
			int64_t z = (int64_t)((double)m.z * (double)lpu);
			x = x < 0 ? 0 : (x >= rw ? rw - 1 : x);
			z = z < 0 ? 0 : (z >= rh ? rh - 1 : z);
			in_river = (int64_t)rv[z * rw + x] >= wet_from;
		}
		if (in_river && !ford(Vector2(m.x, m.z), fords)) {
			if (kind != walk_kind) {
				river_faces.push_back(a);
				river_faces.push_back(b);
				river_faces.push_back(c);
			}
			continue;
		}
		open.push_back(a);
		open.push_back(b);
		open.push_back(c);
	}
	Dictionary out;
	if (is_water) {
		out[StringName("ways")] = water;
		return out;
	}
	out[StringName("open")] = open;
	if (!river_faces.is_empty()) {
		out[StringName("river")] = river_faces;
	}
	return out;
}
