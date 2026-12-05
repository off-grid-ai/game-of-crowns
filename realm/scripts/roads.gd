extends Node3D
const PerfTools := preload("res://scripts/perf_tools.gd")
const WorldStore := preload("res://scripts/world_store.gd")  # what is built instead of restored, named in one inventory
## Draws the road network Freeciv's workers have actually built: every road tile
## (and every town) joins its road-bearing neighbours with a dirt track that
## follows the land. Rebuilt only when the network changes.

const Awareness := preload("res://scripts/awareness.gd")  # the view's one store: the realm's records (rec)
const Units := preload("res://scripts/world_units.gd")  # the world's one scale (Units.M): the verge plants' size
var TEX: String = "res://assets/ground/painted_v2/dirt_road.png"  # the painted ground's road (assets/ground/painted_v2)
static var WIDTH: float = preload("res://scripts/data.gd").num("ground", "roads.width", 0.26)
static var BUSH: String = "res://assets/" + String((preload("res://scripts/data.gd").value("forest", "cover.bush", [""]) as Array)[0])  # the verge's bush: the woods' own (data/forest.json cover.bush)



## The colour a road's earth is drawn in (a multiply on the dirt photo): muted, a little cool, so a
## track reads as worn earth and stones between grass, not an orange stripe (the photo's dirt is warm;
## times the old warm tint and the grade it went saturated orange). The King's road a shade darker,
## worn deeper. One place for every road, street and track (towns.gd draws its streets with it).
## realm/data/ground.json roads.tint, roads.kingsShade.
static func earth(kings := false) -> Color:
	var t: Array = Data.value("ground", "roads.tint", [0.75, 0.85, 1.0])
	var k := Data.num("ground", "roads.kingsShade", 0.92) if kings else 1.0
	return Color(float(t[0]) * k, float(t[1]) * k, float(t[2]) * k)
const Data := preload("res://scripts/data.gd")
var GRASS: String = "res://assets/ground/terrain3d/grass-paint.png"  # a verge's grass: the ground's own grass (tools/pack_ground.gd)

var terrain: Node3D
var _signature := ""
const Bulk := preload("res://scripts/bulk.gd")  # the one drawer of repeated things
var _kings_sig := ""
var _kings: Node3D
var _roads: Node3D  # the network Freeciv's workers built, redrawn when it changes


func sync() -> void:
	var st: Node = Awareness.store()
	var nodes := {}
	for r in st.rec("roads", []):
		nodes["%d,%d" % [int(r[0]), int(r[1])]] = Vector2i(int(r[0]), int(r[1]))
	for c in st.rec("cities", []):
		nodes["%d,%d" % [int(c["x"]), int(c["y"])]] = Vector2i(int(c["x"]), int(c["y"]))
	var sig := str(nodes.size()) + ":" + str(hash(nodes.keys()))
	if sig == _signature:
		return
	_signature = sig
	if _roads == null:
		_roads = Node3D.new()
		_roads.name = "Roads"
		add_child(_roads)
	# Freeciv paves whole patches of tiles; joining every neighbour would draw a
	# lattice. Real tracks branch: keep only a spanning tree, straight steps
	# before diagonals, so each patch becomes a few roads with no loops.
	# Ties taken in the edges' own order (by key), so the same tiles always give the same tree and a new tile changes
	# only the edges round it.
	var edges := []
	for key in nodes:
		var a: Vector2i = nodes[key]
		for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1), Vector2i(-1, 1)]:
			var b: Vector2i = a + d
			if nodes.has("%d,%d" % [b.x, b.y]):
				edges.append([1.0 if d.x == 0 or d.y == 0 else 1.414, a, b, "%d,%d>%d,%d" % [a.x, a.y, b.x, b.y]])
	edges.sort_custom(func(x, y): return x[0] < y[0] or (x[0] == y[0] and String(x[3]) < String(y[3])))
	var root := {}
	var find := func(k: Vector2i) -> Vector2i:
		while root.get(k, k) != k:
			k = root[k]
		return k
	var want := {}  # edge key -> [from tile, to tile]
	for e in edges:
		var ra: Vector2i = find.call(e[1])
		var rb: Vector2i = find.call(e[2])
		if ra == rb:
			continue
		root[ra] = rb
		want[e[3]] = [e[1], e[2]]
	# Each edge kept by its own key, as the great roads are: a worker's new road tile lays only the edges it adds and
	# takes up only those it ends, the rest stand with their decals and lanes (before: one new tile freed and redrew
	# every road of the realm).
	for key: String in _edges.keys():
		if not want.has(key):
			var node: Node3D = _edges[key]
			_edges.erase(key)
			_unpaint(node)
			if is_instance_valid(node):
				node.queue_free()
			_forget_road("roads", "net:" + key)
	# Each new edge painted on the frame's budget with the great roads (_paint_jobs, _process), never all in the sync
	# (live12: roads.sync 1,054 ms in one frame, the first sync laying the whole network).
	for key: String in want:
		if _edges.has(key):
			continue
		var node := Node3D.new()
		node.name = key.validate_node_name()
		_roads.add_child(node)
		_edges[key] = node
		var a: Vector2i = want[key][0]
		var b: Vector2i = want[key][1]
		var edge := key
		_job("net:" + key, node, PackedVector3Array([terrain.world_pos(a.x, a.y), terrain.world_pos(b.x, b.y)]), WIDTH, "roads",
			func() -> Variant: return _edges.get(edge))


var _edges := {}  # Freeciv's network: edge key ("x,y>x,y" tiles) -> its node of painted stretches


## The King's Road: a broad rutted way from Kingsmere to the seat of every great house, following the land (around
## lakes, over the passes); and the lords' roads, every town to the seat of the house that holds it. Each road is kept
## by its ends (kings:<seat id>, lords:<town id>:<seat id>, at their places): a town changing hands redraws only its own
## road, and the rest stand with their verges and stones (combined run 6: every road and its roadside redrawn on each
## capture of a battle, 578 ms a paint, 1 fps). A road no longer wanted goes with its decals, verges and stones.
func kings_road() -> void:
	var st: Node = Awareness.store()
	var cities: Array = st.rec("cities", [])
	var hub: Dictionary = {}
	for c in cities:
		if String(c.get("title", "")) == "Kingsmere":
			hub = c
	var want := {}  # road key -> [its ends' sig, from, to, width, owner]
	if not hub.is_empty():
		var from: Vector3 = terrain.world_pos(float(hub["x"]), float(hub["y"]))
		for c in cities:
			if not c.get("capital", false) or int(c["id"]) == int(hub["id"]):
				continue
			want["kings:%d" % int(c["id"])] = ["%d,%d>%d,%d" % [int(hub["x"]), int(hub["y"]), int(c["x"]), int(c["y"])], from, terrain.world_pos(float(c["x"]), float(c["y"])), WIDTH * 2.2, "kings"]
	for c in cities:
		if c.get("capital", false):
			continue
		for seat in cities:
			if seat.get("capital", false) and int(seat["owner"]) == int(c["owner"]):
				want["lords:%d:%d" % [int(c["id"]), int(seat["id"])]] = ["%d,%d>%d,%d" % [int(c["x"]), int(c["y"]), int(seat["x"]), int(seat["y"])], terrain.world_pos(float(c["x"]), float(c["y"])), terrain.world_pos(float(seat["x"]), float(seat["y"])), WIDTH * 1.4, "track:lords"]
	var sig := str(hash(want.keys())) + ":" + str(hash(want.values().map(func(w): return w[0])))
	if sig == _kings_sig:
		return
	_kings_sig = sig
	if _kings == null:
		_kings = Node3D.new()
		_kings.name = "KingsRoad"  # the King's road's stones (roadside.gd keeps its inns off them)
		add_child(_kings)
		_ways_root = Node3D.new()
		_ways_root.name = "GreatRoads"  # each road's own painted stretches and verges
		add_child(_ways_root)
	for key in _ways.keys():
		if not want.has(key) or String(want[key][0]) != String(_ways[key]["sig"]):
			_drop(key)
	for key in want:
		if _ways.has(key):
			continue
		var w: Array = want[key]
		var node := Node3D.new()
		node.name = String(key).validate_node_name()
		_ways_root.add_child(node)
		_ways[key] = {"sig": w[0], "node": node, "owner": w[4], "stones": []}
		# Routed on a worker (nav_world.gd: the navigation's query is thread-safe), painted a stretch at a time on the
		# frame's budget (_process). Timed: kings_road.route (on the worker), kings_road.paint (a stretch).
		var width: float = w[3]
		var owner: String = w[4]
		_ask(w[1], w[2], func(route: PackedVector3Array) -> void:
			if (_ways.get(key, {}) as Dictionary).get("node") == node:
				_job(key, node, route, width, owner, func() -> Variant: return (_ways.get(key, {}) as Dictionary).get("node")), _kept_route([key, String(w[0])]))


