extends SceneTree
## Headless check of a roadside site raised off the tree and added whole (spikes-towns.md "Left open", G16): a site
## raised in play (a road laid in the reign) is built under a node outside the tree, a piece at a time on the frame's
## budget as before, and joins the sites in one frame with all its pieces, its small props drawn in bulk with it.
## Every site roadside_plan.gd lays over tools/roadside_probe.gd's made-up realm (hamlets, inns, bridges, fords, tolls,
## shrines...) raised by roadside.gd _raise as in play, on a flat stand-in land (no terrain build: the full realm's
## headless build crashes on main, a worker touching the tree), with a small pot so each site takes many frames:
##   - per site, the frames its nodes entered the tree on and the frames its bulk props were added on (printed: main
##     shows a hamlet's cottages, fields and props arriving over many frames; this branch one frame each);
##   - what stands is the same: each site's record and its nodes (class, place, shown, mesh), and its bulk props, as
##     signatures printed the same on main and on this branch.
## Exit 1 on a failure.  godot --headless --path realm -s res://tools/roadside_whole_probe.gd

const Plan := preload("res://scripts/roadside_plan.gd")
const Roadside := preload("res://scripts/roadside.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Bulk := preload("res://scripts/bulk.gd")
const Data := preload("res://scripts/data.gd")

var _fails := 0
var _sites_root: Node3D
var _entered := {}  # site node instance id -> {frame: nodes entered}
var _bulk := {}  # site index -> {"n": props, frame: true}: the frames its bulk props were added on
var _now := -1  # the site being raised


## The land a site is raised on, as roadside.gd asks it: flat, all land, no woods, no 3D soil.
class Land extends Node3D:
	var forest = null
	var land3d = null
	var season := "summer"
	var _tex := ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGB8))

	func height_at(_x: float, _z: float) -> float:
		return 0.0

	func is_land(_x: float, _z: float) -> bool:
		return true

	func land_key() -> String:
		return "probe"

	func tiled_ready(_path: String, _fx: int, _fy: int, _edge: String, _wait_as: StringName) -> Texture2D:
		return _tex

	func paint(parent: Node3D, tex: Texture2D, at: Vector3, size: Vector2, yaw := 0.0) -> Decal:
		var d := Decal.new()
		d.texture_albedo = tex
		d.size = Vector3(size.x, 1.5, size.y)
		d.position = at
		d.rotation.y = yaw
		parent.add_child(d)
		return d


## The roads, as a site asks them: nothing on a road (the plan already keeps sites off them).
class Ways extends Node3D:
	const WIDTH := 0.1

	func on_path(_p: Vector3, _m: float) -> bool:
		return false


class Host extends Node:
	var terrain: Node3D
	var roads: Node3D


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 900.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


## A node entering the tree under the sites: booked to its site (the sites' child it is under) by frame.
func _added(n: Node) -> void:
	var at := n
	while at != null and at.get_parent() != _sites_root:
		at = at.get_parent()
	if at == null:
		return
	var id := at.get_instance_id()
	if not _entered.has(id):
		_entered[id] = {}
	var f := Engine.get_process_frames()
	_entered[id][f] = int(_entered[id].get(f, 0)) + 1


## Each frame: the bulk props of the site being raised counted, the frame booked when they changed.
func _watch_bulk() -> void:
	if _now < 0:
		return
	var owned: Dictionary = Bulk._owned.get("roadside|probe%d" % _now, {})
	if not _bulk.has(_now):
		_bulk[_now] = {"n": 0}
	if owned.size() != int(_bulk[_now]["n"]):
		_bulk[_now]["n"] = owned.size()
		_bulk[_now][Engine.get_process_frames()] = true


func _realm() -> Dictionary:
	var segs: Array = []
	var line := func(a: Vector2, b: Vector2, n: int) -> void:
		var off := (b - a).normalized().orthogonal() * 0.4
		var at := func(i: int) -> Vector2: return a.lerp(b, float(i) / n) + (off * sin(i * 0.7) if i > 0 and i < n else Vector2.ZERO)
		for i in n:
			segs.append([at.call(i), at.call(i + 1)])
	line.call(Vector2(0, 0), Vector2(60, 0), 15)
	line.call(Vector2(60, 0), Vector2(120, 0), 15)
	line.call(Vector2(60, -50), Vector2(60, 0), 12)
	line.call(Vector2(60, 0), Vector2(60, 50), 12)
	var towns := [{"at": Vector2(0, 0), "reach": 6.0, "castle": true, "seat": true},
		{"at": Vector2(120, 0), "reach": 5.0, "castle": true, "seat": false},
		{"at": Vector2(60, 50), "reach": 4.0, "castle": false, "seat": false}]
	var river := func(x: float, w: float) -> Dictionary:
		var pts := PackedVector2Array()
		var ws := PackedFloat32Array()
		for i in 80:
			pts.append(Vector2(x + sin(i * 0.2) * 2.0, -20.0 + i * 0.5))
			ws.append(w)
		return {"pts": pts, "w": ws}
	var near_road := func(v: Vector2, m: float) -> bool:
		for s in segs:
			if v.distance_to(Geometry2D.get_closest_point_to_segment(v, s[0], s[1])) < 0.3 + m:
				return true
		return false
	return {"segs": segs, "towns": towns, "rivers": [river.call(40.0, 0.4), river.call(90.0, 0.9)], "keep_off": [],
		"is_land": func(_v: Vector2) -> bool: return true,
		"tile": func(v: Vector2) -> String: return "Forest" if v.x > 70.0 and v.x < 86.0 else "Grassland",
		"on_road": near_road}


