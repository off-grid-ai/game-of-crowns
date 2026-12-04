extends SceneTree
## A guard (Mac 2026-12-04: "<null>" written in the chronicle of the realm): a scene's caption is the title of its card
## in the chronicle (news.gd _on_staged -> ui.offer_watch -> chronicle_panel.gd notice; news.gd _watch's thread), and
## str() of a JSON null is "<null>". The bridge sent a battle's loser as house: null when it could not name him
## (server.js unit_killed), and director.gd caption printed "<null> loses men near Crowbarrow". A scene whose house or
## label is unknown (null, or not sent) now reads as its kind's own caption ("Battle near Crowbarrow"); a known one is
## unchanged. Prints CHECK lines; exits 1 on a fail. The bridge's half (it never sends house: null): server.js.
##   godot --headless --path realm -s res://tools/null_caption_probe.gd


func _stub(src: String) -> Object:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	return s.new()


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	var store := _stub("extends Node\nfunc rec(k, d = null):\n\treturn [{\"id\": 7, \"name\": \"Crowbarrow\", \"x\": 3, \"y\": 4}] if k == \"cities\" else d\n")
	Engine.set_meta("awareness", store)
	var d: Node = load("res://scripts/director.gd").new()
	var terrain: Node = _stub("extends Node3D\nfunc world_pos(x, y):\n\treturn Vector3(x, 0, y)\n")
	var towns: Node = _stub("extends Node3D\nfunc nearest(at):\n\treturn {}\n")
	d.terrain = terrain
	d.towns = towns
	var cases := [
		["battle, house null (the bridge's entry)", {"kind": "battle", "x": 3, "y": 4, "city": 7, "house": null}, "Battle near Crowbarrow"],
		["battle, house not sent", {"kind": "battle", "x": 3, "y": 4, "city": 7}, "Battle near Crowbarrow"],
		["battle, house known", {"kind": "battle", "x": 3, "y": 4, "city": 7, "house": "House Sunspire"}, "House Sunspire loses men near Crowbarrow"],
		["rider, label null", {"kind": "rider", "x": 3, "y": 4, "city": 7, "label": null}, ""],
		["rider, label known", {"kind": "rider", "x": 3, "y": 4, "city": 7, "label": "The King's oath"}, "The King's oath"],
	]
	var fail := 0
	for c in cases:
		var said: String = d.caption(c[1])
		var ok: bool = not said.contains("<null>") and said.strip_edges() != "" and (String(c[2]) == "" or said == String(c[2]))
		print("CHECK caption %s: \"%s\": %s" % [c[0], said, "PASS" if ok else "FAIL"])
		if not ok:
			fail += 1
	d.free()
	terrain.free()
	towns.free()
	Engine.remove_meta("awareness")
	store.free()
	print("null_caption_probe: %s" % ("PASS" if fail == 0 else "FAIL (%d)" % fail))
	quit(1 if fail else 0)
