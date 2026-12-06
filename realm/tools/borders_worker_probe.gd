extends SceneTree
## Headless proof for STUDIO_BAR.md S2 (political_overlay.gd set_realm): the realm map's images are painted on a
## Jobs worker, never on the main thread, and are byte for byte the ones the main-thread paint made (GAME_PRACTICES
## G4, G16): a full paint, a tile changing hands, and a new war (the borders repainted), from the saved realm in
## tools/fixtures, with a vassal's holding. The reference is set_realm as it stood before S2, read from REF (a copy of
## political_overlay.gd at f70d944a; borders_worker_probe.sh writes it).
##   GOC_REF_OVERLAY=<old political_overlay.gd> godot --headless --path realm -s tools/borders_worker_probe.gd
##   -> "BORDERS-WORKER fails=0"
const PO := preload("res://scripts/political_overlay.gd")
var fails := 0

const STUB_LAND := """extends RefCounted
var land := true
var shown := 0
func set_politics(_a = null, _b = null, _c = null, _d = null, _e = null, _f = null, _g = null, _h = null) -> void:
	pass
func set_realm(_r, _p, _w, _f) -> void:
	shown += 1
"""
const STUB_TERRAIN := """extends Node3D
var height := 0
var width := 0
var _land_mat := ShaderMaterial.new()
var land3d: RefCounted
"""


func _init() -> void:
	_run.call_deferred()


func _check(what: String, ok: bool) -> void:
	print("BORDERS-WORKER %s %s" % [what, "ok" if ok else "FAIL"])
	fails += 0 if ok else 1


func _script(src: String) -> GDScript:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	return s


func _terrain(owners: Array) -> Node3D:
	var t: Node3D = _script(STUB_TERRAIN).new()
	t.height = owners.size()
	var w := 0
	for r in owners:
		w = maxi(w, String(r).split(",").size())
	t.width = w
	t.land3d = _script(STUB_LAND).new()
	root.add_child(t)
	return t


func _same(a: Object, b: Object, what: String) -> void:
	var ok: bool = a._realm_img.get_data() == b._realm_img.get_data() and a._war_img.get_data() == b._war_img.get_data()
	ok = ok and a._realm_ids == b._realm_ids and a._borders.keys() == b._borders.keys() and a._realm_rows == b._realm_rows
	_check("%s: same realm and war images, ids, border tiles (%d)" % [what, a._borders.size()], ok)


func _run() -> void:
	var ref_path := OS.get_environment("GOC_REF_OVERLAY")
	var f := FileAccess.open(ref_path, FileAccess.READ)
	if f == null:
		print("BORDERS-WORKER no reference at GOC_REF_OVERLAY=%s" % ref_path)
		quit(1)
		return
	var Old := _script(f.get_as_text())
	var world: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tools/fixtures/town_build_world.json"))
	var owners: Array = world.get("owners", [])
	var players: Array = world.get("players", [])
	var intrigue: Array = world.get("intrigue", [])
	var cities: Array = world.get("cities", [])
	# A vassal holding the first town of the first house that has two (the held-tile pass).
	var vassals: Array = []
	var seen := {}
	for c: Dictionary in cities:
		var o := int(c.get("owner", -1))
		if seen.has(o):
			vassals.append({"id": "v1", "town": int(c.get("id", -1)), "owner": o})
			break
		seen[o] = true
	var old: Object = Old.new(_terrain(owners))
	var new: Object = PO.new(_terrain(owners))
	var main_before: int = PO.painted_main
	# 1. The first paint: the whole map.
	old.set_realm(owners, players, intrigue, vassals, cities)
	await new.set_realm(owners, players, intrigue, vassals, cities)
	_same(old, new, "full")
	# 2. A tile changes hands (only it and its neighbours repainted).
	var y := owners.size() / 2
	var row := String(owners[y]).split(",")
	for i in row.size():
		if row[i] != "-" and row[i] != "":
			row[i] = str((int(row[i]) + 1) % maxi(players.size(), 2))
			break
	var moved := owners.duplicate()
	moved[y] = ",".join(row)
	old.set_realm(moved, players, intrigue, vassals, cities)
	await new.set_realm(moved, players, intrigue, vassals, cities)
	_same(old, new, "a tile changes hands")
	# 3. A new war between the first two houses (every border tile repainted).
	var warring := players.duplicate(true)
	var foe := String(((warring[1] as Dictionary).get("house", {}) as Dictionary).get("name", "")).trim_prefix("House ")
	(warring[0] as Dictionary)["wars"] = ((warring[0] as Dictionary).get("wars", []) as Array) + [foe]
	old.set_realm(moved, warring, intrigue, vassals, cities)
	await new.set_realm(moved, warring, intrigue, vassals, cities)
	_same(old, new, "a new war")
	# 4. Asked again while a paint is out: the latest reading is the one that stands.
	new.set_realm(owners, players, intrigue, vassals, cities)
	await new.set_realm(moved, warring, intrigue, vassals, cities)  # lands while the first is out: kept, painted after
	while new._painting:
		await process_frame
	old.set_realm(owners, players, intrigue, vassals, cities)
	old.set_realm(moved, warring, intrigue, vassals, cities)
	_same(old, new, "asked twice, the latest stands")
	_check("painted on a worker %d, on the main thread %d" % [PO.painted, PO.painted_main - main_before], PO.painted >= 4 and PO.painted_main == main_before)
	print("BORDERS-WORKER fails=%d" % fails)
	quit(1 if fails > 0 else 0)
