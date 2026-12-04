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
## Prints "LOAD BUILDS ..." lines, the load's inventory ("LOAD INV | component | how | main ms | worker ms | draws |
## prims | GPU ms | nodes |", then "LOAD INV SUMMARY" for the load and a steady frame: _inventory), and "LOAD BUILDS PASS"
## or "LOAD BUILDS FAIL n"; quits 0/1 (2 on the watchdog). Run it drawn (DISPLAY=:99, no --headless) for real draws,
## primitives and GPU time per component; headless they are counted from the meshes ("est").

const PerfTools := preload("res://scripts/perf_tools.gd")
const Ground := preload("res://scripts/ground.gd")
const NavWorld := preload("res://scripts/nav_world.gd")

const MOST := 900.0  # wall-clock seconds for the title, the forging and the load before the probe gives up
const AFTER := 3.0  # seconds after the opening view stands, so a build begun in its last frame is counted

var _main: Node
var _opening_edits := {}  # WorldStore.edits as the opening view stood


func _initialize() -> void:
	PerfTools.probing = true  # every lap and timed call tallied by name: the inventory's main-thread column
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
	_opening_edits = preload("res://scripts/world_store.gd").edits.duplicate()  # edits up to here are the opening's: none may happen
	var load_main := _tally_total()
	var load_work := _worker_total()
	var a := Time.get_ticks_msec()
	while _secs(a) < AFTER:
		await process_frame
	var fails_inv: Array = await _inventory(load_main, load_work)
	var counts: Dictionary = PerfTools.builds.duplicate()
	# The outlines' own count (ground.gd outlines_built, where it has one): pieces worked out since the realm loaded.
	var ground: Variant = Ground  # untyped: the count is asked by name, so a ground.gd without it still loads the probe
	if (ground as Script).get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "outlines_built"):
		counts["outlines (ground.outlines_built)"] = int(ground.call("outlines_built"))
	print("LOAD BUILDS nav: %d chunk layers baked, %d read back" % [NavWorld.baked, NavWorld.read_back])
	print("LOAD BUILDS nav inputs dumped: %d chunks (NAV_DUMP)" % preload("res://tools/nav_inputs_dump.gd").dump())
	var WorldStore := preload("res://scripts/world_store.gd")
	for piece in WorldStore.builds:  # a world piece built in play where it should have been restored from the bake
		print("LOAD BUILDS world built, not restored (%s): %d, e.g. %s" % [piece, WorldStore.builds[piece][0], WorldStore.builds[piece][1]])
		fails_inv.append("%s built, not restored" % piece)
	for piece in WorldStore.edits:  # built because the realm changed: the opening changes nothing; after it the reign plays on
		var early := int(_opening_edits.get(piece, 0))
		print("LOAD BUILDS world edits (%s): %d before the opening view stood, %d after (the reign playing)" % [piece, early, int(WorldStore.edits[piece]) - early])
		if early > 0:
			fails_inv.append("%s edited %d times before the opening view stood" % [piece, early])
	for piece in WorldStore.played:  # the reign's passing state (a host at rest, a banner at its favour): never a fail
		print("LOAD BUILDS reign's own (%s): %d (hosts at rest, banners, tools: never the bake's)" % [piece, int(WorldStore.played[piece])])
	var names := counts.keys()
	names.sort()
	var fails: Array = fails_inv
	for k in names:
		print("LOAD BUILDS BUILT %s %d" % [k, int(counts[k])])
		if int(counts[k]) > 0:
			fails.append("%s built %d at load" % [k, int(counts[k])])
	_end(fails)


