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


## The frame's phases on the main thread (GOC_FRAME_LOG columns, probing): physics steps run and their wall time (with
## their scripts, navigation and the physics server's step), process_frame listeners, every node's _process (engine
## internal process too: animation players, skeletons, agents), what runs after them up to the draw (deferred calls,
## timers, tweens, navigation process and RenderingServer.sync: the wait on the render thread), the gap from the last
## draw call to this frame's start (audio, input, the engine's frame end), and the render thread's own draw.
static var _ph_n := 0  # physics steps so far this frame
static var _ph_at := 0  # the first one's start
static var _ph_pre := 0  # the last frame_pre_draw (main thread)
static var _ph_cur := [0, 0, 0, 0, 0, 0]  # this frame: steps, physics, listeners, nodes, after, gap (usec)
static var ph_done := [0, 0, 0, 0, 0, 0]  # the last frame complete
static var _rt_q := 0  # render thread: when the draw was queued, and how long the last one took (under _render_lock)
static var rt_draw := 0
static var _ph_pf := 0  # this frame's process_frame, first and last marks (the stage marks' own _marks is reset on the render thread)
static var _ph_first := 0
static var _ph_last := 0
## A census of what the engine animates and simulates (GOC_PERF_CENSUS=1, every 5 s): written on that frame's line.
static var census := ""
const _After := preload("res://scripts/perf_after.gd")  # the untimed stretches named (after phase, render-thread tasks, gap)
static func _phase(tag: String, now: int) -> void:
	match tag:
		"physics_frame":
			if _ph_n == 0:
				_ph_at = now
			_ph_n += 1
		"process_frame":
			var start := _ph_at if _ph_n > 0 else now
			_After.frame_start(start)
			_ph_cur = [_ph_n, now - _ph_at if _ph_n > 0 else 0, 0, 0, 0, start - _ph_pre if _ph_pre > 0 else 0]
			_ph_n = 0
			_ph_pf = now
		"first":
			_ph_first = now
			_ph_cur[2] = now - _ph_pf
		"last":
			_ph_last = now
			_ph_cur[3] = now - _ph_first
			_After.last(now)
		"pre_draw":
			_ph_cur[4] = now - _ph_last
			ph_done = _ph_cur.duplicate()
			_After.pre_draw(now)
			_ph_pre = now
			_render_lock.lock()
			_rt_q = now
			_render_lock.unlock()
		"post_draw":  # on the render thread when it is on
			_render_lock.lock()
			if _rt_q > 0:
				rt_draw = now - _rt_q
			_render_lock.unlock()
			_After.post_draw(now)


static func stage(tag: String) -> void:
	var now := Time.get_ticks_usec()
	if probing:
		_phase(tag, now)
		if tag == "physics_frame":
			return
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
			"noocc": main.get_viewport().use_occlusion_culling = false  # the occlusion A/B (W10): culling only, never the look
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
			"costs":  # the open GPU items one at a time against a baseline before each, three rounds (W2, W4, W11, B9)
				_cycle = []
				_cycle_costs = true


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
	# With the video memory standing after it (W15, 2026-12-05: 5.25 GB held at the title before any town; which step
	# holds it): video, textures (render targets included), buffers, in MB. Also printed, so game.log carries it.
	var mb := func(k: int) -> int: return int(RenderingServer.get_rendering_info(k) / 1048576)
	var line := "%s LOAD %7.2f s %s | video %dMB textures %dMB buffers %dMB static %dMB" % [Time.get_time_string_from_system(), Time.get_ticks_msec() / 1000.0, step,
		mb.call(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED), mb.call(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED),
		mb.call(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED), int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576)]
	log_lines([line])
	if probing:
		print(line)
## Something that is world content BUILT at load instead of read from the bake (Mac 2026-12-04: "bake all of it,
## nothing built at load"): counted by kind for tools/load_builds_probe.gd, which fails on any. The first few of each
## kind print "BUILT <what>"; any thread (a mutex), and nothing while the bake itself makes everything (Kept.baking).
static var builds := {}  # what -> times built at load since start
static var _builds_lock := Mutex.new()
static func built(what: String, root: Node = null) -> void:
	if preload("res://scripts/kept.gd").baking:
		return
	_builds_lock.lock()
	var n := int(builds.get(what, 0)) + 1
	builds[what] = n
	_builds_lock.unlock()
	_stood(what, BUILT, root)
	if n <= 3:
		print("BUILT %s" % what)


