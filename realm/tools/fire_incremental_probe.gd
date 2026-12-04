extends SceneTree
## Headless check that the fire matches only the towns whose fire may have changed, and only while they are on
## screen (Mac 2026-12-04: work only on what changed, only within the view; the frame report had every town's houses
## sorted and shuffled each second). The real fire.gd and view_tier.gd; a camera over a row of towns, a stand-in
## store and main. Asserts:
##   - the first look matches the towns on screen only;
##   - with nothing changing, N seconds match no town;
##   - one town's record changed (on screen): that town alone is matched;
##   - one town off screen changed: not matched till the camera comes to it, then matched once;
##   - a town that stood anew (town_stood) is matched once.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/fire_incremental_probe.gd

const Fire := preload("res://scripts/fire.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const N := 30
const TOWNS := 20

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _node(base: String, src: String) -> Node:
	var s := GDScript.new()
	s.source_code = "extends %s\n%s" % [base, src]
	s.reload()
	var n: Node = ClassDB.instantiate(base)
	n.set_script(s)
	return n


func _seconds(f: Node, n: int) -> void:
	for i in n:
		await process_frame
		f._process_timed(1.0)


func _run() -> void:
	root.size = Vector2i(1600, 900)  # headless opens a 100 x 100 window
	var st := _node("Node", "signal synced\nsignal cleared\nsignal record_changed(kind: String, id: int, now: Dictionary, was: Dictionary)\nvar scopes := {}\nfunc town(id: int) -> Blackboard:\n\tif not scopes.has(id):\n\t\tscopes[id] = Blackboard.new()\n\treturn scopes[id]\n")
	root.add_child(st)
	var towns := _node("Node3D", "var towns := {}\nvar _queue := {}\n")
	root.add_child(towns)
	for i in TOWNS:
		var t := Node3D.new()
		towns.add_child(t)
		t.global_position = Vector3(i * 100.0, 0.0, 0.0)  # a row, a hundred units apart: the camera sees one or two
		t.set_meta("city", i)
		t.set_meta("homes", [[Vector3.ZERO, Vector3.FORWARD, 0, 0, 0, "h%d" % i]])
		towns.towns[i] = {"node": t, "data": {"id": i}}
	var main := _node("Node", "var towns\nvar awareness\nvar bridge\n")
	main.towns = towns
	main.awareness = st
	root.add_child(main)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.look_at_from_position(Vector3(0, 20, 20), Vector3(0, 0, 0))
	var vt: Node = ViewTier.new()
	root.add_child(vt)
	var fire: Node = Fire.new()
	fire.main = main
	root.add_child(fire)
	fire.set_process(false)  # the probe steps it itself
	await _seconds(fire, 1)
	_check(fire.looked > 0 and fire.looked < TOWNS, "the first look matches the towns on screen only (%d of %d)" % [fire.looked, TOWNS])
	fire.looked = 0
	await _seconds(fire, N)
	_check(fire.looked == 0, "nothing changing: %d seconds match no town (%d)" % [N, fire.looked])
	st.record_changed.emit("cities", 0, {"id": 0, "damage": {}}, {"id": 0})
	await _seconds(fire, 3)
	_check(fire.looked == 1, "town 0 changed, on screen: it alone matched (%d)" % fire.looked)
	fire.looked = 0
	st.record_changed.emit("cities", 12, {"id": 12, "damage": {}}, {"id": 12})
	await _seconds(fire, 3)
	_check(fire.looked == 0, "town 12 changed off screen: not matched yet (%d)" % fire.looked)
	cam.look_at_from_position(Vector3(1200, 20, 20), Vector3(1200, 0, 0))
	await _seconds(fire, 3)
	_check(fire.looked == 1, "the camera comes to town 12: matched once (%d)" % fire.looked)
	fire.looked = 0
	call_group(&"host_views", &"town_stood", towns.towns[12]["node"])
	await _seconds(fire, 3)
	_check(fire.looked == 1, "town 12 stood anew: matched once (%d)" % fire.looked)
	print("FIRE INCREMENTAL %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
