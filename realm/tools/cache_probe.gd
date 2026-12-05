extends SceneTree
## Headless check of cache.gd's rule (tools/cache_probe.gd): an entry only the cache holds reads as unheld and goes;
## one held elsewhere stays. godot --headless --path realm -s tools/cache_probe.gd
const Cache := preload("res://scripts/cache.gd")
var fails := 0

func check(what: String, got: bool, want: bool) -> void:
	print("%s %s: %s" % ["ok  " if got == want else "FAIL", what, got])
	if got != want:
		fails += 1

func _init() -> void:
	# A plain resource kept by the cache.
	var plain = Cache.make("t_plain", 0.001)
	plain.put("a", ArrayMesh.new())
	check("plain, cache only: unheld", plain._unheld(plain.peek("a")), true)
	var outside: Variant = plain.peek("a")
	check("plain, held outside: held", plain._unheld(plain.peek("a")), false)
	outside = null
	# A model entry shaped as realistic.gd's: parts [[whole, place, low]] and a template node drawing the whole.
	var held := func(v: Dictionary) -> Array:
		var p: Array = v["parts"][0]
		return [[p[0], 2 if v.has("root") else 1], [p[2], 1]]
	var models = Cache.make("t_models", 0.001, held, func(_k, v): if v.has("root"): (v["root"] as Node).free())
	var whole := ArrayMesh.new()
	var low := ArrayMesh.new()
	var root := Node3D.new()
	var mi := MeshInstance3D.new()
	mi.mesh = whole
	root.add_child(mi)
	models.put("m", {"root": root, "parts": [[whole, Transform3D.IDENTITY, low]]})
	whole = null
	low = null
	check("model, cache only: unheld", models._unheld(models.peek("m")), true)
	var drawn: Mesh = (models.peek("m")["parts"][0][0])
	check("model, whole drawn outside: held", models._unheld(models.peek("m")), false)
	drawn = null
	var far: Mesh = (models.peek("m")["parts"][0][2])
	check("model, low drawn outside: held", models._unheld(models.peek("m")), false)
	far = null
	# The sweep lets go only what is idle and unheld.
	var keep: Variant = plain.peek("a")
	OS.delay_msec(5)
	Cache.sweep(Time.get_ticks_usec() + 100000)
	check("sweep keeps the held plain entry", plain.has("a"), true)
	keep = null
	OS.delay_msec(5)
	Cache.sweep(Time.get_ticks_usec() + 100000)
	Cache.sweep(Time.get_ticks_usec() + 100000)
	check("sweep drops the unheld plain entry", plain.peek("a") == null, true)
	check("sweep drops the unheld model and frees its node", models.peek("m") == null and not is_instance_valid(root), true)
	mi = null
	root = null
	# Under video pressure (faked: a budget of 1 byte), the sweep lets go of unheld entries oldest first whatever their
	# idle time, never one held outside, and counts them as lru.
	Cache.video_used = func() -> float: return 2.0
	Cache.video_budget = func() -> float: return 1.0
	var forever = Cache.make("t_lru", 0.0)  # idle_s 0: never let go by age
	forever.put("old", ArrayMesh.new())
	OS.delay_msec(3)
	forever.put("new", ArrayMesh.new())
	var kept: Variant = ArrayMesh.new()
	forever.put("held", kept)
	Cache._lru_made = -Cache.LRU_REBUILD_MS
	Cache.sweep(Time.get_ticks_usec() + 100000)
	check("pressure lets go of the unheld idle_s=0 entries", forever.peek("old") == null and forever.peek("new") == null, true)
	check("pressure keeps the entry held outside", forever.peek("held") != null, true)
	check("pressure counts them as lru", forever.lru_evicted == 2 and forever.evicted == 0, true)
	check("report shows the lru count", Cache.report().contains("t_lru 1/0 (+2 lru)"), true)
	# Off (budget 0) or under budget: nothing goes by pressure.
	Cache.video_budget = func() -> float: return 0.0
	forever.put("again", ArrayMesh.new())
	Cache._lru_made = -Cache.LRU_REBUILD_MS
	Cache.sweep(Time.get_ticks_usec() + 100000)
	check("budget 0: pressure off", forever.peek("again") != null, true)
	kept = null
	Cache.video_used = Callable()  # this script's lambdas must not outlive it in cache.gd's statics
	Cache.video_budget = Callable()
	Cache._lru.clear()
	print(Cache.report())
	print("cache probe: %d failures" % fails)
	quit(1 if fails else 0)
