extends SceneTree
## Guards "they are just standing in the middle of the fucking castle" (Mac 2026-12-03: the King's host at ease in
## Kingsmere's square on a new reign). Every load places the hosts before the towns in view rise, so army.gd
## _outside_walls found no town and the host stood where it was told: the square. A host is stood at a town's centre
## while no town stands, then the town rises (towns.gd calls host_views town_stood): the host must end outside the
## town's reach. Headless, no realm.
##   godot --headless --path realm -s res://tools/host_outside_probe.gd

class Flat extends Node3D:
	var width := 64
	var height := 64
	const TILE := 1.0
	var built := true
	func height_at(_x: float, _z: float) -> float:
		return 0.0
	func is_land(_x: float, _z: float) -> bool:
		return true


class Towns extends Node:
	var towns := {}


class Realm extends Node:
	var terrain: Node3D
	var towns: Node


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 60.0)
	_run.call_deferred()


func _run() -> void:
	var Footing := preload("res://scripts/ground.gd")
	var flat := Flat.new()
	root.add_child(flat)
	Footing.terrain = flat
	var realm := Realm.new()
	realm.terrain = flat
	realm.towns = Towns.new()
	realm.add_child(realm.towns)
	root.add_child(realm)
	var army: Node3D = load("res://scripts/army.gd").new(realm, 1)
	root.add_child(army)
	await process_frame
	var centre := Vector3(20.0, 0.0, 20.0)
	army.call("_stand_on_tile", centre, 0.0)
	var before: Vector3 = army.get("_field")
	# The town rises round where it stands: its reach 3 units (towns.gd root meta reach).
	var town := Node3D.new()
	town.set_meta("reach", 3.0)
	realm.add_child(town)
	town.global_position = centre
	realm.towns.towns[7] = {"node": town}
	army.call("town_stood", town)
	var after: Vector3 = army.get("_field")
	var out := Vector2(after.x - centre.x, after.z - centre.z).length()
	var ok := Vector2(before.x - centre.x, before.z - centre.z).length() < 3.0 and out > 3.0
	print("HOST_OUTSIDE %s: before the town %.2f from its centre, after %.2f (reach 3)" % ["PASS" if ok else "FAIL", Vector2(before.x - centre.x, before.z - centre.z).length(), out])
	quit(0 if ok else 1)
