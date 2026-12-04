extends SceneTree
## Guard: no flag in the air (Mac 2026-12-04, Kingsmere's castle: "the flag is just floating in the fucking air"; a
## pennant over a round tower with nothing joining it to the roof, a banner standing on the bailey's ground with no
## pole, another floating beside the keep's door). Kingsmere is built from the town_build fixture as main.gd builds
## it and its castle dressed as castle_life.gd dresses it; then every standard it flies (heraldry.gd standard: a pole
## from its node's origin up) has its pole's foot checked against what stands under it: the highest surface under
## the foot (a ray down through the town's own meshes, its castle's among them, and the land's height) must lie
## within TOL of the foot. A foot above it floats; a foot below it is buried in a roof with the flag over the peak.
## Then the bailey: no wall hanging (the kit's Banner_1 / Banner_2, a cloth on a wall bracket) stands in the yard.
## Prints FLAG lines; exits 1 on a fail.   godot --headless --path realm -s res://tools/flag_pole_probe.gd

const FIX := "res://tools/fixtures/town_build_%s.json"
const WAIT_S := 240.0
const M := preload("res://scripts/world_units.gd").M
const TOL := 0.3 * M  # how far a pole's foot may stand off the surface under it (30 cm)
const REACH := 40.0 * M  # how far above and below the foot the ray looks

var fail := 0
var _tris := {}  # mesh -> TriangleMesh
var _what := ""  # what the last _top_under found highest


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, WAIT_S + 120.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("FLAG %s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		fail += 1


func _run() -> void:
	var map: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIX % "map"))
	var world: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIX % "world"))
	map["land"]["file"] = ProjectSettings.globalize_path("res://").path_join("../" + String(map["land"]["file"])).simplify_path()
	var crown: Dictionary = {}
	for c: Dictionary in world.get("cities", []):
		if String(c.get("title", c.get("name", ""))) == "Kingsmere":
			crown = c
	world["cities"] = [crown]
	var store: Node = load("res://scripts/awareness.gd").new()
	root.add_child(store)
	await process_frame
	store.dispatch(store.SYNC, {"world": world})
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	await terrain.build(map)
	preload("res://scripts/ground.gd").terrain = terrain
	var towns: Node3D = load("res://scripts/towns.gd").new()
	towns.terrain = terrain
	root.add_child(towns)
	towns.sync(store.houses_by_id())
	towns.ensure(int(crown["id"]))
	var t0 := Time.get_ticks_msec()
	while (Time.get_ticks_msec() - t0) < WAIT_S * 1000.0:
		await process_frame
		var t: Dictionary = towns.towns.get(int(crown["id"]), {})
		if not t.is_empty() and is_instance_valid(t.get("node")) and not towns.building():
			break
	var town: Node3D = (towns.towns.get(int(crown["id"]), {}) as Dictionary).get("node")
	_check(town != null, "Kingsmere stood")
	var castle: Node3D = town.get_node_or_null("Castle") if town else null
	_check(castle != null, "its castle stood")
	if castle == null:
		quit(1)
		return
	# The castle dressed as castle_life.gd dresses it in the game (its tick: _dress), with the game's parts it reads.
	var main := Node.new()
	var src := GDScript.new()
	src.source_code = "extends Node\nvar towns\nvar terrain\nvar awareness\nvar scenes\n"
	src.reload()
	main.set_script(src)
	main.set("towns", towns)
	main.set("terrain", terrain)
	main.set("awareness", store)
	root.add_child(main)
	var life: Node3D = load("res://scripts/castle_life.gd").new()
	life.main = main  # never added to the tree: its tick (guards, torches) is not this probe's
	life._dress(int(crown["id"]), town, castle)
	await process_frame
	var flags := 0
	for b: Node in town.find_children("*", "Node3D", true, false):
		var cloth := b.get_node_or_null("Banner")
		if cloth == null or not (cloth is MeshInstance3D):
			continue
		var pole: CylinderMesh = null
		for c in b.get_children():
			if c is MeshInstance3D and (c as MeshInstance3D).mesh is CylinderMesh:
				pole = (c as MeshInstance3D).mesh
		if pole == null:
			continue
		flags += 1
		var foot: Vector3 = (b as Node3D).global_position
		var seat := _seat_of(b, town)
		var top := _top_under(seat, foot, pole.bottom_radius, terrain, b)
		var off := (foot.y - top) / M
		_check(absf(foot.y - top) <= TOL, "%s: its pole's foot %s the surface under it, %s (%.2f m %s; pole %.1f m)" % [
				town.get_path_to(b), "stands on" if absf(off) <= TOL / M else ("floats over" if off > 0.0 else "is buried under"), _what,
				absf(off), "above" if off > 0.0 else "below", pole.height / M])
	_check(flags >= 5, "the castle flies its standards: %d (its keep and towers)" % flags)
	# No wall hanging stands loose in the bailey (dressing.json bailey rows of props/Banner_*).
	var loose: Array = (preload("res://scripts/data.gd").value("dressing", "bailey", []) as Array).filter(func(r): return String(r[0]).begins_with("props/Banner_"))
	_check(loose.is_empty(), "no wall hanging (props/Banner_*: a cloth on a wall bracket, no pole) stands in the bailey: %d" % loose.size())
	print("FLAG %s" % ("PASS" if fail == 0 else "FAIL %d" % fail))
	quit(1 if fail > 0 else 0)


