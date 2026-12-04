extends "res://tools/load_builds_probe.gd"
## Gate: a new chronicle's grass and town Lives are read from the bake, and what is read is what would have been made
## (Mac 2026-12-04: "bake all of it, nothing built at load"). The load_builds_probe.gd run (a new chronicle begun from the
## title on a private bridge, loaded until the opening view stands), then:
##   grass: no place grown at load (perf_tools.gd built "grass", "grass.bare_ground"); every place read back from its
##     kept file (countryside.gd grass_places), and each kept file's tufts the same, float for float, as growing that
##     place again here gives (countryside.gd _grow over _bare_ground);
##   Lives: none staged at load (built "life"); every staged town's Life read back (town_life.gd kept_from).
## On a private bridge, as load_builds_probe.sh starts one (PORT=8862 FC_PORT=5612 GOC_HOME=<fresh dir> node server.js):
##   godot --headless --render-thread safe --path realm -s res://tools/kept_load_probe.gd -- --bridge=http://127.0.0.1:8862
## Prints "KEPT LOAD ..." lines, then load_builds_probe's verdict with its own fails added; quits 0/1 (2 on the watchdog).

const KeptFiles := preload("res://scripts/kept.gd")


func _end(fails: Array) -> void:
	var mine := fails.filter(func(f: String) -> bool: return f.begins_with("grass") or f.begins_with("tuft_mesh") or f.begins_with("life "))
	var cs: Node = _main.get("countryside") if _main else null
	if cs == null:
		mine.append("no countryside")
	else:
		var places: Dictionary = cs.get("grass_places")
		var read := 0
		var same := 0
		var differ: Array = []
		for key in places:
			var place: Array = places[key]
			if bool(place[6]) and KeptFiles.path("grass", String(place[5]), "bin").begins_with(KeptFiles.BAKED):
				read += 1  # read back from the bake, not from a file this machine kept
			if String(place[5]) == "":
				differ.append("%s: no kept key" % key)
				continue
			var path := KeptFiles.path("grass", String(place[5]), "bin")
			var kept: Variant = cs._kept_grass(path)
			if kept == null:
				differ.append("%s: nothing kept at %s" % [key, path])
				continue
			if place[3] == null and not is_instance_valid(place[2]):
				continue  # its town rebuilt since
			var grown: Array = cs._grow(String(place[4]), place[0], float(place[1]), cs._bare_ground(place[0], float(place[1]), place[2], place[3]))
			if grown == kept:
				same += 1
			else:
				differ.append("%s: kept %s tufts, grown %s" % [key, str((kept as Array).map(func(b): return b.size() / 12)), str(grown.map(func(b): return b.size() / 12))])
		print("KEPT LOAD grass: %d places, %d read back, %d kept the same as grown again" % [places.size(), read, same])
		for d in differ.slice(0, 10):
			print("KEPT LOAD grass differs %s" % d)
		if places.is_empty():
			mine.append("grass: no places")
		if read != places.size():
			mine.append("grass: %d of %d places read back" % [read, places.size()])
		if not differ.is_empty():
			mine.append("grass: %d places' kept tufts differ from grown" % differ.size())
	var towns: Node = _main.get("towns") if _main else null
	var staged := 0
	var kept_lives := 0
	if towns:
		for id in towns.towns:
			var node: Variant = towns.towns[id]["node"]
			var life: Node = (node as Node3D).get_node_or_null("Life") if is_instance_valid(node) else null
			if life == null:
				continue
			staged += 1
			if String(life.get_meta("kept_from", "")).begins_with(KeptFiles.BAKED):  # the bake's, not one this machine kept
				kept_lives += 1
			else:
				print("KEPT LOAD life cast, not read: %s" % String((node as Node3D).get_meta("title", "")))
	print("KEPT LOAD lives: %d staged, %d read back" % [staged, kept_lives])
	if kept_lives != staged:
		mine.append("lives: %d of %d staged read back" % [kept_lives, staged])
	super(mine)
