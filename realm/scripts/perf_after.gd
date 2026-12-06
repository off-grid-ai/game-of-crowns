extends RefCounted
## The frame's untimed stretches cut up and named (GOC_PERF_PROBE only; perf_tools.gd _phase calls in). The spikes no
## named job owned (spikes-hidden, 2026-12-06) sat in three places our code never timed:
## - after the last node's _process up to the draw (perf_tools "after" phase): Godot runs the deferred calls, the
##   timers, the tweens, the delete queue, the idle callbacks, the navigation server and RenderingServer.sync (the main
##   thread waits for the render thread to drain its queue). Marks: a deferred call queued by the last node (the
##   deferred calls queued in _process ran before it), a 0 s SceneTreeTimer it starts (the timers due before it ran),
##   a deferred call that timer queues (runs in main.cpp's flush after the tweens, delete queue and idle callbacks), and
##   a stamp the render thread writes when it reaches the command queued there: named after.deferred, after.timers,
##   after.free (tweens + delete queue + idle callbacks; nodes freed in the census column), after.rs_sync (the render
##   thread still busy) and after.nav (the rest: navigation process and the last flush).
## - the render thread running pool tasks: its pump yields to WorkerThreadPool while it waits for commands
##   (rendering_server_default.cpp _thread_loop -> WorkerThreadPool::yield) and the pool hands it any queued task when
##   no worker is idle (worker_thread_pool.cpp _notify_threads, second round). The main thread's next sync then waits
##   for that task. Our pool wrappers (Jobs, PerfTools.task) report a task run there as rt.task:<tag>.
## - the gap after the draw call: a gap the render thread's draw explains is named gap.rt_draw, and draws that
##   compiled pipelines say so in the census column (pipes canvas/mesh/surface/draw/specialization).

const PerfTools := preload("res://scripts/perf_tools.gd")

static var rt_id := -1  # the render thread's caller id, learned on the render thread (pool wrappers compare against it)
static var _lock := Mutex.new()
static var _rt_at := 0  # when the render thread reached the after-phase stamp (under _lock)
static var _rt_tasks: Array = []  # [tag, usec] pool tasks the render thread ran (under _lock)
static var _post := 0  # the render thread's last frame_post_draw (under _lock)
static var _last := 0
static var _def := 0
static var _tm := 0
static var _m2 := 0
static var _pre := 0  # the last frame_pre_draw
static var _nodes := [0, 0]  # node count at the timer and at the late flush
static var _pipes := [0, 0, 0, 0, 0]
static var note := ""  # this frame's census-column text (perf_tools writes and clears census)


## The last node's _process ran (perf_tools "last" mark).
static func last(now: int) -> void:
	_last = now
	_def = 0
	_tm = 0
	_m2 = 0
	_deferred.call_deferred()


static func _deferred() -> void:
	_def = Time.get_ticks_usec()
	(Engine.get_main_loop() as SceneTree).create_timer(0.0, true, false, true).timeout.connect(_timer)


static func _timer() -> void:
	_tm = Time.get_ticks_usec()
	_nodes[0] = int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	_late.call_deferred()


static func _late() -> void:
	_m2 = Time.get_ticks_usec()
	_nodes[1] = int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	_lock.lock()
	_rt_at = 0
	_lock.unlock()
	RenderingServer.call_on_render_thread(_rt_stamp)


static func _rt_stamp() -> void:  # on the render thread
	var now := Time.get_ticks_usec()
	_lock.lock()
	_rt_at = now
	rt_id = OS.get_thread_caller_id()
	_lock.unlock()


## A pool task's wrapper (any thread): true when this thread is the render thread, so the task's time is told.
static func on_rt() -> bool:
	return rt_id != -1 and OS.get_thread_caller_id() == rt_id


static func rt_task(tag: String, usec: int) -> void:
	_lock.lock()
	_rt_tasks.append([tag, usec])
	_lock.unlock()


static func post_draw(now: int) -> void:  # on the render thread
	_lock.lock()
	_post = now
	_lock.unlock()


## The draw call (frame_pre_draw, main thread): the after phase's pieces named.
static func pre_draw(now: int) -> void:
	_lock.lock()
	var rt_at := _rt_at
	var tasks := _rt_tasks
	_rt_tasks = []
	_lock.unlock()
	if _last > 0 and _def >= _last:
		PerfTools.add("after.deferred", _def - _last)
		if _tm >= _def:
			PerfTools.add("after.timers", _tm - _def)
			if _m2 >= _tm:
				PerfTools.add("after.free", _m2 - _tm)
				var freed := int(_nodes[0]) - int(_nodes[1])
				if freed > 50:
					_note("freed %d nodes" % freed)
				var sync := clampi(rt_at - _m2, 0, now - _m2) if rt_at > 0 else now - _m2
				PerfTools.add("after.rs_sync", sync)
				PerfTools.add("after.nav", now - _m2 - sync)
	for t: Array in tasks:
		PerfTools.add("rt.task:" + String(t[0]), int(t[1]))
	_pre = now
	var p := [RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_CANVAS, RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH,
		RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE, RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW,
		RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION]
	var got := PackedStringArray()
	var any := false
	for i in p.size():
		var v := int(RenderingServer.get_rendering_info(p[i]))
		got.append(str(v - int(_pipes[i])))
		any = any or v != int(_pipes[i])
		_pipes[i] = v
	if any:
		_note("pipes c/m/s/d/sp " + "/".join(got))


## The frame's first mark (perf_tools process_frame, or its first physics step): the gap since the draw call, named
## where the render thread's draw explains it.
static func frame_start(now: int) -> void:
	if _pre == 0:
		return
	_lock.lock()
	var post := _post
	_lock.unlock()
	if post > _pre and post <= now and now - post < 2000 and now - _pre > 5000:  # main went on as the draw ended: it waited on it
		PerfTools.add("gap.rt_draw", post - _pre)


static func _note(s: String) -> void:
	note = s if note == "" else note + "; " + s
