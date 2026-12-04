extends SceneTree
## Headless check that a town's pieces take their holder's colours with the town found once a take, never by mapping
## every town's root for each piece (Mac 2026-12-04: work only on what changed; the frame report had towns.season and
## life.team_colour do that over the whole town or Life). The real team_colour.gd; 60 stand-in towns of 120 roofed
## pieces each, a Life under one. Asserts:
##   - a whole town taken: the town found with one look, and every one of its roofs joined to it;
##   - its Life taken (town_life.gd hands over the Life alone): its pieces joined to that town, a few looks;
##   - the realm taken from above the towns: each piece joined to its own town.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/team_take_probe.gd

const TeamColour := preload("res://scripts/team_colour.gd")
const TOWNS := 60
const PIECES := 120

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _roofed(parent: Node, mesh: Mesh) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	parent.add_child(mi)


func _members_of(tc: Node, town: int) -> int:
	var n := 0
	for k in tc._members:
		n += 1 if int(tc._members[k][1]) == town else 0
	return n


func _run() -> void:
	var s := GDScript.new()
	s.source_code = "extends Node3D\nvar towns := {}\n"
	s.reload()
	var towns := Node3D.new()
	towns.set_script(s)
	var main := Node3D.new()
	main.set_meta("probe", true)
	var ms := GDScript.new()
	ms.source_code = "extends Node3D\nvar towns\nvar awareness\nvar _houses := {}\n"
	ms.reload()
	main.set_script(ms)
	main.towns = towns
	main.add_child(towns)
	var roof := StandardMaterial3D.new()
	roof.resource_name = "MI_RoundTiles_probe"
	var roots: Array = []
	for t in TOWNS:
		var mesh := ArrayMesh.new()  # a mesh of the town's own: each town's pieces are taken afresh
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
		mesh.surface_set_material(0, roof)
		var r := Node3D.new()
		r.set_meta("city", t)
		towns.add_child(r)
		towns.towns[t] = {"node": r}
		var block := Node3D.new()
		r.add_child(block)
		for i in PIECES:
			_roofed(block, mesh)
		roots.append([r, mesh])
	var tc: Node = TeamColour.new()
	tc.main = main
	# A whole town taken (towns.gd as it stands: towns.season).
	tc.town_lookups = 0
	tc._take_all(roots[7][0])
	_check(tc.town_lookups == 1, "a town taken: found with one look (%d)" % tc.town_lookups)
	_check(_members_of(tc, 7) == PIECES, "every roof of it joined to town 7 (%d of %d)" % [_members_of(tc, 7), PIECES])
	# Its Life (town_life.gd: the Life alone).
	var life := Node3D.new()
	life.name = "Life"
	roots[7][0].add_child(life)
	for i in 10:
		_roofed(life, roots[7][1])
	tc.town_lookups = 0
	tc._take_all(life)
	_check(tc.town_lookups <= 2 and _members_of(tc, 7) == PIECES + 10, "its Life taken: %d looks, its 10 pieces joined to town 7" % tc.town_lookups)
	# The realm from above (team_colour's own first take).
	tc._members.clear()
	tc._take_all(main)
	_check(_members_of(tc, 3) == PIECES and _members_of(tc, 59) == PIECES, "the realm taken from above: each piece joined to its own town")
	tc.free()
	main.free()
	print("TEAM TAKE %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
