extends SceneTree
## Probe: the towns' marks on the ground are baked, never replayed at load (Mac 2026-12-04: "bake all of it, nothing
## built at load"; load_builds_probe counted 2818 imprint marks replayed on a new chronicle), and only the towns standing
## are laid. Each case stands a world on its land headless, as tools/bake.gd stands it (its land built, its towns read
## back from the bake):
##   nine years: the nine-year start (bridge/baseline/aldmere), every new chronicle's;
##   razed: the same with one town gone, whose ground must go with it;
##   year one: the year-one start (aldmere_year_one), which must lay its own towns and never the nine-year ones'.
## In each, every town read back must replay 0 marks, and the ground must be the ground a replay of the standing towns'
## marks makes: the same heights, the same levelling, the same Terrain3D heights and ground layers, texel for texel, as
## the land's own heights and layers with those towns' marks laid on them again. A town whose ground the bake has not
## kept yet is kept here as the bake keeps it, in the player's copy, and taken away at the end (never in res://baked).
## Drawn on the virtual screen (headless, the dummy renderer's woods chunks crash the land, as load_builds_probe.sh says):
##   DISPLAY=:99 godot --resolution 640x360 --path realm -s res://tools/town_ground_probe.gd
## Prints "TOWN GROUND ..." lines and "TOWN GROUND PASS" or "TOWN GROUND FAIL: <why>"; quits 0/1 (2 on the watchdog).

const Kept := preload("res://scripts/kept.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Ground := preload("res://scripts/ground.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const TownGround := preload("res://scripts/town_ground.gd")
const TownStore := preload("res://scripts/town_store.gd")
const Bake := preload("res://tools/bake.gd")

var _made := {}  # the town grounds this probe kept itself (taken away at the end)
## Its towns stand in a reign of their own, as a chronicle's do: read from the bake (town_store.gd source), never from a
## tool's earlier unreigned copies in the player's folder; what they save in it is taken away at the end.
const REIGN := "town-ground-probe"


func _reigned(world: Dictionary) -> Dictionary:
	world["reign"] = {"id": REIGN}
	return world


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 2400.0)
	_run.call_deferred()


func _run() -> void:
	ViewTier.loading = true
	ViewTier.LOAD_MS = 1000.0
	ViewTier.tool_tier = ViewTier.FAR  # towns stand as kept, their life not staged (as the bake stands them)
	var nine := Bake.opening_world("aldmere")
	nine["reign"] = {"id": REIGN}
	var razed := nine.duplicate(true)
	var gone: Dictionary = (razed["cities"] as Array).pop_back()
	var bad := []
	for case in [["nine years", nine, "aldmere"], ["razed", razed, "aldmere"], ["year one", _reigned(Bake.opening_world("aldmere_year_one")), "aldmere_year_one"]]:
		var why: String = await _case(String(case[0]), case[1], Bake.opening_map(String(case[2])), gone if case[0] == "razed" else {})
		if why != "":
			bad.append("%s: %s" % [case[0], why])
	_end(", ".join(bad))