var _ways := {}  # road key -> {sig: its ends, node: its painted stretches and verges, owner: its _paths owner, stones}
var _ways_root: Node3D
var _paint_jobs: Array = []  # [road key, node, route, next stretch, width, owner, now: the node its road is drawn under now, kept: where its painting is kept, its own node once begun]: painted a stretch at a time, or read back


## A road no longer wanted (a town changed hands, a seat moved): its stretches, verges and stones go, and its bed.
func _drop(key: String) -> void:
	var w: Dictionary = _ways.get(key, {})
	_ways.erase(key)
	if w.is_empty():
		return
	var node: Node3D = w["node"]
	for stone in w["stones"]:
		if is_instance_valid(stone):
			stone.queue_free()
	_unpaint(node)
	if is_instance_valid(node):
		node.queue_free()  # its decals, and its verges with it (bulk.gd: a node owner's copies go when it leaves)
	_forget_road(String(w["owner"]), key)


## A road's route (or a track's) queued to be painted under `node`, a stretch at a time on the frame's budget, or its
## painting read back whole where the bake kept it (Mac 2026-12-04: "bake all of it, nothing built at load"). `now`
## says which node its road is drawn under now (a road redrawn meanwhile drops the job).
func _job(key: String, node: Node3D, route: PackedVector3Array, width: float, owner: String, now: Callable) -> void:
	_paint_jobs.append([key, node, route, 0, width, owner, now, _kept_painting(key, owner, width, route), null])
	set_process(true)


## Where a road's painting is kept: by its key, its owner, its width, its very route (bytes) and the land, so a road
## routed or laid any other way is never read back.
func _kept_painting(key: String, owner: String, width: float, route: PackedVector3Array) -> String:
	return Kept.path("painted", var_to_bytes([PAINT_V, key, owner, width, route, _land_key()]).hex_encode().md5_text(), "scn")


const PAINT_V := "painted-1"  # how a kept painting is made: bumped when _paint_run, _segment or the verges change
const Chunks := preload("res://scripts/realm_chunks.gd")  # a kept painting packed and read back (pack_kept)
const Loader := preload("res://scripts/jobs.gd")  # kept files read on Jobs' loader threads
const Assets := preload("res://scripts/assets.gd")  # the one way to read a model (a ticket)
const SNUG := 0.01  # a kept stretch already trimmed at a town's setts ends this close to its disc: left as it is
var _done: Array = []  # [kept path, its painting's node]: each road painted here, for keep_painted (tools/bake.gd)
var _reads := 0  # kept paintings on their way in
## A kept painting being made on a worker: one at a time. Forty made at once by as many workers (each a few hundred
## decals) held the main thread's own adds 16-19 ms a frame on the engine's object locks; one at a time it reads back
## as fast, in the same frames (tools/roads_read_frame_probe.gd).
var _taking := false
var _planting := 0  # great roads planting their verges
var _bush: Mesh
var _bush_ticket: RefCounted  # the verge bush's model asked of the pipeline (assets.gd), held while the bush is made
static var fresh := false  # route and paint every road afresh, kept or not, as the bake does (tools/roads_order_probe.gd)
static var keeping := false  # note every painting for keep_painted outside the bake too (tools/roads_kept_probe.gd)
static var painted_read := 0  # roads' paintings read back whole (tools/roads_kept_probe.gd)
static var painted_live := 0  # stretches painted live


## A road's records of painted stretches let go with its node (`node` and every painting under it).
func _unpaint(node: Variant) -> void:
	var nv := is_instance_valid(node)
	_painted = _painted.filter(func(p: Array) -> bool: return is_instance_valid(p[4]) and (not nv or (p[4] != node and not (node as Node).is_ancestor_of(p[4]))))


## One stretch of a road's route painted (the frame's budget asks each): its verges and stones once all are. Each job
## paints under a node of its own (its painting: decals, waystones; its beds, verges and stretches noted on it), so the
## bake keeps it whole (keep_painted) and a launch reads it back (_read_painted).
func _paint_next() -> void:
	var job: Array = _paint_jobs[0]
	var key: String = job[0]
	# A road redrawn or gone meanwhile leaves its job holding a freed node: read it untyped and drop the job (a typed
	# read of a freed node errors before the check and the job never left the queue: run 7, 405,672 errors).
	var held: Variant = job[1]
	if not is_instance_valid(held) or (job[6] as Callable).call() != held:
		_paint_jobs.pop_front()
		return
	var node: Node3D = held
	if job[8] == null:
		var own := Node3D.new()
		own.name = "Painted"
		own.set_meta("beds", [])  # [from, to, half width, a ford]: every stretch's bed, in order
		node.add_child(own)
		job[8] = own
	var own: Node3D = job[8]
	var route: PackedVector3Array = job[2]
	var i: int = job[3]
	if i < route.size() - 1:
		if WorldStore.made("roads", not _stood_once, key):  # before the roads stood: the bake's painting is missing, none painted; after: a road the reign laid
			_paint_jobs.pop_front()
			return
		painted_live += 1
		_segment(route[i], route[i + 1], own, float(job[4]), String(job[5]), key)
		job[3] = i + 1
		return
	_paint_jobs.pop_front()
	_finish(route, key, node, own, String(job[7]), String(job[5]) == "kings")


## A road painted: its painting noted for the bake to keep; a great road's verges and stones wait until every road
## asked so far is routed and painted (_plant_due), so what they keep off is the whole network, not what happened to be
## painted first (Mac: the same world every time).
func _finish(route: PackedVector3Array, key: String, road: Node3D, own: Node3D, kept: String, kings: bool) -> void:
	if is_instance_valid(own) and (Kept.baking or keeping):
		_done.append([kept, own])
	if kings:
		_planting += 1
		_verge_due.append([key, route, road, own])
		set_process(true)


var _verge_due: Array = []  # [key, route, road node, its painting]: great roads waiting to plant their verges
var _verging := false


## Whether nothing is being routed, read or painted: the network stands whole.
func _painting_idle() -> bool:
	return _paint_jobs.is_empty() and _reads == 0 and _asks.is_empty() and _routing < 0 and _routed.is_empty()


## The waiting great roads' verges and stones planted one road after another, in the order of their keys.
func _plant_due() -> void:
	_verging = true
	var due := _verge_due
	_verge_due = []
	due.sort_custom(func(x: Array, y: Array) -> bool: return String(x[0]) < String(y[0]))
	for v in due:
		if is_instance_valid(v[2]) and is_instance_valid(v[3]):
			await _plant_verges(v[1], String(v[0]), v[2], v[3])
		_planting -= 1
	_verging = false
	set_process(true)


