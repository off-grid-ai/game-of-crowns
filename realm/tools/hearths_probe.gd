extends SceneTree
## A guard (frame report 2026-12-04: the main thread never calculates; views react to changes, never re-walk the
## world). hearths.gd sets a town's chimneys only when that town changes, and the lens's distance fades the smoke on
## the GPU. Two towns of three chimneys each, their people faked; checks:
## - hearths.gd has no per-frame CPU fade (_far) and no once-a-second walk of the "hearths" group;
## - every chimney fades on the GPU (visibility range, fade SELF) and shares one process material and one quad;
## - frames with nothing changed set no chimney at all;
## - one villager coming home in town A sets A's three chimneys only (B's untouched) and lights the chimney at that door;
## - a town's mood changing (the store's record_changed) sets that town only.
## Prints CHECK lines; exits 1 on a fail.
##   godot --headless --path realm -s res://tools/hearths_probe.gd

const Hearths := preload("res://scripts/hearths.gd")
const Registry := preload("res://scripts/village_registry.gd")


class FakeMain extends Node:
	var towns: Node
	var villagers: Node


class FakeTowns extends Node:
	var towns := {}


class FakeVillagers extends Node:
	var crowds := {}
	var towns: Node
	var registry: RefCounted


var _fail := 0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 60.0)
	_run.call_deferred()


func _run() -> void:
	# 1. The source: no CPU fade by distance, no walk of every hearth.
	var src := FileAccess.get_file_as_string("res://scripts/hearths.gd")
	_check(not src.contains("func _far") and not src.contains("get_nodes_in_group(\"hearths\")") and not src.contains("distance_to(s.global_position"),
		"hearths.gd has no per-frame CPU fade (_far) and no walk of every hearth")
	# The fake realm: two towns, three chimneys each, a villager per house.
	var main := FakeMain.new()
	var tw := FakeTowns.new()
	var vl := FakeVillagers.new()
	vl.towns = tw
	vl.registry = Registry.new(vl)
	main.towns = tw
	main.villagers = vl
	root.add_child(main)
	var h: Node = Hearths.new(main)
	main.add_child(h)
	h.set("_wait", 1.0e9)  # the meal hour and the wind are not this probe's business
	h.set("_share", 0.0)
	var doors := [Vector3(-2, 0, 0), Vector3(0, 0, 2), Vector3(2, 0, 0)]
	var chims := {}
	for id in [1, 2]:
		var r := Node3D.new()
		r.position = Vector3(id * 50.0, 0, 0)
		root.add_child(r)
		tw.towns[id] = {"node": r}
		chims[id] = []
		vl.crowds[id] = []
		for d in doors:
			var c := Hearths.chimney()
			c.position = d + Vector3(0, 1, 0)
			c.set_meta("door", d)
			c.add_to_group("hearths")
			r.add_child(c)
			(chims[id] as Array).append(c)
			var p := Node3D.new()
			root.add_child(p)  # the people stand in the world's frame, as their homes are given (villagers.gd)
			p.position = r.global_position + d + Vector3(5, 0, 5)  # out on an errand
			vl.crowds[id].append({"town": id, "node": p, "home": r.global_position + d, "placed": true,
				"route": PackedVector2Array(), "block": "work"})
	# 2. The GPU fade and the shared look.
	var a: GPUParticles3D = chims[1][0]
	var shared := true
	for id in chims:
		for c in chims[id]:
			shared = shared and c.process_material == a.process_material and c.draw_pass_1 == a.draw_pass_1
	_check(a.visibility_range_fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF and a.visibility_range_end > 0.0 and a.visibility_range_end_margin > 0.0,
		"chimney smoke fades with the lens's distance on the GPU (visibility range %.1f +- %.1f, fade SELF)" % [a.visibility_range_end, a.visibility_range_end_margin])
	_check(shared, "all six chimneys share one process material and one quad")
	# The first step of everyone (villagers.gd notes each step), then let it settle.
	for id in vl.crowds:
		for v in vl.crowds[id]:
			vl.registry.note(v)
	for i in 5:
		await process_frame
	var lit0 := (chims[1] as Array).filter(func(c): return c.emitting).size()
	# 3. Nothing changes: nothing is set.
	var s0: int = h.get("sets")
	for i in 30:
		for id in vl.crowds:
			for v in vl.crowds[id]:
				vl.registry.note(v)
		await process_frame
	_check(int(h.get("sets")) == s0, "30 frames with nobody coming or going set %d chimneys (want 0)" % (int(h.get("sets")) - s0))
	# 4. One villager of town 1 comes home: town 1's chimneys only.
	var who: Dictionary = vl.crowds[1][1]
	(who["node"] as Node3D).position = who["home"]
	for i in 3:
		for id in vl.crowds:
			for v in vl.crowds[id]:
				vl.registry.note(v)
		await process_frame
	var d1 := int(h.get("sets")) - s0
	var c_home: GPUParticles3D = chims[1][1]
	_check(d1 == 3, "one villager home in town 1 set %d chimneys (want town 1's 3, town 2's untouched)" % d1)
	_check(c_home.emitting, "the chimney at the door they came home to smokes (town 1 lit %d of 3 before)" % lit0)
	# 5. Town 2's mood changes (the store's record_changed): town 2 only.
	var s1: int = h.get("sets")
	h.call("_on_record", "cities", 2, {"mood": "hunger"}, {"mood": ""})
	h.call("_on_record", "cities", 1, {"mood": "", "size": 4}, {"mood": "", "size": 3})  # no mood change: nothing
	for i in 3:
		await process_frame
	var d2 := int(h.get("sets")) - s1
	_check(d2 == 3, "town 2's mood changing set %d chimneys (want its 3)" % d2)
	print("CHECK hearths: %s" % ("PASS" if _fail == 0 else "FAIL (%d)" % _fail))
	quit(1 if _fail > 0 else 0)


func _check(ok: bool, what: String) -> void:
	print("CHECK %s: %s" % [what, "PASS" if ok else "FAIL"])
	if not ok:
		_fail += 1
