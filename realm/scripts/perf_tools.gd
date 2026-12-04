extends RefCounted
## The dev measuring aids: the perf log (user://perf.log, every ten seconds, and
## any stall in the verbose log), the triangle budget (--budget), the system
## cycle (GOC_LOOK=cycle / cyclevis) and the looks tried from the shell
## (GOC_LOOK=filmic,aces,nogi,gi3,gihalf,...), with the test switches that hide the woods,
## the sea, the trees or the instancer. Owned by main.gd, which calls them from
## _setup_environment and _process. Off in play unless asked for.

const Main := preload("res://scripts/main.gd")

var main: Main  # the realm being measured: its systems, sky and land


func _init(owner: Main) -> void:
	main = owner
	if probing or OS.is_debug_build():  # the on-screen meter's split too (fps_meter.gd), in every debug build
		owner.ready.connect(_stage_marks)


## The frame cut into the engine's own stages, timed from its own signals and two marker nodes (one processed first,
## one last), averaged over each perf line (GOC_PERF_PROBE): physics and input (the last draw's end to the frame's
## process_frame), process_frame's listeners, every node's _process, what runs after them (deferred calls, timers,
## tweens, skeletons, navigation), and the draw. Names which stage holds the time no job owns.
class StageMark extends Node:
	var tag := ""
	func _process(_d: float) -> void:
		preload("res://scripts/perf_tools.gd").stage(tag)


var _walks := 0  # perf lines written: the dear node walks ride every sixth
static var testing := ""  # what the measuring run is trying now, for the on-screen meter (fps_meter.gd)
static var draw_sum := 0  # the draw stage's microseconds and frames since the cycle last read them
static var draw_n := 0
static var stages := {}  # stage -> [microseconds over the line, frames]
static var _marks := {}  # tag -> its time this frame
func _stage_marks() -> void:
	for t in [["first", -2147483647], ["last", 2147483647]]:
		var m := StageMark.new()
		m.name = "StageMark_" + t[0]
		m.tag = t[0]
		m.process_priority = t[1]
		m.process_mode = Node.PROCESS_MODE_ALWAYS  # under a pause too: else the frame's middle stages and the coroutines' laps go unclosed
		main.add_child(m)
	main.get_tree().process_frame.connect(stage.bind("process_frame"))
	main.get_tree().physics_frame.connect(stage.bind("physics_frame"))
	RenderingServer.frame_pre_draw.connect(stage.bind("pre_draw"))
	RenderingServer.frame_post_draw.connect(stage.bind("post_draw"))


static func stage(tag: String) -> void:
	var now := Time.get_ticks_usec()
	if tag == "process_frame" and _marks.has("post_draw") and not _marks.has("process_frame"):
		_add_stage("1 physics+input", now - int(_marks["post_draw"]))
	_marks[tag] = now
	match tag:
		"first":
			_close_lap()  # the last coroutine resumed this frame ends here (with the deferred calls after it)
			if _marks.has("process_frame"):
				_add_stage("2 process_frame listeners", now - int(_marks["process_frame"]))
		"last":
			if _marks.has("first"):
				_add_stage("3 nodes' _process", now - int(_marks["first"]))
		"pre_draw":
			if _marks.has("last"):
				_add_stage("4 after nodes (deferred, timers, tweens, skeletons, nav)", now - int(_marks["last"]))
		"post_draw":
			if _marks.has("pre_draw"):
				_add_stage("5 draw", now - int(_marks["pre_draw"]))
				draw_sum += now - int(_marks["pre_draw"])
				draw_n += 1
			_marks = {"post_draw": now}


## The last second's draw, our code and physics, for the on-screen meter (fps_meter.gd); empty unless probing.
static var _live := {}  # stage -> [microseconds, frames] since the meter last read
static func live_split() -> String:
	if _live.is_empty():
		return ""
	var f := func(k: String) -> float: return float(_live.get(k, [0, 1])[0]) / 1000.0 / maxf(float(_live.get(k, [0, 1])[1]), 1.0)
	var out := "draw %.0f ms  ·  code %.0f ms  ·  physics %.0f ms" % [f.call("5 draw"), f.call("3 nodes' _process") + f.call("4 after nodes (deferred, timers, tweens, skeletons, nav)"), f.call("1 physics+input")]
	_live.clear()
	return out


static func _add_stage(k: String, usec: int) -> void:
	var lv: Array = _live.get(k, [0, 0])
	lv[0] += usec
	lv[1] += 1
	_live[k] = lv
	var v: Array = stages.get(k, [0, 0, 0])
	v[0] += usec
	v[1] += 1
	v[2] = maxi(int(v[2]), usec)
	stages[k] = v


static func _stages_line() -> String:
	var keys := stages.keys()
	keys.sort()
	var out := PackedStringArray()
	for k in keys:
		var v: Array = stages[k]
		out.append("%s avg %.1fms worst %.0fms" % [k, v[0] / 1000.0 / maxf(v[1], 1), v[2] / 1000.0])
	stages.clear()
	return " | ".join(out)


