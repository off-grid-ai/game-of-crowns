extends SceneTree
## Guard for the opening's ruins in the bake (2026-12-04 load gate: 601 outlines of the razed and sacked places made at
## load, none read back from the bake). ruins.gd hands a place to the ground (ground.gd stands) only once it is whole:
## its walls, its rubble and its burnt ring all stood, so the bake's read of it and play's are of the same pieces
## (handed over before its ring stood, a read saw the Stumps empty, another saw them full, and their keys never met).
## No realm: a flat stand-in for the land, one sacked and one razed mark. Checks that when each place reaches the
## ground, none of its stumps is still waiting to stand; and that a place the bake stood (ruins.gd _stood: the sacked one
## here) fells no tree at load (its land is kept felled), while a place razed in play fells its own.
## Prints CHECK lines; exits 1 on a fail.   arch -arm64 godot --headless --path realm -s res://tools/ruins_whole_probe.gd

const Ground := preload("res://scripts/ground.gd")


class Land extends Node3D:
	const TILE := 4.0
	var width := 64

	func world_pos(tx: float, ty: float) -> Vector3:
		return Vector3((tx + 0.5) * TILE, 0.0, (ty + 0.5) * TILE)

	func height_at(_x: float, _z: float) -> float:
		return 0.0

	func tile_at(_x: int, _y: int) -> String:
		return "Forest"

	var clears := 0

	func clear_around(_c: Vector3, _r: float) -> void:
		clears += 1


var _fails := 0


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var land := Land.new()
	root.add_child(land)
	var path := "res://scripts/ruins.gd"
	for a in OS.get_cmdline_user_args():  # --ruins=<a copy of ruins.gd>: its before, run from a scratch copy
		if a.begins_with("--ruins="):
			path = a.substr(8)
	var R: Script = load(path)
	if "_stood" in R:  # the bake stood the sacked place, burning: its burnt ring's land is kept felled
		R._stood = {"sack:10:10:true": true}
		R._stood_read = true
	var ruins: Node3D = R.new()
	ruins.terrain = land
	root.add_child(ruins)
	ruins.show_marks([{"kind": "sack", "x": 10, "y": 10, "turn": 37}, {"kind": "razed", "x": 20, "y": 20, "turn": 8}], 38)
	var sack_clears := -1
	var seen := {}  # place name -> stumps still waiting when the ground took it
	for f in 300:
		await process_frame
		for key in ruins._shown:
			var place: Node3D = ruins._shown[key]
			if seen.has(place.name) or not Ground._roots.has(place.get_instance_id()):
				continue
			var stumps: Node = place.get_node_or_null("Stumps")
			seen[place.name] = ruins._stumps_due.filter(func(d: Array) -> bool: return is_instance_valid(d[0]) and d[0] == stumps).size()
		if sack_clears < 0 and ruins._shown.has("sack:10:10") and ruins._stumps_due.is_empty():
			sack_clears = land.clears
		if seen.size() == 2 and ruins._stumps_due.is_empty():
			break
	_check(seen.size() == 2, "both places reached the ground (%s)" % str(seen.keys()))
	for nm in seen:
		_check(int(seen[nm]) == 0, "%s whole when the ground took it (%d stumps still waiting)" % [nm, int(seen[nm])])
	var order: Array = ruins._shown.keys()
	_check(order.size() == 2 and order[0] == "sack:10:10", "the sacked place stood first (%s)" % str(order))
	_check(sack_clears == 0, "the place the bake stood felled no tree at load (%d clears)" % sack_clears)
	_check(land.clears > 0, "the place razed in play felled its own (%d clears)" % land.clears)
	print("RUINS WHOLE %s" % ("PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(1 if _fails else 0)
