extends SceneTree
## Headless check of the store's changed-records list (awareness.gd dirty, record_changed), which the views redraw by
## (Mac 2026-12-04: work only on what changed; ui.gd's panels, decisions_world.gd and map_labels.gd read it). The real
## awareness.gd, fed /worlds through its one way in (dispatch SYNC). Asserts:
##   - the first /world marks every key it has changed;
##   - the same /world again marks nothing and reports no record;
##   - one town's size changed: "cities" and "cities.place" marked, one record_changed for that town alone;
##   - one town's food changed: "cities" marked, not "cities.place"; the peace changed: "peace" alone;
##   - a prep made off the main thread (prepare, as bridge.gd's worker does) against the live store is taken as is.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/store_changes_probe.gd

const Awareness := preload("res://scripts/awareness.gd")

var fails: Array[String] = []
var heard: Array = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _world(size7 := 3, food7 := 5, peace := 0.8) -> Dictionary:
	var cities: Array = []
	for i in 12:
		cities.append({"id": i, "x": i * 3, "y": 4, "owner": i % 3, "capital": i < 3, "title": "Town %d" % i,
			"size": size7 if i == 7 else 3, "food": food7 if i == 7 else 5})
	return {"turn": 4, "cities": cities, "players": [{"id": 0, "favour": 60}, {"id": 1, "favour": 40}, {"id": 2, "favour": 20}],
		"peace": peace, "date": {"text": "Spring, year 4"}}


func _sync(st: Node, w: Dictionary, prep := {}) -> Dictionary:
	heard.clear()
	st.dispatch(Awareness.SYNC, {"world": w, "prep": prep})
	return st.dirty


func _run() -> void:
	var st: Node = Awareness.new()
	st.record_changed.connect(func(kind, id, _now, _was): heard.append([kind, id]))
	var d := _sync(st, _world())
	_check(d.has("cities") and d.has("cities.place") and d.has("peace") and d.has("players"), "the first /world marks its keys (%s)" % str(d.keys()))
	d = _sync(st, _world())
	_check(d.is_empty() and heard.is_empty(), "the same /world again: nothing marked (%s), no record (%d)" % [str(d.keys()), heard.size()])
	d = _sync(st, _world(4))
	_check(d.has("cities") and d.has("cities.place") and heard == [["cities", 7]], "town 7 grew: cities and its place marked, one record (%s, %s)" % [str(d.keys()), str(heard)])
	d = _sync(st, _world(4, 9))
	_check(d.has("cities") and not d.has("cities.place") and heard == [["cities", 7]], "town 7's food: cities marked, not its place (%s)" % str(d.keys()))
	d = _sync(st, _world(4, 9, 0.5))
	_check(d.keys() == ["peace"] and heard.is_empty(), "the peace moved: peace alone (%s)" % str(d.keys()))
	# A worker's prep against the live store (bridge.gd: snapshot, prepare, its gen).
	var snap: Array = st.snapshot()
	var p := Awareness.prepare(_world(5, 9, 0.5), snap[1], snap[2])
	p["gen"] = snap[0]
	d = _sync(st, _world(5, 9, 0.5), p)
	_check(d.has("cities.place") and heard == [["cities", 7]], "a worker's prep is taken (%s, %s)" % [str(d.keys()), str(heard)])
	st.free()
	print("STORE CHANGES %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