func _run() -> void:
	await process_frame
	var sites: Array = await Plan.plan(_realm(), Data.read("roadside"))
	_check(sites.size() > 5, "the plan lays %d sites" % sites.size())
	var host := Host.new()
	host.terrain = Land.new()
	host.roads = Ways.new()
	root.add_child(host)
	host.add_child(host.terrain)
	host.add_child(host.roads)
	var rs: Node = Roadside.new(host)  # never in the tree: only its raising is asked of (no lay, no life)
	_sites_root = Node3D.new()
	_sites_root.name = "Sites"
	root.add_child(_sites_root)
	rs.set("_root", _sites_root)
	Roadside.fresh = true  # raise every site, as a road laid in the reign raises its new ones
	ViewTier.STAGE_MS = 0.02  # a small pot: a site's pieces carried over many frames
	node_added.connect(_added)
	process_frame.connect(_watch_bulk)
	var kinds := {}
	for i in sites.size():
		var s: Dictionary = sites[i]
		kinds[s["kind"]] = int(kinds.get(s["kind"], 0)) + 1
		rs.set("_bulk_owner", "roadside|probe%d" % i)
		_now = i
		await rs.call("_raise", s)
		_watch_bulk()
	_now = -1
	process_frame.disconnect(_watch_bulk)
	node_added.disconnect(_added)
	print("ROADSIDE raised %d sites: %s" % [sites.size(), kinds])

	var spread := 0
	var most := 0
	for id in _entered:
		most = maxi(most, (_entered[id] as Dictionary).size())
		spread += 1 if (_entered[id] as Dictionary).size() > 1 else 0
	print("ROADSIDE sites whose nodes came into the tree over more than one frame: %d of %d (most frames for one site %d)" % [spread, _entered.size(), most])
	var bulk_spread := 0
	var bulk_most := 0
	for i in _bulk:
		var n := (_bulk[i] as Dictionary).size() - 1
		bulk_most = maxi(bulk_most, n)
		bulk_spread += 1 if n > 1 else 0
	print("ROADSIDE sites whose bulk props were added over more than one frame: %d of %d (most frames for one site %d)" % [bulk_spread, _bulk.size(), bulk_most])

	# What stands: every site's record, its nodes and its bulk props.
	var recs: Array = []
	var trees: Array = []
	var props: Array = []
	for i in sites.size():
		var s: Dictionary = sites[i]
		recs.append(str(Roadside._site_record(s)))
		var node: Variant = s.get("node")
		trees.append(_tree(node) if node is Node3D and is_instance_valid(node) and (node as Node).is_inside_tree() else "none")
		var mine: Array = []
		for h in Bulk._owned.get("roadside|probe%d" % i, {}):
			var w: Array = Bulk._where[h]
			var set: Dictionary = Bulk._sets[w[0]]
			mine.append(str([String(w[0]).get_slice(":", 1), (set["xfs"][w[1]] as Transform3D).origin.snapped(Vector3.ONE * 0.0001)]))
		mine.sort()
		props.append(str(mine))
	var nodes := 0
	for c in _sites_root.get_children():
		nodes += _count(c)
	_check(_sites_root.get_child_count() > 0, "sites stand (%d, %d nodes)" % [_sites_root.get_child_count(), nodes])
	print("ROADSIDE records %s" % str(recs).md5_text())
	print("ROADSIDE nodes %s (%d nodes under %d sites)" % [str(trees).md5_text(), nodes, _sites_root.get_child_count()])
	print("ROADSIDE bulk %s" % str(props).md5_text())
	for i in sites.size():
		print("ROADSIDE site %d %s %s %s" % [i, sites[i]["kind"], str(trees[i]).md5_text(), str(props[i]).md5_text()])
	print("roadside whole probe: %d failures" % _fails)
	quit(1 if _fails > 0 else 0)


## A site's nodes as plain lines: class, place under the site, shown, mesh, what it draws; children in order.
func _tree(n: Node, under := "") -> String:
	var line := under + n.get_class()
	if n is Node3D:
		line += " %s %s %s" % [(n as Node3D).transform.origin.snapped(Vector3.ONE * 0.0001), (n as Node3D).transform.basis.get_euler().snapped(Vector3.ONE * 0.0001), (n as Node3D).visible]
	if n is MeshInstance3D and (n as MeshInstance3D).mesh:
		line += " " + String((n as MeshInstance3D).mesh.resource_path)
	if n is MultiMeshInstance3D and (n as MultiMeshInstance3D).multimesh:
		line += " mm%d" % (n as MultiMeshInstance3D).multimesh.instance_count
	if n is Label3D:
		line += " " + (n as Label3D).text
	var out := [line]
	for c in n.get_children():
		out.append(_tree(c, under + " "))
	return "\n".join(out)


func _count(n: Node) -> int:
	var k := 1
	for c in n.get_children():
		k += _count(c)
	return k