## Every road painted here kept whole as it stands (tools/bake.gd, once the opening stands: towns' setts trimmed, verges
## planted), each into its kept painting: its decals and waystones packed, its beds, stretches and verges noted on it.
## A launch then reads each back (_read_painted) and paints none. How many were kept.
func keep_painted() -> int:
	var n := 0
	var seen := {}
	for d in _done:
		var own: Variant = d[1]
		var path := String(d[0])
		if not is_instance_valid(own) or not (own as Node).is_inside_tree() or seen.has(path):
			continue
		seen[path] = true
		var root: Node3D = own
		var names := {}  # decal -> its name in the file
		var i := 0
		for c in root.get_children():
			if c.is_queued_for_deletion():
				c.owner = null
				continue
			c.name = "n%d" % i
			i += 1
			names[c] = String(c.name)
			for g in [c] + c.find_children("*", "", true, false):
				g.owner = root
		var stretches: Array = []  # [from, to, width, owner, [its decals' names]]
		for st in _painted:
			if is_instance_valid(st[4]) and st[4] == root:
				stretches.append([st[0], st[1], st[2], st[3], (st[5] as Array).filter(func(x) -> bool: return is_instance_valid(x) and names.has(x)).map(func(x) -> String: return String(names[x]))])
		root.set_meta("stretches", stretches)
		var scene := Chunks.pack_kept(root)
		if scene:
			Kept.keep(scene, path)
			n += 1
	return n


## A road's painting read back whole (its job's kept file): read on Jobs' loader threads, made on a worker and taken
## apart there (its decals and stones lifted off, its beds and stretches read off its metas), then put back under its
## road a piece at a time on the frame's budget (ViewTier.spend_ok): each decal, each bed, each town's setts trimmed,
## each verge. Nothing is painted; a file that won't read sends the job back to be painted. Timed roads.read_back:
## the main thread's pieces only, never the frames spent waiting on the loader or the worker (2026-12-04 18:16 new
## chronicle: "1.58 s in one frame" was a read's whole wait, and every painting that had come in was laid in
## one frame: the probe's 40, 48 ms; tools/roads_read_frame_probe.gd).
## Left on Jobs, not the pipeline (assets.gd): a painting is read, taken apart on a worker and let go at once, never
## held while shown (its pieces are), so a ticket would only keep a dead PackedScene in the store; and two roads may
## share one file, each taking the loader's copy in turn (the re-ask below).
func _read_painted(job: Array) -> void:
	_reads += 1
	_ask_bush()  # its verges' bush read ahead while the painting is read
	var path := String(job[7])
	Loader.request(path, "PackedScene")
	while Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await PerfTools.next_frame(&"roads:read")
	var scene := Loader.take(path) as PackedScene
	if scene == null and Kept.has(path):
		# The same file asked by another road (it took the loader's copy): read again on the loader threads.
		Loader.request(path, "PackedScene")
		while Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			await PerfTools.next_frame(&"roads:read")
		scene = Loader.take(path) as PackedScene
	var made := {}
	if scene:
		while _taking:  # one painting made on a worker at a time (_taking)
			await PerfTools.next_frame(&"roads:read")
		_taking = true
		var task := preload("res://scripts/perf_tools.gd").task("roads", _take_apart.bind(scene, made), false, "painted " + path.get_file())
		while not WorkerThreadPool.is_task_completed(task):
			await PerfTools.next_frame(&"roads:read")
		WorkerThreadPool.wait_for_task_completion(task)
		_taking = false
	var own: Node3D = made.get("own") as Node3D
	if not _still_wanted(job):
		if own:
			_free_apart(made)
		_reads -= 1
		return
	if own == null:
		job[7] = ""  # unreadable: painted afresh
		_paint_jobs.append(job)
		_reads -= 1
		set_process(true)
		return
	var road: Node3D = job[1]
	var owner := String(job[5])
	var key := String(job[0])
	var t0 := Time.get_ticks_usec()
	road.add_child(own)
	PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
	PerfTools.read("roads", own)  # the load inventory
	var stones: Array = (_ways.get(key, {}) as Dictionary).get("stones", [])
	for c: Node3D in made["parts"]:
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:read")
			if not is_instance_valid(own) or not own.is_inside_tree():
				_free_apart(made)
				_reads -= 1
				return
		t0 = Time.get_ticks_usec()
		own.add_child(c)
		if c is MeshInstance3D:
			stones.append(c)  # its waystones go with its road
		PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
	for b in made["beds"]:
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:read")
		t0 = Time.get_ticks_usec()
		_remember(owner, b[0], b[1], float(b[2]), key)
		if bool(b[3]):
			terrain.ford(b[0], b[1], float(b[2]))
		PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
	if not ViewTier.spend_ok(&"roads"):
		await PerfTools.next_frame(&"roads:read")
	if not is_instance_valid(own) or not own.is_inside_tree():
		_reads -= 1
		return
	t0 = Time.get_ticks_usec()
	var fresh_at := _painted.size()
	for st in made["stretches"]:
		_painted.append([st[0], st[1], st[2], st[3], own, st[4]])
	(terrain.get("_painted") as Array).append_array(made["decals"])  # under winter's snow with the rest (terrain.gd paint_snow)
	PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
	for d in _stone_discs.duplicate():  # a town paved since the bake (or never in it): trimmed as a live road is
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:read")
			fresh_at = mini(fresh_at, _painted.size())  # trimmed meanwhile by a town's clear_in
		t0 = Time.get_ticks_usec()
		if _reaches(d, fresh_at, SNUG):
			clear_in(d[0], float(d[1]), false, fresh_at)
		PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
	var verges: Array = own.get_meta("verges", [])
	if not verges.is_empty():
		await _bush_made(&"roads:verges")
		if not is_instance_valid(own) or not own.is_inside_tree() or not is_instance_valid(road):
			verges = []  # the road went meanwhile
		for xf in verges:
			if not ViewTier.spend_ok(&"roads"):
				await PerfTools.next_frame(&"roads:verges")
				if not is_instance_valid(own) or not own.is_inside_tree():
					break
			Bulk.add(_bush, xf, road, 60.0)
	painted_read += 1
	_reads -= 1
	set_process(true)


## On a worker: a kept painting made from `scene` and taken apart into `made`, off the tree: its node (own) emptied,
## its decals and stones (parts) to be put back one by one, its beds, its stretches with their decals found by name,
## and every decal they hold.
func _take_apart(scene: PackedScene, made: Dictionary) -> void:
	var own := scene.instantiate() as Node3D
	if own == null:
		return
	var stretches: Array = []
	var decals: Array = []
	for st in own.get_meta("stretches", []):
		var ds: Array = []
		for nm in st[4]:
			var d := own.get_node_or_null(NodePath(String(nm)))
			if d:
				ds.append(d)
		decals.append_array(ds)
		stretches.append([st[0], st[1], st[2], st[3], ds])
	var parts: Array = own.get_children()
	for c in parts:
		own.remove_child(c)
		c.owner = null  # put back under `own` one by one: an owner kept from the file warned each add (roads.gd read_back, 2026-12-05 gate log)
	made["own"] = own
	made["parts"] = parts
	made["beds"] = own.get_meta("beds", [])
	made["stretches"] = stretches
	made["decals"] = decals


## A painting taken apart and no longer wanted: its node and every part not yet put back freed.
func _free_apart(made: Dictionary) -> void:
	for c in made.get("parts", []):
		if is_instance_valid(c) and (c as Node).get_parent() == null:
			(c as Node).free()
	var own: Variant = made.get("own")
	if is_instance_valid(own):
		if (own as Node).is_inside_tree():
			(own as Node).queue_free()
		else:
			(own as Node).free()


