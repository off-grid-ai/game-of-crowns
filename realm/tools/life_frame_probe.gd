extends "res://tools/director_probe.gd"
## Gate: standing a town's Life never holds the main thread for one long frame (Mac 2026-12-04: "the main thread only
## applies finished results"; 18:16 new chronicle: life.pin 2.76 s and life.kept 1.03 s in one frame, town_scenes.body
## 0.58 s). The director probe's made-up crown town on flat ground (no GPU), its Life staged twice through the real
## town_life.gd update():
##   cast: staged live (town_scenes.gd body by body), then kept in user://kept/lives (town_life.gd keep_copy, as the
##     bake keeps a Life);
##   kept: a second town with the same facts reads that Life back (people_store.gd remake / live), as a new chronicle
##     reads the bake's.
##     It is the town's market day (a passing state), so its scenes are put right (_restate), as every new
##     chronicle's story facts differ from the bake's world.
## Every light in its Life fades with distance (fade.gd light). The kept file must hold every body cast (2026-12-04: make() stamped a body make_body had stamped, so a save stripped
## its record and 62 of 82 came back as empty stubs).
## Every frame of each staging is timed (process_frame to process_frame) with town_life's own steps (perf_tools.gd
## life.*) summed per frame. Rules, on the kept pass (a new chronicle's path): in no frame do town_life's steps hold over
## LIFE_MS, and no frame is over MOST_MS. Before (2026-12-04): life.pin 47.5 ms in one frame here, the restaging's
## frames counted into it (in play 2.76 s), the Life added to the tree whole. The cast pass is printed, not gated: its
## slowest frame is the first body people.gd makes in a run (~140 ms headless, in whichever step makes it).
##   godot --headless --path realm -s res://tools/life_frame_probe.gd
## Prints "LIFE FRAME ..." lines; quits 0 (pass) / 1 (fail).

const PeopleStore := preload("res://scripts/people_store.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")
const TownScenes := preload("res://scripts/town_scenes.gd")
const MOST_MS := 120.0  # the longest frame reading a kept Life back may hold (headless, no draw): a few bodies, never a town
const LIFE_MS := 30.0  # the most town_life's own steps (life.*) may spend in one frame: a few bodies' worth

## Terrain3D's face to the navigation's bake (nav_world.gd LandFaces.copy): one flat region over the 32 x 32 land.
class FlatRegion extends RefCounted:
	func get_map(_type: int) -> Image:
		return Image.create(64, 64, false, Image.FORMAT_RF)  # heights 0, control 0 (no holes)
class FlatData extends RefCounted:
	func get_region(loc: Vector2i) -> Variant:
		return FlatRegion.new() if loc == Vector2i.ZERO else null
class FlatTerrain extends RefCounted:
	var vertex_spacing := 0.5
	var region_size := 64
	var data := FlatData.new()
class FlatLand3D extends Node3D:
	var land: Variant = FlatTerrain.new()


var _frames: Array = []  # ms of each frame since timing began
var _last_us := 0
var _life_worst := 0.0  # the most ms town_life's own steps (life.*) spent in one frame
var _life_names := {}  # what that frame spent it on
## Pieces gated on their own over the whole run (in any frame, staging or after): keeping a Life (its copy a child at a
## time, its save) and the cart's bodies (before: the whole Life copied 66 ms in one frame, one rig a step).
const PIECES := ["life.keep_copy", "town_scenes.walker_cart"]
var _piece_worst := {}
var _worst_names := {}  # with GOC_PERF_PROBE=1: what the longest frame spent its time on (perf_tools.gd _frame_cost)
const PerfTools := preload("res://scripts/perf_tools.gd")


