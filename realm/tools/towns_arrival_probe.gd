extends SceneTree
## Headless check of the towns-arriving fixes (docs/perf/spikes-towns.md; ISSUES T5, T10, T21, T22): each paced or
## worker path gives the same answer as the one-frame path it replaced (GAME_PRACTICES G4), and the work it moved is
## off the main thread or skipped when its inputs are unchanged.
##   - open_spots_off and cover_people_off on a staged square equal their steps run here in a row on the main thread
##     (the one-frame forms they replaced, retired in CENTRAL.md P3; G4); their pure parts ran on the worker pool, not
##     the main thread (counted by thread id);
##   - NavGround.warm leaves the same outlines a synchronous outlines() reads, kept under the layout's key, so the next
##     outlines() is a cache hit (no walk);
##   - the town part's layout key leaves the Life out: a Life added or put in place of another does not ask the whole
##     town to be walked again; a town piece added still does (P9 / G6);
##   - the square's census read from its meta (square_budget, square_m2) is not worked out again (_square_off).
## Exit 1 on a failure.  godot --headless --path realm -s res://tools/towns_arrival_probe.gd

const NavGround := preload("res://scripts/nav_ground.gd")
var fails := 0


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _town(um: float) -> Node3D:
	var root := Node3D.new()
	get_root().add_child(root)
	root.set_meta("paved", [[Vector2.ZERO, Vector2.ZERO, 15.0 * um]])
	for at in [Vector3(5.0, 1.0, 0.0), Vector3(-6.0, 1.0, 4.0), Vector3(1.0, 1.0, -8.0)]:
		var box := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(3.0 * um, 2.0 * um, 3.0 * um)
		box.mesh = bm
		root.add_child(box)
		box.position = at * um
	var life := Node3D.new()
	life.name = "Life"
	root.add_child(life)
	var stall := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(1.5 * um, 1.0 * um, 1.0 * um)
	stall.mesh = sm
	life.add_child(stall)
	stall.position = Vector3(-2.0, 0.5, -3.0) * um
	return root


func _run() -> void:
	var TS: Script = load("res://scripts/town_scenes.gd")
	var um: float = load("res://scripts/towns.gd").S
	var a := _town(um)
	var b := _town(um)
	await process_frame

	# Outlines: warm (paced node reads, mesh work on a worker) against the synchronous read of an identical town.
	await NavGround.warm(a)
	var kept: Array = NavGround._cache.get_or(a.get_instance_id(), [])
	_check(not kept.is_empty() and kept[0] == NavGround.layout(a), "warm keeps the outlines under the town's layout key (the next outlines() is a hit)")
	var wa: Array = NavGround.all(a)
	var wb: Array = NavGround.all(b)
	_check(wa.size() == wb.size() and wa.size() > 0 and str(wa) == str(wb), "warm's outlines equal outlines() read whole (%d, %d)" % [wa.size(), wb.size()])

	# The layout key: a Life put in place of another leaves the town part's key alone; a town piece changes it.
	var k0: Array = NavGround.layout(a)
	var old: Node3D = a.get_node("Life")
	a.remove_child(old)
	old.free()
	var life := Node3D.new()
	life.name = "Life"
	a.add_child(life)
	await process_frame
	var k1: Array = NavGround.layout(a)
	_check(k0[0] == k1[0], "a new Life leaves the town part's key (%d -> %d): its outlines are not walked again" % [k0[0], k1[0]])
	var shed := Node3D.new()
	a.add_child(shed)
	await process_frame
	_check(NavGround.layout(a)[0] != k1[0], "a town piece added changes the town part's key")
	shed.free()

	# Open spots and the coverage: the worker path against its own steps run in a row on the main thread, on one town.
	var main_id := OS.get_thread_caller_id()
	var sync_spots := _spots_here(TS, b, 4.0, 0.7)
	b.remove_meta("open_spots")
	var off_spots: Array = await TS.call("open_spots_off", b, 4.0, 0.7)
	_check(not sync_spots.is_empty() and str(sync_spots) == str(off_spots), "open_spots_off == its steps in one frame (%d spots)" % off_spots.size())
	var seeds := [Vector2(2.0, 2.0) * um, Vector2(-3.0, -1.0) * um]
	var sync_cover := _cover_here(TS, b, seeds, 8, 0.85)
	var off_cover: Array = await TS.call("cover_people_off", b, seeds, 8, 0.85)
	_check(not sync_cover.is_empty() and str(sync_cover) == str(off_cover), "cover_people_off == its steps in one frame (%d people)" % off_cover.size())
	var on_thread := [-1]
	var job: Dictionary = TS.call("_open_job", b, 5.0, 0.6)
	await preload("res://scripts/jobs.gd").off("town_scenes", func() -> void:  # the path town_scenes' workers take (Jobs.off)
		on_thread[0] = OS.get_thread_caller_id()
		TS.call("_open_far", job), "probe")
	_check(on_thread[0] != main_id and (job.get("far", []) as Array).size() > 0, "the cells' distances worked out off the main thread")

	# The square's census: measured once, then read from its metas.
	b.set_meta("square_budget", 7)
	b.set_meta("square_m2", 123.0)
	await TS.call("_square_off", b)
	_check(int(b.get_meta("square_budget")) == 7 and float(b.get_meta("square_m2")) == 123.0, "a measured square is read from its metas, never worked out again")
	b.remove_meta("square_budget")
	await TS.call("_square_off", b)
	_check(b.has_meta("square_budget") and b.has_meta("square_m2"), "an unmeasured square is measured once (budget %d, %.0f m2)" % [int(b.get_meta("square_budget", -9)), float(b.get_meta("square_m2", 0.0))])

	print("towns arrival probe: %d failures" % fails)
	quit(1 if fails > 0 else 0)


## The lane test the off path paces, here at once (town_scenes.gd _on_lane).
static func _off_lanes_here(TS: Script, root: Node3D, points: Array, keep: Array) -> Array:
	var TL: GDScript = TS.call("TownLife")
	var out: Array = []
	for i in points.size():
		if not TS.call("_on_lane", TL, root, points[i]):
			out.append(keep[i])
	return out


## open_spots_off's steps run in a row on the main thread: what the retired one-frame open_spots did.
static func _spots_here(TS: Script, root: Node3D, apart: float, within: float) -> Array:
	var job: Dictionary = TS.call("_open_job", root, apart, within)
	if job.has("spots"):
		return job["spots"]
	TS.call("_open_far", job)
	job["cells"] = _off_lanes_here(TS, root, (job["far"] as Array).map(func(c): return c[1]), job["far"])
	TS.call("_open_pick", job)
	return job["picked"]


## cover_people_off's steps run in a row on the main thread: what the retired one-frame cover_people did.
static func _cover_here(TS: Script, root: Node3D, seeds: Array, budget: int, within: float) -> Array:
	var job: Dictionary = TS.call("_cover_job", root, seeds, budget, within)
	if job.has("spots"):
		return job["spots"]
	TS.call("_cover_cells", job)
	job["cells"] = _off_lanes_here(TS, root, job["cand"], job["cells_of"])
	TS.call("_cover_pick", job)
	return job["spots"]
