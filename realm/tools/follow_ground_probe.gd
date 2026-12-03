extends SceneTree
## Guards "the men don't respect the up-down of the terrain" (Mac 2026-12-03, a field battle: men floating on dips and
## sunk on rises). A man stepping toward his mark (army.gd _follow) stands on the land where he is, not at his mark's
## height. A regiment on a slope (rising 0.5 a unit along x), a man 1 unit off his mark: after a step his feet are on
## the slope under him, within a hair. Headless, no realm.
##   godot --headless --path realm -s res://tools/follow_ground_probe.gd

class Realm extends Node:
	var terrain: Node3D


class Slope extends Node3D:
	var width := 64
	func height_at(x: float, _z: float) -> float:
		return 0.5 * x


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 60.0)
	_run.call_deferred()


func _run() -> void:
	var Footing := preload("res://scripts/ground.gd")
	var slope := Slope.new()
	root.add_child(slope)
	Footing.terrain = slope
	var realm := Realm.new()
	realm.terrain = slope
	root.add_child(realm)
	var army: Node3D = load("res://scripts/army.gd").new(realm, 1)
	root.add_child(army)
	var node := Node3D.new()
	army.add_child(node)
	node.global_position = Vector3(0.0, 0.0, 0.0)
	var vat: MultiMeshInstance3D = preload("res://addons/godot_vat/vat_multi_mesh_instance_3d.gd").new()
	vat.multimesh = MultiMesh.new()
	vat.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	vat.multimesh.instance_count = 1
	node.add_child(vat)
	# His mark at x=1 (ground 0.5); he stands at x=0 (ground 0) and steps toward it.
	var r := {"node": node, "vat": vat, "marks": PackedVector3Array([Vector3(1.0, 0.5, 0.0)]), "yaws": PackedFloat32Array([0.0]),
		"sizes": PackedFloat32Array([1.0]), "tall_k": 1.0, "men_at": PackedVector3Array([Vector3(0.0, 0.5, 0.0)]),
		"men_yaw": PackedFloat32Array([0.0]), "men_world": PackedVector3Array([Vector3(0.0, 0.5, 0.0)])}
	await process_frame
	army.call("_follow", r, 0.5)
	var at: Vector3 = (r["men_at"] as PackedVector3Array)[0]
	var ground := slope.height_at(at.x, at.z)
	var ok := at.x > 0.0 and at.x < 1.0 and absf(at.y - ground) < 0.001
	print("FOLLOW_GROUND %s: he stands at x %.3f, feet %.3f, the land %.3f" % ["PASS" if ok else "FAIL", at.x, at.y, ground])
	quit(0 if ok else 1)