## Trying a look from the shell, for side-by-side renders: GOC_LOOK=filmic,aces,nogi,nossao,nofog.
func _try_look(look: String) -> void:
	for k in look.split(",", false):
		if k.begins_with("sat="):
			main.env.adjustment_saturation = float(k.substr(4))
		match k:
			"filmic": main.env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
			"aces": main.env.tonemap_mode = Environment.TONE_MAPPER_ACES
			"nogi": main.env.sdfgi_enabled = false
			"gi3": main.env.sdfgi_cascades = 3  # the SDFGI A/B: one cascade fewer
			"gihalf": RenderingServer.gi_set_use_half_resolution(true)  # and the bounce traced at half resolution
			"nossao": main.env.ssao_enabled = false
			"nofog": main.env.fog_enabled = false
			"noshadow": main.sun.shadow_enabled = false
			"noforest": _no_forest = true
			"notrees": _no_trees = true
			"nosea": _no_sea = true
			"noinstancer": _no_instancer = true
			"noparticles": _no_particles = true
			"profile": main._shot["budget"] = 3.0
			"cycle": _cycle = []  # starts once the towns are built; see _cycle_step
			"cyclevis":  # the same, hiding each system rather than pausing it: what each one draws
				_cycle = []
				_cycle_vis = true


## Every ten seconds, how hard the frame is working, to user://perf.log (read
## from outside the game to find what makes it lag).
var _perf_at := 10.0
## Any frame that held the window for over half a second, and what was last
## under way: the spinning cursor's culprits, in the verbose log.
## A test aid (GOC_PERF_PROBE=1, off in play): microseconds spent per named job
## since the last perf line, written on it as "jobs=name:ms/calls,...".
static var probing := OS.get_environment("GOC_PERF_PROBE") != ""
static var _marked := {}  # loading steps already written


## One step of loading reached (the bridge answered, the land, the woods, the towns...): one LOAD line in
## user://perf.log with its time since launch, once per step and always on, so any game shows where load time
## goes. The steps call this; none keeps its own clock.
static func mark(step: String) -> void:
	if _marked.has(step):
		return
	_marked[step] = true
	var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://perf.log") else FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line("%s LOAD %7.2f s %s" % [Time.get_time_string_from_system(), Time.get_ticks_msec() / 1000.0, step])
## Something that is world content BUILT at load instead of read from the bake (Mac 2026-12-04: "bake all of it,
## nothing built at load"): counted by kind for tools/load_builds_probe.gd, which fails on any. The first few of each
## kind print "BUILT <what>"; any thread (a mutex), and nothing while the bake itself makes everything (Kept.baking).
static var builds := {}  # what -> times built at load since start
static var _builds_lock := Mutex.new()
static func built(what: String) -> void:
	if preload("res://scripts/kept.gd").baking:
		return
	_builds_lock.lock()
	var n := int(builds.get(what, 0)) + 1
	builds[what] = n
	_builds_lock.unlock()
	if n <= 3:
		print("BUILT %s" % what)


## A tripwire (always on, once per `what`): a value that must never happen was offered and refused. One TRIP line in
## user://perf.log with who offered it (the stack), and the same as a warning, so the first bad caller is named.
static var _tripped := {}
static func trip(what: String, detail: String) -> void:
	if _tripped.has(what):
		return
	_tripped[what] = true
	var where := "\n".join(get_stack().slice(1).map(func(f): return "  %s:%d %s" % [f.get("source", "?"), int(f.get("line", 0)), f.get("function", "")]))
	push_warning("TRIP %s: %s\n%s" % [what, detail, where])
	var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://perf.log") else FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line("%s TRIP %s: %s\n%s" % [Time.get_time_string_from_system(), what, detail, where])


static var tally := {}  # name -> [microseconds, calls]
## The probe's clip census (the VAT townsfolk plan, step 1): frames each clip was shown on a body in the ring past
## anim_lod.NEAR (where a baked crowd would draw them), since the last perf line. anim_lod.gd counts; written below.
static var ring_clips := {}  # clip -> frames shown
static func seen_clip(clip: String) -> void:
	ring_clips[clip] = int(ring_clips.get(clip, 0)) + 1
static var _frame_cost := {}  # name -> microseconds this frame: a slow frame names what it spent its time on
static func add(name: String, usec: int) -> void:
	if not probing:
		return
	var t: Array = tally.get(name, [0, 0])
	tally[name] = [t[0] + usec, t[1] + 1]
	_frame_cost[name] = int(_frame_cost.get(name, 0)) + usec
	_mark(name)


## A staged coroutine's wait for the next frame (the one way any of ours waits on process_frame): its pieces between
## frames are tallied as `who` (GOC_PERF_PROBE), so the time spent in 'process_frame listeners' is named.
static var _lap_who := &""
static var _lap_at := 0
static func next_frame(who: StringName) -> void:
	_close_lap()
	await (Engine.get_main_loop() as SceneTree).process_frame
	if probing:
		_close_lap()
		_lap_who = who
		_lap_at = Time.get_ticks_usec()


static func _close_lap() -> void:
	if _lap_who != &"":
		add("resume." + _lap_who, Time.get_ticks_usec() - _lap_at)
		_lap_who = &""


