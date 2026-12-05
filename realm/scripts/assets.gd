extends RefCounted
## Assets: the one pipeline every model, texture and bake in play comes through (Mac 2026-12-05: "dynamic loading,
## warming, and all of that, it should be a pipeline ... trigger the pipeline and it should do everything"). Before
## it, each system read in its own way (the scene cache's boot warm-up, town models on first sight, the crowd's bakes,
## the woods' read-ahead, the dressing's own load) and each had its own bug: an 18 s freeze behind a full queue, a
## 19.7 s loading-card wait on a beast read cold, ~1.4 GB held at the title with nothing on screen.
##
## The one way:
##   var t := Assets.want(paths)              a ticket: every path read on Jobs' loader threads (never the main thread)
##   var t := Assets.want_groups(["beasts"])  the same for named groups (groups(): people, beasts, horse, arms, ...)
##   if not t.done(): await t.ready           a maker waits on its ticket, frame by frame; never on a file
##   t.of(path)                               what was read (null: nothing there), held while the ticket lives
##   Assets.peek(path)                        held now or null: never reads, never waits
##   first = true                             what is on screen now goes ahead of everything read ahead
##
## Holding: a ticket keeps what it asked for alive; drop the ticket (the maker freed, the town gone) and the store
## (cache.gd "assets") lets each read go once nothing holds it and it has gone unasked `IDLE_S` seconds. Nothing is
## read at boot unless something asks; the view's read-ahead is just tickets asked early (first = false).
## A read nobody ticketed (SceneCache.of cold) still works but is a bug: printed with its caller in probe runs.

const Jobs := preload("res://scripts/jobs.gd")
const IDLE_S := 120.0

## path -> the resource read (null: nothing there), on the one cache: held while any ticket or maker holds it.
static var _store: RefCounted = preload("res://scripts/cache.gd").make("assets", IDLE_S)
static var _out := {}  # path -> Array of weakref(Ticket) waiting on its read (the read asked of Jobs)
static var _mutex := Mutex.new()


class Ticket extends RefCounted:
	signal ready
	var paths := PackedStringArray()
	var _res := {}  # path -> Resource (or null: nothing there): held while the ticket lives
	var _left := 0

	func done() -> bool:
		return _left == 0

	func of(path: String) -> Resource:
		return _res.get(path)

	func _got(path: String, res: Resource) -> void:
		if _res.has(path):
			return
		_res[path] = res
		_left -= 1
		if _left == 0:
			ready.emit()


## A ticket for `paths`: each held at once if already read, else read on the loader threads (`first`: ahead of all
## queued). Its `ready` fires once every path is in (at once: check done() before awaiting).
static func want(paths: PackedStringArray, first := false) -> Ticket:
	var t := Ticket.new()
	var seen := {}
	for p in paths:
		if p != "" and not seen.has(p):
			seen[p] = true
			t.paths.append(p)
	t._left = t.paths.size()
	for p in t.paths:
		var have: Variant = null
		_mutex.lock()
		var held: bool = _store.has(p)
		if held:
			have = _store.get_or(p)
		else:
			var waiting: Array = _out.get(p, [])
			var fresh := waiting.is_empty()
			waiting.append(weakref(t))
			_out[p] = waiting
			_mutex.unlock()
			if not ResourceLoader.exists(p):
				_land(p, null)
			elif fresh or first:
				Jobs.request(p, "", false, first)
			continue
		_mutex.unlock()
		t._got(p, have)
	return t


## A ticket for every path of the named groups (groups()).
static func want_groups(names: Array, first := false) -> Ticket:
	var all := PackedStringArray()
	var g := groups()
	for n in names:
		all.append_array(g.get(String(n), PackedStringArray()))
	return want(all, first)


## Held now (touched, so it stays), or null: never reads, never waits.
static func peek(path: String) -> Resource:
	_mutex.lock()
	var r: Variant = _store.get_or(path) if _store.has(path) else null
	_mutex.unlock()
	return r


static func has(path: String) -> bool:
	_mutex.lock()
	var h: bool = _store.has(path)
	_mutex.unlock()
	return h


## Whether `path` is asked of the loader and not in yet.
static func out(path: String) -> bool:
	_mutex.lock()
	var o := _out.has(path)
	_mutex.unlock()
	return o


## The finished reads handed to their tickets (main thread, Jobs._process). Only reads already done are taken: never a wait.
static func pump() -> void:
	if _out.is_empty():
		return
	_mutex.lock()
	var paths := _out.keys()
	_mutex.unlock()
	for p in paths:
		if Jobs.status(String(p)) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		var res := Jobs.take(String(p))
		if res == null and ResourceLoader.has_cached(String(p)):  # its read taken by an old caller (Jobs.take): the same copy
			res = ResourceLoader.get_cached_ref(String(p))
		_land(String(p), res)


## A read in (or nothing there): stored and handed to every ticket still waiting on it.
static func _land(path: String, res: Resource) -> void:
	_mutex.lock()
	_store.put(path, res)
	var waiting: Array = _out.get(path, [])
	_out.erase(path)
	_mutex.unlock()
	for w: WeakRef in waiting:
		var t: Ticket = w.get_ref()
		if t != null:
			t._got(path, res)


## A read that came in outside the pipeline (SceneCache.of cold, a tool): stored as any other.
static func keep(path: String, res: Resource) -> void:
	_land(path, res)


## The named groups of play's assets (scene_cache.gd builds them from the data and the makers' tables).
static func groups() -> Dictionary:
	return preload("res://scripts/scene_cache.gd").groups()
