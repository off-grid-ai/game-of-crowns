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
	print(Cache.report())
	print("cache probe: %d failures" % fails)
	quit(1 if fails else 0)
