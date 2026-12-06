extends RefCounted
## Cache: the one way the game keeps something it read or made, and the one way it lets it go (Mac 2026-12-05: "there
## needs to be a standard way to handle eviction for everything ... SSOT, SOLID"). Every cache in the game is one of
## these, made by name and registered here; one sweep (Cache.sweep, from Jobs._process inside the frame budget) walks
## them all, a few entries a frame. No cache keeps its own dictionary of things for good, or its own eviction timer.
##
## An entry is let go when
##   1. nobody has asked for it (get / has_fresh) in `idle_s` seconds (idle_s <= 0: never by age), and
##   2. nothing outside the cache still holds what it keeps: each RefCounted it is made of is back at the reference
##      count the cache alone gives it (its owner says what those are and how many holds its own value structure
##      takes, `held`); or at once when the owner's `stale(key, value)` says so (what it describes is gone).
##   3. or, while video memory is over budget (data/cache.json video_budget_mb, 0 = off), least recently used first
##      across every cache, whatever its idle_s; still only when nothing outside holds it (rule 2). P8, 2026-12-05:
##      idle time alone let a long session fill the card while every entry was still "recent".
## The owner's `dropped(key, value)` does its own teardown (a template node freed, a side table cleared).
## Letting go is memory-safe either way: a holder outside keeps a resource alive; the cache just stops pointing at it.
##
##   const Cache := preload("res://scripts/cache.gd")
##   static var models := Cache.make("models", 90.0, held, dropped)
##   models.put(key, value)      models.get_or(key, default)     models.has(key)      models.peek(key)  (no touch)
##   models.erase(key)           models.size()                   models.keys()
##   Cache.sweep(until_usec)     Cache.report()  -> "models 41/12 (+3 lru) scenes 380/0" (held/evicted, +let go
##                                                      under video pressure, for the probe)
##
## held, dropped and stale are named functions (a script's static func, or Cache.held_none / gone_id / gone_first_id),
## never lambdas (2026-12-06, the heap crash at every quit: "double free or corruption"). A cache lives in _all until
## the engine's last teardown, after the script that made it; a lambda kept that long is the last holder of its own
## script, and Godot 4.7's lambda callable lets go of the script before its own function pointer
## (gdscript_lambda_callable.h: `function` is declared before `script`), so the freed script's list is written to
## and freed twice. A named function is held by object id only and is simply invalid once its script is gone.
##
## Thread-safe: makers on worker threads (SceneCache's lives slices) put and get under the cache's mutex.

static var _all: Array = []  # every cache made: the sweep's list and the report's. Copy on write under _all_lock: a
## cache is made from a script's static initialiser, which runs on whichever thread first loads the script (a loader
## thread reading a scene), while the main thread's sweep walks the list.
static var _all_lock := Mutex.new()
static func _every() -> Array:
	_all_lock.lock()
	var a := _all
	_all_lock.unlock()
	return a
static var _turn := 0  # which cache the sweep looks at next
## Video memory in use and the budget (bytes, 0 = off), when set: the probe fakes pressure through these. Unset (the
## game): Performance and data/cache.json. No lambdas kept in statics: one outliving its script crashed the exit.
static var video_used := Callable()
static var video_budget := Callable()
const LRU_PER_STEP := 4  ## let go at most this many a sweep step under pressure: freeing lands on the render thread later
const LRU_REBUILD_MS := 1000  ## the oldest-first list is remade at most this often (it walks every cache's keys)
static var _lru: Array = []  # [used ms, cache, key] oldest first: the pressure pass's queue
static var _lru_made := -LRU_REBUILD_MS

var name: String
var idle_s: float
var evicted := 0
var lru_evicted := 0  # let go under video pressure (rule 3), apart from evicted
var _held: Callable  # held(value) -> Array of [RefCounted, holds the value's own structure takes]; default below
var _dropped: Callable  # dropped(key, value): the owner's teardown
var _stale: Callable  # stale(key, value) -> bool: what it describes is gone, let go now
var _v := {}
var _used := {}  # key -> when last asked (ms)
var _pass: Array = []  # keys still to look at in this pass
var _mutex := Mutex.new()


## A cache named `name` (the probe's report), its entries let go after `idle_s` seconds unasked (<= 0: never by age).
static func make(cache_name: String, idle: float, held := Callable(), dropped := Callable(), stale := Callable()) -> RefCounted:
	for f: Callable in [held, dropped, stale]:
		if is_lambda(f):
			push_error("Cache.make(%s): a lambda outlives its script here and crashes the quit; pass a named function" % cache_name)
	var c: RefCounted = load("res://scripts/cache.gd").new()
	c.name = cache_name
	c.idle_s = idle
	c._held = held
	c._dropped = dropped
	c._stale = stale
	_all_lock.lock()
	_all = _all + [c]  # a new list: a walk of the old one is never grown under it
	_all_lock.unlock()
	return c


## A lambda (an anonymous or inline func), not a named method or a bound one (make: never kept here).
static func is_lambda(f: Callable) -> bool:
	return f.is_custom() and f.get_bound_arguments_count() == 0 and str(f).ends_with("(lambda)")


## A held() for values holding nothing the cache must wait on.
static func held_none(_value: Variant) -> Array:
	return []


## A stale() for entries keyed by an instance id: stale once that object is gone.
static func gone_id(id: Variant, _value: Variant) -> bool:
	return not is_instance_id_valid(int(id))


## A stale() for entries keyed by an Array whose first item is an instance id.
static func gone_first_id(key: Variant, _value: Variant) -> bool:
	return not is_instance_id_valid(int(key[0]))


