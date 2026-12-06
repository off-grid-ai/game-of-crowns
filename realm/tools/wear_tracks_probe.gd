extends SceneTree
## Headless proof for STUDIO_BAR.md S1 (wear.gd, a host's track): the route's query is answered on a Jobs worker,
## never on the main thread, and the patches it wears are byte for byte the ones the old main-thread path wore (its
## route answered here, its bands laid as brushes: GAME_PRACTICES G4, G16). Also checks band_ops is the old _band.
##   cd realm && godot --headless --path . -s tools/wear_tracks_probe.gd   -> "WEAR-TRACKS fails=0"
const Wear := preload("res://scripts/wear.gd")
const NavWorld := preload("res://scripts/nav_world.gd")
const Jobs := preload("res://scripts/jobs.gd")
var fails := 0


func _init() -> void:
	_run.call_deferred()


## The old _band, as it stood before S1 (the reference).
static func _old_band(a: Vector3, b: Vector3, half: float, amount: float, hold: bool, out: Array) -> void:
	var n := maxi(1, ceili(a.distance_to(b) / maxf(half * 0.7, 0.1)))
	for i in n + 1:
		out.append([a.lerp(b, float(i) / n), half, amount / sqrt(float(n) * 0.2 + 1.0), hold])


func _check(what: String, ok: bool) -> void:
	print("WEAR-TRACKS %s %s" % [what, "ok" if ok else "FAIL"])
	fails += 0 if ok else 1


func _run() -> void:
	# 1. The recipe: band_ops is the old _band, brush for brush.
	var same := true
	for c in [[Vector3(1, 0, 2), Vector3(9, 0, 4), 0.5, 0.45, true], [Vector3(-3, 1, 7), Vector3(-3.2, 0, 7.1), 0.3, 0.15, false]]:
		var a: Array = []
		var b: Array = []
		Wear.band_ops(c[0], c[1], c[2], c[3], c[4], a)
		_old_band(c[0], c[1], c[2], c[3], c[4], b)
		same = same and a == b
	_check("band_ops==old_band", same)
	# 2. A navigation map the size of a few patches: one flat square, 2 units a cell, a wall of nothing in it.
	var map := NavigationServer3D.map_create()
	NavigationServer3D.map_set_cell_size(map, 0.25)
	NavigationServer3D.map_set_active(map, true)
	var region := NavigationServer3D.region_create()
	NavigationServer3D.region_set_map(region, map)
	var mesh := NavigationMesh.new()
	mesh.cell_size = 0.25
	mesh.vertices = PackedVector3Array([Vector3(0, 0, 0), Vector3(40, 0, 0), Vector3(40, 0, 40), Vector3(0, 0, 40)])
	var q := NavigationPathQueryParameters3D.new()
	q.map = map
	q.start_position = Vector3(3, 0, 3)
	q.target_position = Vector3(30, 0, 21)
	var route := PackedVector3Array()
	for winding in [PackedInt32Array([0, 3, 2, 1]), PackedInt32Array([0, 1, 2, 3])]:  # whichever face is up
		mesh.clear_polygons()
		mesh.add_polygon(winding)
		NavigationServer3D.region_set_navigation_mesh(region, mesh)
		for i in 120:  # the map's iteration built (async on the server's own thread)
			await physics_frame
			if NavigationServer3D.map_get_iteration_id(map) > 0 and not NavWorld.answer(q).is_empty():
				break
		route = NavWorld.answer(q)
		if not route.is_empty():
			break
	_check("route answered (%d points)" % route.size(), route.size() >= 2)
	# 3. Before: the route answered here and its bands laid as brushes. After: the track op, answered on a worker.
	var half := 0.6 * 0.5
	var amount := 0.05 * 3.0
	var cfg := {"step": 0.012, "grow": 0.002, "floor": 0.6}
	var before_ops: Array = [[Vector3(3, 0, 3), 0.9, 0.05, false]]  # the host's camp brush, as _facts lays it first
	for i in route.size() - 1:
		_old_band(route[i], route[i + 1], half, amount, false, before_ops)
	var after_ops: Array = [[Vector3(3, 0, 3), 0.9, 0.05, false], [Wear.TRACK, q, half, amount]]
	var before := Wear.Pixels.new()
	var b_out: Dictionary = before.lay(before_ops, [], true, cfg)
	var after := Wear.Pixels.new()
	var main_before := Wear.tracks_answered_main
	var t: Jobs.Ticket = Jobs.start("wear", func() -> Dictionary: return after.lay(after_ops, [], true, cfg), "wear tracks probe")
	while not t.done():
		await process_frame
	var a_out: Dictionary = t.result
	_check("answered on a worker (%d) none on main (%d)" % [Wear.tracks_answered, Wear.tracks_answered_main - main_before],
		Wear.tracks_answered == 1 and Wear.tracks_answered_main == main_before)
	var keys_same: bool = (b_out["changed"] as Dictionary).keys() == (a_out["changed"] as Dictionary).keys()
	var bytes_same := keys_same
	var worn := 0
	for k in b_out["changed"]:
		bytes_same = bytes_same and (b_out["changed"][k] as Image).get_data() == (a_out["changed"][k] as Image).get_data()
		for v in (b_out["changed"][k] as Image).get_data():
			worn += 1 if v not in [0, 255] else 0
	_check("same patches (%d) same bytes, %d worn bytes" % [(b_out["changed"] as Dictionary).size(), worn], bytes_same and worn > 0)
	# 4. A track whose query can't be answered (null: the map not ready) lays nothing, as an empty route did.
	var b2 := Wear.Pixels.new()
	var a2 := Wear.Pixels.new()
	var b2_out: Dictionary = b2.lay([[Vector3(5, 0, 5), 0.9, 0.05, false]], [], true, cfg)
	var a2_out: Dictionary = a2.lay([[Vector3(5, 0, 5), 0.9, 0.05, false], [Wear.TRACK, null, half, amount]], [], true, cfg)
	var same2: bool = (b2_out["changed"] as Dictionary).keys() == (a2_out["changed"] as Dictionary).keys()
	for k in b2_out["changed"]:
		same2 = same2 and (b2_out["changed"][k] as Image).get_data() == (a2_out["changed"][k] as Image).get_data()
	_check("no route, no bands", same2)
	NavigationServer3D.free_rid(region)
	NavigationServer3D.free_rid(map)
	print("WEAR-TRACKS fails=%d" % fails)
	quit(1 if fails > 0 else 0)