## The load's inventory (Mac 2026-12-04: "one list of every component that draws at load, each marked read-from-bake or
## built live", and where its work runs). Every system that sets anything visible down at load says how it came:
##   read(what)  - from res://baked (kept.gd, town_store.gd, people_store.gd, realm_chunks.gd): nothing worked out;
##   built(what) - worked out live (world content the bake should have made: tools/load_builds_probe.gd FAILS on it);
##   live(what)  - made live by its nature, never baked: a shader's water, the sky, the weather, smoke and flames,
##                 moving traffic, the interface's map (the probe lists it, no fail);
##   per_reign(what) - what this reign holds (its hosts, companies, decisions, borders): varies by design, no fail.
## `root`: the node it stood under (any thread may report; a node is only kept as a weak reference), so the probe can
## count its nodes and, in a drawn run, hide it for a frame to measure its draws, primitives and GPU time. Its
## main-thread time is the tally of its own laps and timed calls (next_frame / timed, named "<file>:<line>" or
## "<file>.<step>"); its workers' time comes from task() and Jobs, by the same first word.
enum { READ, BUILT, LIVE, PER_REIGN }
const HOW := ["read", "built", "live", "per reign"]
static var inventory := {}  # what -> {how, n, roots: {instance id: WeakRef}}
static func read(what: String, root: Node = null) -> void:
	_stood(what, READ, root)
static func live(what: String, root: Node = null) -> void:
	_stood(what, LIVE, root)
static func per_reign(what: String, root: Node = null) -> void:
	_stood(what, PER_REIGN, root)
static func _stood(what: String, how: int, root: Node) -> void:
	if preload("res://scripts/kept.gd").baking:
		return
	_builds_lock.lock()
	var e: Dictionary = inventory.get_or_add(what, {"how": how, "n": 0, "roots": {}})
	e["n"] = int(e["n"]) + 1
	if how == BUILT or (how == LIVE and int(e["how"]) == READ):
		e["how"] = how  # one piece built live marks the whole component built
	if root and (e["roots"] as Dictionary).size() < 4096:
		(e["roots"] as Dictionary)[root.get_instance_id()] = weakref(root)
	_builds_lock.unlock()


## Worker time by component (µs, calls): task() and Jobs add to it from any thread.
static var worker_tally := {}  # component -> [usec, calls]
static func worker(what: String, usec: int) -> void:
	_builds_lock.lock()
	var t: Array = worker_tally.get(what, [0, 0])
	worker_tally[what] = [int(t[0]) + usec, int(t[1]) + 1]
	_builds_lock.unlock()


## A pool task's time: the worker column, and (probing) told when the render thread ran it (perf_after.gd).
static func _ran(what: String, usec: int) -> void:
	worker(what, usec)
	if probing and _After.on_rt():
		_After.rt_task(what, usec)


## Jobs' pool tasks (jobs.gd _work): the worker column by component, the whole tag when the render thread ran it.
static func ran(tag: String, usec: int) -> void:
	worker(component_of(tag), usec)
	if probing and _After.on_rt():
		_After.rt_task(tag, usec)


## WorkerThreadPool.add_task, its time tallied to `what` (the component: its file's name).
static func task(what: String, f: Callable, high := false, desc := "") -> int:
	return WorkerThreadPool.add_task(func() -> void:
		var t0 := Time.get_ticks_usec()
		f.call()
		_ran(what, Time.get_ticks_usec() - t0), high, desc if desc != "" else what)


## A task nobody waits on (fire and forget): as task(), and reaped by reap_loose() once it has finished. Godot's
## WorkerThreadPool docs: every task must be waited on, or its entry and its bound arguments (a chunk's faces, a
## pack's bytes) are never freed. Its callable is held here until after the wait, so what it holds is let go on the
## main thread, never inside the pool's lock (Jobs.HELD, kept.gd).
static var _loose: Array = []  # [task id, the callable], main thread only
static func loose(what: String, f: Callable, high := false, desc := "") -> int:
	var job := func() -> void:
		var t0 := Time.get_ticks_usec()
		f.call()
		_ran(what, Time.get_ticks_usec() - t0)
	var id := WorkerThreadPool.add_task(job, high, desc if desc != "" else what)
	_loose.append([id, job])
	return id


