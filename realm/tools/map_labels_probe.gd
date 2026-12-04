extends SceneTree
## Headless check that the town names are laid out only when something they are laid out by changed, and only for the
## towns under the frame (Mac 2026-12-04: work only on what changed, only within the view; the frame report had every
## caption projected and every town walked each frame). The real map_labels.gd; a camera over a 1600 x 1600 realm of
## 400 towns, a stand-in store. Asserts:
##   - the first frame lays the names out once, looking at the towns under the frame only (not all 400);
##   - with nothing changing, N frames lay nothing out;
##   - one town's record changed: one layout, and only that town's words rewritten;
##   - the camera moved: one layout.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/map_labels_probe.gd

const ML := preload("res://scripts/map_labels.gd")
const N := 90
const SIDE := 20  # towns a side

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


func _frames(ml: Node, n: int) -> void:
	for i in n:
		await process_frame
		ml._process_timed(0.016)


func _run() -> void:
	root.size = Vector2i(1600, 900)  # headless opens a 100 x 100 window
	var st := _node("Node", "signal synced\nsignal cleared\nsignal record_changed(kind: String, id: int, now: Dictionary, was: Dictionary)\nvar dirty := {}\nfunc rec(k, d = null):\n\treturn d\n")
	root.add_child(st)
	Engine.set_meta("awareness", st)
	var towns := _node("Node3D", "var towns := {}\n")
	root.add_child(towns)
	for i in SIDE * SIDE:
		var n := Node3D.new()
		towns.add_child(n)
		n.global_position = Vector3((i % SIDE) * 80.0 + 20.0, 0.0, (i / SIDE) * 80.0 + 20.0)
		towns.towns[i] = {"node": n, "data": {"id": i, "name": "Town %d" % i, "owner": i % 5, "capital": i % 17 == 0, "size": 3 + i % 6}}
	var rig := _node("Node3D", "var distance := 40.0\n")
	root.add_child(rig)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.look_at_from_position(Vector3(800, 30, 830), Vector3(800, 0, 800))
	var ml: Node = ML.new()
	ml.towns = towns
	ml.rig = rig
	ml.ui = CanvasLayer.new()  # an interface that covers nothing
	root.add_child(ml)
	ml.set_process(false)  # the probe steps it itself
	await _frames(ml, 1)
	_check(ml.layouts == 1, "the first frame lays the names out once (%d)" % ml.layouts)
	_check(ml.laid_out > 0 and ml.laid_out < SIDE * SIDE / 4, "it looks at the towns under the frame only: %d of %d" % [ml.laid_out, SIDE * SIDE])
	var shown := 0
	for id in ml._tags:
		shown += 1 if ml._tags[id]["box"].visible else 0
	_check(shown > 0, "some names stand (%d)" % shown)
	ml.layouts = 0
	ml.laid_out = 0
	ml.refreshed = 0
	await _frames(ml, N)
	_check(ml.layouts == 0 and ml.laid_out == 0, "nothing changing: %d frames lay nothing out (%d layouts, %d towns)" % [N, ml.layouts, ml.laid_out])
	# One town in view renamed.
	var id: int = ml._shown.keys()[0]
	var was: Dictionary = towns.towns[id]["data"].duplicate()
	towns.towns[id]["data"]["name"] = "Newmarket"
	st.record_changed.emit("cities", id, towns.towns[id]["data"], was)
	await _frames(ml, 5)
	_check(ml.layouts == 1, "one town's record changed: one layout (%d)" % ml.layouts)
	_check(ml.refreshed == 1 and ml._tags[id]["name"].text == "Newmarket", "only its words rewritten (%d)" % ml.refreshed)
	ml.layouts = 0
	cam.look_at_from_position(Vector3(300, 30, 330), Vector3(300, 0, 300))
	await _frames(ml, 5)
	_check(ml.layouts == 1, "the camera moved: one layout (%d)" % ml.layouts)
	Engine.remove_meta("awareness")
	print("MAP LABELS %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
