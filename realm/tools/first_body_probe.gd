extends SceneTree
## Gate: the first townsman of a body made in a run costs the main thread about what a later one does (2026-12-04: a
## body's first villager cost 8-30 ms in play, its measures sampled from the moves on the main thread). A body's own measures (how far its feet fall short, its strides, its low
## moves' lifts, its height: people.gd measure) are worked out once for the realm on Jobs at boot (People.warm_measures),
## never by the first maker on the main thread.
## Every model read ahead first, as the loading card does (scene_cache.gd), and the measures awaited as the makers do;
## then one townsman of each of BODIES made twice: the first make of each must stay under MOST_MS.
##   godot --headless --path realm -s res://tools/first_body_probe.gd
## Prints "FIRST BODY ..." lines; PASS / FAIL last.

const People := preload("res://scripts/people.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")
const MOST_MS := 3.0  # a townsman made once his files are read and his body measured (headless): ~0.6 ms; his measures sampled on the main thread cost 7-8 ms more
const BODIES := 6  # body kinds tried (the kit's and the cast's)


func _init() -> void:
	_run.call_deferred()
	create_timer(240.0, true, false, true).timeout.connect(func() -> void:
		print("FIRST BODY FAIL (timed out)")
		quit(1))


func _run() -> void:
	SceneCache.warm()
	People.warm()
	await SceneCache.settled()
	People.library()
	var P: GDScript = load("res://scripts/people.gd")  # by name: a tree from before measures were kept (the before-run) has none
	if P.get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "warm_measures"):
		P.call("warm_measures")
		while not P.call("measured"):
			await process_frame
	var maker := People.new()
	var kinds: Array = ((People.BODIES as Dictionary).keys() + (preload("res://scripts/data.gd").value("cast", "members", {}) as Dictionary).keys()).filter(func(b: Variant) -> bool: return not String(b) in People.NEVER).slice(0, BODIES)
	var fails: Array = []
	for body: String in kinds:
		var ms: Array = []
		for i in 2:
			var rng := RandomNumberGenerator.new()
			rng.seed = 7 + i
			var t0 := Time.get_ticks_usec()
			var p: Node3D = maker.make_body(rng, body)
			ms.append((Time.get_ticks_usec() - t0) / 1000.0)
			if p:
				p.free()
			await process_frame
		print("FIRST BODY %s: first %.1f ms, again %.1f ms" % [body, ms[0], ms[1]])
		if float(ms[0]) > MOST_MS:
			fails.append("%s: the first made held %.0f ms (most %.0f)" % [body, ms[0], MOST_MS])
	for f in fails:
		print("FIRST BODY FAIL " + f)
	print("FIRST BODY %s" % ("PASS" if fails.is_empty() else "FAIL"))
	quit(0 if fails.is_empty() else 1)
