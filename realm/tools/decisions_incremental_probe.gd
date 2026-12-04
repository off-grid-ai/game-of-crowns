extends SceneTree
## Headless check that the decisions in the world read only the towns whose readings changed (Mac 2026-12-04: work
## only on what changed; the frame report had every city's scope read on any sync). The real decisions_world.gd; a
## stand-in store (the store's signals, rec, town scopes) and a stand-in main. Asserts:
##   - the first look reads every town once;
##   - with nothing changing, N looks (and N syncs that changed nothing it reads) read no town;
##   - one town's record changed: only that town is read, and only its mark is queued;
##   - a holder's favour moved: only that holder's towns are read;
##   - a levy at one town: only it is read; a new chronicle reads every town again.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/decisions_incremental_probe.gd

const DW := preload("res://scripts/decisions_world.gd")
const Awareness := preload("res://scripts/awareness.gd")
const N := 60
const TOWNS := 40

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _node(src: String) -> Node:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	var n := Node.new()
	n.set_script(s)
	return n


func _run() -> void:
	Awareness.bands = {"cooling": 25, "steady": 35}
	var st := _node("""extends Node
signal synced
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
	var towns := _node("extends Node\nvar towns := {}\n")
	var main := _node("extends Node\nvar awareness\nvar towns\nvar terrain\nvar scenes\nvar _houses := {}\nvar _shot := {}\n")
	main.awareness = st
	main.towns = towns
	main.terrain = Node.new()
	main.scenes = Node.new()
	var cities: Array = []
	for i in TOWNS:
		cities.append({"id": i, "owner": i % 4, "capital": i < 4})
		towns.towns[i] = {"data": cities[i]}  # raised, but with no node: a wanted mark stays queued, never built
		st.town(i).set_var(&"favour", 80.0)
	st.records = {"cities": cities, "players": [{"id": 0, "favour": 80}, {"id": 1, "favour": 80}, {"id": 2, "favour": 80}, {"id": 3, "favour": 80}], "scenes": [], "turn": 5}
	for h in 4:
		main._houses[h] = {"name": "House %d" % h}
	var dw: Node = DW.new()
	dw.main = main
	dw._process_timed(5.0)
	_check(dw.reads == TOWNS, "the first look reads every town (%d of %d)" % [dw.reads, TOWNS])
	dw.reads = 0
	for i in N:
		dw._process_timed(5.0)
		st.dirty = {"units": true, "date": true}
		st.synced.emit()
	_check(dw.reads == 0, "nothing changing: %d looks and syncs read no town (read %d)" % [N, dw.reads])
	# One town's record: a feast at town 7.
	st.town(7).set_var(&"mood", "feast")
	var was: Dictionary = cities[7].duplicate()
	cities[7]["mood"] = "feast"
	st.record_changed.emit("cities", 7, cities[7], was)
	st.dirty = {"cities": true}
	st.synced.emit()
	dw._process_timed(5.0)
	_check(dw.reads == 1, "town 7's record changed: one town read (%d)" % dw.reads)
	_check(dw._raise_q.keys() == ["7:feast"], "only its feast is queued (%s)" % str(dw._raise_q.keys()))
	dw.reads = 0
	# House 2's favour falls: its towns only (TOWNS / 4).
	st.records["players"][2] = {"id": 2, "favour": 10}
	st.dirty = {"players": true}
	st.synced.emit()
	dw._process_timed(5.0)
	_check(dw.reads == TOWNS / 4, "house 2's favour moved: its %d towns read (%d)" % [TOWNS / 4, dw.reads])
	dw.reads = 0
	# A levy at town 13.
	st.records["scenes"] = [{"kind": "muster", "city": 13, "turn": 5}]
	st.town(13).set_var(&"levy", true)
	st.dirty = {"scenes": true}
	st.synced.emit()
	dw._process_timed(5.0)
	_check(dw.reads == 1 and dw._raise_q.has("13:levy"), "a levy at town 13: it alone read, its levy queued (%d)" % dw.reads)
	dw.reads = 0
	st.cleared.emit()
	dw._process_timed(5.0)
	_check(dw.reads == TOWNS, "a new chronicle reads every town (%d)" % dw.reads)
	dw.free()
	for n in [main.terrain, main.scenes, towns, main, st]:
		n.free()
	print("DECISIONS INCREMENTAL %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