## A per-frame call of ours timed (GOC_PERF_PROBE) as `who`: `f` called either way.
static func timed(who: String, f: Callable) -> void:
	if not probing:
		f.call()
		return
	var t0 := Time.get_ticks_usec()
	f.call()
	add(who, Time.get_ticks_usec() - t0)


## What the frame just ended spent over `least` ms on, dearest first, and what no named job accounts for.
static func _dear(took_usec: int, least := 10.0) -> String:
	var named := 0
	var out := PackedStringArray()
	var keys := _frame_cost.keys()
	keys.sort_custom(func(a, b): return int(_frame_cost[a]) > int(_frame_cost[b]))
	for k in keys:
		named += int(_frame_cost[k])
		if _frame_cost[k] / 1000.0 >= least:
			out.append("%s %.0f" % [k, _frame_cost[k] / 1000.0])
	out.append("unnamed %.0f" % ((took_usec - named) / 1000.0))
	# What the engine's own clocks say of the frame before (the unnamed part split): every node's _process together,
	# physics, the navigation server, and the render's CPU side.
	var vp := (Engine.get_main_loop() as SceneTree).root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	out.append("(engine: process %.0f, physics %.0f, navigation %.0f, render_cpu %.0f, gpu %.0f)" % [
		Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.TIME_NAVIGATION_PROCESS) * 1000.0,
		RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu(),
		RenderingServer.viewport_get_measured_render_time_gpu(vp)])
	return ", ".join(out)


## The freeze watch (GOC_PERF_PROBE only): a thread that wakes four times a
## second, and when nothing on the main thread has finished for over a second,
## logs the last job that did, the stage, and the job that came after it in the
## frame before: the one most likely stuck. The official build is stripped, so
## a native sample can't name GDScript; this can.
static var _last_job := ""
static var _last_at := 0
static var _order := PackedStringArray()  # the jobs finished this frame, in order
static var _prev_order := PackedStringArray()  # and in the frame before
static var _watch: Thread
static var _frame_at := 0
static var _frames := 0
static var _slow := 0  # frames over SLOW_FRAME, with _frames: the PERF line's hitch count
const SLOW_FRAME := 0.2  # a frame longer than this is logged (SLOW-FRAME): the player feels it as a hitch
static var _mutex := Mutex.new()


static func _mark(name: String) -> void:
	_mutex.lock()
	_last_job = name
	_last_at = Time.get_ticks_usec()
	_order.append(name)
	_mutex.unlock()
	if _watch == null:
		_watch = Thread.new()
		_watch.start(_watching)


## A new frame: the job order so far becomes the frame before's (main.gd calls
## _log_perf every frame).
static func _frame() -> void:
	_mutex.lock()
	_prev_order = _order
	_order = PackedStringArray()
	_last_at = Time.get_ticks_usec()
	_last_job = "(frame start)"
	_mutex.unlock()


## Stops the freeze watch and joins its thread (shot_harness.quit_clean): left running, it locked a mutex the
## engine had already destroyed at quit ("libc++abi: recursive_mutex lock failed").
static var _watch_stop := false
static func stop_watch() -> void:
	if _watch == null:
		return
	_watch_stop = true
	if _watch.is_started():
		_watch.wait_to_finish()
	_watch = null


static func _watching() -> void:
	var told := 0
	while not _watch_stop:
		OS.delay_msec(250)
		_mutex.lock()
		var at := _last_at
		var job := _last_job
		var before := _prev_order.duplicate()
		var now := _order.duplicate()
		_mutex.unlock()
		var quiet := Time.get_ticks_usec() - at
		if quiet > 1000000 and at != told:
			told = at
			var i := before.find(job)
			var next := before[i + 1] if i >= 0 and i + 1 < before.size() else "(after the last wrapped job: an unwrapped node, physics, navigation or rendering)"
			printerr("FREEZE-WATCH %.1f s with nothing finished: last done %s, next in the frame before %s; done this frame %s" % [quiet / 1000000.0, job, next, ",".join(now)])


func _log_perf(delta: float) -> void:
	if probing:
		# Timed on the wall clock between frames: the engine's delta is smoothed.
		var now := Time.get_ticks_usec()
		var took := (now - _frame_at) / 1000000.0 if _frame_at > 0 else 0.0
		_frame_at = now
		_frames += 1
		if took > SLOW_FRAME:
			_slow += 1
			_mutex.lock()
			var jobs := _prev_order.duplicate()
			_mutex.unlock()
			print("SLOW-FRAME %d ms at %.1f s (stage %s); spent: %s; the frame before's jobs %s" % [int(took * 1000.0), Time.get_ticks_msec() / 1000.0, Engine.get_meta("stage", ""), _dear(int(took * 1000000.0)), ",".join(jobs)])
		_frame_cost.clear()
		_frame()
	if delta > 0.5:
		print_verbose("STALL %.2f s after: %s" % [delta, Engine.get_meta("stage", "")])
	_perf_at -= delta
	if _perf_at > 0.0:
		return
	_perf_at = 10.0
	var t_log := Time.get_ticks_usec()
	_write_perf()
	add("perf.log", Time.get_ticks_usec() - t_log)  # the probe's own cost, named, so a SLOW-FRAME never blames the game for it