## Waits on (frees) every loose task that has finished; `all`: every one, finished or not (a realm torn down).
## Main thread, once a frame (jobs.gd _process).
static func reap_loose(all := false) -> void:
	if all:
		_log_mutex.lock()
		var fid := _flush_id if not _log_flushing else -1
		if fid >= 0:
			_flush_id = -1
		_log_mutex.unlock()
		if fid >= 0:
			WorkerThreadPool.wait_for_task_completion(fid)
	if _loose.is_empty():
		return
	var left: Array = []
	for e: Array in _loose:
		var id := int(e[0])
		if all or WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
		else:
			left.append(e)
	_loose = left  # the finished callables dropped here, on the main thread


## WorkerThreadPool.add_group_task, its time tallied to `what`.
static func group_task(what: String, f: Callable, count: int, tasks := -1, high := false, desc := "") -> int:
	return WorkerThreadPool.add_group_task(func(i: int) -> void:
		var t0 := Time.get_ticks_usec()
		f.call(i)
		_ran(what, Time.get_ticks_usec() - t0), count, tasks, high, desc if desc != "" else what)


## The component a lap, timed call or job tag belongs to: its first word ("terrain:49", "towns.sync", "nav read c"),
## through COMPONENT where a tag's word is not its file's name.
const COMPONENT := {"ground": "land_bake", "nav": "nav_world", "chunk": "realm_chunks", "town": "town_store", "pack": "town_store",
	"life": "people_store", "painted": "roads", "routes": "mover", "keep": "kept", "bake": "house_builder", "scenes": "town_scenes",
	"borders": "political_overlay", "scars": "political_overlay", "kings_road": "roads", "minimap": "minimap", "ui": "ui"}
static func component_of(name: String) -> String:
	var n := name.trim_prefix("resume.")
	var cut := n.length()
	for sep in [":", ".", " ", "@"]:
		var i := n.find(sep)
		if i > 0:
			cut = mini(cut, i)
	var w := n.substr(0, cut)
	return String(COMPONENT.get(w, w))


## Nodes under `n`, itself counted.
static func nodes_under(n: Node) -> int:
	return 1 + n.find_children("*", "", true, false).size() if is_instance_valid(n) else 0


## A tripwire (always on, once per `what`): a value that must never happen was offered and refused. One TRIP line in
## user://perf.log with who offered it (the stack), and the same as a warning, so the first bad caller is named.
static var _tripped := {}
static func trip(what: String, detail: String) -> void:
	if _tripped.has(what):
		return
	_tripped[what] = true
	var where := "\n".join(get_stack().slice(1).map(func(f): return "  %s:%d %s" % [f.get("source", "?"), int(f.get("line", 0)), f.get("function", "")]))
	push_warning("TRIP %s: %s\n%s" % [what, detail, where])
	log_lines(["%s TRIP %s: %s\n%s" % [Time.get_time_string_from_system(), what, detail, where]])


## Lines for user://perf.log: buffered, and written by one worker task at a time (2026-12-03: the probe's own perf.log
## line held a frame 384 ms; the main thread never opens or writes the file).
static var _log_mutex := Mutex.new()
static var _log_buf := PackedStringArray()
static var _log_flushing := false
static func log_lines(lines: PackedStringArray) -> void:
	_log_mutex.lock()
	_log_buf.append_array(lines)
	var start := not _log_flushing
	_log_flushing = true
	var prev := _flush_id if start else -1
	if start:
		_flush_id = -2  # being started: nobody else waits on the old one
	_log_mutex.unlock()
	if start:
		# The last flush has cleared _log_flushing as its final step, so it is done or about to be: waited on (freed),
		# never leaked (WorkerThreadPool: every task must be waited on).
		if prev >= 0:
			WorkerThreadPool.wait_for_task_completion(prev)
		var id := WorkerThreadPool.add_task(_flush_log)
		_log_mutex.lock()
		_flush_id = id
		_log_mutex.unlock()


static var _flush_id := -1  # the last flush task, under _log_mutex


static func _flush_log() -> void:
	while true:
		_log_mutex.lock()
		var lines := _log_buf
		_log_buf = PackedStringArray()
		if lines.is_empty():
			_log_flushing = false
			_log_mutex.unlock()
			return
		_log_mutex.unlock()
		var f := FileAccess.open("user://perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://perf.log") else FileAccess.WRITE)
		if f == null:
			continue
		f.seek_end()
		for l in lines:
			f.store_line(l)
		f.close()


