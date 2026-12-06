extends Node
## Jobs (autoload): the one way the game runs work off the main thread (Mac 2026-12-03: "can't you create some
## singleton that just uses multithreading and delegates to the GPU?"). The rule: the main thread never calculates;
## it only applies finished results. Built on Godot's own blocks: WorkerThreadPool (every core) for CPU work, and a
## local RenderingDevice (RenderingServer.create_local_rendering_device) for GLSL compute.
##
##   Jobs.run(work, then, tag)        work() on a worker; then.call(result) later on the main thread
##   Jobs.latest(tag, work, then)     the same, but a newer request with that tag drops every older one's result
##   Jobs.cancel(tag)                 results of jobs with that tag already asked for are dropped, never applied
##   Jobs.group(items, work_each, then_all)  work_each(item) across all cores; then_all(results) once, in item order
##   Jobs.gpu(shader_path, buffers, groups, then)  a compute shader; then.call({binding: PackedByteArray})
##   Jobs.height_grid(values, w, h, per_unit) + Jobs.heights(points, then)  many height reads in one dispatch
##   Jobs.stats()                     static: queued, running, applied, dropped, apply_ms this frame (perf_tools)
##   Jobs.load(path, then)            a resource read on Jobs' own loader threads; then.call(resource) on the main thread
##   Jobs.request(path) / Jobs.status(path) / Jobs.take(path)   the same reads, polled (ResourceLoader's threaded trio)
##   Jobs.start(what, work, desc) -> Ticket   static: work() on a worker, polled (ticket.done(), ticket.result)
##   Jobs.start_group(what, work_each, count, tasks, desc) -> Ticket   static: work_each(i) for i < count, polled as one
##   await Jobs.off(what, work, desc, wait_as)  static: the same, awaited a frame at a time; work()'s result returned
##
## No script waits on WorkerThreadPool by hand (a task id kept, is_task_completed polled, wait_for_task_completion):
## a coroutine that needs the answer before going on awaits Jobs.off, a system that polls holds a Jobs.start ticket
## (review 2026-12-06: eleven private copies of that loop; tools/rules_check.sh pool-by-hand). Jobs hands out every
## pool task itself: a task nobody waits on (fire and forget) is a Jobs.start whose ticket is dropped, reaped here once
## done. PerfTools only times them (PerfTools.ran: the worker column), it gives out none (CENTRAL.md P5).
##
## Every resource read goes through Jobs' loader threads, never ResourceLoader.load_threaded_request (2026-12-03): with
## the render thread on (thread_model 2) the render thread is a WorkerThreadPool task that runs other pool tasks while
## it waits (rendering_server_default.cpp _thread_loop -> WorkerThreadPool::yield), and a threaded load can block its
## thread on the main thread (resource_loader.cpp:1141-1143, resource-changed connections handed over); the main
## thread waits on the render thread every frame (main.cpp RenderingServer::sync): the game froze after Continue.
##
## Results are applied from _process within a per-frame budget (data/jobs.json apply_ms, and ViewTier's frame pot),
## so a burst of finished jobs spreads over frames instead of hitching one (CLAUDE.md, smooth play first).