## The ten-second line in user://perf.log (and, measuring, the PERF line and the minute's node walks).
func _write_perf() -> void:
	var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://perf.log") else FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line("%s fps=%d frame=%.1fms process=%.1fms draws=%d objects=%d prims=%dk nodes=%d dist=%.0f towns_building=%s" % [
		Time.get_time_string_from_system(), Engine.get_frames_per_second(),
		1000.0 / maxf(Engine.get_frames_per_second(), 1.0), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME), Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000.0), Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		main.rig.distance if main.rig else 0.0, main.towns.building() if main.towns and main.towns.has_method("building") else "?"])
	if probing and main.towns and main.towns.building():
		f.store_line("    raising %s" % main.towns.building_at())
	if probing:
		# The render's own clock (Godot measures it once asked): CPU submitting the frame, GPU drawing it.
		var vp_rid := main.get_viewport().get_viewport_rid()
		RenderingServer.viewport_set_measure_render_time(vp_rid, true)
		var render_cpu := RenderingServer.viewport_get_measured_render_time_cpu(vp_rid) + RenderingServer.get_frame_setup_time_cpu()
		var render_gpu := RenderingServer.viewport_get_measured_render_time_gpu(vp_rid)
		# The people walked once a minute with the other node walks (every ten seconds they were the probe's own hitch).
		var walk := _walks % 6 == 0
		var folk: Array = main.get_tree().get_nodes_in_group("people") if walk else []
		var minds := folk.filter(func(n): return n.get_node_or_null("Mind") != null).size()
		# The jobs' tally since the last line, on this line too (the run's log is what is read; perf.log has it below).
		var tallied := PackedStringArray()
		for k in tally:
			tallied.append("%s:%.1fms/%d" % [k, tally[k][0] / 1000.0, tally[k][1]])
		print("PERF video=%.0fMB buffers=%.0fMB static=%.0fMB frames=%d over_200ms=%d fps=%d process=%.1fms render_cpu=%.1fms gpu=%.1fms people=%d minds=%d view=%dx%d scale=%.2f jobs=%s holders=%s" % [Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0, Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, _frames, _slow,
			Engine.get_frames_per_second(), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, render_cpu, render_gpu, folk.size(), minds, main.get_viewport().get_visible_rect().size.x, main.get_viewport().get_visible_rect().size.y, main.get_viewport().scaling_3d_scale, ",".join(tallied), _holders(folk) if walk else "-"])
	if probing:
		f.store_line("    stages " + _stages_line())
		_walks += 1
		if _walks % 6 == 1:
			f.store_line("    people by holder (all/visible) " + _holders(main.get_tree().get_nodes_in_group("people")))  # the node walks once a minute: every ten seconds they were the probe's own 250-350 ms hitch
			f.store_line("    every frame " + _tickers())
			f.store_line("    textures " + _textures())
			var torn := _torn()
			if torn != "":
				f.store_line("    TORN " + torn)
	if probing and not tally.is_empty():
		var jobs := PackedStringArray()
		for k in tally:
			jobs.append("%s:%.1fms/%d" % [k, tally[k][0] / 1000.0, tally[k][1]])
		f.store_line("    jobs (10 s) " + ", ".join(jobs))
		if _walks % 6 == 1:
			f.store_line("    engine " + _engine_counts())  # every node in the tree: once a minute with the other walks
		if _walks % 6 == 1 and main.terrain and main.terrain.forest and main.get_viewport().get_camera_3d():
			f.store_line("    woods " + main.terrain.forest.census(main.get_viewport().get_camera_3d()))  # forest.gd: tiers in range and on screen
	if probing and not ring_clips.is_empty():
		var by := ring_clips.keys()
		by.sort_custom(func(x, y): return int(ring_clips[x]) > int(ring_clips[y]))
		var shown := PackedStringArray()
		for k in by:
			shown.append("%s:%d" % [k, ring_clips[k]])
		f.store_line("    ring clips (10 s) " + ", ".join(shown))
		ring_clips.clear()
		tally.clear()


