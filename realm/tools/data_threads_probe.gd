extends SceneTree
## Data.value's found-once cache (data.gd _found, a static Dictionary) written from several threads at once, as the
## game does (people.gd _measure on a Jobs group, nav_world.gd's bakes, a script's static vars first read on a worker)
## while the main thread adds keys of its own (danger.gd kind_num's "panic.kinds.<kind>.<key>").
## Prints DONE when every round finished (a crash or a hang is the race back).

const Data := preload("res://scripts/data.gd")
const ROUNDS := 40
const WORKERS := 12
const KEYS := 4000


func _initialize() -> void:
	var t0 := Time.get_ticks_msec()
	for r in ROUNDS:
		Data._lock.lock()
		Data._found.clear()
		Data._lock.unlock()
		var group := WorkerThreadPool.add_group_task(func(i: int) -> void:
			for k in KEYS:
				Data.num("towns", "panic.kinds.w%d_%d.reach" % [i, k], 1.0)
				Data.num("ground", "nav.bodies.k%d.radius" % (k % 97), 0.05), WORKERS, WORKERS, true)
		for k in KEYS:
			Data.num("towns", "panic.kinds.main%d.life" % k, 10.0)
		WorkerThreadPool.wait_for_group_task_completion(group)
		print("round %d: %d keys" % [r, Data._found.size()])
	print("DONE %d rounds in %d ms" % [ROUNDS, Time.get_ticks_msec() - t0])
	quit(0)
