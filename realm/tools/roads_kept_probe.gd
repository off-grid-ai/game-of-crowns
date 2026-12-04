extends SceneTree
## Probe: a road's painting and a roadside site kept whole by the bake are read back at launch, nothing painted or
## raised, looking the same (Mac 2026-12-04: "bake all of it, nothing built at load"). On a small flat land of its own
## (a river across it, two towns' setts), headless:
##   1. three roads painted live (a King's road with its verges and waystones, over the river's ford and past both
##      towns' setts; a network edge; a farm track) and kept (roads.gd keep_painted, as tools/bake.gd does);
##   2. the same roads asked again on a new roads node: each must be read back (0 stretches painted), every decal one of
##      the file's (none painted again at the setts), the same decals, waystones, verges, beds and fords;
##   3. an inn, a hamlet and a bridge raised live and kept (roadside.gd keep_sites); raised again on a new roadside:
##      each read back (0 raised), the same nodes, record and small props.
## Prints CHECK lines and "ROADS KEPT PASS" or "ROADS KEPT FAIL n"; quits 0/1 (2 on the watchdog).
##   godot --headless --path realm -s res://tools/roads_kept_probe.gd
## Its kept files go to user://kept (painted/, roadside/), swept by kept.gd like any player's copy.

const Roads := preload("res://scripts/roads.gd")
const Roadside := preload("res://scripts/roadside.gd")
const Bulk := preload("res://scripts/bulk.gd")

var _fails := 0
var _land_key := "roads-kept-probe-%d" % Time.get_unix_time_from_system()  # a land of its own each run: never an older file


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 240.0)
	_run.call_deferred()


func _run() -> void:
	Roads.keeping = true
	Roadside.keeping = true
	# 1. painted live and kept
	var land_a := _land()
	var a := await _roads(land_a)
	_records_ok(a, "painted live")
	var before := _look(a, land_a)
	var live_a := Roads.painted_live
	_check("roads painted live the first time (%d stretches)" % live_a, live_a > 0)
	var kept := a.keep_painted() as int
	_check("roads kept: %d paintings" % kept, kept == 3)
	var sites_a := await _roadside(a, land_a)
	var site_look_a := _site_look(sites_a)
	var raised_a := Roadside.sites_raised
	_check("roadside raised live the first time (%d sites)" % raised_a, raised_a == 3)
	var kept_sites := sites_a.keep_sites() as int
	_check("roadside kept: %d sites" % kept_sites, kept_sites == 3)
	for n in [sites_a.main, a, land_a]:
		root.remove_child(n)
		n.free()
	await process_frame
	# 2. read back
	var land_b := _land()
	var b := await _roads(land_b)
	_records_ok(b, "read back")
	var after := _look(b, land_b)
	_check("no stretch painted at the second load (%d)" % (Roads.painted_live - live_a), Roads.painted_live == live_a)
	_check("every painting read back (%d of 3)" % Roads.painted_read, Roads.painted_read == 3)
	_check("every decal is the kept file's (none painted again at the setts)", int(after["strays"]) == 0)
	for k in ["decals", "stones", "verges", "beds", "fords", "snow"]:
		_check("%s the same (%d)" % [k, (before[k] as Array).size()], str(before[k]) == str(after[k]))
		if str(before[k]) != str(after[k]):
			print("  only before: %s\n  only after:  %s" % [str((before[k] as Array).filter(func(x) -> bool: return not (after[k] as Array).has(x))).left(900), str((after[k] as Array).filter(func(x) -> bool: return not (before[k] as Array).has(x))).left(900)])
	# 3. roadside read back
	var sites_b := await _roadside(b, land_b)
	var site_look_b := _site_look(sites_b)
	_check("no site raised at the second load (%d)" % (Roadside.sites_raised - raised_a), Roadside.sites_raised == raised_a)
	_check("every site read back (%d of 3)" % Roadside.sites_read, Roadside.sites_read == 3)
	for k in ["nodes", "records", "props", "particles", "groups"]:
		_check("sites' %s the same (%d)" % [k, (site_look_a[k] as Array).size()], str(site_look_a[k]) == str(site_look_b[k]))
		if str(site_look_a[k]) != str(site_look_b[k]):
			print("  before: %s\n  after:  %s" % [str(site_look_a[k]).left(600), str(site_look_b[k]).left(600)])
	print("ROADS KEPT PASS" if _fails == 0 else "ROADS KEPT FAIL %d" % _fails)
	quit(0 if _fails == 0 else 1)


## Every decal standing is held by the record of the stretch it paints (clear_in trims by them), none by another's.
func _records_ok(r: Node3D, tag: String) -> void:
	var bad := 0
	var n := 0
	var held := {}
	for st in r.get("_painted"):
		var mid: Vector3 = (st[0] as Vector3).lerp(st[1], 0.5)
		for d in st[5]:
			n += 1
			held[d] = true
			if is_instance_valid(d) and Vector2((d as Node3D).global_position.x - mid.x, (d as Node3D).global_position.z - mid.z).length() > 0.001:
				bad += 1
	var loose := 0
	for d in r.find_children("*", "Decal", true, false):
		if not held.has(d):
			loose += 1
	_check("%s: every decal held by its stretch's record (%d held, %d off their stretch, %d held by none)" % [tag, n, bad, loose], bad == 0 and loose == 0 and n > 0)