## Whether a job's road is still the one drawn there (a road redrawn or gone meanwhile drops it).
func _still_wanted(job: Array) -> bool:
	var held: Variant = job[1]
	return is_instance_valid(held) and (job[6] as Callable).call() == held


# --- routes, asked off the main thread ----------------------------------------------------------------------------

var _asks: Array = []  # [from, to, then(route)] waiting for the navigation
var _routed: Array = []  # [then, route] back from the worker, painted on the budget
var _routing := -1  # the worker group routing a batch, a route a worker (WorkerThreadPool.add_group_task)
var _lock := Mutex.new()
const NavWorld := preload("res://scripts/nav_world.gd")  # the realm's one navigation
const Kept := preload("res://scripts/kept.gd")  # where a road's route and its lanes' felled trees are kept
const ViewTier := preload("res://scripts/view_tier.gd")


## The route from `from` to `to` over the land (a cart's and a rider's map: wide), asked on a worker once the
## navigation is ready; `then` (route) runs on the main thread on the frame's budget. A road with no route isn't drawn.
## A route is worked out once and kept at `kept` (_kept_route: by the road and its ends on this land): a launch reads it
## back at once, never waiting for the navigation (round 11: the great roads were drawn some 80 s in, once the wide map
## was baked) nor asking it again; tools/bake.gd keeps the starting realm's and the chronicle's into the game.
func _ask(from: Vector3, to: Vector3, then: Callable, kept: String) -> void:
	set_process(true)
	if not fresh and Kept.has(kept):
		var t0 := Time.get_ticks_usec()
		var way: Variant = bytes_to_var(FileAccess.get_file_as_bytes(kept))
		PerfTools.add("roads.read_back", Time.get_ticks_usec() - t0)
		if way is PackedVector3Array:  # an empty one: the navigation found no way, kept so it isn't asked again
			if (way as PackedVector3Array).size() >= 2:
				_lock.lock()
				_routed.append([then, way, 0, kept])
				_lock.unlock()
			return
	if not fresh and _stood_once:
		preload("res://scripts/world_store.gd").edited("roads.routes")  # a road the reign laid (world_store.gd)
	elif not fresh and preload("res://scripts/world_store.gd").missing("roads.routes", kept.get_file()):  # the bake's route is missing: none routed in play
		return
	_asks.append([from, to, then, kept])


## Where a road's route is kept: by what decides it (`what`: its key and its ends) and the land it runs over.
func _kept_route(what: Array) -> String:
	return Kept.path("routes", str(what + [_land_key()]).md5_text(), "bin")


## The land's fingerprint (terrain.land_key): a route or a lane kept on other land is never read back.
func _land_key() -> String:
	return terrain.land_key()


func _process(_delta: float) -> void:
	if not PerfTools.probing:
		_process_timed()
		return
	var t0 := Time.get_ticks_usec()
	_process_timed()
	PerfTools.add("roads", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed() -> void:
	if _routing >= 0 and WorkerThreadPool.is_group_task_completed(_routing):
		WorkerThreadPool.wait_for_group_task_completion(_routing)
		_routing = -1
	if _routing < 0 and not _asks.is_empty() and NavWorld.ready(&"wide"):
		var batch := _asks
		_asks = []
		for e: Array in batch:
			e.append(NavWorld.ask(e[0], e[1], &"wide"))  # the query made here (it reads what has landed), answered on a worker
		# A quarter of the cores at most: a pool filled by asks starved the navigation server's own map sync and the
		# game hung (mover.gd's asks, one task at a time for that).
		_routing = preload("res://scripts/perf_tools.gd").group_task("roads", _route_one.bind(batch), batch.size(), clampi(OS.get_processor_count() / 4, 1, batch.size()), false, "roads")
	# Routes taken in a fixed order, never as the workers happen to finish (Mac: the same world every time): only once the
	# batch out is all back, sorted by where each is kept, so two runs paint and bed every road in the same order.
	var got: Array = []
	if _routing < 0:
		_lock.lock()
		got = _routed
		_routed = []
		_lock.unlock()
		got.sort_custom(func(x: Array, y: Array) -> bool: return String(x[3]) < String(y[3]))
	for e: Array in got:  # each only queues its road's stretches (or a track's): cheap
		PerfTools.add("kings_road.route", int(e[2]))  # timed on the worker
		if (e[1] as PackedVector3Array).size() >= 2:
			(e[0] as Callable).call(e[1])
	while not _paint_jobs.is_empty() and ViewTier.spend_ok(&"roads"):
		var job: Array = _paint_jobs[0]
		if int(job[3]) == 0 and job[8] == null and String(job[7]) != "" and not Kept.baking and not fresh and Kept.has(String(job[7])):
			_paint_jobs.pop_front()
			_read_painted(job)  # kept by the bake: read back whole, nothing painted
			continue
		var t0 := Time.get_ticks_usec()
		_paint_next()
		PerfTools.add("kings_road.paint", Time.get_ticks_usec() - t0)
	if not _verge_due.is_empty() and not _verging and _painting_idle():
		_plant_due()
	if _lanes_ready():
		_cut_lanes()  # over frames, on the woods' own budget (forest.gd clear_where)
	if _painting_idle() and _lanes_due.is_empty() and _verge_due.is_empty():
		set_process(false)


## On a worker: the `i`th asked route of `batch`, handed back as it is found (a batch's routes on several cores: the
## navigation server's query is thread-safe; the query itself made on the main thread, nav_world.gd ask).
func _route_one(i: int, batch: Array) -> void:
	var e: Array = batch[i]
	var t0 := Time.get_ticks_usec()
	var way := NavWorld.answer(e[4])  # the server's query alone: safe on any thread
	Kept.keep_bytes(String(e[3]), var_to_bytes(way))  # kept, a way or none: the next launch reads it back
	_lock.lock()
	_routed.append([e[2], way, Time.get_ticks_usec() - t0, e[3]])
	_lock.unlock()


## The life of a great road: bushes and brambles along both verges, a
## waystone now and then, and every so often, a day's walk from any town, an
## inn with its stable yard, carts and a fire, where travellers stop.
const Real = preload("res://scripts/realistic.gd")


func _roadside(route: PackedVector3Array, key: String, own: Node3D) -> Array:
	var spots: Array = []
	var rng := RandomNumberGenerator.new()
	rng.seed = int(route[0].x * 31.0 + route[route.size() - 1].z * 17.0)
	var walked := 0.0
	for i in route.size() - 1:
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:verges")
			if not _ways.has(key):
				return []  # the road went meanwhile
			if not is_instance_valid(own):
				return []
		var a: Vector3 = route[i]
		var b: Vector3 = route[i + 1]
		var seg := Vector2(b.x - a.x, b.z - a.z)
		var len := seg.length()
		if len < 0.01:
			continue
		var dir := Vector3(seg.x, 0, seg.y) / len
		var side := Vector3(-dir.z, 0, dir.x)
		var t := 0.0
		while t < len:
			var p := a.lerp(b, t / len)
			for sgn in [-1.0, 1.0]:
				if rng.randf() < 0.55:
					var q: Vector3 = p + side * sgn * rng.randf_range(0.42, 0.7) + dir * rng.randf_range(-0.2, 0.2)
					if terrain.is_land(q.x, q.z):
						spots.append(q)
			t += 0.3
		walked += len
		# The wayside inns are roadside.gd's (data/roadside.json): one owner, one sign each.
		if rng.randf() < 0.08:
			_waystone(p_side(b, side, 0.38), rng, key, own)
	return spots


## Where every waystone of the great roads stands (roadside.gd keeps its sites off them).
func waystones() -> Array:
	var out: Array = []
	for w in _ways.values():
		for st in w["stones"]:
			if is_instance_valid(st):
				out.append((st as Node3D).position)
	return out


func p_side(p: Vector3, side: Vector3, d: float) -> Vector3:
	return p + side * d


## A milestone of grey stone by the verge.
func _waystone(at: Vector3, rng: RandomNumberGenerator, key: String, own: Node3D) -> void:
	if not terrain.is_land(at.x, at.z):
		return
	var st := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(0.05, 0.11, 0.035)
	st.mesh = box
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.5, 0.49, 0.46)
	m.roughness = 1.0
	st.material_override = m
	st.position = Vector3(at.x, terrain.height_at(at.x, at.z) + 0.045, at.z)
	st.rotation = Vector3(rng.randf_range(-0.08, 0.08), rng.randf() * TAU, rng.randf_range(-0.08, 0.08))
	own.add_child(st)  # kept with its road's painting
	((_ways.get(key, {}) as Dictionary).get("stones", []) as Array).append(st)  # it goes with its road


