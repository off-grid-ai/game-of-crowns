extends SceneTree
## Guards "a town's edits belong to its chronicle" (2026-12-04: a new chronicle's Kingsmere loaded at edition 8, a copy a
## probe with no reign had laid and edited in the player's folder, so its baked Life never matched). With a town kept
## by the bake, an older reign's edited copy and a no-chronicle copy in the player's folder: a new chronicle reads the
## bake's; the old reign still reads its own; nothing outside the bake keeps a town without a chronicle (keeps).
## Writes its own throwaway files (a land no map has) and removes them. Headless:
##   godot --headless --path realm -s res://tools/town_chronicle_probe.gd

const TownStore := preload("res://scripts/town_store.gd")
const Kept := preload("res://scripts/kept.gd")


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 60.0)
	var tiles := [["Probe", "Land", str(Time.get_unix_time_from_system())]]  # a land of its own: no real file is touched
	var at := Vector2i(26, 46)
	var fails: Array = []
	Kept.baking = true
	var baked := TownStore.path_of(at, tiles, "")
	Kept.baking = false
	var old_reign := TownStore.path_of(at, tiles, "old-reign-probe")
	var no_reign := Kept.path("towns", TownStore._name(at, tiles, ""), "scn")  # the player's no-chronicle copy, before the bake's exists
	var made: Array = []
	for p: String in [no_reign, baked, old_reign]:
		DirAccess.make_dir_recursive_absolute(p.get_base_dir())
		var f := FileAccess.open(p, FileAccess.WRITE)
		if f == null:
			fails.append("could not write %s" % p)
			continue
		f.store_string("probe")
		f.close()
		made.append(p)
	if not no_reign.begins_with(Kept.USER) or not baked.begins_with(Kept.BAKED):
		fails.append("paths: no-chronicle %s, baked %s" % [no_reign, baked])
	var fresh := TownStore.source(at, tiles, "new-reign-probe")
	if fresh != baked:
		fails.append("a new chronicle reads %s, not the bake's %s" % [fresh, baked])
	var old := TownStore.source(at, tiles, "old-reign-probe")
	if old != old_reign:
		fails.append("the old reign reads %s, not its own %s" % [old, old_reign])
	DirAccess.remove_absolute(baked)
	var bare := TownStore.source(at, tiles, "new-reign-probe")
	if bare != "":
		fails.append("with no bake a new chronicle reads %s (a copy of no chronicle), not a fresh layout" % bare)
	if TownStore.keeps(""):
		fails.append("a town with no chronicle is kept in play")
	if not TownStore.keeps("new-reign-probe"):
		fails.append("a chronicle's town is not kept")
	for p: String in made:
		DirAccess.remove_absolute(p)
	for f in fails:
		print("TOWN CHRONICLE FAIL %s" % f)
	print("TOWN CHRONICLE %s" % ("PASS" if fails.is_empty() else "FAIL %d" % fails.size()))
	quit(0 if fails.is_empty() else 1)