## The load's inventory as a table (Mac 2026-12-04: "one list of every component that draws at load, each marked
## read-from-bake or built live", and where its work runs): component | how | main ms | worker ms | draws | prims |
## GPU ms | nodes, from PerfTools.inventory (each system's read / built / live / per_reign report), the main thread's
## tally by component (its laps and timed calls), the workers' (task() and Jobs). Draws, primitives and GPU time: in a
## drawn run, each component hidden for a few frames and the drop measured (RenderingServer's counters, the viewport's
## measured GPU time); headless, its visible meshes' surfaces and triangles counted ("est"). Then a summary per frame
## type: the load, and a steady frame after it (main vs workers vs GPU). Fails on any component built live; per reign
## (hosts, companies, decisions, borders) and live by nature (water, sky, smoke, traffic, the interface's map) do not.
func _inventory(load_main: float, load_work: float) -> Array:
	var drawn := DisplayServer.get_name() != "headless"
	var vp := root.get_viewport_rid()
	if drawn:
		RenderingServer.viewport_set_measure_render_time(vp, true)
	var base := await _measure(drawn, vp)
	var rows: Array = []
	var inv: Dictionary = PerfTools.inventory
	var keys := inv.keys()
	keys.sort()
	var fails: Array = []
	print("LOAD INV | component | how | main ms | worker ms | draws | prims | GPU ms | nodes |")
	for what: String in keys:
		var e: Dictionary = inv[what]
		var comp := PerfTools.component_of(what)
		var main_ms := 0.0
		for name: String in PerfTools.tally:
			if PerfTools.component_of(name) == comp:
				main_ms += float(PerfTools.tally[name][0]) / 1000.0
		var work_ms := float((PerfTools.worker_tally.get(comp, [0, 0]) as Array)[0]) / 1000.0
		var roots: Array = []
		var nodes := 0
		for id in e["roots"]:
			var n: Variant = (e["roots"][id] as WeakRef).get_ref()
			if n is Node and is_instance_valid(n):
				roots.append(n)
				nodes += PerfTools.nodes_under(n)
		var gpu := "-"
		var draws := "-"
		var prims := "-"
		if not roots.is_empty():
			if drawn:
				for n: Node in roots:
					_show(n, false)
				var off := await _measure(true, vp)
				for n: Node in roots:
					_show(n, true)
				draws = str(int(base[0] - off[0]))
				prims = str(int(base[1] - off[1]))
				gpu = "%.2f" % (base[2] - off[2])
			else:
				var est := Vector2i.ZERO
				for n: Node in roots:
					est += _estimate(n)
				draws = "%d est" % est.x
				prims = "%d est" % est.y
		var how := String(PerfTools.HOW[int(e["how"])])
		print("LOAD INV | %s | %s | %.1f | %.1f | %s | %s | %s | %d |" % [what, how, main_ms, work_ms, draws, prims, gpu, nodes])
		if int(e["how"]) == PerfTools.BUILT:
			fails.append("%s built live at load (%d pieces)" % [what, int(e["n"])])
	# A steady frame after the load: the main thread's process time, the workers' time a frame, the GPU's.
	var f0 := Engine.get_process_frames()
	var w0 := _worker_total()
	var main_sum := 0.0
	for i in 60:
		await process_frame
		main_sum += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var frames := maxi(1, Engine.get_process_frames() - f0)
	print("LOAD INV SUMMARY load: main %.0f ms, workers %.0f ms (named laps and tasks)" % [load_main, load_work])
	print("LOAD INV SUMMARY frame: main %.2f ms, workers %.2f ms, GPU %s, %s draws, %s prims" % [main_sum / 60.0, (_worker_total() - w0) / frames,
		("%.2f ms" % base[2]) if drawn else "n/a (headless)", str(int(base[0])) if drawn else "n/a", str(int(base[1])) if drawn else "n/a"])
	return fails


## Draws, primitives and GPU ms of the frame, averaged over a few frames (zeros headless).
func _measure(drawn: bool, vp: RID) -> Array:
	if not drawn:
		return [0.0, 0.0, 0.0]
	for i in 3:
		await process_frame  # the change shown
	var out := [0.0, 0.0, 0.0]
	for i in 8:
		await process_frame
		out[0] += RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME) / 8.0
		out[1] += RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 8.0
		out[2] += RenderingServer.viewport_get_measured_render_time_gpu(vp) / 8.0
	return out


func _show(n: Node, on: bool) -> void:
	if n is Node3D:
		(n as Node3D).visible = on
	elif n is CanvasItem:
		(n as CanvasItem).visible = on


## Headless: what `n` would draw, counted from its visible meshes (a draw a surface; its triangles, times its copies).
func _estimate(n: Node) -> Vector2i:
	var out := Vector2i.ZERO
	var all := n.find_children("*", "GeometryInstance3D", true, false)
	if n is GeometryInstance3D:
		all.append(n)
	for g in all:
		if not (g as Node3D).is_visible_in_tree():
			continue
		var mesh: Mesh = null
		var copies := 1
		if g is MeshInstance3D:
			mesh = (g as MeshInstance3D).mesh
		elif g is MultiMeshInstance3D and (g as MultiMeshInstance3D).multimesh:
			var mm := (g as MultiMeshInstance3D).multimesh
			mesh = mm.mesh
			copies = mm.instance_count if mm.visible_instance_count < 0 else mm.visible_instance_count
		elif g is GPUParticles3D:
			out.x += (g as GPUParticles3D).draw_passes
			continue
		if mesh == null or copies == 0:
			continue
		out.x += mesh.get_surface_count()
		if mesh is ArrayMesh:
			for si in mesh.get_surface_count():
				var ix := (mesh as ArrayMesh).surface_get_array_index_len(si)
				out.y += (ix if ix > 0 else (mesh as ArrayMesh).surface_get_array_len(si)) / 3 * copies
	return out


func _tally_total() -> float:
	var t := 0.0
	for name in PerfTools.tally:
		t += float(PerfTools.tally[name][0]) / 1000.0
	return t


func _worker_total() -> float:
	var t := 0.0
	for c in PerfTools.worker_tally:
		t += float(PerfTools.worker_tally[c][0]) / 1000.0
	return t


func _secs(since: int) -> float:
	return (Time.get_ticks_msec() - since) / 1000.0


func _end(fails: Array) -> void:
	for f in fails:
		print("LOAD BUILDS FAIL %s" % f)
	print("LOAD BUILDS %s" % ("PASS" if fails.is_empty() else "FAIL %d" % fails.size()))
	quit(0 if fails.is_empty() else 1)
