extends SceneTree
## Probe: a town's crowd is made with no long frame while the models are still being read (new chronicle 2026-12-04
## 18:16: resume.villagers:421 1.8 s over 10 frames, one at 1.6 s). Headless: the models and the moves' library start
## reading on Jobs' loader threads as the game's boot starts them (SceneCache.warm, People.warm), and a town's crowd is
## asked at once (villagers.gd _spawn), as a town that comes into view under the loading card asks it. The longest
## stretch the main thread spends making the crowd at one go (the call itself up to its first wait, and every lap after:
## perf_tools.gd resume.villagers:*) must stay under MOST_MS, and nobody may be made from a model not yet read
## (SceneCache.cold: a maker waiting on the loader on the main thread). Every villager asked is made. `-- --each`
## prints every frame's costs.
##   godot --headless --path realm -s res://tools/villagers_spawn_probe.gd
## Prints "VILLAGERS SPAWN PASS" or "VILLAGERS SPAWN FAIL ..."; quits 0/1 (2 on the watchdog).

const Villagers := preload("res://scripts/villagers.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")
const People := preload("res://scripts/people.gd")

## One villager at a go: the frame's staging pot (camera.json view_tier.stage_ms, 4) and one villager over it. A body's
## first villager costs 8-30 ms (people.gd measures its stand, kneel and strides from the moves the first time it is
## made); a model waited on the loader cost 170 ms here and 1.6 s in the game.
const MOST_MS := 50.0


## The towns as villagers.gd reads them: one town of HOMES houses.
class ProbeTowns extends Node3D:
	var towns := {}
	func building() -> bool:
		return false


const HOMES := 40


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 300.0)
	_run.call_deferred()


func _run() -> void:
	PerfTools.probing = true
	var towns := ProbeTowns.new()
	root.add_child(towns)
	var town := Node3D.new()
	towns.add_child(town)
	var homes: Array = []
	for i in HOMES:
		homes.append([Vector3(cos(i) * 2.0, 0, sin(i) * 2.0), Vector3(1, 0, 0)])
	town.set_meta("homes", homes)
	town.set_meta("rank", "town")
	towns.towns[1] = {"node": town, "data": {"size": 8, "owner": -1}}
	var v: Node3D = Villagers.new()
	v.towns = towns
	v.terrain = Node3D.new()
	root.add_child(v)
	v.set_process(false)  # only the crowd's making: no refresh, no walking (after _ready, which turns it on)
	await process_frame
	SceneCache.warm()  # the boot's reads begin (main.gd)
	People.warm()
	var t0 := Time.get_ticks_usec()
	v._spawn(1)  # runs to its first wait
	var worst := (Time.get_ticks_usec() - t0) / 1000.0
	var frames := 0
	var w0 := Time.get_ticks_msec()
	while not v.crowds.has(1) and Time.get_ticks_msec() - w0 < 120000:
		PerfTools._frame_cost.clear()
		await process_frame
		frames += 1
		if OS.get_cmdline_user_args().has("--each"):
			print("FRAME %d %s" % [frames, str(PerfTools._frame_cost)])
		for k in PerfTools._frame_cost:
			if String(k).begins_with("resume.villagers:"):
				worst = maxf(worst, int(PerfTools._frame_cost[k]) / 1000.0)
	var made: int = (v.crowds.get(1, []) as Array).size()
	var cold := 0
	for p in SceneCache.cold:
		cold += int(SceneCache.cold[p])
	var fails: Array = []
	if made == 0:
		fails.append("no crowd made")
	if cold > 0:
		fails.append("%d models asked before they were read" % cold)
	if worst > MOST_MS:
		fails.append("the crowd's making held the main thread %.1f ms at one go" % worst)
	print("VILLAGERS SPAWN %d made over %d frames: worst stretch %.1f ms (most %.0f), %d cold model asks" % [made, frames, worst, MOST_MS, cold])
	print("VILLAGERS SPAWN PASS" if fails.is_empty() else "VILLAGERS SPAWN FAIL %s" % ", ".join(fails))
	quit(0 if fails.is_empty() else 1)