func _check(what: String, ok: bool) -> void:
	print("CHECK %s: %s" % [what, "PASS" if ok else "FAIL"])
	if not ok:
		_fails += 1


func _land() -> Node3D:
	var land := ProbeLand.new()
	land.key = _land_key
	root.add_child(land)
	return land


## The three roads asked as play asks them: the King's road (its node and record as kings_road makes them), a network
## edge and a farm track, the first town's setts laid before and the second's after (as towns pave while roads paint).
func _roads(land: Node3D) -> Node3D:
	var r: Node3D = Roads.new()
	r.terrain = land
	root.add_child(r)
	r.set("_kings_sig", "probe")  # the great roads asked (the lanes may be cut: there are no woods)
	r.clear_in(Vector2(6.0, 0.4), 1.2)
	var kings := Node3D.new()
	kings.name = "kings_1"
	r.add_child(kings)
	(r.get("_ways") as Dictionary)["kings:1"] = {"sig": "probe", "node": kings, "owner": "kings", "stones": []}
	var route := PackedVector3Array()
	for i in 25:
		route.append(Vector3(i * 0.8, 0.0, sin(i * 0.4) * 1.5))
	r._job("kings:1", kings, route, Roads.WIDTH * 2.2, "kings", func() -> Variant: return kings)
	var net := Node3D.new()
	r.add_child(net)
	r._job("net:3,3>4,4", net, PackedVector3Array([Vector3(3, 0, 3), Vector3(4, 0, 4)]), Roads.WIDTH, "roads", func() -> Variant: return net)
	var track := Node3D.new()
	r.add_child(track)
	r._job("", track, PackedVector3Array([Vector3(2, 0, -4), Vector3(5, 0, -2), Vector3(9, 0, -3)]), Roads.WIDTH * 0.45, "track:probe", func() -> Variant: return track)
	var t0 := Time.get_ticks_msec()
	var late := false
	while Time.get_ticks_msec() - t0 < 60000:
		await process_frame
		if not late and Time.get_ticks_msec() - t0 > 200:
			late = true
			r.clear_in(Vector2(14.0, -0.6), 0.9)  # a town paved while (or after) the roads were painted
		if late and r.laid():
			break
	_check("roads laid", r.laid())
	for i in 3:
		await process_frame  # the decals the setts trimmed gone
	return r


## What a load shows of the roads: every decal (where, how big, its paint), the waystones, the verges' bushes, the beds
## and the fords; and how many decals were not read from a file (painted again: strays).
func _look(r: Node3D, land: Node3D) -> Dictionary:
	var decals: Array = []
	var stones: Array = []
	var verges: Array = []
	var strays := 0
	for d in r.find_children("*", "Decal", true, false):
		var dec := d as Decal
		decals.append(str([dec.global_transform, dec.size, dec.modulate, dec.distance_fade_begin, dec.sorting_offset, dec.texture_albedo.get_size() if dec.texture_albedo else Vector2.ZERO]))
		if Roads.painted_read > 0 and not String(dec.name).begins_with("n"):
			strays += 1
	for m in r.find_children("*", "MeshInstance3D", true, false):
		stones.append(str((m as Node3D).global_transform))
	for p in r.find_children("Painted", "", true, false):
		for xf in p.get_meta("verges", []):
			verges.append(str(xf))
	var beds: Array = []
	for owner in r.get("_paths"):
		for st in r.get("_paths")[owner]:
			beds.append(str(st))
	var snow: Array = []
	for d in land._painted:
		if is_instance_valid(d):
			snow.append(str((d as Decal).global_transform))
	for x in [decals, stones, verges, beds, snow]:
		x.sort()
	return {"decals": decals, "stones": stones, "verges": verges, "beds": beds, "fords": land.fords.duplicate(), "snow": snow, "strays": strays}


## An inn, a hamlet and a bridge raised by a roadside over the roads `r` (its main a stand-in for main.gd's).
func _roadside(r: Node3D, land: Node3D) -> Node:
	var main := ProbeMain.new()
	main.terrain = land
	main.roads = r
	main.towns = ProbeTowns.new()
	main.add_child(main.towns)
	root.add_child(main)
	var rs: Node = Roadside.new(main)
	main.add_child(rs)
	rs.set_process(false)  # no watching, no life: the sites alone
	var holder := Node3D.new()
	holder.name = "Sites"
	rs.add_child(holder)
	rs.set("_root", holder)
	var sites := [
		{"kind": "inn", "road": Vector2(4, 1), "at": Vector2(4, 2.2), "dir": Vector2(1, 0), "side": Vector2(0, 1), "seed": 11},
		{"kind": "hamlet", "road": Vector2(12, 1), "at": Vector2(12, 4.5), "dir": Vector2(1, 0), "side": Vector2(0, 1), "seed": 22},
		{"kind": "bridge", "road": Vector2(10.15, 0.5), "at": Vector2(10.15, 0.5), "dir": Vector2(1, 0), "side": Vector2(0, 1), "seed": 33, "width": 0.3},
	]
	for s in sites:
		await rs._raise(s)
		(rs.get("_sites") as Array).append(s)
	return rs


