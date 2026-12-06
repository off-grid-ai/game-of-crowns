extends SceneTree
## Headless check of the square's one code path (docs/review/CENTRAL.md P3): the open spots and the coverage are worked
## out only off the frame (open_spots_off, cover_people_off); the anchors' fallbacks (_open, _stops: an anchor asked
## before _anchor_ready made its spots) take that same path and give the same answers. Printed as SQUARE lines, the same
## on main (where the fallbacks still ran the one-frame forms) and on this branch:
##   - open_spots_off and cover_people_off on a staged square;
##   - the "open" anchor (plain and covering) and the errands' "stops" anchor, each asked cold (the fallback);
##   - this branch: town_scenes.gd has no one-frame open_spots / cover_people / _off_lanes left, and _stops and _open
##     are coroutines their one caller awaits.
## Exit 1 on a failure.  godot --headless --path realm -s res://tools/square_one_path_probe.gd

var _fails := 0


## town_life.gd's place() as _stops asks it: the spot itself (the staged square has nothing to keep it off).
class Places:
	func place(_root: Node3D, p: Vector3, _r: float) -> Vector3:
		return p


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 120.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


func _square(um: float) -> Node3D:
	var r := Node3D.new()
	root.add_child(r)
	r.set_meta("paved", [[Vector2.ZERO, Vector2.ZERO, 15.0 * um]])
	r.set_meta("square_r", 15.0 * um)
	for at in [Vector3(5.0, 1.0, 0.0), Vector3(-6.0, 1.0, 4.0)]:
		var box := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(3.0 * um, 2.0 * um, 3.0 * um)
		box.mesh = bm
		r.add_child(box)
		box.position = at * um
	var life := Node3D.new()
	life.name = "Life"
	life.set_meta("standing", PackedVector2Array([Vector2(2.0, 2.0) * um, Vector2(-3.0, -1.0) * um]))
	r.add_child(life)
	return r


func _k(r: Node3D, row: Dictionary) -> Dictionary:
	return {"root": r, "life": r.get_node("Life"), "tl": Places.new(), "row": row, "census": {"cast": 2}}


func _run() -> void:
	var TS: GDScript = load("res://scripts/town_scenes.gd")
	var um: float = load("res://scripts/towns.gd").S
	await process_frame
	var names := TS.get_script_method_list().map(func(m: Dictionary) -> String: return String(m["name"]))
	var one_frame := ["open_spots", "cover_people", "_off_lanes"].filter(func(n: String) -> bool: return n in names)
	print("SQUARE one-frame forms left: %s" % [one_frame])

	var a := _square(um)
	await process_frame
	var spots: Array = await TS.call("open_spots_off", a, 4.0, 0.7)
	print("SQUARE open_spots_off %s" % [spots])
	var seeds := [Vector2(2.0, 2.0) * um, Vector2(-3.0, -1.0) * um]
	var cover: Array = await TS.call("cover_people_off", a, seeds, 8, 0.85)
	print("SQUARE cover_people_off %s" % [cover])
	_check(not spots.is_empty() and not cover.is_empty(), "the staged square has open spots (%d) and needs cover (%d)" % [spots.size(), cover.size()])

	# The anchors asked cold: no _anchor_ready before them, so each takes its fallback.
	var ts: Node = TS.new(null)
	var b := _square(um)
	await process_frame
	var k1 := _k(b, {})
	var open: Dictionary = await ts.call("_open", k1, {"apart": 4.0, "within": 0.85})
	print("SQUARE open anchor %s" % [open])
	var c := _square(um)
	await process_frame
	var k2 := _k(c, {})
	var covered: Dictionary = await ts.call("_open", k2, {"cover": true, "within": 0.85})
	print("SQUARE covering anchor %s budget %d" % [covered, int(c.get_meta("square_budget", -9))])
	var d := _square(um)
	await process_frame
	var k3 := _k(d, {"open_stops": 3, "open_apart": 6.0})
	var stops: Dictionary = await ts.call("_stops", k3)
	print("SQUARE stops anchor %s" % [stops])
	_check(not (open.get("spots", []) as Array).is_empty(), "the open anchor asked cold stands on the open spots")
	_check((stops.get("points", []) as Array).size() > 0, "the stops anchor asked cold has its stops (%d)" % (stops.get("points", []) as Array).size())

	# This branch: one path. On main the one-frame forms are still there (the lines above are the reference).
	if one_frame.is_empty():
		var src := (TS as GDScript).source_code
		_check(src.contains("await _stops(") or src.contains("await _anchor("), "the anchors' one caller awaits them")
	else:
		print("NOTE the one-frame forms are still on this tree: the SQUARE lines are the reference")
	ts.free()
	for r in [a, b, c, d]:
		root.remove_child(r)
		r.free()
	print("square one path probe: %d failures" % _fails)
	quit(1 if _fails > 0 else 0)