## The triangle budget's check (--budget=<millions>, Mac 2026-11-15: "13.5M to 10.3M is nothing", target 2-3M): once
## the shot is taken (shot_harness, the camera framed and the towns standing), DrawCensus counts what the camera draws by part; CHECK lines in perf.log and on stdout say the
## total against the budget, the dearest parts, and every batch too wide to be culled. Fails (exit 1) when over.
## Torn frames (Mac 2026-11-15: ground and men stretched into fans across the land): every drawn GeometryInstance3D
## whose transform, box or (a MultiMesh's) copies hold a number that isn't finite or a place far off the realm, or
## whose box is far bigger than a thing of its kind. Prints TORN lines; a test aid behind --torn, never in play.
func torn_check() -> void:
	if not main._shot.has("torn"):
		return
	var bad := func(v: Vector3) -> bool: return not (is_finite(v.x) and is_finite(v.y) and is_finite(v.z)) or v.length() > 5000.0
	var n := 0
	for g in main.find_children("*", "GeometryInstance3D", true, false):
		var gi := g as GeometryInstance3D
		if not gi.is_visible_in_tree():
			continue
		var xf := gi.global_transform
		var box := gi.get_aabb()
		var why := ""
		if bad.call(xf.origin) or bad.call(xf.basis.x) or bad.call(xf.basis.y) or bad.call(xf.basis.z):
			why = "transform %s" % str(xf)
		elif bad.call(box.position) or bad.call(box.size):
			why = "box %s" % str(box)
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh:
			var mm := (gi as MultiMeshInstance3D).multimesh
			var count := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			for i in count:
				var t := mm.get_instance_transform(i)
				if bad.call(t.origin) or bad.call(t.basis.x) or bad.call(t.basis.y) or bad.call(t.basis.z):
					why = "copy %d of %d: %s" % [i, count, str(t)]
					break
				if mm.use_custom_data:
					var c := mm.get_instance_custom_data(i)
					if not (is_finite(c.r) and is_finite(c.g) and is_finite(c.b) and is_finite(c.a)) or absf(c.g) > 100000.0 or absf(c.b) > 100000.0:
						why = "copy %d custom %s" % [i, str(c)]
						break
		if why != "":
			n += 1
			print("TORN %s (%s, box %s): %s" % [gi.get_path(), gi.get_class(), str(box.size), why])
	for line in preload("res://scripts/bulk.gd").torn():  # the batch drawer's copies stand under the tree's root
		n += 1
		print("TORN bulk " + line)
	for sk in main.find_children("*", "Skeleton3D", true, false):
		var k := sk as Skeleton3D
		if not k.is_visible_in_tree():
			continue
		for b in k.get_bone_count():
			var t := k.global_transform * k.get_bone_global_pose(b)
			if bad.call(t.origin) or bad.call(t.basis.x) or bad.call(t.basis.y) or bad.call(t.basis.z) or t.basis.get_scale().length() > 20.0 or t.origin.distance_to(k.global_position) > 20.0:
				n += 1
				print("TORN bone %s of %s: %s" % [k.get_bone_name(b), k.get_path(), str(t)])
				break
	print("TORN %d drawn things broken" % n)


func budget_check() -> void:
	var cam := main.get_viewport().get_camera_3d()
	if not main._shot.has("budget") or cam == null:
		return
	var c := preload("res://scripts/draw_census.gd").by_part(cam, main)
	var budget := float(main._shot["budget"]) * 1000000.0
	var by: Dictionary = c["by"]
	var keys := by.keys()
	keys.sort_custom(func(x, y): return by[x] > by[y])
	var out := PackedStringArray(["CHECK triangles %.2fM budget %.2fM %s" % [c["all"] / 1000000.0, budget / 1000000.0, "ok" if c["all"] <= budget else "FAIL"]])
	for k in keys.slice(0, 12):
		out.append("CHECK part %.2fM %s" % [by[k] / 1000000.0, k])
	for w in c["wide"]:
		out.append("CHECK wide FAIL " + str(w))
	var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://perf.log") else FileAccess.WRITE)
	if f:
		f.seek_end()
	for l in out:
		print(l)
		if f:
			f.store_line(l)