## Waits (up to a second) for the buffered lines to reach the file: before a test run quits.
static func flush_wait() -> void:
	for i in 200:
		_log_mutex.lock()
		var busy := _log_flushing
		_log_mutex.unlock()
		if not busy:
			return
		OS.delay_msec(5)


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
## A lap ends when the timed code waits again or returns (2026-12-03: it used to end only when any other code next
## awaited a frame, so "resume.battle:field 361 ms" and "resume.main 869 ms over 8" also counted the rest of the frame):
## probing, each waiter is resumed on its own (Waiter.go) and its lap closed the moment that resume hands back.
class Waiter extends RefCounted:
	signal go
	var who := &""
static var _lap_who := &""
static var _lap_at := 0
static var _waiters: Array = []  # this frame's Waiters, resumed one by one in process_frame
static var _drain_on := false
static func next_frame(who: StringName) -> void:
	_close_lap()
	var tree := Engine.get_main_loop() as SceneTree
	if not probing:
		await tree.process_frame
		return
	if not _drain_on:
		_drain_on = true
		tree.process_frame.connect(_drain_waiters)
	var w := Waiter.new()
	w.who = who
	_waiters.append(w)
	await w.go


static func _drain_waiters() -> void:
	var now := _waiters
	_waiters = []  # a resumed coroutine that waits again lands in the next frame's list
	for w in now:
		_close_lap()
		_lap_who = (w as Waiter).who
		_lap_at = Time.get_ticks_usec()
		(w as Waiter).go.emit()  # runs that coroutine up to its next wait or its end
		_close_lap()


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
	var rt := render_times((Engine.get_main_loop() as SceneTree).root.get_viewport_rid())
	out.append("(engine: process %.0f, physics %.0f, navigation %.0f, render_cpu %.0f, gpu %.0f)" % [
		Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.TIME_NAVIGATION_PROCESS) * 1000.0, rt.x, rt.y])
	return ", ".join(out)


## The render's own clocks (ms: x CPU submitting the frame, y GPU drawing it) as last read on the render thread: the
## read is queued there (RenderingServer.call_on_render_thread) and this hands back the one before, so the main thread
## never waits on the render thread for them (with the render thread on, each getter was a sync every frame).
static var _render_ms := Vector2.ZERO
static var _render_lock := Mutex.new()
static var _render_out := false
static func render_times(vp: RID) -> Vector2:
	_render_lock.lock()
	var got := _render_ms
	var ask := not _render_out
	_render_out = true
	_render_lock.unlock()
	if ask:
		RenderingServer.call_on_render_thread(_read_render.bind(vp))
	return got


static func _read_render(vp: RID) -> void:  # on the render thread: these getters answer at once there
	RenderingServer.viewport_set_measure_render_time(vp, true)
	var t := Vector2(RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu(),
		RenderingServer.viewport_get_measured_render_time_gpu(vp))
	_render_lock.lock()
	_render_ms = t
	_render_out = false
	_render_lock.unlock()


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
	flush_wait()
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


## GOC_FRAME_LOG=<file> (with GOC_PERF_PROBE): one line per frame, every frame: its wall time, the stage, the engine's
## own split, draws and nodes, and every named cost of ours in it (Mac 2026-12-04: "what all happened for this frame to
## take so much time"). Buffered, written each 120 frames.
static var frame_log := OS.get_environment("GOC_FRAME_LOG")
const PIPE_INFO := [RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE, RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW,
	RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION]
