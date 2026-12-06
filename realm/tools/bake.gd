extends SceneTree
## Bakes what every new game would otherwise make on the player's Mac at first launch, into the game itself (Mac,
## 2026-11-15: "cant you just bundle it"): every model's merged mesh and its low level (realistic.gd), the starting
## realm's towns (towns.gd, with the ground, crops and dressing they make; a town is keyed by its tile alone, so each is
## baked once), the land outside them as realm chunks (realm_chunks.gd: the woods and the wild cover, kept as the
## starting realm left them), its farmsteads (countryside.gd, by patch) and its roads (roads.gd: each route and the
## lanes through the woods), into res://baked/ through kept.gd, the one loader the game reads them by (an exported
## game: baked, else the player's own copy, else made and kept there), under the kept version's fingerprint, stamped in
## res://baked/code.txt.
##
## On every core (Mac 2026-11-19: "why does it take so long"): the land's chunks are laid out once, then the towns are
## raised by OS.get_processor_count() / 2 Godots at once, each a slice of them (-- --towns=from:to), then this one reads
## them back and lays the roads and farms over them and keeps the land as they leave it.
##
## packaging/build-mac.sh runs it before every export (docs/TUNING.md "Export"); a script or data edit after it leaves the
## bake unused until it is run again.  Headless, no GPU:  arch -arm64 godot --headless --path realm -s res://tools/bake.gd
## (-- --troops: the soldiers alone, into the bake already made, after tools/rig bakes a soldier again)
## res://baked is made from third-party art, so it stays out of git (.gitignore) and is baked anew for each export.

