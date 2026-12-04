#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string_name.hpp>

namespace godot {

// The game's hot pure math, native. Every method is static and holds no state: safe to call from any thread
// (nav_world.gd bakes on WorkerThreadPool workers). Each mirrors a NavWorld (nav_world.gd) static function exactly;
// tools/native_probe.gd checks they agree.
class GocNative : public Object {
	GDCLASS(GocNative, Object)

protected:
	static void _bind_methods();

public:
	static PackedVector3Array ways_faces(const PackedVector3Array &open, const Array &ways);
	static Vector3 lift(const Vector2 &q, const Vector3 &a, const Vector3 &b, const Vector3 &c);
	static bool ford(const Vector2 &q, const Array &fords);
	static Array in_order(const Array &polys);
	// NavWorld._split with what it reads from outside passed in: `terrain` (terrain.gd: its tiles and river mask,
	// read once per call) and `deep` (sea - ground.json nav.water.draft).
	static Dictionary split(const StringName &kind, const PackedVector3Array &faces, const Array &fords, Object *terrain, double deep);
};

} // namespace godot