static var _pipes := PackedInt64Array([0, 0, 0])  # the counts at the last frame line (the engine's are since launch)
static var _frame_buf := PackedStringArray()
static func _frame_line(took: float) -> void:
	var rt := render_times((Engine.get_main_loop() as SceneTree).root.get_viewport_rid())
	var named := 0
	var parts := PackedStringArray()
	var keys := _frame_cost.keys()
	keys.sort_custom(func(a, b): return int(_frame_cost[a]) > int(_frame_cost[b]))
	for k in keys:
		named += int(_frame_cost[k])
		parts.append("%s=%.2f" % [k, _frame_cost[k] / 1000.0])
	_mutex.lock()
	var jobs := ",".join(_order)
	_mutex.unlock()
	_frame_buf.append("%d\t%.3f\t%.2f\t%s\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%d\t%d\t%d\t%.2f\t%s\t%s\t%.0f\t%.0f\t%.0f" % [
		_frames, Time.get_ticks_usec() / 1000000.0, took * 1000.0, String(Engine.get_meta("stage", "")),
		Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.TIME_NAVIGATION_PROCESS) * 1000.0, rt.x, rt.y,
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)), int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)),
		int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), (took * 1000000.0 - named) / 1000.0, " ".join(parts), jobs,
		Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0, Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0])
	_render_lock.lock()
	var rtd := rt_draw
	_render_lock.unlock()
	var ph: Array = ph_done
	# Pipelines Godot compiled this frame (H7: a season's first change must compile none): at a surface's creation,
	# at draw (the frame waits on these) and specialisations (in the background).
	var pipes := PackedInt64Array()
	for i in 3:
		var now := RenderingServer.get_rendering_info(PIPE_INFO[i])
		pipes.append(now - _pipes[i])
		_pipes[i] = now
	_frame_buf[-1] += "\t%d\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%d\t%d\t%d\t%s" % [ph[0], ph[1] / 1000.0, ph[2] / 1000.0, ph[3] / 1000.0, ph[4] / 1000.0, ph[5] / 1000.0, rtd / 1000.0, pipes[0], pipes[1], pipes[2], census]
	if _After.note != "":
		_frame_buf[-1] += ("; " if census != "" else "") + _After.note
		_After.note = ""
	census = ""
	if _frame_buf.size() >= 120:
		var f := FileAccess.open(frame_log, FileAccess.READ_WRITE if FileAccess.file_exists(frame_log) else FileAccess.WRITE)
		if f:
			if f.get_length() == 0:
				f.store_line("frame\tt_s\tms\tstage\tprocess_ms\tphysics_ms\tnav_ms\trender_cpu_ms\tgpu_ms\tdraws\tobjects\tnodes\tunnamed_ms\tcosts\tjobs\tvideo_mb\ttex_mb\tbuf_mb\tphys_n\tphys_ms\tlisten_ms\tnodes_ms\tafter_ms\tgap_ms\trt_draw_ms\tpipe_surface\tpipe_draw\tpipe_spec\tcensus")
			f.seek_end()
			f.store_string("\n".join(_frame_buf) + "\n")
		_frame_buf.clear()


static var census_on := OS.get_environment("GOC_PERF_CENSUS") == "1"
static var _census_at := 0
## What the engine itself works on each frame: animation mixers (all; the engine's own clock; playing ones it
## processes; anim_lod's manual ones), skeletons (all; visible in tree), particles emitting, navigation agents,
## physics bodies awake (the physics server's count) and nodes processing.
func _census() -> String:
	var root := main.get_tree().root
	var mixers := root.find_children("*", "AnimationMixer", true, false)
	var mix_engine := 0
	var mix_playing := 0
	for m in mixers:
		var am := m as AnimationMixer
		if am.active and am.callback_mode_process != AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL and am.is_inside_tree():
			mix_engine += 1
			if am is AnimationPlayer and (am as AnimationPlayer).is_playing() or am is AnimationTree:
				mix_playing += 1
	var skels := root.find_children("*", "Skeleton3D", true, false)
	var skel_vis := 0
	for k in skels:
		if (k as Node3D).is_visible_in_tree():
			skel_vis += 1
	var parts := 0
	for p in root.find_children("*", "GPUParticles3D", true, false):
		if (p as GPUParticles3D).emitting:
			parts += 1
	var cparts := 0
	for p in root.find_children("*", "CPUParticles3D", true, false):
		if (p as CPUParticles3D).emitting:
			cparts += 1
	var agents := root.find_children("*", "NavigationAgent3D", true, false).size()
	var bodies := root.find_children("*", "CollisionObject3D", true, false).size()
	var audio := root.find_children("*", "AudioStreamPlayer3D", true, false).size()
	var mmi := root.find_children("*", "MultiMeshInstance3D", true, false).size()
	return "mix=%d engine=%d playing=%d skel=%d vis=%d gpart=%d cpart=%d agents=%d bodies=%d awake=%d nav_agents=%d audio3d=%d mmi=%d nodes=%d" % [
		mixers.size(), mix_engine, mix_playing, skels.size(), skel_vis, parts, cparts, agents, bodies,
		int(Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)), int(Performance.get_monitor(Performance.NAVIGATION_AGENT_COUNT)),
		audio, mmi, int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))]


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
		# Every 5 s once the loading card is off: under the card a census each second broke its 3 s steady run and held
		# the card up to its 90 s cap (the walk takes tens of ms).
		if census_on and _marked.has("loading screen off") and Time.get_ticks_msec() >= _census_at:
			_census_at = Time.get_ticks_msec() + 5000
			var tc := Time.get_ticks_usec()
			census = _census()
			add("perf.census", Time.get_ticks_usec() - tc)
		if frame_log != "":
			_frame_line(took)
		_frame_cost.clear()
		_frame()
	_walk_one()
	if delta > 0.5:
		print_verbose("STALL %.2f s after: %s" % [delta, Engine.get_meta("stage", "")])
	_perf_at -= delta
	if _perf_at > 0.0:
		return
	_perf_at = 10.0
	var t_log := Time.get_ticks_usec()
	_write_perf()
	add("perf.log", Time.get_ticks_usec() - t_log)  # the probe's own cost, named, so a SLOW-FRAME never blames the game for it