const Real := preload("res://scripts/realistic.gd")
const Kept := preload("res://scripts/kept.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand: main.gd sets its land and towns
## The fixed starts, each a bridge baseline (bridge/tools/make-baseline.sh): nine years in first (its land, roads and farms
## are the ones kept), then year one, whose towns not already kept are raised and whose people are kept for its facts.
const STARTS := ["aldmere", "aldmere_year_one"]
var _base := "aldmere"  # --base=<start>: the start a slice works on
const WAIT_S := 1800.0
const NAV_SETTLE_S := 300.0  # the most the navigation may take to settle over the laid roads before it is packed
const ROADS_WAIT_S := 600.0  # the most one realm's roads may take (the navigation baked, every route asked)
const LOGS := "user://bake/"  # each slice's Godot writes its log here (--log-file)


var _slice := []  # --towns=from:to: this run raises only those of the starting realm's towns (_towns_apart)
var _lost := 0  # slices ended without their verdict (_apart): their pieces are missing, so the bake fails
var _lives := []  # --lives=from:to: this run stages and keeps only those towns' Lives (_lives_apart)
const LIVES_WAIT_S := 300.0  # the most one slice's Lives may take to stage
const SLICE_WAIT_S := 180.0  # how long a slice's Godot may go without writing to its log before it is taken as hung and started again (_apart): one now and then sits at its start (Terrain3D set up, 2026-12-04) and goes through when started again; a slow one still working (Kingsmere's Life) is never stopped
const TOWNS_WAIT_S := 300.0  # the most one realm's towns may take to stand (a read-back of kept towns: 1 s, 2026-12-04)


func _init() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--towns="):
			_slice = Array(a.substr(8).split(":")).map(func(x): return int(x))
		elif a.begins_with("--lives="):
			_lives = Array(a.substr(8).split(":")).map(func(x): return int(x))
		elif a.begins_with("--base="):
			_base = a.substr(7)
	preload("res://tools/watchdog.gd").arm(self, WAIT_S)
	_run.call_deferred()


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	Kept.baking = true
	# Nothing is drawn here: every staged loop (towns, roads, farms, lanes) may spend a second a frame, not a frame's
	# few milliseconds (view_tier.gd spend_ok), so a pass is not thousands of headless frames of waiting.
	ViewTier.loading = true
	ViewTier.LOAD_MS = 1000.0
	# Every place FAR (no lens here): a town stands as it is kept (towns.gd keeps it before its life is staged), and
	# its life, never kept, is not staged at all (the read-back pass staged 31 towns' life on one core for 11+ minutes).
	ViewTier.tool_tier = ViewTier.FAR
	if OS.get_cmdline_user_args().has("--check"):
		quit(0 if baked_ok() else 1)
		return
	if OS.get_cmdline_user_args().has("--troops"):
		# The soldiers alone, into the bake already made (a soldier baked again by tools/rig: his file is keyed by his mesh).
		print("BAKE troops: %d soldiers kept" % preload("res://scripts/army_visual.gd").bake())
		quit(0)
		return
	var world := _world()
	var map := _base_map()
	if not _lives.is_empty():
		world["cities"] = (world["cities"] as Array).slice(_lives[0], _lives[1])
		var kept := await _lives_of(world, map)
		print("BAKE lives slice: %d kept" % kept)
		quit(0)
		return
	if not _slice.is_empty():
		world["cities"] = (world["cities"] as Array).slice(_slice[0], _slice[1])
		var n := await _realm(world, map, false, true)
		print("BAKE slice: %d towns" % n)
		quit(0)
		return
	_clear(ProjectSettings.globalize_path(Kept.BAKED))
	var made := 0
	for n in Real.KIT.keys():
		if not Real._template(n).is_empty():
			made += 1
	print("BAKE models: %d merged in %.0f s" % [made, (Time.get_ticks_msec() - t0) / 1000.0])
	print("BAKE troops: %d soldiers kept" % preload("res://scripts/army_visual.gd").bake())
	print("BAKE fire: %d sheets kept" % preload("res://scripts/fire.gd").bake())  # its flipbooks painted once, so an exported build ships them (fire.gd bake)
	await _land(map)
	print("BAKE land: its chunks laid out and kept, %.0f s in" % ((Time.get_ticks_msec() - t0) / 1000.0))
	var raised := _apart((world["cities"] as Array).size(), "towns", "BAKE slice:")
	print("BAKE towns: %d raised on every core, %.0f s in" % [raised, (Time.get_ticks_msec() - t0) / 1000.0])
	var stood := await _realm(world, map, true)
	print("BAKE towns: %d stood and kept, %.0f s in" % [stood, (Time.get_ticks_msec() - t0) / 1000.0])
	var lived := _apart((world["cities"] as Array).size(), "lives", "BAKE lives slice:")
	print("BAKE lives: %s, %d towns' people kept on every core, %.0f s in" % [_base, lived, (Time.get_ticks_msec() - t0) / 1000.0])
	for start in STARTS.slice(1):
		_base = start
		var n := (_world()["cities"] as Array).size()
		raised = _apart(n, "towns", "BAKE slice:")
		lived = _apart(n, "lives", "BAKE lives slice:")
		print("BAKE %s: %d towns stand, %d towns' people kept, %.0f s in" % [start, raised, lived, (Time.get_ticks_msec() - t0) / 1000.0])
	Kept.stamp()
	# The far crowd's bodies and moves (tools/crowd_vat_bake.gd into res://baked/crowd/, which _clear emptied above), so
	# every packaging build and fresh tree has them: its own Godot, as the slices are.
	var crowd := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", "res://tools/crowd_vat_bake.gd"])
	print("BAKE crowd: %s, %.0f s in" % ["baked" if crowd == 0 else "FAILED (exit %d)" % crowd, (Time.get_ticks_msec() - t0) / 1000.0])
	print("BAKE done in %.0f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	if _lost > 0:
		push_error("BAKE FAILED: %d slices ended without their verdict: their towns or Lives are missing (the bake is left unswapped)" % _lost)
	quit(0 if made > 0 and stood > 0 and _lost == 0 and baked_ok() else 1)


## The world a new reign's first sync sends (bridge/baseline/aldmere/state/world_served.json,
## bridge/tools/baseline-world.mjs). Every reign seats the same bannermen in the starting towns (bridge 0ed3fcb8).
func _world() -> Dictionary:
	return opening_world(_base)


## The baseline's map with its land.
func _base_map() -> Dictionary:
	return opening_map(_base)


## Whether res://baked was made for this kept version (realm/data/kept.json): a version bumped without a bake leaves
## every kept thing (towns, their people, the navigation, the outlines) built at load on the player's machine (2026-12-04:
## version 23 had no bake; a new chronicle rebaked every navigation chunk, 17 s). Says so loudly when not. Packaging runs
## `-s res://tools/bake.gd -- --check` and stops on exit 1; the bake itself checks its own stamp when it ends.
static func baked_ok() -> bool:
	var want := Kept.code()
	var got := FileAccess.get_file_as_string(Kept.STAMP).strip_edges() if FileAccess.file_exists(Kept.STAMP) else ""
	if got == want:
		print("BAKE check: res://baked is of kept version %d (%s)" % [int(preload("res://scripts/data.gd").num("kept", "version", 1)), want])
		return true
	push_error("BAKE check FAILED: realm/data/kept.json version %d (%s) has no bake (res://baked is %s): run tools/bake.gd before shipping" % [int(preload("res://scripts/data.gd").num("kept", "version", 1)), want, got if got != "" else "empty"])
	printerr("BAKE check FAILED: kept version has no bake (want %s, res://baked is %s)" % [want, got if got != "" else "empty"])
	return false


## A start's first /world as a new reign is served it: world_served.json, with the war marks the reign opens with
## (state/marks.json: ruins.gd stands a razed town's ruin and a sacked one's burnt ring at once, and the navigation
## carves them), and the save's owners, worked and tilled maps as the bridge serves them (land_use.gd lays the worked
## land from them). Shared with tools/nav_pack_probe.gd.
static func opening_world(start: String) -> Dictionary:
	var base := ProjectSettings.globalize_path("res://../bridge/baseline/%s/" % start).simplify_path()
	var world: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(base + "/state/world_served.json"))
	if (world.get("worked", []) as Array).is_empty():
		push_error("BAKE: %s/state/world_served.json has no worked map: run node bridge/tools/baseline-world.mjs %s" % [base, start])
	var marks: Variant = JSON.parse_string(FileAccess.get_file_as_string(base + "/state/marks.json")) if FileAccess.file_exists(base + "/state/marks.json") else null
	if marks is Array and not world.has("marks"):
		world["marks"] = marks
	return world


static func opening_map(start: String) -> Dictionary:
	var base := ProjectSettings.globalize_path("res://../bridge/baseline/%s/" % start).simplify_path()
	var map: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(base + "/state/map.json"))
	map["land"] = (JSON.parse_string(FileAccess.get_file_as_string(base + "/baseline.json")) as Dictionary)["land"]
	return map