func put(key: Variant, value: Variant) -> void:
	_mutex.lock()
	_v[key] = value
	_used[key] = Time.get_ticks_msec()
	_mutex.unlock()


## The value kept for `key` (marked as used), or `default` when there is none.
func get_or(key: Variant, default: Variant = null) -> Variant:
	_mutex.lock()
	var has := _v.has(key)
	var v: Variant = _v[key] if has else default
	if has:
		_used[key] = Time.get_ticks_msec()
	_mutex.unlock()
	return v


## The value kept for `key`, not marked as used (a census, a check that must not keep it alive).
func peek(key: Variant, default: Variant = null) -> Variant:
	_mutex.lock()
	var v: Variant = _v.get(key, default)
	_mutex.unlock()
	return v


func has(key: Variant) -> bool:
	_mutex.lock()
	var h := _v.has(key)
	if h:
		_used[key] = Time.get_ticks_msec()
	_mutex.unlock()
	return h


func erase(key: Variant) -> void:
	_mutex.lock()
	_v.erase(key)
	_used.erase(key)
	_mutex.unlock()


func size() -> int:
	return _v.size()


func keys() -> Array:
	_mutex.lock()
	var k := _v.keys()
	_mutex.unlock()
	return k


## The holds an entry's own structure takes on each RefCounted it is made of, past which something else holds it.
## Default: a RefCounted value itself, held once by the cache's dictionary.
func _parts_of(value: Variant) -> Array:
	if _held.is_valid():
		return _held.call(value)
	return [[value, 1]] if value is RefCounted else []


## Whether nothing outside the cache holds what `value` is made of. The counts read here carry this call's own holds:
## the [RefCounted, holds] pair (1) and the loop's `r` (1); a RefCounted value passed in itself carries two more (the
## caller's variable and this parameter). Calibrated by tools/cache_probe.gd.
func _unheld(value: Variant) -> bool:
	for pair in _parts_of(value):
		var r: RefCounted = pair[0]
		if r == null:
			continue
		var mine := int(pair[1]) + 2 + (2 if is_same(r, value) else 0)
		if r.get_reference_count() > mine:
			return false
	return true


## Looks at this cache's entries until `until_usec`; returns how many it let go.
func _step(until_usec: int) -> int:
	if _pass.is_empty():
		_pass = keys()
		if _pass.is_empty():
			return 0
	var now := Time.get_ticks_msec()
	var gone := 0
	while not _pass.is_empty() and Time.get_ticks_usec() < until_usec:
		var key: Variant = _pass.pop_back()
		_mutex.lock()
		var there := _v.has(key)
		var value: Variant = _v.get(key)
		var used := int(_used.get(key, now))
		_mutex.unlock()
		if not there:
			continue
		var stale := _stale.is_valid() and bool(_stale.call(key, value))
		if not stale:
			if idle_s <= 0.0 or now - used < int(idle_s * 1000.0) or not _unheld(value):
				continue
		_let_go(key, value)
		gone += 1
	evicted += gone
	return gone


func _let_go(key: Variant, value: Variant) -> void:
	erase(key)
	if _dropped.is_valid():
		_dropped.call(key, value)


## Under video pressure: lets go of up to LRU_PER_STEP unheld entries, oldest use first across every cache, until
## `until_usec`. An entry asked for since the list was made, or held outside, is passed over.
static func _pressure_step(until_usec: int) -> int:
	var budget := float(video_budget.call()) if video_budget.is_valid() else preload("res://scripts/data.gd").num("cache", "video_budget_mb", 6000.0) * 1048576.0
	var used := float(video_used.call()) if video_used.is_valid() else Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)
	if budget <= 0.0 or used <= budget:
		_lru.clear()
		return 0
	var now := Time.get_ticks_msec()
	if _lru.is_empty() and now - _lru_made >= LRU_REBUILD_MS:
		_lru_made = now
		for c in _every():
			c._mutex.lock()
			for k in c._v:
				_lru.append([int(c._used.get(k, now)), c, k])
			c._mutex.unlock()
		_lru.sort_custom(func(a, b): return a[0] < b[0])
		_lru.reverse()  ## oldest at the back: pop_back is cheap
	var gone := 0
	while gone < LRU_PER_STEP and not _lru.is_empty() and Time.get_ticks_usec() < until_usec:
		var e: Array = _lru.pop_back()
		var c: RefCounted = e[1]
		c._mutex.lock()
		var there: bool = c._v.has(e[2]) and int(c._used.get(e[2], -1)) == int(e[0])
		var value: Variant = c._v.get(e[2])
		c._mutex.unlock()
		if not there or not c._unheld(value):
			continue
		c._let_go(e[2], value)
		c.lru_evicted += 1
		gone += 1
	return gone


## One step of the one sweep over every cache, until `until_usec` (Time.get_ticks_usec). Jobs._process calls it.
static func sweep(until_usec: int) -> int:
	var gone := _pressure_step(until_usec)
	var tried := 0
	var all := _every()
	while tried < all.size() and Time.get_ticks_usec() < until_usec:
		_turn = (_turn + 1) % all.size()
		gone += all[_turn]._step(until_usec)
		tried += 1
	return gone


## Every cache's held/evicted counts, for the probe's PERF line.
static func report() -> String:
	var out := PackedStringArray()
	for c in _every():
		out.append("%s %d/%d" % [c.name, c.size(), c.evicted] + (" (+%d lru)" % c.lru_evicted if c.lru_evicted > 0 else ""))
	return " ".join(out)
