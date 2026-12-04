extends SceneTree
## Gate: a new chronicle builds nothing at load (Mac 2026-12-04: "bake all of it, nothing built at load"). A new
## chronicle always opens on the same baked world, so its load only reads baked files. The real game (main.tscn,
## headless) is started on a private bridge, a new chronicle begun as the title's New Chronicle begins one (show_new,
## _begin), and the load run until the opening view stands (intro.gd's "loading screen off", or "steady"). Every place
## that builds world content at load instead of reading it counts itself (perf_tools.gd built: nav chunks baked, lives
## staged live, town and life outlines worked out, the King's road painted, roadside raised, grass grown, a town's
## imprint replayed, towns raised, farm meshes made, the land's layers and mask made); the probe prints each count and
## FAILS on any above 0, listing them: that list is the work queue.
## Run through tools/load_builds_probe.sh (it starts and stops the private bridge), or by hand on one:
##   godot --headless --path realm -s res://tools/load_builds_probe.gd -- --bridge=http://127.0.0.1:8862
## Prints "LOAD BUILDS ..." lines and "LOAD BUILDS PASS" or "LOAD BUILDS FAIL n"; quits 0/1 (2 on the watchdog).

const PerfTools := preload("res://scripts/perf_tools.gd")
const Ground := preload("res://scripts/ground.gd")
const NavWorld := preload("res://scripts/nav_world.gd")

const MOST := 900.0  # wall-clock seconds for the title, the forging and the load before the probe gives up
const AFTER := 3.0  # seconds after the opening view stands, so a build begun in its last frame is counted

var _main: Node


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, MOST + 120.0)
	_run.call_deferred()


func _run() -> void:
	_main = load("res://main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main  # as the game runs it
	var t0 := Time.get_ticks_msec()
	var title: Node = null
	while title == null and _secs(t0) < 60.0:
		await process_frame
		title = _main.get("title")
	if title == null:
		_end(["no title menu after 60 s"])
		return
	for i in 30:  # the menu's first frames: its chronicles listed, its options asked of the bridge
		await process_frame
	print("LOAD BUILDS beginning a new chronicle (%.0f s)" % _secs(t0))
	title.call("show_new")
	await process_frame
	if title.get("_name_edit") == null:  # the name page not yet shown: the default name, as an empty field gives
		var edit := LineEdit.new()
		title.add_child(edit)
		title.set("_name_edit", edit)
	title.call("_begin")
	var shown := ""
	var said := {}
	while _secs(t0) < MOST:
		await process_frame
		for m in PerfTools._marked:  # each loading step as it is reached, so a run that dies says how far it got
			if not said.has(m):
				said[m] = true
				print("LOAD BUILDS step %s (%.0f s) %s" % [m, _secs(t0), str(PerfTools.builds)])
		if PerfTools._marked.has("loading screen off"):
			shown = "loading screen off"
			break
		if PerfTools._marked.has("steady"):
			shown = "steady"
			break
	if shown == "":
		_end(["the opening view never stood in %.0f s" % MOST])
		return
	print("LOAD BUILDS opening view stood (%s) after %.0f s" % [shown, _secs(t0)])
	var a := Time.get_ticks_msec()
	while _secs(a) < AFTER:
		await process_frame
	var counts: Dictionary = PerfTools.builds.duplicate()
	# The outlines' own count (ground.gd outlines_built, where it has one): pieces worked out since the realm loaded.
	var ground: Variant = Ground  # untyped: the count is asked by name, so a ground.gd without it still loads the probe
	if (ground as Script).get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "outlines_built"):
		counts["outlines (ground.outlines_built)"] = int(ground.call("outlines_built"))
	print("LOAD BUILDS nav: %d chunk layers baked, %d read back" % [NavWorld.baked, NavWorld.read_back])
	print("LOAD BUILDS nav inputs dumped: %d chunks (NAV_DUMP)" % preload("res://tools/nav_inputs_dump.gd").dump())
	for why in NavWorld.why_packed:  # which inputs differed from the bake's on a chunk laid from the pack
		print("LOAD BUILDS nav why (%s): %d chunks, e.g. %s" % [why, NavWorld.why_packed[why][0], NavWorld.why_packed[why][1]])
	for why in Ground.missed:  # why a piece's outlines were worked out, not read from the bake
		print("LOAD BUILDS outlines missed (%s): %d, e.g. %s" % [why, Ground.missed[why][0], Ground.missed[why][1]])
	var names := counts.keys()
	names.sort()
	var fails: Array = []
	for k in names:
		print("LOAD BUILDS BUILT %s %d" % [k, int(counts[k])])
		if int(counts[k]) > 0:
			fails.append("%s built %d at load" % [k, int(counts[k])])
	_end(fails)


func _secs(since: int) -> float:
	return (Time.get_ticks_msec() - since) / 1000.0


func _end(fails: Array) -> void:
	for f in fails:
		print("LOAD BUILDS FAIL %s" % f)
	print("LOAD BUILDS %s" % ("PASS" if fails.is_empty() else "FAIL %d" % fails.size()))
	quit(0 if fails.is_empty() else 1)