## One world stood and checked: "" when it passes, else why not.
func _case(name: String, world: Dictionary, map: Dictionary, gone: Dictionary) -> String:
	var t0 := Time.get_ticks_msec()
	var s: Array = await _stand(world, map)
	var terrain: Node3D = s[1]
	var towns: Node3D = s[2]
	var replayed := int(PerfTools.builds.get("imprint", 0))
	if replayed > 0:
		# Towns whose ground was not kept yet: kept here as the bake keeps it, then the world stood again.
		for c in world["cities"]:
			var p := TownGround.path(TownStore.at_of(c), terrain.terrain)
			if p.begins_with(Kept.BAKED):
				await _down(s)
				return "%d marks replayed although res://baked keeps their ground (%s)" % [replayed, p.get_file()]
			if not FileAccess.file_exists(p):
				_made[p] = true
		print("TOWN GROUND %s: %d marks replayed live, so kept here: %s" % [name, replayed, towns.keep_ground()])
		await _down(s)
		TownGround.forget()
		s = await _stand(world, map)
		terrain = s[1]
		towns = s[2]
		replayed = int(PerfTools.builds.get("imprint", 0))
	var stood: int = towns.towns.size()
	print("TOWN GROUND %s: %d towns read back, %d marks replayed, %.0f s in" % [name, stood, replayed, (Time.get_ticks_msec() - t0) / 1000.0])
	var bad := []
	if not gone.is_empty():
		var at := TownStore.at_of(gone)
		var kept := FileAccess.file_exists(TownGround.path(at, terrain.terrain))
		print("TOWN GROUND %s: the town gone stood at %s, its ground %s" % [name, at, "kept by the bake: it must not be laid" if kept else "NOT kept (the case proves nothing)"])
		if not kept:
			bad.append("the town gone has no kept ground")
	var l3: Node3D = terrain.land3d
	var data = l3.land.data
	var raw_c: Image = l3._control_kept(l3.control_path(terrain), terrain)
	var size := raw_c.get_size()
	var loaded := _ground(terrain, data, size)
	# The reference: the land as it is before any town (its own heights, its own layers), the standing towns' marks laid on it.
	var ungraded: PackedFloat32Array = terrain.get("_ungraded")
	if ungraded.is_empty():
		ungraded = terrain.land.get_data().to_float32_array()  # nothing levelled
	var raw_h := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RF, ungraded.to_byte_array())
	terrain.land = raw_h
	terrain.set("_ungraded", ungraded)
	var none := PackedFloat32Array()
	none.resize(ungraded.size())
	terrain.set("_graded_k", none)
	data.import_images([raw_h, raw_c, null], Vector3.ZERO, 0.0, 1.0)
	var marks := 0
	for id in towns.towns:
		for e in (towns.towns[id]["node"] as Node).get_meta("imprint", []):
			if String(e[0]) in ["flatten", "mud"]:  # the ground's (the woods' fellings and crowns are the kept woods')
				towns._mark(String(e[0]), e[1])
				marks += 1
	var again := _ground(terrain, data, size)
	print("TOWN GROUND %s: reference, %d ground marks of %d towns laid again on the land's own %dx%d heights and layers" % [name, marks, stood, size.x, size.y])
	for k in loaded:
		var n := _differ(loaded[k], again[k])
		print("TOWN GROUND %s: %s, %d of %d texels differ" % [name, k, n, (loaded[k] as PackedByteArray).size() / 4])
		if n != 0:
			bad.append("%s: %d texels differ" % [k, n])
	if replayed != 0:
		bad.append("%d marks replayed at load" % replayed)
	if stood == 0 or marks == 0:
		bad.append("no towns or no marks to compare (%d towns, %d marks)" % [stood, marks])
	await _down(s)
	TownGround.forget()
	return ", ".join(bad)


func _ground(terrain: Node3D, data: Variant, size: Vector2i) -> Dictionary:
	return {
		"heights": terrain.land.get_data(),
		"levelled": (terrain.get("_graded_k") as PackedFloat32Array).to_byte_array() if not (terrain.get("_graded_k") as PackedFloat32Array).is_empty() else PackedFloat32Array([0.0]).to_byte_array(),
		"terrain3d heights": _crop(data, Terrain3DRegion.TYPE_HEIGHT, size),
		"ground layers": _crop(data, Terrain3DRegion.TYPE_CONTROL, size),
	}


## Every texel (4 bytes) where `a` and `b` differ; all of them when their sizes differ.
func _differ(a: PackedByteArray, b: PackedByteArray) -> int:
	if a.size() != b.size():
		return maxi(a.size(), b.size()) / 4
	var x := a.to_int32_array()
	var y := b.to_int32_array()
	var n := 0
	for i in x.size():
		if x[i] != y[i]:
			if n < 3:
				print("TOWN GROUND   differs at pixel %d (x %d, z %d)" % [i, i % 896, i / 896])
			n += 1
	return n


## A Terrain3D map over the land's own extent (from the origin, where land3d.gd imports it).
func _crop(data: Variant, type: int, size: Vector2i) -> PackedByteArray:
	var img: Image = data.layered_to_image(type)
	if img == null or img.get_width() < size.x or img.get_height() < size.y:
		return PackedByteArray()
	return img.get_region(Rect2i(Vector2i.ZERO, size)).get_data()


## A world stood as tools/bake.gd stands it (_realm): its store, land and towns, the towns read back. Every build
## counted from here (PerfTools.builds). [store, terrain, towns]
func _stand(world: Dictionary, map: Dictionary) -> Array:
	PerfTools.builds.clear()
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
	var t0 := Time.get_ticks_msec()
	while towns.building() and Time.get_ticks_msec() - t0 < 600000:
		await process_frame
	return [store, terrain, towns]


func _down(s: Array) -> void:
	Ground.towns = null
	Ground.terrain = null
	for n in [s[2], s[1], s[0]]:
		root.remove_child(n)
		n.queue_free()
	await process_frame


func _end(why: String) -> void:
	var towns_dir := ProjectSettings.globalize_path(Kept.USER + "towns")
	for f in DirAccess.get_files_at(towns_dir) if DirAccess.dir_exists_absolute(towns_dir) else PackedStringArray():
		if REIGN in f:
			DirAccess.remove_absolute(towns_dir.path_join(f))
	for p in _made:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	if not _made.is_empty():
		print("TOWN GROUND the probe's own %d town grounds taken away" % _made.size())
	print("TOWN GROUND PASS" if why == "" else "TOWN GROUND FAIL: " + why)
	quit(0 if why == "" else 1)
