extends SceneTree
## Probe: the roads and the roadside come out the same however the frames are paced (Mac: the same world every time; three
## bakes kept 53, 24 and 35 roadside sites). The baseline realm (tools/bake.gd opening_world, its towns read back as
## kept) has its roads routed afresh on the navigation's workers and painted, and its opening stood (farms, ruins,
## roadside) as tools/bake.gd stands it, twice: once with a second a frame to spend, once with a few milliseconds (so
## routes, paints and sites land on very different frames). Every road's beds, decals and verges and every roadside
## site's record must be the same, in the same order. Headless; read-only on res://baked (routes it asks are kept in the
## player's copy, user://kept).
##   godot --headless --path realm -s res://tools/roads_order_probe.gd
## Prints CHECK lines and "ROADS ORDER PASS" or "ROADS ORDER FAIL n"; quits 0/1 (2 on the watchdog).

const Bake := preload("res://tools/bake.gd")
const Roads := preload("res://scripts/roads.gd")
const Roadside := preload("res://scripts/roadside.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Ground := preload("res://scripts/ground.gd")
const WAIT_MS := 600000

var _fails := 0


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 1500.0)
	_run.call_deferred()


func _run() -> void:
	Roads.fresh = true
	Roads.keeping = true  # each painting noted (_done), as the bake notes them
	Roadside.fresh = true
	ViewTier.loading = true
	ViewTier.tool_tier = ViewTier.FAR
	var world := Bake.opening_world("aldmere")
	var map := Bake.opening_map("aldmere")
	var a := await _pass(world, map, 1000.0)
	var b := await _pass(world, map, 2.0)
	for k in ["beds", "decals", "verges", "paintings", "sites"]:
		var same := str(a[k]) == str(b[k])
		_check("%s the same in both passes (%d / %d)" % [k, (a[k] as Array).size(), (b[k] as Array).size()], same and not (a[k] as Array).is_empty())
		if not same:
			for i in mini((a[k] as Array).size(), (b[k] as Array).size()):
				if str(a[k][i]) != str(b[k][i]):
					print("  first difference at %d:\n    fast: %s\n    slow: %s" % [i, str(a[k][i]).left(300), str(b[k][i]).left(300)])
					break
	print("ROADS ORDER PASS" if _fails == 0 else "ROADS ORDER FAIL %d" % _fails)
	quit(0 if _fails == 0 else 1)


func _check(what: String, ok: bool) -> void:
	print("CHECK %s: %s" % [what, "PASS" if ok else "FAIL"])
	if not ok:
		_fails += 1


## One realm stood with `ms` a frame to spend (ViewTier.LOAD_MS): its towns read back, its roads laid as tools/bake.gd
## lays them, its opening stood; what came of it, then all of it taken down.
func _pass(world: Dictionary, map: Dictionary, ms: float) -> Dictionary:
	ViewTier.LOAD_MS = ms
	var t0 := Time.get_ticks_msec()
	var store: Node = load("res://scripts/awareness.gd").new()
	root.add_child(store)
	await process_frame
	store.dispatch(store.SYNC, {"world": world})
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	var towns: Node3D = load("res://scripts/towns.gd").new()
	towns.terrain = terrain
	Ground.towns = towns
	Ground.terrain = terrain
	await terrain.build(map)
	root.add_child(towns)
	towns.sync(store.houses_by_id())
	while towns.building() and Time.get_ticks_msec() - t0 < WAIT_MS:
		await process_frame
	var NavWorld := load("res://scripts/nav_world.gd")
	var nav: Node = NavWorld.new()
	root.add_child(nav)
	var roads: Node3D = Roads.new()
	roads.terrain = terrain
	root.add_child(roads)
	NavWorld.start(terrain, roads)
	roads.sync()
	await process_frame
	roads.kings_road()
	while not roads.laid() and Time.get_ticks_msec() - t0 < WAIT_MS:
		await process_frame
	_check("roads laid at %.0f ms a frame (%.0f s)" % [ms, (Time.get_ticks_msec() - t0) / 1000.0], roads.laid())
	var per := {}
	for owner in roads.get("_paths"):
		per[owner] = (roads.get("_paths")[owner] as Array).size()
	print("ROADS stretches by owner: %s; great roads asked %d" % [per, (roads.get("_ways") as Dictionary).size()])
	# The opening stood as tools/bake.gd stand_opening stands it (farms, ruins, roadside), waited on until the roadside
	# stands whole (roadside.gd stood) rather than its fixed ten minutes.
	var land: Node3D = load("res://scripts/countryside.gd").new()
	land.terrain = terrain
	land.roads = roads
	land.towns = towns
	root.add_child(land)
	await land.build(store.rec("cities", []))
	var ruins: Node3D = load("res://scripts/ruins.gd").new()
	ruins.terrain = terrain
	root.add_child(ruins)
	ruins.show_marks(world.get("marks", []), int(world.get("turn", 0)))
	var main := Bake.Opening.new()
	main.terrain = terrain
	main.towns = towns
	main.roads = roads
	main.countryside = land
	root.add_child(main)
	var rs: Node = Roadside.new(main)
	main.add_child(rs)
	var t1 := Time.get_ticks_msec()
	while not (rs.stood() and roads.laid()) and Time.get_ticks_msec() - t1 < 180000:
		await process_frame
	rs.set_process(false)
	var stood: Array = [land, ruins, main]

	_check("roadside stood at %.0f ms a frame (%d sites, %.0f s)" % [ms, (rs.get("_sites") as Array).size(), (Time.get_ticks_msec() - t1) / 1000.0], rs.stood() and not (rs.get("_sites") as Array).is_empty())
	var out := _look(roads, rs)
	NavWorld.stop()
	Ground.towns = null
	Ground.terrain = null
	for n in stood + [roads, nav, towns, terrain, store]:
		root.remove_child(n)
		n.queue_free()
	await process_frame
	await process_frame
	return out


func _look(roads: Node3D, rs: Node) -> Dictionary:
	var beds: Array = []
	var owners: Array = (roads.get("_paths") as Dictionary).keys()
	owners.sort()
	for owner in owners:
		for st in roads.get("_paths")[owner]:
			beds.append(str([owner, st[0], st[1], st[2], st[4]]))
	var decals: Array = []
	var verges: Array = []
	var paintings: Array = []
	for d in roads.get("_done"):
		if is_instance_valid(d[1]):
			paintings.append(String(d[0]).get_file())
			for c in (d[1] as Node).get_children():
				if c is Decal and not c.is_queued_for_deletion():
					decals.append(str([(c as Decal).global_transform, (c as Decal).size]))
			verges.append_array((d[1] as Node).get_meta("verges", []).map(func(x) -> String: return str(x)))
	paintings.sort()
	decals.sort()
	verges.sort()
	var sites: Array = []
	if rs:
		for s in rs.get("_sites"):
			sites.append(str(Roadside._site_record(s)))
	return {"beds": beds, "decals": decals, "verges": verges, "paintings": paintings, "sites": sites}