## All the roadside bushes in one batch, so a long road costs one draw.
## Planted once the towns stand and their plots are graded, at the ground's
## height then (not before, or they sank where a town levelled its lots), and
## never within a town's reach or on a road's bed.
## A great road's verges and waystones, a piece at a time on the frame's budget (live12: kings_road.paint 551 ms in one
## frame, a whole road's verge laid as its last stretch was painted).
## Each bush's place noted on the road's painting (`own`, meta verges): the bake keeps them, a launch hands them back.
func _plant_verges(route: PackedVector3Array, key: String, road: Node3D, own: Node3D) -> void:
	_ask_bush()
	var spots: Array = await _roadside(route, key, own)
	if spots.is_empty() or not is_instance_valid(road):
		return
	var towns = get_parent().get("towns")
	while towns and towns.building():
		await PerfTools.next_frame(&"roads:187")
		if not is_instance_valid(road) or not road.is_inside_tree():
			return  # the road went meanwhile
	var places: Array = []
	if towns:
		for t in towns.towns.values():
			if is_instance_valid(t["node"]):
				places.append([Vector2(t["node"].position.x, t["node"].position.z), float(t["node"].get_meta("reach", 6.0))])
	var kept: Array = []
	for q in spots:
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:verges")
			if not is_instance_valid(road) or not road.is_inside_tree():
				return
		var town := false
		for pl in places:
			town = town or Vector2(q.x, q.z).distance_to(pl[0]) < pl[1]
		if not town and not on_path(q, 0.05):
			kept.append(Vector3(q.x, terrain.height_at(q.x, q.z), q.z))
	await _bush_made(&"roads:verges")  # the nature set's bush (data/forest.json cover.bush)
	if not is_instance_valid(own) or not is_instance_valid(road) or not road.is_inside_tree():
		return
	var verges: Array = []
	own.set_meta("verges", verges)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	# Through the one drawer of repeated things (bulk.gd, a batch a cell of the land, culled a cell at a time): one batch
	# for every verge of the realm's road was never culled and drew every bush (Mac's fps card, 2026-11-15: 2.3M).
	for p in kept:
		if not ViewTier.spend_ok(&"roads"):
			await PerfTools.next_frame(&"roads:verges")
			if not is_instance_valid(road) or not road.is_inside_tree():
				return
		var k := Units.M * rng.randf_range(0.5, 1.0)  # 0.8-1.7 m: nt_bush is 1.69 m at scale 1
		var xf := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(k, k * rng.randf_range(0.8, 1.3), k)), p - Vector3(0, 0.02, 0))
		verges.append(xf)
		Bulk.add(_bush, xf, road, 60.0)  # go with the road's node


## The verge bush's model asked of the pipeline (an Assets ticket, assets.gd): read on Jobs' loader threads while the
## road's painting or route comes in, never on the main thread when the first verge is planted (2026-12-05 gate: the
## bush's glTF and its textures read cold in _read_painted's verges, a sync load and a wait on its detail levels).
func _ask_bush() -> void:
	if _bush == null and _bush_ticket == null:
		_bush_ticket = Assets.want(PackedStringArray([BUSH]))


## The verge bush made once: its ticket waited on frame by frame, its pieces gathered from what the ticket read
## (house_builder.gd bake_ahead; its load() finds the model read) and its detail levels made on a worker, waited on
## frame by frame; bake_path then only takes the finished bake. The same bake as before, never a wait on the main thread.
func _bush_made(who: StringName) -> void:
	if _bush != null:
		return
	_ask_bush()
	var ticket: RefCounted = _bush_ticket  # held here: another road may let the field go once the bush is made
	while not ticket.done():
		await PerfTools.next_frame(who)
	if _bush != null:
		return  # made by another road meanwhile
	var HouseBuilder := preload("res://scripts/house_builder.gd")
	var builder = HouseBuilder.new()
	builder.bake_ahead(BUSH)
	var ahead: Dictionary = HouseBuilder._ahead
	while ahead.has(BUSH) and not WorkerThreadPool.is_task_completed(int(ahead[BUSH][0])):
		await PerfTools.next_frame(who)
	if _bush == null:
		_bush = builder.bake_path(BUSH)
	_bush_ticket = null  # the bake holds its own arrays now (house_builder.gd _baked)


## A road or track along the land between two points. Tracks have a layer of
## their own, kept by whoever laid them (`key`: a patch of farms, the lords'
## roads), so each can be taken up without disturbing the rest.
var _tracks: Node3D
var _track_keys := {}  # key -> its node of painted track


func clear_tracks(key := "") -> void:
	for k in _track_keys.keys():
		if key == "" or k == key:
			if is_instance_valid(_track_keys[k]):
				_track_keys[k].queue_free()
			_track_keys.erase(k)
			_forget("track:" + k)


func track(a: Vector3, b: Vector3, width := WIDTH * 0.7, key := "") -> void:
	if _tracks == null:
		_tracks = Node3D.new()
		_tracks.name = "FarmTracks"
		add_child(_tracks)
	if not _track_keys.has(key):
		var n := Node3D.new()
		n.name = "Track_" + key.validate_node_name()
		_tracks.add_child(n)
		_track_keys[key] = n
	var layer: Node3D = _track_keys[key]
	# Painted a stretch at a time on the frame's budget with the roads (_paint_jobs), once its route is back.
	_ask(a, b, func(route: PackedVector3Array) -> void:
		if is_instance_valid(layer) and _track_keys.get(key) == layer:
			_job("", layer, route, width, "track:" + key, func() -> Variant: return _track_keys.get(key)), _kept_route(["track:" + key, "%.2f,%.2f>%.2f,%.2f" % [a.x, a.z, b.x, b.z]]))


## Where every road and track runs, so grass and the like can keep off them:
## owner ("roads", "kings", "track:<key>") -> [from, to, half width] in the
## ground plane, and a coarse grid over them, remade on the first ask after a change.
var _paths := {}
var _grid := {}
var _grid_stale := true
var version := 0  # goes up whenever a road or track is laid or taken up
const CELL := 2.0


## One road's bed taken up (kings_road's roads, kept by their ends), the rest of its owner's kept.
func _forget_road(owner: String, road: String) -> void:
	var was: Array = _paths.get(owner, [])
	var kept := was.filter(func(s: Array) -> bool: return s.size() < 5 or String(s[4]) != road)
	if kept.size() != was.size():
		_paths[owner] = kept
		for st in was:
			if st.size() >= 5 and String(st[4]) == road:
				_unindex(st)
		_grid_stale = true
		version += 1