## The land built once, so its chunks are laid out and kept (terrain.gd _plant) before the slices read them.
func _land(map: Dictionary) -> void:
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	await terrain.build(map)
	root.remove_child(terrain)
	terrain.queue_free()
	await process_frame


## The starting realm's `count` towns worked by OS.get_processor_count() / 2 Godots at once, each a slice of them
## (this script with --<what>=from:to: towns raised, or their Lives staged and kept; its log under LOGS), waited for
## together: the sum of what each says on its `said` line.
func _apart(count: int, what: String, said: String) -> int:
	var want := OS.get_environment("GOC_BAKE_LANES")  # a shared box caps it (tools/bake.sh: GOC_BAKE_LANES=6 on 12 cores)
	var lanes := clampi(int(want) if want.is_valid_int() else OS.get_processor_count() / 2, 1, maxi(count, 1))
	var per := ceili(float(count) / lanes)
	var logs := ProjectSettings.globalize_path(LOGS)
	DirAccess.make_dir_recursive_absolute(logs)
	var pids := []  # [pid, log, args, last written (ms), tries, log length]
	for i in range(0, count, per):
		var log := logs.path_join("%s_%s_%d.log" % [_base, what, i])
		var args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--log-file", log, "-s", "res://tools/bake.gd",
			"--", "--%s=%d:%d" % [what, i, mini(i + per, count)], "--base=" + _base]
		DirAccess.remove_absolute(log)
		pids.append([OS.create_process(OS.get_executable_path(), args), log, args, Time.get_ticks_msec(), 1, 0])
	# Waited for together, each writing its own towns' kept files. A slice that has said its line is done: one still
	# running after it is held at its quit (a Godot that never exits, 2026-12-04: three lives slices sat 25 min after
	# "kept" and the whole bake with them) and is let go. One past SLICE_WAIT_S without its line is stopped and started
	# once more; stopped a second time, it is named.
	var open := pids.duplicate()
	while not open.is_empty():
		for p in open.duplicate():
			var pid := int(p[0])
			var log := String(p[1])
			var took := (Time.get_ticks_msec() - int(p[3])) / 1000.0
			var text := FileAccess.get_file_as_string(log)
			var said_it := text.contains("\n" + said)
			if text.length() != int(p[5]):  # still writing: working, however slow (2026-12-04: Kingsmere's Life stopped twice at 180 s and the bake passed without it)
				p[5] = text.length()
				p[3] = Time.get_ticks_msec()
			if said_it or not OS.is_process_running(pid):
				if OS.is_process_running(pid):
					OS.kill(pid)
				print("BAKE slice time: %s %.0f s%s" % [log.get_file(), took, "" if said_it else " (exited without its verdict)"])
				if not said_it:
					_lost += 1
				open.erase(p)
			elif took > SLICE_WAIT_S:
				OS.kill(pid)
				if int(p[4]) < 2:
					print("BAKE %s: stopped after %.0f s without its verdict, started again" % [log.get_file(), took])
					DirAccess.remove_absolute(log)
					p[0] = OS.create_process(OS.get_executable_path(), p[2])
					p[3] = Time.get_ticks_msec()
					p[4] = int(p[4]) + 1
					p[5] = 0
				else:
					print("BAKE %s: stopped twice after %.0f s without its verdict" % [log.get_file(), took])
					_lost += 1
					open.erase(p)
		OS.delay_msec(250)
	var n := 0
	for p in pids:
		for line in FileAccess.get_file_as_string(String(p[1])).split("\n"):
			if line.begins_with(said):
				n += int(line.trim_prefix(said).strip_edges().get_slice(" ", 0))
			elif line.begins_with("BAKE lives:") and "not kept" in line:
				print(line)
			elif line.begins_with("PROBE TIMEOUT") or line.begins_with("SCRIPT ERROR"):
				print("BAKE %s: %s" % [String(p[1]).get_file(), line])
	return n


