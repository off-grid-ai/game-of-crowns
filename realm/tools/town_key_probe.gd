extends SceneTree
## Guards "every new reign raises all 33 towns live" (2026-12-03: the bake kept towns as 180_..., 189_..., a new
## reign's Kingsmere was city 354, so no baked town, its dressing or its people ever matched and every reign built them
## all on the player's machine, with the navigation rebaking round each). A town's kept files are keyed by its tile:
## the same town under two Freeciv ids gets one file, and the id is in no name. With the bake made (tools/bake.gd), a
## new reign's town reads the baked file. Headless.
##   godot --headless --path realm -s res://tools/town_key_probe.gd

func _init() -> void:
	var TownStore := preload("res://scripts/town_store.gd")
	var PeopleStore := preload("res://scripts/people_store.gd")
	var tiles := [["Grassland", "Hills"], ["Ocean", "Plains"]]
	var bake := {"id": 180, "x": 41, "y": 27}
	var reign := {"id": 354, "x": 41, "y": 27}
	var a := TownStore.path_of(TownStore.at_of(bake), tiles, "")
	var b := TownStore.path_of(TownStore.at_of(reign), tiles, "")
	var la := PeopleStore.key(TownStore.at_of(bake), ["facts"])
	var lb := PeopleStore.key(TownStore.at_of(reign), ["facts"])
	var ok := a == b and la == lb and not a.get_file().begins_with("354_") and not a.get_file().begins_with("180_")
	print("TOWN_KEY %s: bake %s, reign %s; lives %s / %s" % ["PASS" if ok else "FAIL", a.get_file(), b.get_file(), la, lb])
	quit(0 if ok else 1)