const Data := preload("res://scripts/data.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const HEIGHTS_SHADER := "res://scripts/compute/heights.glsl"

static var APPLY_MS: float = Data.num("jobs", "apply_ms", 2.0)  # main-thread ms a frame for applying results
static var GPU_GROUP: int = int(Data.num("jobs", "gpu_group", 64))  # local_size_x of the compute shaders

# The frame's numbers for perf_tools (2026-12-03: measured in memory, no file writes on the frame).
static var _stats := {"queued": 0, "running": 0, "applied": 0, "dropped": 0, "apply_ms": 0.0}

var _mutex := Mutex.new()
var _done: Array = []  # finished, waiting for the main thread: [then, result, tag, gen]
var _head := 0  # next _done entry to apply (a cursor, so a long queue isn't shifted every pop)
## [WorkerThreadPool task id, its work and then] not yet waited on: the callables are held here past the wait, since the
## pool frees a finished task under its own lock and a resource freed there deadlocks with the render thread on
## (kept.gd _held).
var _tasks: Array = []
var _groups: Array = []  # [group id, state, then_all, tag, gen]
var _finished := 0  # tasks finished since _process last reaped them (bumped by the workers)
var _gen := {}  # tag -> its generation: a result asked under an older one is stale (cancel, latest)

# The GPU's own thread: submit() and sync() wait on the card, so they never run on the main thread.
var _gpu_thread: Thread
var _gpu_sem := Semaphore.new()
var _gpu_jobs: Array = []  # [shader path, buffers, groups, then, tag, gen]; null asks the thread to stop
var _rd: RenderingDevice  # made and used on the GPU thread only
var _rd_tried := false
var _shaders := {}  # path -> shader RID on _rd
var _pipelines := {}  # path -> pipeline RID on _rd
var _grid := {}  # the height grid heights() samples: values, w, h, per_unit, and its bytes for the GPU


func _ready() -> void:
	process_priority = -1000  # applied before the views draw on the frame
	# The kept fingerprint, made once here on the main thread before any worker can be its first asker (kept.gd code():
	# its lazy first call sweeps user://kept with no lock; two workers asking at once would both run it).
	preload("res://scripts/kept.gd").code()


# --- resource reads, on Jobs' own threads (never the worker pool: see the top) -------------------------------------

static var LOADERS: int = int(OS.get_environment("GOC_LOADERS")) if OS.get_environment("GOC_LOADERS") != "" and OS.get_environment("GOC_PERF_PROBE") == "1" else int(Data.num("jobs", "loader_threads", 3))  # dedicated loader threads (GOC_LOADERS: a probe run's count; 1 gives each read's exact memory)
static var _ld_mutex := Mutex.new()
static var _ld_sem := Semaphore.new()
static var _ld_queue: Array = []  # [path, type hint] waiting for a loader; null asks one to stop
static var _ld := {}  # path -> [ResourceLoader.ThreadLoadStatus, the resource once read]
static var _ld_then: Array = []  # [path, then] for load(): handed the resource on the main thread
static var _ld_threads: Array = []
static var _LD_PROBE := OS.get_environment("GOC_PERF_PROBE") == "1"  # probe runs: each read's video memory printed (LOADED lines)


## Starts reading `path` on a loader thread (as ResourceLoader.load_threaded_request; asked again while it is out or
## read and not taken, nothing more happens). `own`: read past ResourceLoader's cache (CACHE_MODE_IGNORE), a copy of
## its own for a caller that changes what it reads (forest.gd kept_model: each kit mesh's materials set per reader).
## `first`: read before everything queued (assets.gd: what is on screen now goes ahead of what is read ahead).
static func request(path: String, hint := "", own := false, first := false) -> Error:
	if path == "":
		return ERR_INVALID_PARAMETER
	_ld_mutex.lock()
	var fresh := not _ld.has(path)
	if fresh:
		_ld[path] = [ResourceLoader.THREAD_LOAD_IN_PROGRESS, null]
		if first:
			_ld_queue.push_front([path, hint, own])
		else:
			_ld_queue.append([path, hint, own])
	elif first and int(_ld[path][0]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		for i in _ld_queue.size():  # still queued: moved to the front
			var q: Variant = _ld_queue[i]
			if q is Array and not (q as Array).is_empty() and String(q[0]) == path:
				_ld_queue.remove_at(i)
				_ld_queue.push_front(q)
				break
	_ld_mutex.unlock()
	_ld_keep()
	if fresh:
		_ld_sem.post()
	return OK


## Where a read asked with request() stands (ResourceLoader.ThreadLoadStatus); INVALID_RESOURCE if never asked or taken.
static func status(path: String) -> ResourceLoader.ThreadLoadStatus:
	_ld_mutex.lock()
	var e: Array = _ld.get(path, [])
	_ld_mutex.unlock()
	return ResourceLoader.THREAD_LOAD_INVALID_RESOURCE if e.is_empty() else e[0]


## The resource read for `path`, the request forgotten (as ResourceLoader.load_threaded_get: waits if it is still out).
static func take(path: String) -> Resource:
	_ld_mutex.lock()
	var e: Array = _ld.get(path, [])
	_ld.erase(path)
	_ld_mutex.unlock()
	if e.is_empty():
		return null
	if int(e[0]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		# Still out. Not started yet (queued behind other reads): taken out of the queue and read here at once, so a
		# wait is this file's own read, never every read ahead of it (2026-12-05: an 18 s freeze, a town's model taken
		# behind the scene cache's ~190 queued reads). Started: waits on that loader's read of it (the cache).
		var own := false
		_ld_mutex.lock()
		for i in _ld_queue.size():
			var q: Variant = _ld_queue[i]
			if q is Array and not (q as Array).is_empty() and String(q[0]) == path:
				own = (q as Array).size() > 2 and bool(q[2])
				_ld_queue.remove_at(i)
				break
		_ld_mutex.unlock()
		return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE if own else ResourceLoader.CACHE_MODE_REUSE)
	return e[1]


## `path` read on a loader thread; then.call(resource, or null) later on the main thread.
static func load(path: String, then: Callable) -> void:
	request(path)
	_ld_mutex.lock()
	_ld_then.append([path, then])
	_ld_mutex.unlock()


static func _ld_loop() -> void:
	while true:
		_ld_sem.wait()
		_ld_mutex.lock()
		var job: Variant = _ld_queue.pop_front() if not _ld_queue.is_empty() else []
		_ld_mutex.unlock()
		if job == null:
			break  # only _ld_stop's own null ends a loader
		if (job as Array).is_empty():
			continue  # a wake with nothing queued never ends a loader (the realm-forming hang: every loader gone, reads out forever)
		var tex0 := Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) if _LD_PROBE else 0.0
		var buf0 := Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) if _LD_PROBE else 0.0
		var t0 := Time.get_ticks_usec()
		var mode := ResourceLoader.CACHE_MODE_IGNORE if (job as Array).size() > 2 and bool(job[2]) else ResourceLoader.CACHE_MODE_REUSE
		var res: Resource = ResourceLoader.load(job[0], job[1], mode) if ResourceLoader.exists(job[0], job[1]) else null
		if _LD_PROBE:  # W15: each read's video memory (another loader's read may overlap: a share, not exact)
			print("LOADED %s +%.0fMB textures +%.0fMB buffers (%.0f ms) video %.0fMB" % [job[0], (Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) - tex0) / 1048576.0,
				(Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) - buf0) / 1048576.0, (Time.get_ticks_usec() - t0) / 1000.0, Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0])
		_ld_mutex.lock()
		if _ld.has(job[0]) and int(_ld[job[0]][0]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			_ld[job[0]] = [ResourceLoader.THREAD_LOAD_LOADED if res else ResourceLoader.THREAD_LOAD_FAILED, res]
		_ld_mutex.unlock()


## load()'s finished reads handed over (main thread, from _process).
static func _ld_apply() -> void:
	_ld_keep()
	if _ld_then.is_empty():
		return
	_ld_mutex.lock()
	var ready: Array = []
	var left: Array = []
	for e: Array in _ld_then:
		var st: int = int((_ld.get(e[0], [ResourceLoader.THREAD_LOAD_FAILED]) as Array)[0])
		(left if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS else ready).append(e)
	_ld_then = left
	_ld_mutex.unlock()
	for e: Array in ready:
		var res := take(e[0])
		if (e[1] as Callable).is_valid():
			(e[1] as Callable).call(res)


## Keeps LOADERS loader threads running: one that ended (it may not, but if it did every read it held would stay out
## forever and the loading card would wait on SceneCache for ever: the realm-forming hang) is joined and replaced.
## Asked on every request and once a frame (_ld_apply); _ld_stop sets _ld_stopping so a quitting game starts none.
static var _ld_stopping := false
static func _ld_keep() -> void:
	if _ld_stopping:
		return
	_ld_mutex.lock()
	var alive: Array = []
	for t: Thread in _ld_threads:
		if t.is_alive():
			alive.append(t)
		else:
			t.wait_to_finish()
	while alive.size() < maxi(LOADERS, 1):
		var t := Thread.new()
		t.start(_ld_loop)
		alive.append(t)
	_ld_threads = alive
	_ld_mutex.unlock()


static func _ld_stop() -> void:
	_ld_stopping = true
	_ld_mutex.lock()
	for t in _ld_threads:
		_ld_queue.push_front(null)
	_ld_mutex.unlock()
	for t in _ld_threads:
		_ld_sem.post()
	for t: Thread in _ld_threads:
		t.wait_to_finish()
	_ld_threads.clear()


# --- one piece of work on a worker, polled or awaited ---------------------------------------------------------------

## A piece of work handed to a worker (start): done() says whether it has finished, and waits on its task once it has
## (the pool's rule: every task waited on); `result` is work()'s return value from then on.
class Ticket extends RefCounted:
	var result: Variant = null
	var _task := -1  # the pool's task id until it is waited on
	var _group := false  # a group task (start_group): its id is a group's
	var _work: Callable  # held past the wait, so what it holds is let go on the main thread, never in the pool's lock
	func done() -> bool:
		if _task < 0:
			return true
		if not (WorkerThreadPool.is_group_task_completed(_task) if _group else WorkerThreadPool.is_task_completed(_task)):
			return false
		wait()
		return true
	## Waits for the work here (a quit, a bake that needs it now); nothing when it is already waited on.
	func wait() -> void:
		if _task < 0:
			return
		if _group:
			WorkerThreadPool.wait_for_group_task_completion(_task)
		else:
			WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_work = Callable()
	func _run(what: String) -> void:  # on the worker: work() and its time, tallied to `what` (the worker column)
		var t0 := Time.get_ticks_usec()
		result = _work.call()
		_PT.ran(what, Time.get_ticks_usec() - t0)


static var _tickets: Array = []  # every Ticket not yet seen done by _reap_tickets: waited on at the latest at quit


## `work` (no arguments) on a worker, its time tallied to `what` (the component: its file's name); poll the ticket's
## done(), or drop the ticket (fire and forget: Jobs still waits on it once it is done, the pool's rule).
static func start(what: String, work: Callable, desc := "") -> Ticket:
	var t := Ticket.new()
	t._work = work
	_tickets.append(t)
	t._task = WorkerThreadPool.add_task(t._run.bind(what), false, desc if desc != "" else what)
	return t


## work_each(i) for every i below `count`, across at most `tasks` workers (-1: as many as the pool likes), its time
## tallied to `what`; one ticket for the whole group: done() once every i has run (no result).
static func start_group(what: String, work_each: Callable, count: int, tasks := -1, desc := "") -> Ticket:
	var t := Ticket.new()
	t._work = work_each
	t._group = true
	_tickets.append(t)
	t._task = WorkerThreadPool.add_group_task(_each.bind(what, work_each), count, tasks, false, desc if desc != "" else what)
	return t


static func _each(i: int, what: String, work_each: Callable) -> void:  # on a worker: one item of a group, timed
	var t0 := Time.get_ticks_usec()
	work_each.call(i)
	_PT.ran(what, Time.get_ticks_usec() - t0)


## `work` on a worker, awaited a frame at a time (PerfTools.next_frame, its resumes tallied as `wait_as`, else
## "<what>.worker"); returns work()'s result.
static func off(what: String, work: Callable, desc := "", wait_as := &"") -> Variant:
	var t := start(what, work, desc)
	var as_ := wait_as if wait_as != &"" else StringName(what + ".worker")
	while not t.done():
		await _PT.next_frame(as_)
	return t.result


## Forgets the tickets that are done (each frame), or waits on every one (`all`: Jobs leaving the tree, a quit).
static func _reap_tickets(all := false) -> void:
	if _tickets.is_empty():
		return
	var left: Array = []
	for t: Ticket in _tickets:
		if all:
			t.wait()
		elif not t.done():
			left.append(t)
	_tickets = left


## Runs `work` (no arguments) on a worker thread; its return value goes to `then` on the main thread. A `tag` lets
## cancel() and latest() drop the result.
func run(work: Callable, then: Callable = Callable(), tag := "") -> void:
	var gen := int(_gen.get(tag, 0))
	_tasks.append([WorkerThreadPool.add_task(_work.bind(work, then, tag, gen), false, tag), work, then])


## Latest wins: a request under `tag` drops the result of every earlier one still out (a path asked again before the
## first came back, a view rebuilt for a camera that has already moved on).
func latest(tag: String, work: Callable, then: Callable = Callable()) -> void:
	cancel(tag)
	run(work, then, tag)


## Drops the results of every job asked under `tag` so far; their work may finish, but nothing is applied.
func cancel(tag: String) -> void:
	_gen[tag] = int(_gen.get(tag, 0)) + 1


## work_each(item) for every item across all cores (WorkerThreadPool.add_group_task); then_all(results) once on the
## main thread, the results in the items' order.
func group(items: Array, work_each: Callable, then_all: Callable, tag := "") -> void:
	var state := {"items": items, "work": work_each, "out": [], "tag": tag if tag != "" else "jobs"}
	(state["out"] as Array).resize(items.size())
	var id := WorkerThreadPool.add_group_task(_work_item.bind(state), items.size(), -1, false, tag)
	_groups.append([id, state, then_all, tag, int(_gen.get(tag, 0))])


## A GLSL compute shader (a file with `#[compute]` first) on the local RenderingDevice. `buffers`: binding (int) ->
## the storage buffer's data (a PackedByteArray or any packed array), all in set 0. Dispatches `groups` and hands
## then({binding: PackedByteArray}) every buffer read back, on the main thread; {} when there is no GPU device
## (the Compatibility renderer, headless).
func gpu(shader_path: String, buffers: Dictionary, groups: Vector3i, then: Callable, tag := "") -> void:
	_mutex.lock()
	_gpu_jobs.append([shader_path, buffers, groups, then, tag, int(_gen.get(tag, 0))])
	_mutex.unlock()
	if _gpu_thread == null:
		_gpu_thread = Thread.new()
		_gpu_thread.start(_gpu_loop)
	_gpu_sem.post()


## The height grid heights() samples: row-major values (w by h), `per_unit` cells per world unit, the same sampling
## as terrain.gd's land image (a cell's value sits at its centre). Set once per realm, by whoever holds the land.
func height_grid(values: PackedFloat32Array, w: int, h: int, per_unit: float) -> void:
	_grid = {"values": values, "w": w, "h": h, "per_unit": per_unit}


## Heights at many world points (x, z) at once: one compute dispatch instead of a height_at loop on the frame.
## then.call(PackedFloat32Array), one height per point. Without a GPU device the same sampling runs on the workers.
func heights(points: PackedVector2Array, then: Callable, tag := "") -> void:
	var g := _grid
	if g.is_empty():
		push_error("Jobs.heights: no height_grid set")
		return
	var n := points.size()
	var params := PackedFloat32Array([g["w"], g["h"], g["per_unit"], n])
	var bufs := {0: params.to_byte_array(), 1: (g["values"] as PackedFloat32Array).to_byte_array(),
		2: points.to_byte_array(), 3: _zeros(n)}
	var groups := Vector3i(maxi(1, ceili(n / float(GPU_GROUP))), 1, 1)
	gpu(HEIGHTS_SHADER, bufs, groups, func(out: Dictionary) -> void:
		if out.has(3):
			then.call((out[3] as PackedByteArray).to_float32_array().slice(0, n))
		else:  # no device: the same bilinear read across the cores
			run(func() -> PackedFloat32Array: return sample_heights(g["values"], g["w"], g["h"], g["per_unit"], points),
				then, tag), tag)


## The CPU twin of heights.glsl (terrain.gd _land_height's bilinear read): the probe's reference and the no-GPU path.
static func sample_heights(values: PackedFloat32Array, w: int, h: int, per_unit: float, points: PackedVector2Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(points.size())
	for i in points.size():
		var x := clampf(points[i].x * per_unit - 0.5, 0.0, w - 1.001)
		var z := clampf(points[i].y * per_unit - 0.5, 0.0, h - 1.001)
		var x0 := int(x)
		var z0 := int(z)
		var fx := x - x0
		var fz := z - z0
		var top := lerpf(values[z0 * w + x0], values[z0 * w + x0 + 1], fx)
		var bottom := lerpf(values[(z0 + 1) * w + x0], values[(z0 + 1) * w + x0 + 1], fx)
		out[i] = lerpf(top, bottom, fz)
	return out


## This frame's numbers: queued (finished, not yet applied), running (asked, not finished), applied and dropped
## this frame, and the ms spent applying.
static func stats() -> Dictionary:
	return _stats.duplicate()


var _sweep_at := 0.0  # seconds to the next step of the caches' one sweep (cache.gd)


func _process(_delta: float) -> void:
	var tr := Time.get_ticks_usec()
	_reap()
	_reap_tickets()
	preload("res://scripts/perf_tools.gd").reap_loose()  # fire-and-forget pool tasks waited on once done (never leaked)
	_PT.add("jobs.reap", Time.get_ticks_usec() - tr)
	tr = Time.get_ticks_usec()
	_ld_apply()
	_PT.add("jobs.loads", Time.get_ticks_usec() - tr)
	tr = Time.get_ticks_usec()
	preload("res://scripts/assets.gd").pump()
	_PT.add("assets.pump", Time.get_ticks_usec() - tr)  # the asset pipeline's finished reads handed to their tickets
	# Every cache's eviction, one sweep (cache.gd), a short step four times a second on the frame's pot.
	_sweep_at -= _delta
	if _sweep_at <= 0.0 and ViewTier.spend_ok(&"cache.sweep"):
		_sweep_at = 0.25
		var ts := Time.get_ticks_usec()
		preload("res://scripts/cache.gd").sweep(ts + 300)
		preload("res://scripts/perf_tools.gd").add("cache.sweep", Time.get_ticks_usec() - ts)
	var t0 := Time.get_ticks_usec()
	var budget := int(APPLY_MS * 1000.0)
	var applied := 0
	var dropped := 0
	while true:
		_mutex.lock()
		var item: Array = _done[_head] if _head < _done.size() else []
		if not item.is_empty():
			_head += 1
		_mutex.unlock()
		if item.is_empty():
			break
		if int(_gen.get(item[2], 0)) != int(item[3]):
			dropped += 1  # cancelled or overtaken (latest): never applied
			continue
		if (item[0] as Callable).is_valid():
			var ta := Time.get_ticks_usec()
			(item[0] as Callable).call(item[1])
			_PT.add("jobs.then:" + String(item[2]), Time.get_ticks_usec() - ta)  # each result's apply named by its tag (GOC_PERF_PROBE)
		applied += 1
		# At least one a frame, so nothing waits forever; past the budget or the frame's pot, the rest wait a frame.
		if Time.get_ticks_usec() - t0 >= budget or not ViewTier.spend_ok(&"jobs"):
			break
	_mutex.lock()
	if _head > 256 and _head * 2 > _done.size():
		_done = _done.slice(_head)
		_head = 0
	var queued := _done.size() - _head
	var gpu_out := _gpu_jobs.size()
	_mutex.unlock()
	_stats = {"queued": queued, "running": _tasks.size() + _groups.size() + gpu_out, "applied": applied,
		"dropped": dropped, "apply_ms": (Time.get_ticks_usec() - t0) / 1000.0}


## Waits on (frees) the pool's finished tasks; a finished group's results join the apply queue.
func _reap() -> void:
	_mutex.lock()
	var fin := _finished
	_finished = 0
	_mutex.unlock()
	if fin > 0:
		var left: Array = []
		for t: Array in _tasks:
			if WorkerThreadPool.is_task_completed(t[0]):
				WorkerThreadPool.wait_for_task_completion(t[0])  # t holds its callables till after this
			else:
				left.append(t)
		_tasks = left
	for i in range(_groups.size() - 1, -1, -1):
		var g: Array = _groups[i]
		if WorkerThreadPool.is_group_task_completed(g[0]):
			WorkerThreadPool.wait_for_group_task_completion(g[0])
			_groups.remove_at(i)
			_mutex.lock()
			_done.append([g[2], g[1]["out"], g[3], g[4]])
			_mutex.unlock()


func _work(work: Callable, then: Callable, tag: String, gen: int) -> void:
	var t0 := Time.get_ticks_usec()
	var result: Variant = work.call()
	_PT.ran(tag if tag != "" else "jobs", Time.get_ticks_usec() - t0)  # the load inventory's worker column; told if the render thread ran it
	_mutex.lock()
	_done.append([then, result, tag, gen])
	_finished += 1
	_mutex.unlock()


func _work_item(index: int, state: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var r: Variant = (state["work"] as Callable).call(state["items"][index])
	_PT.ran(String(state.get("tag", "jobs")), Time.get_ticks_usec() - t0)
	_mutex.lock()
	state["out"][index] = r
	_mutex.unlock()


const _PT := preload("res://scripts/perf_tools.gd")


static func _zeros(n: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(maxi(n, 1) * 4)
	return b


## The GPU thread: makes the local device on first use (on this thread, which then owns it), and for each request
## uploads the buffers, dispatches, waits for the card here and reads every buffer back.
func _gpu_loop() -> void:
	while true:
		_gpu_sem.wait()
		_mutex.lock()
		var job: Variant = _gpu_jobs.pop_front() if not _gpu_jobs.is_empty() else null
		_mutex.unlock()
		if job == null:
			break
		var out := _dispatch(job[0], job[1], job[2])
		_mutex.lock()
		_done.append([job[3], out, job[4], job[5]])
		_mutex.unlock()
	if _rd:
		for p in _pipelines.values():
			_rd.free_rid(p)
		for s in _shaders.values():
			_rd.free_rid(s)
		_rd.free()
		_rd = null


func _dispatch(path: String, buffers: Dictionary, groups: Vector3i) -> Dictionary:
	if not _rd_tried:
		_rd_tried = true
		_rd = RenderingServer.create_local_rendering_device()
		if _rd == null:
			push_warning("Jobs.gpu: no local RenderingDevice (Compatibility renderer or headless)")
	if _rd == null:
		return {}
	if not _shaders.has(path):
		var spirv := _spirv(path)
		if spirv == null or spirv.compile_error_compute != "":
			push_error("Jobs.gpu: %s: %s" % [path, spirv.compile_error_compute if spirv else "not found"])
			return {}
		_shaders[path] = _rd.shader_create_from_spirv(spirv)
		_pipelines[path] = _rd.compute_pipeline_create(_shaders[path])
	var rids := {}
	var uniforms: Array[RDUniform] = []
	for b in buffers:
		var v: Variant = buffers[b]
		var bytes: PackedByteArray = v if v is PackedByteArray else v.to_byte_array()
		rids[b] = _rd.storage_buffer_create(bytes.size(), bytes)
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.binding = int(b)
		u.add_id(rids[b])
		uniforms.append(u)
	var set_rid := _rd.uniform_set_create(uniforms, _shaders[path], 0)
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[path])
	_rd.compute_list_bind_uniform_set(list, set_rid, 0)
	_rd.compute_list_dispatch(list, groups.x, groups.y, groups.z)
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()
	var out := {}
	for b in rids:
		out[b] = _rd.buffer_get_data(rids[b])
	_rd.free_rid(set_rid)
	for b in rids:
		_rd.free_rid(rids[b])
	return out


## The shader's SPIR-V: the imported RDShaderFile when the editor has imported it (exported builds), else compiled
## from the file's text (a fresh checkout, before any import).
func _spirv(path: String) -> RDShaderSPIRV:
	if ResourceLoader.exists(path):
		var f: Variant = ResourceLoader.load(path)
		if f is RDShaderFile:
			return (f as RDShaderFile).get_spirv()
	if not FileAccess.file_exists(path):
		return null
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = FileAccess.get_file_as_string(path).replace("#[compute]", "")
	return _rd.shader_compile_spirv_from_source(src)


func _exit_tree() -> void:
	_ld_stop()
	# Every pool task this game handed out waited on before the engine's teardown, and with it every callable the
	# statics held for them let go (tickets; PerfTools.loose's _loose; kept.gd's writes and their _held): a lambda left
	# in a static until GDScriptLanguage::finish is the quit crash (docs/perf/CRASH_REPORT.md, "Open").
	_reap_tickets(true)
	_PT.reap_loose(true)
	load("res://scripts/danger.gd").release()
	load("res://scripts/people.gd").release_listeners()  # its clip listeners: lambdas let go before GDScript's teardown  # its watches hold callers' lambdas: let go before GDScript's teardown
	_PT.stop_watch()  # the freeze watch thread joined on every quit, not only shot_harness.quit_clean: a probe quit() left it running (anim_lod_arrival_probe, exit 139)
	preload("res://scripts/kept.gd").flush()
	for t: Array in _tasks:
		WorkerThreadPool.wait_for_task_completion(t[0])
	_tasks.clear()
	for g in _groups:
		WorkerThreadPool.wait_for_group_task_completion(g[0])
	_groups.clear()
	if _gpu_thread:
		_mutex.lock()
		_gpu_jobs.append(null)
		_mutex.unlock()
		_gpu_sem.post()
		_gpu_thread.wait_to_finish()
		_gpu_thread = null