## What a load shows of the sites: every node under them (its kind, where, which mesh), each site's record, the small
## props drawn in bulk, the particles lit and the groups they are in.
func _site_look(rs: Node) -> Dictionary:
	var nodes: Array = []
	var particles: Array = []
	var groups: Array = []
	var holder: Node3D = rs.get("_root")
	for n in holder.find_children("*", "", true, false):
		if n is GPUParticles3D or n is CPUParticles3D:
			particles.append(str([(n as Node3D).global_position.snappedf(0.0001)]))
			continue
		var mesh := ""
		if n is MeshInstance3D and (n as MeshInstance3D).mesh:
			mesh = (n as MeshInstance3D).mesh.resource_path
		elif n is MultiMeshInstance3D and (n as MultiMeshInstance3D).multimesh:
			mesh = "%d copies" % (n as MultiMeshInstance3D).multimesh.instance_count
		var at: Variant = (n as Node3D).global_transform if n is Node3D else null
		nodes.append(str([n.get_class(), at, mesh, (n as Label3D).text if n is Label3D else ""]))
		for g in n.get_groups():
			if not String(g).begins_with("_"):
				groups.append("%s %s" % [n.get_class(), g])
	var records: Array = []
	for s in rs.get("_sites"):
		var rec := {}
		for k in s:
			if not String(k) in ["node", "_k", "life", "holder"]:
				rec[k] = s[k]
		records.append(str(rec))
	var props: Array = []
	for e in rs.get("_done") if not (rs.get("_done") as Array).is_empty() else []:
		props.append_array((e[3] as Dictionary).get("bulk", []).map(func(b) -> String: return str(b)))
	if props.is_empty():  # read back: what each kept site did, as handed to the drawer
		for n in holder.get_children():
			props.append_array((n.get_meta("did", {}) as Dictionary).get("bulk", []).map(func(b) -> String: return str(b)))
	for x in [nodes, particles, groups, props]:
		x.sort()
	return {"nodes": nodes, "records": records, "props": props, "particles": particles, "groups": groups}


## A small flat land: a river across it at x 10-10.3 (a ford on the roads, a bridge's water), painting as terrain.gd does.
class ProbeLand extends Node3D:
	const TILE := 1.0
	var key := ""
	var forest: Node = null
	var land3d: Node = null
	var season := "summer"
	var built := true
	var paths := Bows.new()
	var fords: Array = []
	var _painted: Array = []
	var _tex := {}

	func land_key() -> String:
		return key

	func world_pos(x: float, y: float) -> Vector3:
		return Vector3(x, 0.0, y)

	func is_land(x: float, _z: float) -> bool:
		return not in_river(x, _z)

	func in_river(x: float, _z: float) -> bool:
		return x > 10.0 and x < 10.3

	func height_at(x: float, z: float) -> float:
		return 0.05 * sin(x * 0.7) * cos(z * 0.5)

	func tile_at(_x: int, _y: int) -> String:
		return "grassland"

	func ford(a: Vector3, b: Vector3, half: float) -> void:
		fords.append(str([a, b, half]))

	func tiled(path: String, fx: float, fy: float, edge := "") -> Texture2D:
		var k := "%s:%.2f:%.2f:%s" % [path, fx, fy, edge]
		if not _tex.has(k):
			var img := Image.create(maxi(1, ceili(fx)) * 4, maxi(1, ceili(fy)) * 4, false, Image.FORMAT_RGBA8)
			img.fill(Color(0.5, 0.4, 0.3))
			_tex[k] = ImageTexture.create_from_image(img)
		return _tex[k]

	func paint(parent: Node3D, tex: Texture2D, at: Vector3, size: Vector2, yaw := 0.0, tint := Color.WHITE, depth := 1.5, fade := 40.0) -> Decal:
		var d := Decal.new()
		d.distance_fade_enabled = true
		d.distance_fade_begin = fade
		d.distance_fade_length = fade * 0.75
		d.texture_albedo = tex
		d.modulate = tint
		d.size = Vector3(size.x, depth, size.y)
		d.position = at
		d.rotation.y = yaw
		parent.add_child(d)
		_painted.append(d)
		return d


class Bows extends RefCounted:
	func road_bow(a: Vector3, b: Vector3) -> Vector3:
		return a.lerp(b, 0.5) + Vector3(0.05, 0.0, 0.0)


class ProbeTowns extends Node3D:
	var towns := {}

	func building() -> bool:
		return false


class ProbeMain extends Node:
	var terrain: Node3D
	var towns: Node3D
	var roads: Node3D
	var countryside: Node3D = null
	var scenes: Node = null
