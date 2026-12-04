extends SceneTree
## Probe: the starting towns' marks on the ground are baked, never replayed at load (Mac 2026-12-04: "bake all of it,
## nothing built at load"; load_builds_probe counted 2818 imprint marks replayed on a new chronicle). The starting realm
## (bridge/baseline/aldmere, as tools/bake.gd stands it) is stood headless: its land built, its towns read back from the
## bake. With the town ground baked (town_ground.gd; when the bake has not kept it yet, this probe keeps it first in the
## player's copy, as tools/bake.gd would, and takes it away at the end) every town read back must replay 0 marks, and
## the ground must be the ground a replay makes: the same heights, the same levelling, the same Terrain3D heights and
## ground layers, texel for texel, as the land's own heights and layers with every town's marks laid on them again.
## Drawn on the virtual screen (headless, the dummy renderer's woods chunks crash the land, as load_builds_probe.sh says):
##   DISPLAY=:99 godot --resolution 640x360 --path realm -s res://tools/town_ground_probe.gd
## Prints "TOWN GROUND ..." lines and "TOWN GROUND PASS" or "TOWN GROUND FAIL: <why>"; quits 0/1 (2 on the watchdog).

const Kept := preload("res://scripts/kept.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Ground := preload("res://scripts/ground.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const TownGround := preload("res://scripts/town_ground.gd")
const Bake := preload("res://tools/bake.gd")
const START := "aldmere"

var _made := ""  # the town ground this probe kept itself (taken away at the end)


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 1500.0)
	_run.call_deferred()


func _run() -> void:
	ViewTier.loading = true
	ViewTier.LOAD_MS = 1000.0
	ViewTier.tool_tier = ViewTier.FAR  # towns stand as kept, their life not staged (as the bake stands them)
	var world := Bake.opening_world(START)
	var map := Bake.opening_map(START)
	var t0 := Time.get_ticks_msec()
	var s: Array = await _stand(world, map)
	var terrain: Node3D = s[1]
	var towns: Node3D = s[2]
	var key: String = terrain.land_key()
	if TownGround.of(key).is_empty():
		# Not baked yet: kept here as the bake keeps it, over the towns as they stand with their marks replayed.
		print("TOWN GROUND not baked for this land: kept from %d towns replayed live (%d marks): %s" % [towns.towns.size(), int(PerfTools.builds.get("imprint", 0)), towns.keep_ground()])
		_made = TownGround.path(key)
		if _made.begins_with(Kept.BAKED):
			_end("the probe would have written into res://baked (%s)" % _made)
			return
		await _down(s)
		TownGround.forget()
		s = await _stand(world, map)
		terrain = s[1]
		towns = s[2]
	var replayed := int(PerfTools.builds.get("imprint", 0))
	var stood: int = towns.towns.size()
	print("TOWN GROUND load: %d towns read back, %d marks replayed, %.0f s in" % [stood, replayed, (Time.get_ticks_msec() - t0) / 1000.0])
	var l3: Node3D = terrain.land3d
	var data = l3.land.data
	var raw_c: Image = l3._control_kept(l3.control_path(terrain), terrain)
	var size := raw_c.get_size()
	var loaded := {
		"heights": terrain.land.get_data(),
		"levelled": (terrain.get("_graded_k") as PackedFloat32Array).to_byte_array(),
		"terrain3d heights": _crop(data, Terrain3DRegion.TYPE_HEIGHT, size),
		"ground layers": _crop(data, Terrain3DRegion.TYPE_CONTROL, size),
	}
	# The reference: the land as it is before any town (its own heights, its own layers), every town's marks laid on it.
	var ungraded: PackedFloat32Array = terrain.get("_ungraded")
	if ungraded.is_empty():
		_end("the land has no record of its heights before levelling (nothing levelled?)")
		return
	var raw_h := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RF, ungraded.to_byte_array())
	terrain.land = raw_h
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
	var again := {
		"heights": terrain.land.get_data(),
		"levelled": (terrain.get("_graded_k") as PackedFloat32Array).to_byte_array(),
		"terrain3d heights": _crop(data, Terrain3DRegion.TYPE_HEIGHT, size),
		"ground layers": _crop(data, Terrain3DRegion.TYPE_CONTROL, size),
	}
	print("TOWN GROUND reference: %d ground marks of %d towns laid again on the land's own %dx%d heights and layers" % [marks, stood, size.x, size.y])
	var bad := []
	for k in loaded:
		var a: PackedByteArray = loaded[k]
		var b: PackedByteArray = again[k]
		var n := _differ(a, b)
		print("TOWN GROUND %s: %d of %d texels differ" % [k, n, a.size() / 4])
		if n != 0:
			bad.append("%s: %d texels differ" % [k, n])
	if replayed != 0:
		bad.append("%d marks replayed at load" % replayed)
	if stood == 0 or marks == 0:
		bad.append("no towns or no marks to compare (%d towns, %d marks)" % [stood, marks])
	_end(", ".join(bad))


## Every texel (4 bytes) where `a` and `b` differ; all of them when their sizes differ.
func _differ(a: PackedByteArray, b: PackedByteArray) -> int:
	if a.size() != b.size():
		return maxi(a.size(), b.size()) / 4
	var x := a.to_int32_array()
	var y := b.to_int32_array()
	var n := 0
	for i in x.size():
		if x[i] != y[i]:
			n += 1
	return n


## A Terrain3D map over the land's own extent (from the origin, where land3d.gd imports it).
func _crop(data: Variant, type: int, size: Vector2i) -> PackedByteArray:
	var img: Image = data.layered_to_image(type)
	if img == null or img.get_width() < size.x or img.get_height() < size.y:
		return PackedByteArray()
	return img.get_region(Rect2i(Vector2i.ZERO, size)).get_data()


## The starting realm stood as tools/bake.gd stands it (_realm): its store, land and towns, the towns read back. Every
## build counted from here (PerfTools.builds). [store, terrain, towns]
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
	if _made != "" and FileAccess.file_exists(_made):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_made))
		print("TOWN GROUND the probe's own town ground taken away (%s)" % _made.get_file())
	print("TOWN GROUND PASS" if why == "" else "TOWN GROUND FAIL: " + why)
	quit(0 if why == "" else 1)