## One realm's towns raised on its land and kept, then the realm taken down: how many stand. The land outside the
## towns (the woods and the wild cover) is kept as realm chunks the first time its land is built (terrain.gd _plant,
## realm_chunks.gd); for the starting realm (`baseline`) what its towns and roads felled is written into them too, so
## every game loads that land as it stands and nothing is felled in front of the player.
## `towns_only`: a slice's run (_towns_apart), its towns alone.
func _realm(world: Dictionary, map: Dictionary, baseline := false, towns_only := false) -> int:
	var store: Node = load("res://scripts/awareness.gd").new()
	root.add_child(store)
	await process_frame
	store.dispatch(store.SYNC, {"world": world})
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	var towns: Node3D = load("res://scripts/towns.gd").new()
	towns.terrain = terrain
	# The ground told of the land and the towns before the land is built, as main.gd does (2026-12-03: the bake never
	# set them, so its navigation baked every chunk without the towns' pieces and ways, and play baked each again).
	Ground.towns = towns
	Ground.terrain = terrain
	await terrain.build(map)
	root.add_child(towns)
	towns.sync(store.houses_by_id())
	var t0 := Time.get_ticks_msec()
	while towns.building():
		if Time.get_ticks_msec() - t0 > TOWNS_WAIT_S * 1000.0:
			# Said and stopped, never sat on (2026-12-04: a read-back sat 6 min at 4% of a core with nothing said).
			printerr("BAKE FAILED: the towns still building after %.0f s (%d of them stand)" % [TOWNS_WAIT_S, towns.towns.size()])
			quit(1)
			return 0
		await process_frame
	print("BAKE ground: %s" % towns.keep_ground())  # each standing town's levelled and worn ground beside its town file (town_ground.gd), before the roads and farms paint theirs
	var n: int = towns.towns.size()
	if not towns_only:
		print("BAKE towns: %d read back in %.0f s" % [n, (Time.get_ticks_msec() - t0) / 1000.0])
	if towns_only:
		Ground.towns = null
		Ground.terrain = null
		for n2 in [towns, terrain, store]:
			root.remove_child(n2)
			n2.queue_free()
		await process_frame
		return n
	var laid := await _roads(terrain)
	var stood := await stand_opening(self, world, terrain, towns, laid[0], store)
	if baseline:
		print("BAKE roads: %d paintings kept" % laid[0].keep_painted())
		var roadside: Node = (stood.back() as Node).get_node_or_null("Roadside") if stood.size() > 2 else null
		print("BAKE roadside: %s sites kept" % (str(roadside.keep_sites()) if roadside else "no"))
		var land_use: Node = (stood[0] as Node).get("land_use") if not stood.is_empty() else null
		print("BAKE land use: %s" % (land_use.keep_fields() if land_use else "no fields kept"))  # the starting fields whole, their soil beside them (item 8)
	# Everything the opening set down read through before the navigation is packed and while it still stands (2026-12-04
	# load gate: the ruins' and burnt rings' pieces were read lazily, after _pack had freed them, so their outlines were
	# never kept and the navigation was packed without them: 601 outlines and hundreds of nav layers made at load).
	print("BAKE ground: everything set down read in %.1f s" % await _read_through())
	if baseline:
		print("BAKE ground: %d pieces' outlines kept" % Ground.keep_outlines())
	await _pack(laid, stood)
	if baseline:
		terrain.keep_chunks()
		print("BAKE land: the starting realm's woods and cover kept as they stand")
		print("BAKE ground: %d outlines cut and kept" % Ground.keep_parts())
	Ground.towns = null
	Ground.terrain = null
	for n2 in [towns, terrain, store]:
		root.remove_child(n2)
		n2.queue_free()
	await process_frame
	return n