## The ten-second line in user://perf.log (and, measuring, the PERF line and the minute's node walks). The lines are
## buffered and written on a worker (log_lines), and each node walk runs in a frame of its own (_walk_jobs, one per
## frame from _log_perf): 2026-12-03, perf.log cost 384 ms in one frame with the file write and every walk together.
var _walk_jobs: Array[Callable] = []
func _write_perf() -> void:
	var out := PackedStringArray()
	out.append("%s fps=%d frame=%.1fms process=%.1fms draws=%d objects=%d prims=%dk nodes=%d dist=%.0f towns_building=%s" % [
		Time.get_time_string_from_system(), Engine.get_frames_per_second(),
		1000.0 / maxf(Engine.get_frames_per_second(), 1.0), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME), Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000.0), Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		main.rig.distance if main.rig else 0.0, main.towns.building() if main.towns and main.towns.has_method("building") else "?"])
	if probing and main.towns and main.towns.building():
		out.append("    raising %s" % main.towns.building_at())
	var walk := false
	if probing:
		# The render's own clock (Godot measures it once asked): CPU submitting the frame, GPU drawing it.
		var rt := render_times(main.get_viewport().get_viewport_rid())
		var render_cpu := rt.x
		var render_gpu := rt.y
		# The people walked once a minute with the other node walks (every ten seconds they were the probe's own hitch).
		walk = _walks % 6 == 0
		# The jobs' tally since the last line, on this line too (the run's log is what is read; perf.log has it below).
		var tallied := PackedStringArray()
		for k in tally:
			tallied.append("%s:%.1fms/%d" % [k, tally[k][0] / 1000.0, tally[k][1]])
		var head := "PERF video=%.0fMB buffers=%.0fMB static=%.0fMB frames=%d over_200ms=%d fps=%d process=%.1fms render_cpu=%.1fms gpu=%.1fms" % [Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0, Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, _frames, _slow,
			Engine.get_frames_per_second(), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, render_cpu, render_gpu]
		head += " caches=[%s]" % preload("res://scripts/cache.gd").report()  # every cache held/evicted (cache.gd)
		head += " pool=[%s]" % preload("res://scripts/pool.gd").report()  # burst nodes out/parked, made, freed past cap (pool.gd)
		var view := " view=%dx%d scale=%.2f jobs=%s" % [main.get_viewport().get_visible_rect().size.x, main.get_viewport().get_visible_rect().size.y, main.get_viewport().scaling_3d_scale, ",".join(tallied)]
		var people_line := func() -> String:
			var folk: Array = main.get_tree().get_nodes_in_group("people") if walk else []
			var minds := folk.filter(func(n): return n.get_node_or_null("Mind") != null).size()
			print("%s people=%d minds=%d%s holders=%s" % [head, folk.size(), minds, view, _holders(folk) if walk else "-"])
			return ""
		if walk:
			_walk_jobs.append(people_line)
		else:
			people_line.call()
		out.append("    stages " + _stages_line())
		_walks += 1
		if _walks % 6 == 1:
			_walk_jobs.append(func() -> String: return "    people by holder (all/visible) " + _holders(main.get_tree().get_nodes_in_group("people")))
			_walk_jobs.append(func() -> String: return "    every frame " + _tickers())
			if _walks % 30 == 1:  # every material's every property read: once in five minutes, not every minute (P1)
				_walk_jobs.append(func() -> String: return "    textures " + _textures())
			_walk_jobs.append(func() -> String:
				var torn := _torn()
				return "    TORN " + torn if torn != "" else "")
	if probing and not tally.is_empty():
		var jobs := PackedStringArray()
		for k in tally:
			jobs.append("%s:%.1fms/%d" % [k, tally[k][0] / 1000.0, tally[k][1]])
		out.append("    jobs (10 s) " + ", ".join(jobs))
		if _walks % 6 == 1:
			_walk_jobs.append(func() -> String: return "    engine " + _engine_counts())  # every node in the tree: once a minute with the other walks
		if _walks % 6 == 1 and main.terrain and main.terrain.forest and main.get_viewport().get_camera_3d():
			_walk_jobs.append(_woods_walk.bind({}))  # forest.gd: tiers in range and on screen, a step a frame
	if probing and not ring_clips.is_empty():
		var by := ring_clips.keys()
		by.sort_custom(func(x, y): return int(ring_clips[x]) > int(ring_clips[y]))
		var shown := PackedStringArray()
		for k in by:
			shown.append("%s:%d" % [k, ring_clips[k]])
		out.append("    ring clips (10 s) " + ", ".join(shown))
		ring_clips.clear()
		tally.clear()
	log_lines(out)