func _forget(owner: String) -> void:
	for st in _paths.get(owner, []):
		_unindex(st)
	if _paths.erase(owner):
		_grid_stale = true
		version += 1


func _remember(owner: String, a: Vector3, b: Vector3, half: float, road := "") -> void:
	if not _paths.has(owner):
		_paths[owner] = []
	var st := [Vector2(a.x, a.z), Vector2(b.x, b.z), half, owner, road]
	_paths[owner].append(st)
	_index(st)
	if owner == "roads" or owner == "kings":
		_lane_due(st)
	_grid_stale = true
	version += 1


func _cells() -> Dictionary:
	if not _grid_stale:
		return _grid
	_grid = {}
	for owner in _paths:
		for s in _paths[owner]:
			var lo: Vector2 = (s[0] as Vector2).min(s[1]) - Vector2.ONE * s[2]
			var hi: Vector2 = (s[0] as Vector2).max(s[1]) + Vector2.ONE * s[2]
			for cx in range(floori(lo.x / CELL), floori(hi.x / CELL) + 1):
				for cz in range(floori(lo.y / CELL), floori(hi.y / CELL) + 1):
					var c := Vector2i(cx, cz)
					if not _grid.has(c):
						_grid[c] = []
					_grid[c].append(s)
	_grid_stale = false
	return _grid


## A way from `from` to `to` that keeps to the drawn roads where they serve (the navigation's ways layer costs least:
## nav_world.gd), as a cart or a rider goes; empty while the navigation isn't ready.
func route(from: Vector3, to: Vector3) -> PackedVector3Array:
	return NavWorld.path(from, to, &"wide")


# --- the navigation's ways, by WAYS_CELL cell ----------------------------------------------------------------------
# Each stretch laid is kept in the cells its bounds cover (as ground.gd keeps its shapes), added when laid and dropped
# when taken up, so a navigation chunk reads only its own cells (nav_world.gd _inputs: every stretch walked for every
# chunk was its top cost, run 9: 5 ms a call).
const WAYS_CELL := 16.0  # nav_world.gd's chunk (ground.json nav.chunk), as ground.gd SHAPES_CELL
var _way_cells := {}  # cell (Vector2i) -> [stretch]
var _way_rev := {}  # cell (Vector2i) -> how many times its stretches changed


func _way_span(st: Array) -> Rect2i:
	var half := float(st[2])
	var lo: Vector2 = (st[0] as Vector2).min(st[1]) - Vector2.ONE * half
	var hi: Vector2 = (st[0] as Vector2).max(st[1]) + Vector2.ONE * half
	var c0 := Vector2i(floori(lo.x / WAYS_CELL), floori(lo.y / WAYS_CELL))
	var c1 := Vector2i(floori(hi.x / WAYS_CELL), floori(hi.y / WAYS_CELL))
	return Rect2i(c0, c1 - c0)


func _index(st: Array) -> void:
	var r := _way_span(st)
	for x in range(r.position.x, r.end.x + 1):
		for z in range(r.position.y, r.end.y + 1):
			var c := Vector2i(x, z)
			if not _way_cells.has(c):
				_way_cells[c] = []
			(_way_cells[c] as Array).append(st)
			_way_rev[c] = int(_way_rev.get(c, 0)) + 1


func _unindex(st: Array) -> void:
	var r := _way_span(st)
	for x in range(r.position.x, r.end.x + 1):
		for z in range(r.position.y, r.end.y + 1):
			var c := Vector2i(x, z)
			var at: Array = _way_cells.get(c, [])
			for i in range(at.size() - 1, -1, -1):
				if is_same(at[i], st):
					at.remove_at(i)
			if at.is_empty():
				_way_cells.erase(c)
			_way_rev[c] = int(_way_rev.get(c, 0)) + 1


## The stretches whose bounds touch `area` (world XZ), each once: the navigation's ways over one chunk.
func segments_in(area: Rect2) -> Array:
	var out: Array = []
	var a0 := Vector2i(floori(area.position.x / WAYS_CELL), floori(area.position.y / WAYS_CELL))
	var a1 := Vector2i(floori(area.end.x / WAYS_CELL), floori(area.end.y / WAYS_CELL))
	for x in range(a0.x, a1.x + 1):
		for z in range(a0.y, a1.y + 1):
			for st in _way_cells.get(Vector2i(x, z), []):
				var r := _way_span(st)  # once: from the first of its cells inside the area
				if x == maxi(r.position.x, a0.x) and z == maxi(r.position.y, a0.y):
					out.append(st)
	return out


## How many times the stretches over `area` changed (world XZ): a chunk's ways read again only when it moves.
func ways_rev_in(area: Rect2) -> int:
	var n := 0
	for x in range(floori(area.position.x / WAYS_CELL), floori(area.end.x / WAYS_CELL) + 1):
		for z in range(floori(area.position.y / WAYS_CELL), floori(area.end.y / WAYS_CELL) + 1):
			n += int(_way_rev.get(Vector2i(x, z), 0))
	return n


## What the roads over `area` are (world XZ): the stretches touching it, in a fixed order, hashed. The same roads give
## the same number in the bake and in play, however they came to be laid (ways_rev_in counts the changes, so it
## differs between a run that routed the roads and one that read them back).
## Kept by the area and its cells' change count (ways_rev_in): the stretches there are rewritten to text, sorted and
## hashed only when one of them was laid or taken up, never on every ask (P9: town_scenes open_spots asks it for each
## square's stage, and the roads seldom change). A stretch is never edited in place (_remember, _forget_road).
func ways_sig_in(area: Rect2) -> int:
	var rev := ways_rev_in(area)
	var kept: Variant = _ways_sig_kept.get(area)
	if kept is Array and int(kept[0]) == rev:
		return int(kept[1])
	var ways := segments_in(area).map(func(st: Array) -> String: return var_to_str(st))
	ways.sort()
	var sig := hash(ways)
	_ways_sig_kept[area] = [rev, sig]
	return sig


var _ways_sig_kept := {}  # area (Rect2) -> [its ways_rev_in, its ways_sig_in] when last worked out


## Every stretch of road and track laid, as [from, to (world XZ), half width]: the navigation's ways (nav_world.gd).
func segments() -> Array:
	var out: Array = []
	for owner in _paths:
		out.append_array(_paths[owner])
	return out


## True when a spot lies on a road or track, or within `margin` of its verge.
func on_path(p: Vector3, margin := 0.0) -> bool:
	var q := Vector2(p.x, p.z)
	for s in _cells().get(Vector2i(floori(q.x / CELL), floori(q.y / CELL)), []):
		if q.distance_to(Geometry2D.get_closest_point_to_segment(q, s[0], s[1])) < float(s[2]) + margin:
			return true
	return false


## True when a spot lies within `margin` of a road's verge (the great roads
## and the King's road, not farm tracks), looking in the neighbouring cells too.
func near_road(p: Vector3, margin: float) -> bool:
	var q := Vector2(p.x, p.z)
	var cells := _cells()
	var r := ceili(margin / CELL)
	var c0 := Vector2i(floori(q.x / CELL), floori(q.y / CELL))
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			for s in cells.get(c0 + Vector2i(dx, dz), []):
				if s[3] != "roads" and s[3] != "kings":
					continue
				if q.distance_to(Geometry2D.get_closest_point_to_segment(q, s[0], s[1])) < float(s[2]) + margin:
					return true
	return false