var _no_instancer := false  # test: Terrain3D's instancer switched off
var _no_sea := false  # test: hide the sea
var _no_trees := false  # test: hide what Terrain3D's instancer draws
var _no_forest := false  # GOC_LOOK=noforest: the woods hidden, to measure what they cost
var _no_particles := false  # GOC_LOOK=noparticles: every particle system stopped and hidden, to measure what the GPU spends simulating them
var _particles_at := 0.0
## GOC_LOOK=cycle: once the realm is built, each system in turn stops processing
## for a few seconds while script time and frame rate are averaged, so the
## frame's cost can be pinned on the system that carries it.
var _cycle = null
var _cycle_vis := false
var _cycle_prims := 0.0
var _cycle_began := false
var _cycle_wait := 0.0
var _cycle_i := -1
var _cycle_t := 0.0
var _cycle_sum := 0.0
var _cycle_fps := 0.0
var _cycle_n := 0
var _cycle_base := Vector2.ZERO  # the baseline just before: its process ms and fps
var _fx_was := {}  # the effects as the look had them, put back as each comes on again
func _cycle_step(delta: float) -> void:
	if _cycle == null or main.towns == null or main.terrain.width == 0 or (main.towns.building() and not _cycle_began):
		return
	if not _cycle_began:
		_cycle_wait += delta
		if _cycle_wait < 40.0:  # the world keeps streaming in for a while after the towns are built: measure steady play only
			return
	_cycle_began = true
	if _cycle.is_empty():
		_cycle = [["nothing", null], ["villagers", main.villagers], ["units", main.units], ["scenes", main.scenes], ["towns", main.towns], ["labels", main.labels], ["director", main.director], ["ui", main.ui], ["sound", main.sound], ["countryside", main.countryside], ["roads", main.roads], ["terrain", main.terrain], ["bridge", main.bridge], ["anim", main.get_node_or_null("AnimLOD")], ["chatter", main.get_node_or_null("Chatter")], ["control", main.control], ["awareness", main.get_node_or_null("Awareness")], ["traffic", main.get_node_or_null("Traffic")]]
		if _cycle_vis:
			_cycle = [["nothing", null], ["villagers", main.villagers], ["units", main.units], ["scenes", main.scenes], ["towns", main.towns], ["countryside", main.countryside], ["roads", main.roads], ["forest", main.terrain.forest], ["ground", main.terrain.land3d], ["rivers", main.terrain.get_node_or_null("Rivers")], ["vegetation", main.terrain.vegetation], ["sea", main.terrain.get_node_or_null("Sea")], ["seafloor", main.terrain.get_node_or_null("SeaFloor")], ["grass", main.terrain.get_node_or_null("GrassBatches")], ["wear", main.terrain.get_node_or_null("Wear")], ["bulk", main.get_tree().root.get_node_or_null("Bulk")], ["terrain", main.terrain]]
			for c in main.terrain.get_children():  # every child of the ground, named or not: hiding all of it doubles fps
				if c is Node3D and not _cycle.any(func(e): return e[1] == c):
					_cycle.insert(_cycle.size() - 1, ["t:" + String(c.name), c])
			for c in main.get_children():  # and every other layer of the realm (a field battle, a siege, the camps)
				if c is Node3D and c != main.terrain and not _cycle.any(func(e): return e[1] == c):
					_cycle.insert(_cycle.size() - 1, ["m:" + String(c.name), c])
			# The woods by tier (forest.gd's meta "tier": full, mid, card, map): which of them costs the frame.
			var woods: Node = main.terrain.forest
			if woods:
				for tier in ["full", "mid", "card", "map"]:
					_cycle.append(["forest:" + tier, func(on: bool):
						for c in woods.batches():
							if c is GeometryInstance3D and String(c.get_meta("tier", "")) == tier:
								(c as GeometryInstance3D).visible = on])
				_cycle.append(["forest: full and mid without shadows", func(on: bool):
					for c in woods.batches():
						if c is GeometryInstance3D and String(c.get_meta("tier", "")) in ["full", "mid"]:
							(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if on else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF])
				_cycle.append(["forest: lod_bias 1 (Godot's own thinning)", func(on: bool):
					for c in woods.batches():
						if c is GeometryInstance3D and c.has_meta("tier"):
							if not c.has_meta("lod_was"):
								c.set_meta("lod_was", (c as GeometryInstance3D).lod_bias)
							(c as GeometryInstance3D).lod_bias = float(c.get_meta("lod_was")) if on else 1.0])
			# The renderer's own effects, each off in turn (what each costs the draw).
			var env := main.env
			var sun := main.sun
			_cycle.append(["fx:shadows", func(on: bool): sun.shadow_enabled = on])
			_cycle.append(["fx:sdfgi", func(on: bool): env.sdfgi_enabled = on and bool(_fx_was.get("sdfgi", false))])
			_cycle.append(["fx:ssao", func(on: bool): env.ssao_enabled = on and bool(_fx_was.get("ssao", false))])
			_cycle.append(["fx:ssil", func(on: bool): env.ssil_enabled = on and bool(_fx_was.get("ssil", false))])
			_cycle.append(["fx:volfog", func(on: bool): env.volumetric_fog_enabled = on and bool(_fx_was.get("vol", false))])
			_cycle.append(["fx:glow", func(on: bool): env.glow_enabled = on and bool(_fx_was.get("glow", false))])
			var vp := main.get_viewport()
			var lod0 := vp.mesh_lod_threshold
			_cycle.append(["fx:lod x4 (simpler meshes sooner)", func(on: bool): vp.mesh_lod_threshold = lod0 if on else lod0 * 4.0])
			_cycle.append(["fx:lod x10", func(on: bool): vp.mesh_lod_threshold = lod0 if on else lod0 * 10.0])
			var sd := sun.directional_shadow_max_distance
			_cycle.append(["fx:shadow reach half", func(on: bool): sun.directional_shadow_max_distance = sd if on else sd * 0.5])
			var sc := vp.scaling_3d_scale
			_cycle.append(["fx:render scale 0.5", func(on: bool): vp.scaling_3d_scale = sc if on else 0.5])
			_fx_was = {"sdfgi": env.sdfgi_enabled, "ssao": env.ssao_enabled, "ssil": env.ssil_enabled, "vol": env.volumetric_fog_enabled, "glow": env.glow_enabled}
		# A baseline before every system: the realm keeps settling for minutes, so each is read against the one just
		# before it (cycle39: 137 ms at the start, 25 ms by the end, whatever was off).
		var paired := []
		for e in _cycle:
			if e[0] != "nothing":
				paired.append(["nothing", null])
				paired.append(e)
		_cycle = paired
		_cycle_i = 0
		_cycle_t = 0.0
	_cycle_t += delta
	if _cycle_t <= 2.0:
		draw_sum = 0
		draw_n = 0
	if _cycle_t > 2.0:  # let it settle before measuring
		_cycle_sum += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		_cycle_fps += Engine.get_frames_per_second()
		_cycle_prims += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		_cycle_n += 1
	if _cycle_t < 8.0:
		return
	var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE)
	if f:
		f.seek_end()
		var ms := _cycle_sum / maxf(_cycle_n, 1)
		var fps := _cycle_fps / maxf(_cycle_n, 1)
		if _cycle[_cycle_i][0] == "nothing":
			_cycle_base = Vector2(ms, fps)
		else:
			f.store_line("CYCLE %s=%s saves=%.1fms (%.1f -> %.1f) fps %.1f -> %.1f draw=%.1fms prims=%dk" % ["hidden" if _cycle_vis else "off", _cycle[_cycle_i][0], _cycle_base.x - ms, _cycle_base.x, ms, _cycle_base.y, fps, draw_sum / 1000.0 / maxf(draw_n, 1), int(_cycle_prims / maxf(_cycle_n, 1) / 1000.0)])
	var was_e: Variant = _cycle[_cycle_i][1]
	if was_e is Callable:
		(was_e as Callable).call(true)
	var was: Node = was_e if was_e is Node else null
	if was:
		if _cycle_vis:
			was.visible = true
		else:
			was.process_mode = Node.PROCESS_MODE_INHERIT
	_cycle_i += 1
	_cycle_t = 0.0
	_cycle_sum = 0.0
	_cycle_fps = 0.0
	_cycle_n = 0
	_cycle_prims = 0.0
	if _cycle_i >= _cycle.size():
		_cycle = null
		testing = "done"
		return
	testing = "%s hidden or off (%d of %d)" % [_cycle[_cycle_i][0], _cycle_i, _cycle.size() - 1]
	var next_e: Variant = _cycle[_cycle_i][1]
	if next_e is Callable:
		(next_e as Callable).call(false)
	var next: Node = next_e if next_e is Node else null
	if next:
		if _cycle_vis:
			next.visible = false
		else:
			next.process_mode = Node.PROCESS_MODE_DISABLED