## The woods' census (forest.gd census_step), one step a frame: the step puts itself back at the front of the walks until
## every batch is counted, then gives the line (2026-12-05 pan gate: the whole census in one frame was 1864 ms,
## perf.walk.woods). `c`: the census under way ({} before its first step).
func _woods_walk(c: Dictionary) -> String:
	var forest: Node = main.terrain.forest if main.terrain else null
	var cam := main.get_viewport().get_camera_3d()
	if forest == null or not is_instance_valid(forest) or cam == null:
		return ""
	if c.is_empty():
		c.merge(forest.census_begin())
	if not forest.census_step(c, cam):
		_walk_jobs.push_front(_woods_walk.bind(c))
		return ""
	return "    woods " + forest.census_line(c)


## One of the minute's node walks, in this frame (they must read the tree, so they stay on the main thread, but never
## two in one frame).
func _walk_one() -> void:
	if _walk_jobs.is_empty():
		return
	var job: Callable = _walk_jobs.pop_front()
	var t0 := Time.get_ticks_usec()
	var line: String = job.call()
	# Each walk under its own name (P1, audit 2026-12-05: all of them booked to perf.walk, 0.3-1.2 s frames, no way to
	# tell which); the name is the line's first word (textures, TORN, engine, every, people, woods).
	var words := line.strip_edges().split(" ", false)
	add("perf.walk", Time.get_ticks_usec() - t0)
	add("perf.walk." + (words[0] if words.size() > 0 else ("woods" if job.get_method() == &"_woods_walk" else "empty")), Time.get_ticks_usec() - t0)  # a woods census step gives no line till its last
	if line != "":
		log_lines([line])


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


## Draw calls by big part (build 16), from the frame-rate card's census each time it lands (fps_meter.gd, every two
## seconds while probing): one DRAWS line on stdout, which the perf gate's evaluate.py reads into its table and summary.
## census: the calls the census counts (one a mesh surface a drawn node, no shadow passes); engine: Godot's own count
## for the frame (every pass). Off unless probing.
static func draws(g: Dictionary) -> void:
	if not probing or g.is_empty():
		return
	print("DRAWS t=%.1f %s engine=%d" % [Time.get_ticks_msec() / 1000.0, draws_line(g), int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))])


## "troops=N vegetation=N ... other=N all=N" (census.json's order), then the keys "other" holds (dearest three), so a part
## with no group is seen.
static func draws_line(g: Dictionary) -> String:
	var parts := PackedStringArray()
	var all := 0
	for k: String in g:
		if k == "other_keys":
			continue
		parts.append("%s=%d" % [k, int(g[k])])
		all += int(g[k])
	parts.append("all=%d" % all)
	var ok: Dictionary = g.get("other_keys", {})
	var keys := ok.keys()
	keys.sort_custom(func(a, b): return ok[a] > ok[b])
	if not keys.is_empty():
		parts.append("other_keys=" + ";".join(keys.slice(0, 3).map(func(k): return "%s:%d" % [String(k).replace(" ", "_"), ok[k]])))
	return " ".join(parts)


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
	var g := preload("res://scripts/draw_census.gd").groups(c["calls"])
	out.append("CHECK calls " + draws_line(g))  # draw calls by big part (build 16), no shadows
	for w in c["wide"]:
		out.append("CHECK wide FAIL " + str(w))
	for l in out:
		print(l)
	log_lines(out)
	flush_wait()  # the check's run quits after it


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
var _cycle_costs := false  # GOC_LOOK=costs: the toggles of _costs_list, each paired with a baseline, three rounds
var _cycle_base_gpu := 0.0
var _cycle_gpu := 0.0  # GPU ms summed over the measured frames of this step (render_times)