## What a flag's pole may stand on: the realm map's seat (MapSeat, its own stand-in) for its own standard, else the
## town without it.
func _seat_of(b: Node, town: Node3D) -> Node3D:
	var n := b.get_parent()
	while n != null and n != town:
		if n.name == "MapSeat":
			return n as Node3D
		n = n.get_parent()
	return town


## The highest surface under `foot`: the land, and every mesh of `holder` (not a standard's own pole and cloth, not
## the realm map's seat when the holder is the town) a ray down through the foot and four points round the pole hits.
func _top_under(holder: Node3D, foot: Vector3, r: float, terrain: Node3D, own: Node) -> float:
	var top := -INF if holder.name == "MapSeat" else float(terrain.height_at(foot.x, foot.z))
	_what = "the land"
	var rays: Array[Vector3] = [Vector3.ZERO]
	for k in 4:
		rays.append(Vector3(cos(k * PI / 2.0), 0, sin(k * PI / 2.0)) * maxf(r, 0.002))
	for mi: MeshInstance3D in holder.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or mi.mesh is CylinderMesh or mi.name == "Banner" or own.is_ancestor_of(mi):
			continue
		if holder.name != "MapSeat" and _under_map_seat(mi, holder):
			continue
		if mi.visibility_range_begin > 0.0:
			continue  # a far stand-in, not what is seen up close
		var ab := mi.global_transform * mi.get_aabb()
		if foot.x < ab.position.x - r or foot.x > ab.end.x + r or foot.z < ab.position.z - r or foot.z > ab.end.z + r:
			continue
		if not _tris.has(mi.mesh):
			_tris[mi.mesh] = mi.mesh.generate_triangle_mesh()
		var tm: TriangleMesh = _tris[mi.mesh]
		if tm == null:
			continue
		var inv := mi.global_transform.affine_inverse()
		for o in rays:
			var hit: Dictionary = tm.intersect_segment(inv * (foot + o + Vector3.UP * REACH), inv * (foot + o - Vector3.UP * REACH))
			if not hit.is_empty() and (mi.global_transform * (hit["position"] as Vector3)).y > top:
				top = (mi.global_transform * (hit["position"] as Vector3)).y
				_what = String(holder.get_path_to(mi))
	return top


func _under_map_seat(n: Node, town: Node3D) -> bool:
	var p := n.get_parent()
	while p != null and p != town:
		if p.name == "MapSeat":
			return true
		p = p.get_parent()
	return false
