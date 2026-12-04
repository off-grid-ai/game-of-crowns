extends SceneTree
## Headless check that the panels draw only on their own records (Mac 2026-12-04: work only on what changed; the frame
## report had ui.set_world run whole on any dirty key). The real ui.gd, a stand-in store with the store's signals.
## Asserts:
##   - the first set_world draws every panel;
##   - with nothing changing, N set_world calls draw nothing;
##   - a sync that changed "peace" draws only the panels that read it (omens, the top bar);
##   - a sync that changed "vassals" draws only the houses table;
##   - changes from two syncs before one set_world are both drawn; a new chronicle (cleared) draws everything.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/ui_panels_probe.gd

const UI := preload("res://scripts/ui.gd")
const N := 120

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _store() -> Node:
	var s := GDScript.new()
	s.source_code = "extends Node\nsignal synced\nsignal cleared\nvar dirty := {}\n"
	s.reload()
	var n := Node.new()
	n.set_script(s)
	return n


func _sync(st: Node, keys: Array) -> void:
	var d := {}
	for k in keys:
		d[k] = true
	st.dirty = d
	st.synced.emit()


func _run() -> void:
	var ui: Node = UI.new()
	var st := _store()
	ui._watch_store(st)
	var first: PackedStringArray = ui.panels_due()
	_check(first.size() == UI.PANEL_READS.size(), "the first look draws every panel (%d)" % first.size())
	var drawn := 0
	for i in N:
		drawn += ui.panels_due().size()
	_check(drawn == 0, "nothing changing: %d looks draw nothing (drew %d)" % [N, drawn])
	_sync(st, ["peace"])
	var d: PackedStringArray = ui.panels_due()
	_check(Array(d) == ["omens", "top_bar"], "peace changed: only omens and the top bar (%s)" % ", ".join(d))
	_sync(st, ["vassals"])
	d = ui.panels_due()
	_check(Array(d) == ["houses"], "vassals changed: only the houses table (%s)" % ", ".join(d))
	_sync(st, ["goal"])
	_sync(st, ["fallen"])
	d = ui.panels_due()
	_check(Array(d) == ["standing", "rank"], "two syncs before one look: both drawn (%s)" % ", ".join(d))
	_sync(st, ["units", "roads"])
	_check(ui.panels_due().is_empty(), "a sync of records no panel reads draws nothing")
	st.cleared.emit()
	_check(ui.panels_due().size() == UI.PANEL_READS.size(), "a new chronicle draws every panel")
	ui.free()
	st.free()
	print("UI PANELS %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