## GOC_LOOK=costs: what each open GPU item costs the frame, measured by turning it off for a step against the step
## before (ISSUES W2 ground decals, W4 the weather's second pass, W11 visibility fades drawn transparent, B9 the
## troops' VAT draws). A measuring aid: every toggle is put back after its step.
func _costs_list() -> Array:
	var tree := main.get_tree()
	var out := []
	var every := func(cls: String) -> Array: return tree.root.find_children("*", cls, true, false)
	out.append(["W4 roof overlay pass", func(on: bool):
		for g in every.call("GeometryInstance3D"):
			var gi := g as GeometryInstance3D
			if on and gi.has_meta(&"cost_overlay"):
				gi.material_overlay = gi.get_meta(&"cost_overlay")
				gi.remove_meta(&"cost_overlay")
			elif not on and gi.material_overlay != null:
				gi.set_meta(&"cost_overlay", gi.material_overlay)
				gi.material_overlay = null])
	out.append(["W2 decals hidden", func(on: bool):
		for d in every.call("Decal"):
			if on and d.has_meta(&"cost_hid"):
				(d as Decal).visible = true
				d.remove_meta(&"cost_hid")
			elif not on and (d as Decal).visible:
				d.set_meta(&"cost_hid", true)
				(d as Decal).visible = false])
	out.append(["W11 fade self -> disabled", func(on: bool):
		for g in every.call("GeometryInstance3D"):
			var gi := g as GeometryInstance3D
			if on and gi.has_meta(&"cost_fade"):
				gi.visibility_range_fade_mode = gi.get_meta(&"cost_fade")
				gi.remove_meta(&"cost_fade")
			elif not on and gi.visibility_range_fade_mode != GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED:
				gi.set_meta(&"cost_fade", gi.visibility_range_fade_mode)
				gi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED])
	out.append(["B9 troops VAT hidden", func(on: bool):
		for g in every.call("MultiMeshInstance3D"):
			if g is VATMultiMeshInstance3D:
				if on and g.has_meta(&"cost_hid"):
					(g as Node3D).visible = true
					g.remove_meta(&"cost_hid")
				elif not on and (g as Node3D).visible:
					g.set_meta(&"cost_hid", true)
					(g as Node3D).visible = false])
	var rounds := []
	for i in 3:
		for e in out:
			rounds.append(["nothing", null])  # a baseline just before each: the realm keeps settling
			rounds.append(e)
	return rounds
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
	if _cycle.is_empty() and _cycle_costs:
		_cycle = _costs_list()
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
		_cycle_gpu += render_times(main.get_viewport().get_viewport_rid()).y
		_cycle_n += 1
	if _cycle_t < 8.0:
		return
	var ms := _cycle_sum / maxf(_cycle_n, 1)
	var fps := _cycle_fps / maxf(_cycle_n, 1)
	var gpu := _cycle_gpu / maxf(_cycle_n, 1)
	_cycle_gpu = 0.0
	if _cycle[_cycle_i][0] == "nothing":
		_cycle_base = Vector2(ms, fps)
		_cycle_base_gpu = gpu
	elif _cycle_costs:
		var line := "COSTS %s gpu %.2f -> %.2f ms (saves %.2f) process %.1f -> %.1f ms fps %.1f -> %.1f" % [_cycle[_cycle_i][0], _cycle_base_gpu, gpu, _cycle_base_gpu - gpu, _cycle_base.x, ms, _cycle_base.y, fps]
		print(line)  # in the run's game.log too
		log_lines([line])
	else:
		log_lines(["CYCLE %s=%s saves=%.1fms (%.1f -> %.1f) fps %.1f -> %.1f draw=%.1fms prims=%dk" % ["hidden" if _cycle_vis else "off", _cycle[_cycle_i][0], _cycle_base.x - ms, _cycle_base.x, ms, _cycle_base.y, fps, draw_sum / 1000.0 / maxf(draw_n, 1), int(_cycle_prims / maxf(_cycle_n, 1) / 1000.0)]])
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