## A lives slice: its towns read back as kept and staged NEAR (their people, scenes and minds, as play casts them), each
## Life kept whole as it stands (town_life.gd _keep_life, people_store.gd); the land as it was kept, no roads (a Life's
## facts don't include them). How many were kept.
func _lives_of(world: Dictionary, map: Dictionary) -> int:
	ViewTier.tool_tier = ViewTier.NEAR
	var TownLife := load("res://scripts/town_life.gd")
	TownLife.keep_lives = true
	var store: Node = load("res://scripts/awareness.gd").new()
	root.add_child(store)
	await process_frame
	store.dispatch(store.SYNC, {"world": world})
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	await terrain.build(map)
	var towns: Node3D = load("res://scripts/towns.gd").new()
	towns.terrain = terrain
	root.add_child(towns)
	# The ground reads each Life and its town's dressing as play will see them (town_life.gd _keep_life reads its town
	# just before the save takes the Life apart), and this slice keeps those outlines in a file of its own: a new
	# chronicle restores them with the Lives instead of working them out (2026-12-04 load probe: 407 outlines built,
	# every one a Life's or a dressing's, because this slice never handed its towns to the ground).
	Ground.towns = towns
	Ground.terrain = terrain
	towns.sync(store.houses_by_id())
	var want := (world["cities"] as Array).size()
	var t0 := Time.get_ticks_msec()
	while TownLife.lives_kept + TownLife.lives_not < want and Time.get_ticks_msec() - t0 < LIVES_WAIT_S * 1000.0:
		await process_frame
	if TownLife.lives_kept + TownLife.lives_not < want:
		print("BAKE lives: %d of %d towns staged in %.0f s" % [TownLife.lives_kept + TownLife.lives_not, want, LIVES_WAIT_S])
	print("BAKE lives: %d pieces' outlines kept" % Ground.keep_outlines("lives_%s_%d" % [_base, _lives[0]], false))
	Ground.towns = null
	Ground.terrain = null
	return TownLife.lives_kept