## The GOC_LOOK test switches, each frame: the woods, the instancer, the sea or
## the trees hidden, to measure what they cost.
func _test_hides() -> void:
	if _no_particles and Time.get_ticks_msec() * 0.001 > _particles_at:
		_particles_at = Time.get_ticks_msec() * 0.001 + 5.0  # new fires and hearths come and go: every 5 s
		for p in main.get_tree().root.find_children("*", "GPUParticles3D", true, false):
			(p as GPUParticles3D).emitting = false
			(p as GPUParticles3D).visible = false
	if _no_forest and main.terrain.forest:
		main.terrain.forest.visible = false
	if _no_instancer and main.terrain.land3d and main.terrain.land3d.land and main.terrain.land3d.land.instancer_mode != 0:
		main.terrain.land3d.land.instancer_mode = 0
	if _no_sea:
		for n in main.terrain.get_children():
			if n.name.to_lower().contains("ocean") or n.name.to_lower().contains("sea"):
				n.visible = false
	if _no_trees and main.terrain.land3d and main.terrain.land3d.land:
		for m in main.terrain.land3d.land.find_children("*", "MultiMeshInstance3D", true, false):
			m.visible = false


## What the engine runs each frame outside any script's _process (the probe's
## other half): physics time and the per-frame things by kind. A walk of the
## tree every ten seconds, while probing only.
func _engine_counts() -> String:
	var n := {"bt_players": 0, "bt_active": 0, "mixers_self": 0, "particles": 0, "labels3d": 0, "nav_agents": 0, "lights": 0}
	for node in main.get_tree().root.find_children("*", "", true, false):
		if node is BTPlayer:
			n["bt_players"] += 1
			if (node as BTPlayer).active:
				n["bt_active"] += 1
		elif node is AnimationMixer:
			if (node as AnimationMixer).active and (node as AnimationMixer).callback_mode_process != AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL:
				n["mixers_self"] += 1  # advancing itself every frame, not through anim_lod
		elif node is CPUParticles3D or node is GPUParticles3D:
			n["particles"] += 1
		elif node is Label3D:
			n["labels3d"] += 1
		elif node is NavigationAgent3D:
			n["nav_agents"] += 1
		elif node is Light3D and (node as Light3D).visible:
			n["lights"] += 1
	return "physics=%.1fms nav=%d %s" % [Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		int(Performance.get_monitor(Performance.NAVIGATION_ACTIVE_MAPS)), " ".join(n.keys().map(func(k): return "%s=%d" % [k, n[k]]))]


## Who holds the realm's people (GOC_PERF_PROBE): each body counted under the first script above it (villagers.gd,
## castle_life.gd, units.gd, town_life.gd...), as all/visible-in-tree, most first: which layer the count comes from.
static func _holders(folk: Array) -> String:
	var by := {}
	for n in folk:
		var up: Node = (n as Node).get_parent()
		while up != null and up.get_script() == null:
			up = up.get_parent()
		var key := String((up.get_script() as Script).resource_path.get_file().get_basename()) if up != null else "?"
		var c: Array = by.get(key, [0, 0])
		c[0] += 1
		c[1] += 1 if (n as Node3D).is_visible_in_tree() else 0
		by[key] = c
	var keys := by.keys()
	keys.sort_custom(func(x, y): return int(by[x][0]) > int(by[y][0]))
	var out := PackedStringArray()
	for k in keys:
		out.append("%s:%d/%d" % [k, by[k][0], by[k][1]])
	return ",".join(out)