# --- lanes through the woods, kept by cell ---------------------------------------------------------------------------
# A great road (Freeciv's network, the King's roads) through the woods runs down a lane cut through them, wide enough that
# no crown closes over it: what travels it can be watched from above. Cut here, by WAYS_CELL cell of the land, once no
# road is mid-paint: each cell's felled trees are kept (kept.gd 'lanes') by the stretches reaching into it and the land,
# so a launch fells the kept trees by a lookup and never searches the woods round every road again (round 11: the lane
# cut held the load's roads step ~10 s, LANES 120 trees 6749 ms, 0 trees 2663 ms). One owner of what has been cut: this.
const LANE_MARGIN := 0.8  # a pine's crown reaches about this far from its trunk
var _lanes_due := {}  # cell (Vector2i) -> true: a great road laid over it since its lane was cut
var _lane_done := {}  # cell -> the key its lane was last cut for
var _laning := false  # a cut is under way (over frames)


## A stretch's reach with the lane's margin: the woods it clears.
func _lane_rect(st: Array) -> Rect2:
	var g := float(st[2]) + LANE_MARGIN
	var lo: Vector2 = (st[0] as Vector2).min(st[1]) - Vector2.ONE * g
	var hi: Vector2 = (st[0] as Vector2).max(st[1]) + Vector2.ONE * g
	return Rect2(lo, hi - lo)


## The cells a great road's stretch clears, due for their lane.
func _lane_due(st: Array) -> void:
	var r := _lane_rect(st)
	for x in range(floori(r.position.x / WAYS_CELL), floori(r.end.x / WAYS_CELL) + 1):
		for z in range(floori(r.position.y / WAYS_CELL), floori(r.end.y / WAYS_CELL) + 1):
			_lanes_due[Vector2i(x, z)] = true
	set_process(true)


## What a cell's lane is cut for: every great road's stretch reaching into it, on this land.
func _lane_key(c: Vector2i, land: String) -> String:
	var r := Rect2(Vector2(c) * WAYS_CELL, Vector2.ONE * WAYS_CELL)
	var seen: Array = []
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			for st in _way_cells.get(c + Vector2i(dx, dz), []):
				if (st[3] == "roads" or st[3] == "kings") and _lane_rect(st).intersects(r):
					var s := "%s|%s|%s" % [st[0], st[1], st[2]]
					if not seen.has(s):
						seen.append(s)
	seen.sort()
	return str([c, seen, LANE_MARGIN, land]).md5_text()


static func _spot(q: Vector2) -> Vector2i:
	return Vector2i(roundi(q.x * 100.0), roundi(q.y * 100.0))


## Whether the due cells' lanes can be cut now: the great roads asked (kings_road) and none still to route or mid-paint,
## so each cell is keyed by its whole roads, the same in tools/bake.gd as in play.
func _lanes_ready() -> bool:
	if _lanes_due.is_empty() or _laning or _kings_sig == "" or not _asks.is_empty() or _routing >= 0:
		return false
	if not _routed.is_empty() or not _paint_jobs.is_empty() or _reads > 0:
		return false
	var forest: Variant = terrain.get("forest")
	if forest == null or not (forest as Object).has_method("clear_where"):
		_lanes_due.clear()  # no woods to cut
		return false
	return true


## The due cells' lanes cut in one pass over the woods (forest.gd clear_where, over frames): a cell kept fells its kept
## trees by a lookup, a cell not kept looks for the trees within LANE_MARGIN of a road (near_road) and keeps them.
func _cut_lanes() -> void:
	_laning = true
	var t0 := Time.get_ticks_msec()
	var land := _land_key()
	var kept := {}  # spot -> true: the kept cells' felled trees
	var fresh := {}  # cell -> [its kept path, {spot: Vector2}]: the cells worked out now
	var box := Rect2()
	var boxed := false
	for c: Vector2i in _lanes_due.keys():
		var key := _lane_key(c, land)
		if _lane_done.get(c, "") == key:
			continue
		_lane_done[c] = key
		var path := Kept.path("lanes", key, "bin")
		if Kept.has(path):
			var at: Variant = bytes_to_var(FileAccess.get_file_as_bytes(path))
			if at is PackedVector2Array:
				for p: Vector2 in at:
					kept[_spot(p)] = true
					box = box.expand(p) if boxed else Rect2(p, Vector2.ZERO)
					boxed = true
				continue
		if preload("res://scripts/world_store.gd").missing("roads.lanes", key):  # the bake's lane is missing: none worked out in play
			continue
		fresh[c] = [path, {}]
		var r := Rect2(Vector2(c) * WAYS_CELL, Vector2.ONE * WAYS_CELL)
		box = box.merge(r) if boxed else r
		boxed = true
	_lanes_due.clear()
	var n := 0
	if boxed:
		n = await terrain.forest.clear_where(func(o: Vector3) -> bool:
			var q := Vector2(o.x, o.z)
			var c := Vector2i(floori(q.x / WAYS_CELL), floori(q.y / WAYS_CELL))
			if fresh.has(c):
				if near_road(o, LANE_MARGIN):
					(fresh[c][1] as Dictionary)[_spot(q)] = q
					return true
				return false
			return kept.has(_spot(q)), box.grow(0.01))
	for c in fresh:
		Kept.keep_bytes(String(fresh[c][0]), var_to_bytes(PackedVector2Array((fresh[c][1] as Dictionary).values())))
	print_verbose("LANES %d trees, %d cells worked out, %d ms" % [n, fresh.size(), Time.get_ticks_msec() - t0])
	_laning = false
	if not _lanes_due.is_empty():
		set_process(true)


## Whether every road asked so far stands: routed (or waiting on the navigation for a route never kept), painted, and
## its lanes cut (tools/bake.gd waits for it).
## Whether the realm's roads stand whole: the great roads asked (kings_road) and every road laid (roadside.gd lays out
## only then, so its sites never depend on how far the painting had got).
func settled() -> bool:
	var now := _kings_sig != "" and laid()
	_stood_once = _stood_once or now  # what was read back stands: a route asked from now is the reign's (world_store.gd)
	return now


var _stood_once := false  # the roads stood once (settled): later routes are edits


func laid() -> bool:
	return _asks.is_empty() and _routing < 0 and _routed.is_empty() and _paint_jobs.is_empty() and _lanes_due.is_empty() and not _laning and _reads == 0 and _planting == 0


func trunk_sig() -> int:
	return _paths.get("roads", []).size() * 100003 + _paths.get("kings", []).size()


## A number that changes when any road or track within `r` of `p` does.
func paths_near(p: Vector3, r: float) -> int:
	var near := []
	var cells := _cells()
	for cx in range(floori((p.x - r) / CELL), floori((p.x + r) / CELL) + 1):
		for cz in range(floori((p.z - r) / CELL), floori((p.z + r) / CELL) + 1):
			near.append(cells.get(Vector2i(cx, cz), []))
	return hash(near)


func _segment(a: Vector3, b: Vector3, parent: Node3D = null, width := WIDTH, owner := "roads", road := "") -> void:
	var fresh := _painted.size()  # only what this segment paints is trimmed against the setts below
	var mid: Vector3 = terrain.paths.road_bow(a, b)  # the same bow travellers ride
	for run in [[a, mid], [mid, b]]:
		var p: Vector3 = run[0]
		var q: Vector3 = run[1]
		# Roads stop at the shore: never a track drawn across the sea. Over a river the road goes on as a ford: no
		# track painted on the water, but the way runs through it (route) and the ground there is walked (terrain
		# walkable): the realm's only crossings of a river.
		var wet := false
		var sea := false
		for k in 5:
			var s := p.lerp(q, k / 4.0)
			if not terrain.is_land(s.x, s.z):
				wet = true
				sea = sea or not terrain.in_river(s.x, s.z)
		if wet:
			if not sea:
				_remember(owner, p, q, width * 0.5, road)
				PerfTools.timed("roads.ford", func(): terrain.ford(p, q, width * 0.5))  # parts of kings_road.paint (live12: 1 s a stretch)
				_bed(parent, p, q, width * 0.5, true)
			continue
		_remember(owner, p, q, width * 0.5, road)
		_bed(parent, p, q, width * 0.5, false)
		var t_run := Time.get_ticks_usec()
		_painted.append([p, q, width, owner, parent if parent else self, _paint_run(p, q, width, owner, parent)])
		PerfTools.add("roads.paint_run", Time.get_ticks_usec() - t_run)
	# Every earlier stretch was trimmed when it was painted or when its disc was laid: rescanning them all for every
	# segment was segments x towns x stretches (11:01 load, 2 fps for minutes in kings_road; SEGV trace clear_in).
	var t_clear := Time.get_ticks_usec()
	for d in _stone_discs:
		if _reaches(d, fresh):
			clear_in(d[0], float(d[1]), false, fresh)
	PerfTools.add("roads.clear_in", Time.get_ticks_usec() - t_clear)