## What a new reign stands over its land besides the towns and roads, as main.gd stands it, so the navigation packed
## after it is what play opens with (2026-12-04 frame report: 54 walk chunks of every new chronicle differed from the
## pack, nav_world.why.shapes, and ~17 s of Recast rebaked them; the bake had never stood these):
##   the land the towns work (land_use.gd: strip fields, their hedges and clump trees, the woods felled under them);
##   the farmsteads (countryside.gd, by patch, kept: a launch reads every one back), given the roads (2026-12-03: the bake
##   gave none, so play painted cart tracks the bake never did), their tracks painted;
##   the ruins of the start's war marks (ruins.gd: a razed town's walls, a sacked town's burnt ring felling its woods);
##   the roadside (roadside.gd, on with data/roadside.json: inns, hamlets with their fields, tracks and ploughed land,
##   mills, waystones), laid once the roads stand, as play lays it.
## Each is left standing for the pack (_pack takes them down); tools/nav_pack_probe.gd stands the same. The nodes stood.
static func stand_opening(tree: SceneTree, world: Dictionary, terrain: Node3D, towns: Node3D, roads: Node3D, store: Node) -> Array:
	var t0 := Time.get_ticks_msec()
	var main := Opening.new()
	main.terrain = terrain
	main.towns = towns
	main.roads = roads
	tree.root.add_child(main)
	# The land the towns work (land_use.gd, from the world's worked and tilled maps), laid as main.gd lays it right after
	# the towns: its strips' hedges and clump trees stand in the ground and its fields fell the woods under them
	# (2026-12-04 load gate, nav_world.bake 9.5 s at a new chronicle's opening: the bake never laid them, its world had
	# no worked map, so every chunk round a working town was packed without its hedges and baked again in play).
	var land_use: Node3D = load("res://scripts/land_use.gd").new()
	land_use.main = main
	main.add_child(land_use)
	land_use.sync()
	while (not (land_use._queue as Array).is_empty() or land_use._laying) and Time.get_ticks_msec() - t0 < ROADS_WAIT_S * 1000.0:
		await tree.process_frame
	print("BAKE land use: %d worked tiles laid in %.0f s" % [(land_use._tiles as Dictionary).size(), (Time.get_ticks_msec() - t0) / 1000.0])
	var land: Node3D = load("res://scripts/countryside.gd").new()
	land.terrain = terrain
	land.roads = roads
	land.towns = towns
	land.land_use = land_use
	main.countryside = land
	tree.root.add_child(land)
	await land.build(store.rec("cities", []))
	while not roads.laid() and Time.get_ticks_msec() - t0 < ROADS_WAIT_S * 1000.0:  # the cart tracks painted
		await tree.process_frame
	print("BAKE farms: %d patches in %.0f s" % [land._patches.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	var ruins: Node3D = load("res://scripts/ruins.gd").new()
	ruins.terrain = terrain
	tree.root.add_child(ruins)
	ruins.show_marks(world.get("marks", []), int(world.get("turn", 0)))
	var stood: Array = [land, ruins, main]  # main last: the bake reads its Roadside off stood.back()
	var RoadsideScript := load("res://scripts/roadside.gd")
	var roadside: Node = null
	if RoadsideScript.on():
		roadside = RoadsideScript.new(main)
		main.add_child(roadside)
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < ROADS_WAIT_S * 1000.0:
		await tree.process_frame
		var ruins_up: bool = (ruins._waiting as Dictionary).is_empty() and (ruins._stumps_due as Array).is_empty()
		var roadside_up: bool = roadside == null or (not roadside._busy and not (roadside._sites as Array).is_empty())
		if ruins_up and roadside_up and roads.laid():
			break
	print("BAKE opening: %d ruins, %s roadside sites, %.0f s" % [(ruins._shown as Dictionary).size(), str((roadside._sites as Array).size()) if roadside else "no", (Time.get_ticks_msec() - t0) / 1000.0])
	if roadside:
		roadside.set_process(false)  # its travellers and its people near the lens are play's: nothing more is set down
	return stood


## What roadside.gd and land_use.gd read of main.gd: the land, the towns, the roads, the farmsteads (no scenes: no one
## is peopled).
class Opening extends Node:
	var terrain: Node3D
	var towns: Node3D
	var roads: Node3D
	var countryside: Node3D
	var scenes: Node = null


## The realm's roads laid as main.gd lays them, after the towns (they grade the land): Freeciv's network, then the next
## frame the King's and the lords' roads, each route asked of the navigation and kept (roads.gd _ask), and the lanes
## through the woods cut and kept by cell (roads.gd _cut_lanes), so a launch reads every one back. The navigation's
## chunks it bakes on the way are kept too (nav_world.gd). The roads and the navigation left standing for what the
## opening stands over them (stand_opening) and the pack (_pack): [roads, the navigation's node].
func _roads(terrain: Node3D) -> Array:
	var NavWorld := load("res://scripts/nav_world.gd")
	var nav: Node = NavWorld.new()
	root.add_child(nav)
	var roads: Node3D = load("res://scripts/roads.gd").new()
	roads.terrain = terrain
	root.add_child(roads)
	NavWorld.start(terrain, roads)
	var t0 := Time.get_ticks_msec()
	roads.sync()
	await process_frame
	roads.kings_road()
	var said := t0
	while not roads.laid() and Time.get_ticks_msec() - t0 < ROADS_WAIT_S * 1000.0:
		await process_frame
		if Time.get_ticks_msec() - said > 10000:  # where the roads' wait stands, every 10 s (which part holds it)
			said = Time.get_ticks_msec()
			var pending := 0
			for k in NavWorld._pending:
				pending += (NavWorld._pending[k] as Dictionary).size()
			print("BAKE roads: %.0f s: navigation %d queued, %d baking, %d chunks not landed, wide map %s; roads %d to route, %d routing, %d to paint, lanes %d due" % [
				(said - t0) / 1000.0, NavWorld._queue.size(), NavWorld._out, pending, "ready" if NavWorld.ready(&"wide") else "not ready",
				roads._asks.size(), 1 if roads._routing >= 0 else 0, roads._paint_jobs.size(), roads._lanes_due.size()])
	print("BAKE roads: %s in %.0f s" % ["laid" if roads.laid() else "NOT all laid", (Time.get_ticks_msec() - t0) / 1000.0])
	return [roads, nav]


## The navigation settled over the laid roads and farmsteads (every chunk they cross baked again with its ways and
## pieces), then written whole for this land (nav_world.gd write_pack): a launch lays it from one file instead of
## baking or naming each chunk. Written after the farms (2026-12-03: it was written before them, so every farm chunk's
## signature differed in play and was baked again). Then the roads, the navigation and the countryside taken down.
func _pack(laid: Array, stood: Array) -> void:
	var NavWorld := load("res://scripts/nav_world.gd")
	var roads: Node3D = laid[0]
	var nav: Node = laid[1]
	var t1 := Time.get_ticks_msec()
	while not NavWorld.settled() and Time.get_ticks_msec() - t1 < NAV_SETTLE_S * 1000.0:
		await process_frame
	print("BAKE nav: %s, %d chunk layers packed in %.0f s" % ["settled" if NavWorld.settled() else "NOT settled", NavWorld.write_pack(), (Time.get_ticks_msec() - t1) / 1000.0])
	preload("res://tools/nav_inputs_dump.gd").dump()  # NAV_DUMP=<file>: what each chunk was packed from, by owner (nav_pack_probe, load_builds_probe diff it)
	NavWorld.stop()
	for n2 in stood + [roads, nav]:
		root.remove_child(n2)
		n2.queue_free()
	await process_frame


## Every root ground.gd knows read through (what stands over the whole realm brought up to date, as an ask over it
## would), and the woods' trunks laid: how long it took.
func _read_through() -> float:
	var t0 := Time.get_ticks_msec()
	var r: Rect2 = Ground._realm_rect().grow(64.0)
	while Time.get_ticks_msec() - t0 < ROADS_WAIT_S * 1000.0:
		Ground._fresh(r)
		Ground._clean_sources(r)
		if Ground._dirty.is_empty() and Ground._flying.is_empty() and Ground._src_dirty.is_empty():
			break
		await process_frame
	return (Time.get_ticks_msec() - t0) / 1000.0


## Everything under a folder of the bake's, gone (an older bake's files are never read again).
func _clear(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	for d in DirAccess.get_directories_at(dir):
		_clear(dir.path_join(d))
		DirAccess.remove_absolute(dir.path_join(d))