## Anything drawn whose place or size is absurd (GOC_PERF_PROBE): a world box over TORN_UNITS across or not finite,
## by its path from main, so a torn frame (Mac 2026-11-15: grey sheets streaked across the land) names what tore.
const TORN_UNITS := 150.0
func _torn() -> String:
	var out := PackedStringArray()
	for g: GeometryInstance3D in main.find_children("*", "GeometryInstance3D", true, false):
		if not g.is_visible_in_tree() or g is GPUParticles3D or g is CPUParticles3D:
			continue
		var box: AABB = g.global_transform * g.get_aabb()
		if not box.size.is_finite() or not box.position.is_finite() or box.size.length() > TORN_UNITS:
			if g.get_parent() == main.terrain or String(g.name).begins_with("Sea") or g.get_class() == "Terrain3D":
				continue  # the land and the sea are realm-wide by design
			out.append("%s %s size=%s" % [String(main.get_path_to(g)), g.get_class(), str(box.size)])
			if out.size() >= 8:
				break
	return ", ".join(out)


## Who runs code every frame (GOC_PERF_PROBE): nodes with _process or _physics_process on, by their script (else their
## class), most first, so the frame's time no named job holds can be pinned on someone.
## Where video memory goes (the Mac swapped 14 GB with the game at 7 GB of it, every frame waiting on paged-out
## memory): every texture the realm's materials hold, once each, its bytes by folder and the dearest few (Godot 4.7
## binds no per-texture list; bytes worked from size and format, mipmaps a third more).
func _textures() -> String:
	var seen := {}
	var mats := {}
	for g in main.get_tree().root.find_children("*", "GeometryInstance3D", true, false):
		var gi := g as GeometryInstance3D
		for m in [gi.material_override, gi.material_overlay]:
			if m:
				mats[m] = true
		var mesh: Mesh = gi.get("mesh") if gi is MeshInstance3D else ((gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh else null)
		if mesh:
			for i in mesh.get_surface_count():
				var m := mesh.surface_get_material(i)
				if m:
					mats[m] = true
		if gi is MeshInstance3D:
			for i in (gi as MeshInstance3D).get_surface_override_material_count():
				var m := (gi as MeshInstance3D).get_surface_override_material(i)
				if m:
					mats[m] = true
	for m: Material in mats:
		var walk := m
		while walk:
			for pr in walk.get_property_list():
				var v: Variant = walk.get(pr["name"])
				if v is Texture2D:
					seen[v] = true
			walk = walk.next_pass
	var by := {}
	var all := 0
	var top: Array = []
	for t: Texture2D in seen:
		var rid := t.get_rid()
		var fmt := RenderingServer.texture_get_format(rid) if rid.is_valid() else Image.FORMAT_RGBA8
		var bpp := 4.0
		if fmt >= Image.FORMAT_DXT1 and fmt <= Image.FORMAT_ASTC_8x8_HDR:
			bpp = 1.0
		elif fmt == Image.FORMAT_RGBAH:
			bpp = 8.0
		elif fmt == Image.FORMAT_RGBAF:
			bpp = 16.0
		elif fmt == Image.FORMAT_L8 or fmt == Image.FORMAT_R8:
			bpp = 1.0
		var b := int(t.get_width() * t.get_height() * bpp * 1.33)
		all += b
		var p := t.resource_path
		var k := p.get_base_dir().trim_prefix("res://") if p != "" and not p.contains("::") else "(made in game)"
		by[k] = int(by.get(k, 0)) + b
		top.append([b, "%s %dx%d f%d" % [p.get_file() if p != "" else "?", t.get_width(), t.get_height(), fmt]])
	var keys := by.keys()
	keys.sort_custom(func(x, y): return by[x] > by[y])
	var out := PackedStringArray(["%d textures %dMB of video %dMB" % [seen.size(), all >> 20, int(Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED)) >> 20]])
	for k in keys.slice(0, 12):
		out.append("%s:%dMB" % [k, by[k] >> 20])
	top.sort_custom(func(x, y): return x[0] > y[0])
	for x in top.slice(0, 8):
		out.append("[%s %dMB]" % [x[1], x[0] >> 20])
	return ", ".join(out)


func _tickers() -> String:
	var by := {}
	for n in main.get_tree().root.find_children("*", "", true, false):
		if not (n.is_processing() or n.is_physics_processing()):
			continue
		var sc: Script = n.get_script()
		var k := String(sc.resource_path).get_file() if sc and sc.resource_path != "" else n.get_class()
		by[k] = int(by.get(k, 0)) + 1
	var keys := by.keys()
	keys.sort_custom(func(a, b): return by[a] > by[b])
	var out := PackedStringArray()
	for k in keys.slice(0, 15):
		out.append("%s:%d" % [k, by[k]])
	return ", ".join(out)