## A stretch's bed noted on the painting it is drawn under (meta beds), so a painting read back lays it again.
func _bed(own: Node3D, p: Vector3, q: Vector3, half: float, ford: bool) -> void:
	if own and own.has_meta("beds"):
		(own.get_meta("beds") as Array).append([p, q, half, ford])


## Whether any stretch from `from` on reaches into town disc `d` ([centre, r]) with its verge: only then is it trimmed.
## `snug`: one that ends within that of the disc's edge doesn't (a kept stretch trimmed there already).
func _reaches(d: Array, from: int, snug := 0.0) -> bool:
	var verge := Data.num("ground", "roads.verge", 2.4) * 0.5
	var c: Vector2 = d[0]
	for i in range(from, _painted.size()):
		var st: Array = _painted[i]
		var p: Vector3 = st[0]
		var q: Vector3 = st[1]
		if Geometry2D.get_closest_point_to_segment(c, Vector2(p.x, p.z), Vector2(q.x, q.z)).distance_to(c) < float(d[1]) + float(st[2]) * verge - snug:
			return true
	return false


## The stretches painted so far: [from, to, width, owner, parent, [its decals]] (clear_in trims them where a town lays
## its setts).
var _painted: Array = []


## One painted stretch from p to q: the verge (painted ground) under the track; its decals.
func _paint_run(p: Vector3, q: Vector3, width: float, owner: String, parent: Node3D) -> Array:
	var made: Array = []
	var c := p.lerp(q, 0.5)
	var len := Vector2(q.x - p.x, q.z - p.z).length() + width
	var at := Vector3(c.x, (p.y + q.y) / 2.0, c.z)
	var yaw := atan2(q.x - p.x, q.z - p.z)
	var fade := 100.0 if width > WIDTH * 0.8 else 40.0
	# A soft grass verge either side, under the track (realm/data/ground.json roads), so it reads as a worn way
	# through the grass (Foundation, Tiny Glade); the track itself warmer.
	var vt: Array = Data.value("ground", "roads.vergeTint", [0.82, 0.86, 0.55, 0.85])
	var t_tex := Time.get_ticks_usec()
	var verge_tex: Texture2D = terrain.tiled(GRASS, 2, roundi(len / width), "sides")
	var track_tex: Texture2D = terrain.tiled(TEX, 2 if width > WIDTH else 1, roundi(len / width), "track")
	PerfTools.add("roads.tex", Time.get_ticks_usec() - t_tex)  # the stretch's two textures (kept, near, or drawn)
	var verge: Decal = terrain.paint(parent if parent else self, verge_tex, at, Vector2(width * Data.num("ground", "roads.verge", 2.4), len), yaw, Color(float(vt[0]), float(vt[1]), float(vt[2]), float(vt[3]) if vt.size() > 3 else 1.0), absf(p.y - q.y) + 3.0, fade)
	verge.sorting_offset = -1.0  # under the track
	made.append(verge)
	made.append(terrain.paint(parent if parent else self, track_tex, at, Vector2(width, len), yaw, earth(owner == "kings"), absf(p.y - q.y) + 3.0, fade))
	return made


## No road painted over a town's laid stone (towns.gd, once its square is paved; round 7: the road into Kingsmere
## ran on over the setts to the square's heart as an olive band of verge and track, whatever the decals' order):
## every stretch reaching into the disc round `centre` (world x/z) of radius `r` is drawn again only outside it,
## a stretch wholly inside goes. Its bed (_paths, on_path) is kept: travellers still walk it.
var _stone_discs: Array = []  # [centre, r] of every town's laid stone so far: a road laid later is trimmed too


## Whether a world point lies on a town's laid stone (its square's setts: clear_in's discs). A road's painted stretch
## ends there; its path runs on for the travellers' routes, but the setts are the square's own ground, where people
## stand (town_life on_lane asks: GoC's square life, Kingsmere's paths' lanes kept the whole square bare).
func in_setts(p: Vector3) -> bool:
	var q := Vector2(p.x, p.z)
	for d in _stone_discs:
		if q.distance_to(d[0]) < float(d[1]):
			return true
	return false
## from: only the stretches from this index on are looked at (a new segment's own); the rest are kept as they are.
func clear_in(centre: Vector2, r: float, remember := true, from := 0) -> void:
	if remember:
		_stone_discs.append([centre, r])
	# A stretch painted under a town's root went with it when the town was rebuilt (its decals too): its record goes now,
	# before anything is painted again under a freed node (clip4: 694 errors; tools/roads_probe.gd).
	if from == 0:
		_painted = _painted.filter(func(st: Array) -> bool: return is_instance_valid(st[4]))
	var verge := Data.num("ground", "roads.verge", 2.4) * 0.5  # the verge's half-width, per unit of track width
	# Only the stretches from `from` on are looked at and rebuilt; the rest stay where they are (copying every earlier
	# stretch for each town's disc made each new stretch ~6 ms once the realm's roads ran to thousands: combined run 8,
	# kings_road.paint every frame of a battle).
	var kept: Array = []
	for st in _painted.slice(from):
		var p: Vector3 = st[0]
		var q: Vector3 = st[1]
		var a := Vector2(p.x, p.z)
		var b := Vector2(q.x, q.z)
		var reach := r + float(st[2]) * verge  # the verge's half-width as well
		if Geometry2D.get_closest_point_to_segment(centre, a, b).distance_to(centre) >= reach - SNUG:  # one trimmed here already stands
			kept.append(st)
			continue
		for d in st[5]:
			if is_instance_valid(d):
				d.queue_free()
		# What lies outside the disc: up to two pieces of p..q.
		var ts: Array = []
		var d2 := b - a
		var aa := d2.dot(d2)
		if aa > 0.0:
			var f := a - centre
			var bb := 2.0 * f.dot(d2)
			var cc := f.dot(f) - reach * reach
			var disc := bb * bb - 4.0 * aa * cc
			if disc > 0.0:
				var sq := sqrt(disc)
				ts = [(-bb - sq) / (2.0 * aa), (-bb + sq) / (2.0 * aa)]
		if ts.size() == 2:
			for piece in [[0.0, float(ts[0])], [float(ts[1]), 1.0]]:
				if float(piece[1]) - float(piece[0]) > 0.02:
					var p2 := p.lerp(q, clampf(float(piece[0]), 0.0, 1.0))
					var q2 := p.lerp(q, clampf(float(piece[1]), 0.0, 1.0))
					if Vector2(q2.x - p2.x, q2.z - p2.z).length() > 0.05:
						kept.append([p2, q2, st[2], st[3], st[4], _paint_run(p2, q2, float(st[2]), String(st[3]), st[4])])
	_painted.resize(from)
	_painted.append_array(kept)