func _tick() -> void:
	var now := Time.get_ticks_usec()
	if _last_us > 0:
		var ms := (now - _last_us) / 1000.0
		if _frames.is_empty() or ms > (_frames.max() as float):
			_worst_names = PerfTools._frame_cost.duplicate()
		_frames.append(ms)
		for n: String in PIECES:
			_piece_worst[n] = maxf(float(_piece_worst.get(n, 0.0)), int(PerfTools._frame_cost.get(n, 0)) / 1000.0)
		var life_us := 0
		for n: String in PerfTools._frame_cost:
			if n.begins_with("life."):
				life_us += int(PerfTools._frame_cost[n])
		if life_us / 1000.0 > _life_worst:
			_life_worst = life_us / 1000.0
			_life_names = PerfTools._frame_cost.duplicate()
	PerfTools._frame_cost.clear()
	_last_us = now


func _timed(life: Object, town: Node3D, c: Dictionary) -> Array:
	_frames.clear()
	_life_worst = 0.0
	_life_names = {}
	_last_us = Time.get_ticks_usec()
	await life.update(town, c, {"color": "#884422"})
	_tick()  # the staging's last stretch, up to its return
	var worst := 0.0
	var total := 0.0
	for f: float in _frames:
		worst = maxf(worst, f)
		total += f
	return [worst, _frames.size(), total, _life_worst]


## Whether `x` stands inside another body made from a record, below `top` (a cart's carter: made again with the cart).
static func _in_made(x: Node, top: Node) -> bool:
	var up := x.get_parent()
	while up != null and up != top:
		if up.has_meta("made"):
			return true
		up = up.get_parent()
	return false


