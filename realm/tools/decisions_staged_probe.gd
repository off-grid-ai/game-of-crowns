extends SceneTree
## Headless check that a decision's mark is built a piece at a time on the frame's budget, hidden till it stands whole,
## one mark at a time (Mac 2026-12-04: a garrison's twenty men in one frame were 230-500 ms on his screen). The real
## decisions_world.gd with the frame's pot shut (view_tier.gd STAGE_MS 0: each piece waits a frame); stand-in store,
## towns and scenes. Asserts:
##   - a feast at town 1: its mark taken and hidden while built, the second town's feast waits its turn;
##   - built over many frames, then shown whole; then the second is raised;
##   - a mark lowered mid-build stops building, and the next mark may rise.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/decisions_staged_probe.gd

const DW := preload("res://scripts/decisions_world.gd")
const ViewTier := preload("res://scripts/view_tier.gd")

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


func _until(cond: Callable, most := 400) -> int:
	var n := 0
	while not cond.call() and n < most:
		await process_frame
		n += 1
	return n


func _run() -> void:
	ViewTier.STAGE_MS = 0.0  # the pot shut: every piece after the first waits a frame
	var st := _node("Node", """signal synced
signal cleared
signal record_changed(kind: String, id: int, now: Dictionary, was: Dictionary)
var dirty := {}
var records := {}
var scopes := {}
func rec(k, d = null):
	return records.get(k, d)
func town(id: int) -> Blackboard:
	if not scopes.has(id):
		scopes[id] = Blackboard.new()
	return scopes[id]
""")
	var towns := _node("Node3D", "var towns := {}\n")
	var scenes := _node("Node", "func ground(v):\n\treturn v\nfunc stand(v):\n\treturn v\n")
	var main := _node("Node", "var awareness\nvar towns\nvar terrain\nvar scenes\nvar _houses := {}\nvar _shot := {}\n")
	root.add_child(main)
	main.add_child(towns)
	main.awareness = st
	main.towns = towns
	main.terrain = Node.new()
	main.scenes = scenes
	main._houses = {0: {"name": "House Probe", "color": "#a03020"}}
	var cities: Array = []
	for i in 2:
		var n := Node3D.new()
		towns.add_child(n)
		n.position = Vector3(i * 30.0, 0, 0)
		cities.append({"id": i + 1, "owner": 0, "capital": false})
		towns.towns[i + 1] = {"node": n, "data": cities[i]}
		st.town(i + 1).set_var(&"mood", "feast")
	st.records = {"cities": cities, "players": [{"id": 0, "favour": 80}], "scenes": [], "turn": 1}
	var dw: Node = DW.new()
	dw.main = main
	root.add_child(dw)
	dw.set_process(false)  # the probe steps its looks itself
	dw._process_timed(5.0)
	_check(dw._marks.size() == 1 and dw._raising, "one mark taken and being built (%s)" % str(dw._marks.keys()))
	var first: String = dw._marks.keys()[0]
	var r1: Node3D = dw._marks[first]["root"]
	_check(not r1.visible, "hidden while it is built")
	dw._process_timed(5.0)
	_check(dw._marks.size() == 1 and dw._raise_q.size() == 1, "the second town's feast waits its turn (%d queued)" % dw._raise_q.size())
	var frames := await _until(func(): return not dw._raising)
	_check(frames > 5 and r1.visible and r1.get_child_count() > 0, "built over %d frames, then shown whole (%d pieces)" % [frames, r1.get_child_count()])
	dw._process_timed(5.0)
	_check(dw._marks.size() == 2 and dw._raising, "then the second is raised")
	# Lowered mid-build: its town's feast is over.
	var second: String = (dw._marks.keys() as Array).filter(func(k): return k != first)[0]
	var id2 := int(second.get_slice(":", 0))
	st.town(id2).set_var(&"mood", "")
	st.record_changed.emit("cities", id2, cities[id2 - 1], cities[id2 - 1])
	dw._process_timed(5.0)
	frames = await _until(func(): return not dw._raising, 60)
	_check(not dw._marks.has(second) and not dw._raising and frames < 5, "lowered mid-build: it stops at once (%d frames)" % frames)
	print("DECISIONS STAGED %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