func _run() -> void:
	PerfTools.probing = true  # its steps named (perf_tools.gd add)
	process_frame.connect(_tick)
	# Every model read ahead as the loading card does (scene_cache.gd), so a frame times the making, never a file read.
	SceneCache.warm()
	await SceneCache.settled()
	var fails: Array = []
	var world := Node3D.new()
	root.add_child(world)
	var land := FlatLand.new()
	land.land3d = FlatLand3D.new()
	world.add_child(land)
	world.add_child(NavWorld.new())
	NavWorld.start(land, null)
	var t_nav := Time.get_ticks_msec()
	while not NavWorld.ready(&"walk") and Time.get_ticks_msec() - t_nav < 60000:
		NavigationServer3D.map_force_update(NavWorld.map(&"walk"))
		await process_frame
	var main := Main.new()
	main.terrain = land
	main.towns = Towns.new()
	main.scenes = Scenes.new()
	main.awareness = Aware.new()
	root.add_child(main)
	main.add_child(main.scenes)
	main.add_child(main.awareness)
	Engine.set_meta("awareness", main.awareness)
	var director: Node = load("res://scripts/town_scenes.gd").new(main)
	main.add_child(director)
	# A town file of its own each run, so the kept Life read back is the one this run kept.
	var file := "user://life_frame_probe_%d.scn" % Time.get_ticks_msec()
	var reg := Towns.new()
	reg.towns = {7: {"path": file}}
	main.add_child(reg)
	var c := {"id": 7, "size": 8, "kind": "", "building": "", "food": 30, "granary": 40, "x": 3, "y": 3}
	var rows: Array = []
	for pass_name in ["cast", "kept"]:
		var town := _town(world, true)
		town.set_meta("kept_file", file)
		var life := TownLife.new()
		life.terrain = land
		life.director = director
		life.towns_node = reg
		TownScenes.day = 0 if pass_name == "kept" else 1  # the kept pass on its market day: a passing state its Life wasn't staged for (_restate)
		var got: Array = await _timed(life, town, c)
		var l: Node3D = town.get_node_or_null("Life")
		var people := l.find_children("*", "Node3D", true, false).filter(func(n: Node) -> bool: return n.has_meta("made")).size() if l else 0
		var from := String(l.get_meta("kept_from", "")) if l else ""
		print("LIFE FRAME %s: %d people, %d frames, %.0f ms in all, longest frame %.1f ms, town_life's steps at most %.1f ms a frame%s" % [pass_name, people, got[1], got[2], got[0], got[3], (" (read back from %s)" % from.get_file()) if from != "" else ""])
		rows.append(got)
		if l and OS.get_environment("LIFE_FRAME_DEBUG") != "":
			var h := {}
			for n in l.find_children("*", "Node3D", true, false):
				if n.has_meta("made"):
					var key := "%s/%s" % [n.get_meta("scene", "works" if n.has_meta("works") else "-"), n.get_parent().name]
					h[key] = int(h.get(key, 0)) + 1
			print("LIFE FRAME %s by scene: %s; %d nodes" % [pass_name, str(h), l.find_children("*", "", true, false).size()])
		var ln := _life_names.keys().filter(func(n: String) -> bool: return n.begins_with("life."))
		print("LIFE FRAME %s town_life's slowest frame: %s" % [pass_name, ", ".join(ln.map(func(n: String) -> String: return "%s %.1f ms" % [n, _life_names[n] / 1000.0]))])
		var names := _worst_names.keys()
		names.sort_custom(func(a: String, b: String) -> bool: return int(_worst_names[a]) > int(_worst_names[b]))
		print("LIFE FRAME %s longest frame spent: %s" % [pass_name, ", ".join(names.slice(0, 8).map(func(n: String) -> String: return "%s %.1f ms" % [n, _worst_names[n] / 1000.0]))])
		# Its lights dim out with distance and are culled past it (fade.gd light): a town's lamps and forge glow never
		# cost a far view (docs/perf/culling_audit.md).
		var lights: Array = l.find_children("*", "Light3D", true, false) if l else []
		var unfaded: Array = lights.filter(func(x: Node) -> bool: return not (x as Light3D).distance_fade_enabled)
		print("LIFE FRAME %s: %d lights, %d without a distance fade" % [pass_name, lights.size(), unfaded.size()])
		if not unfaded.is_empty():
			fails.append("%s: %d of its %d lights never fade (first: %s)" % [pass_name, unfaded.size(), lights.size(), unfaded[0].get_path()])
		if l == null:
			fails.append("%s: no Life" % pass_name)
		elif pass_name == "kept" and from == "":
			fails.append("kept: the second town cast its Life again instead of reading the kept one")
		if pass_name == "kept" and float(got[3]) > LIFE_MS:
			fails.append("%s: town_life's steps held a frame %.0f ms (most %.0f)" % [pass_name, got[3], LIFE_MS])
		if pass_name == "kept" and float(got[0]) > MOST_MS:
			fails.append("kept: a frame held %.0f ms (most %.0f)" % [got[0], MOST_MS])
		if pass_name == "cast":
			var key := String(l.get_meta("kept_key", "")) if l else ""
			if l:
				life.keep_copy(town, l)  # the bake's role: the cast Life kept under its one key
			var t_keep := Time.get_ticks_msec()
			while key != "" and PeopleStore.source(key) == "" and Time.get_ticks_msec() - t_keep < 30000:
				await process_frame
			if key == "" or PeopleStore.source(key) == "":
				fails.append("cast: its Life was never kept (key '%s')" % key)
				break
			# Everyone cast is kept: the file holds as many bodies made from their records as the Life it was kept from.
			var made_in := func(n: Node) -> int: return n.find_children("*", "", true, false).filter(func(x: Node) -> bool: return x.has_meta("made") and not _in_made(x, n)).size()  # a carter is his cart's, made again with it
			var inst := (load(PeopleStore.source(key)) as PackedScene).instantiate()
			var kept_n: int = made_in.call(inst)
			inst.free()
			print("LIFE FRAME kept file: %d of the %d bodies cast" % [kept_n, made_in.call(l)])
			if kept_n != made_in.call(l):
				fails.append("kept: the kept file holds %d of the %d bodies cast" % [kept_n, made_in.call(l)])
		town.get_parent().queue_free()
		await process_frame
	for n: String in PIECES:
		print("LIFE FRAME %s at most %.1f ms a frame" % [n, float(_piece_worst.get(n, 0.0))])
		if float(_piece_worst.get(n, 0.0)) > LIFE_MS:
			fails.append("%s held a frame %.0f ms (most %.0f)" % [n, _piece_worst[n], LIFE_MS])
	for f in fails:
		print("LIFE FRAME FAIL " + f)
	print("LIFE FRAME %s" % ("PASS" if fails.is_empty() else "FAIL"))
	quit(0 if fails.is_empty() else 1)
