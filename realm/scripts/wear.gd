extends Node3D
## Paths worn by real feet (Foundation, Manor Lords): where townsfolk and carters
## walk, the grass thins to bare earth; where nobody goes any more it grows back.
## The ground's one wear record (finesse catalogue's shared facts: ground wear),
## later read for snow tracks and mud in rain too.
##
## Terrain3D's own maps hold one value per vertex (a game unit, ~8 m): too coarse
## for a footpath. So the wear is a small image per patch of land people use
## (TILE units square, ~0.5 m a pixel), stamped from the people's positions a few
## times a second on the CPU, uploaded every few seconds, and drawn as a soft
## earth-coloured decal under the roads (the decals the roads and squares use).
## On with realm/data/ground.json wear.on.

const Data := preload("res://scripts/data.gd")
const NavWorld := preload("res://scripts/nav_world.gd")  # the realm's one navigation: a host's track asked of it
static var ON: bool = bool(Data.value("ground", "wear.on", false))

const TILE := 8.0  # game units a patch spans
const PX := 128  # its image's side (TILE units over PX pixels: ~0.5 m a pixel)
var STEP: float = Data.num("ground", "wear.step", 0.012)  # wear a stamp adds (0..1)
var GROW: float = Data.num("ground", "wear.growBack", 0.002)  # wear lost each upload, where nobody walks
var EVERY: float = Data.num("ground", "wear.stampEvery", 0.25)  # seconds between stamps
var UPLOAD: float = Data.num("ground", "wear.uploadEvery", 3.0)  # seconds between uploads
var COLOUR: Color = (func():
	var c: Array = Data.value("ground", "wear.colour", [0.47, 0.38, 0.27])
	return Color(float(c[0]), float(c[1]), float(c[2]))).call()

var terrain: Node3D
var _tiles := {}  # Vector2i -> {img, tex, decal, dirty}
var _stamp_t := 0.0
var _up_t := 0.0
var _was := {}  # a person (instance id) -> where they stood at the last stamp
var WALK: float = Data.num("ground", "wear.walkMin", 0.01)
var STONE: bool = bool(Data.value("ground", "wear.onStone", false))  # wear earth into laid stone too (it read as a mud band across the square)
var _stone: Array = []  # [a, b, half] in the world: each town's paved square, streets and forecourt (towns.gd meta paved)
var _stone_t := -1  # the towns' paving the list was read for (_stone_list's hash; -1: never read)  # moved at least this far (units) since the last stamp to wear the ground


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("wear", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


## The main thread only gathers and applies (Mac 2026-12-03: no calculations on the main thread; wear was up to 73 ms
## a frame): it reads where the people stand and what the realm says (hosts, gates, roads) into a list of wear to lay,
## and a Jobs worker lays it into the patches' bytes (Pixels), grows them back and hands the changed patches back to
## be uploaded. One job out at a time: the Pixels are the worker's while it is out, the main thread's images only
## ever replaced whole from its result (wear_at reads those).
var _px := Pixels.new()
var _ops: Array = []  # wear waiting for the next job: [at] a footprint, [at, r, amount, hold] a soft brush
var _out := false  # a job is out
var _up_due := false  # the next job also grows a patch back and hands the changed patches back
var _people: Array[Node] = []  # the people group as last read (W5)
var _people_ms := -100000
const PEOPLE_MS := 2000


func _process_timed(delta: float) -> void:
	_stamp_t += delta
	_up_t += delta
	if _stamp_t >= EVERY:
		_stamp_t = 0.0
		# Paths, not pads: only feet that moved since the last stamp wear the ground. A man standing at
		# the drill or a stall stamped the same pixels four times a second and wore a 1.5 m square of bare
		# earth under himself (batch 7 review #13: the bailey's figures on brown blob pads).
		var seen := {}
		var now := Time.get_ticks_msec()
		if now - _people_ms >= PEOPLE_MS:  # the group read again every PEOPLE_MS, not on every stamp (W5)
			_people_ms = now
			_people = get_tree().get_nodes_in_group("people")
		for n in _people:
			if not is_instance_valid(n):
				continue
			var p := n as Node3D
			if p and p.is_visible_in_tree() and not p.has_meta("mounted"):
				var id := p.get_instance_id()
				var at := p.global_position
				seen[id] = at
				if _was.has(id) and Vector2(at.x - (_was[id] as Vector3).x, at.z - (_was[id] as Vector3).z).length() >= WALK:
					_ops.append([at])
		_was = seen
	if _up_t >= UPLOAD:
		_up_t = 0.0
		_facts()
		_up_due = true
	if not _out and (_up_due or not _ops.is_empty()):
		_send()


func _send() -> void:
	var ops := _ops
	_ops = []
	var up := _up_due
	_up_due = false
	_out = true
	var px := _px
	var stone: Array = [] if STONE else _stone_list()
	var cfg := {"step": STEP, "grow": GROW, "floor": float(ROADS.get("floor", 0.6))}
	get_node("/root/Jobs").run(func() -> Dictionary: return px.lay(ops, stone, up, cfg), _landed, "wear")  # the Jobs autoload


## A job's changed patches: a new one gets its decal, every one its image replaced whole and uploaded.
func _landed(out: Dictionary) -> void:
	_out = false
	if not is_inside_tree():
		return
	var changed: Dictionary = out.get("changed", {})
	for key: Vector2i in changed:
		var img: Image = changed[key]  # made on the worker (W5): only the upload is the main thread's
		var t: Dictionary = _tiles.get(key, {})
		if t.is_empty():
			_new_tile(key, img)
		else:
			t["img"] = img
			(t["tex"] as ImageTexture).update(img)


# --- the realm's own traffic: hosts and roads (ground.json wear.hosts, wear.roads) ------------------------------
# 03-army: dusty bare earth under the column and its camp, the verges of the roads worn. From the facts, not painted
# on: the hosts in the field as the awareness mirror holds them (every house's: realm armies, from /world's units),
# the land route each one moved by between two readings (land_paths, roads cheap), and Freeciv's roads (rec roads).
var HOSTS: Dictionary = Data.value("ground", "wear.hosts", {})
var ROADS: Dictionary = Data.value("ground", "wear.roads", {})
## The trodden ground at every town gate (WC3, AoE2: a gate opens on a fan of bare earth where every cart and
## walker passes): ground.json wear.gates (out: how far the worn path runs out, half: its half-width at the gate,
## spread: how much wider it fans at its end, worn: how much, hold: grows back no further than this share).
var GATES: Dictionary = Data.value("ground", "wear.gates", {})
var _gates_sig := -1
var _gates_worn := {}  # a gate's place (Vector3i, decimetres) -> true: worn once
var _hosts_was: Array = []  # [owner, world point] of each host at the last reading
var _roads_sig := -1  # the road list's size when last laid
var _road_queue: Array = []  # road links still to wear: [a, its bow, b]


func _facts() -> void:
	var aw: Variant = get_tree().current_scene.get("awareness") if get_tree().current_scene else null
	if aw == null or terrain == null:
		return
	if not HOSTS.is_empty():
		var now: Array = []
		for h in (aw.realm.get_var(&"armies", [], false) as Array):
			var at: Vector3 = terrain.world_pos(float(h["x"]), float(h["y"]))
			var men := float(h.get("men", 0))
			var r := minf(float(HOSTS.get("camp_max", 2.4)), float(HOSTS.get("camp", 0.6)) + float(HOSTS.get("camp_per_men", 0.12)) * sqrt(men))
			_brush(at, r, float(HOSTS.get("step", 0.05)))
			# Where it came from: the nearest of the house's hosts at the last reading, if it has moved since.
			var best: Variant = null
			for w in _hosts_was:
				if int(w[0]) == int(h["owner"]) and (best == null or (w[1] as Vector3).distance_to(at) < (best as Vector3).distance_to(at)):
					best = w[1]
			if best != null and (best as Vector3).distance_to(at) > 0.5 and (best as Vector3).distance_to(at) < float(HOSTS.get("track_most", 24.0)):
				# The route's query asked here (cheap: what has landed) and answered on the job's worker, its bands laid
				# in this op's place (Pixels.lay): answered here, query_path held the frame ~11 ms a host (wear 59 ms
				# at a turn's towns.grow, gate2 2026-12-06; STUDIO_BAR.md S1, GAME_PRACTICES G16).
				_ops.append([TRACK, NavWorld.ask(best, at, &"host"), r * float(HOSTS.get("track", 0.5)), float(HOSTS.get("step", 0.05)) * 3.0])
				tracks_asked += 1
			now.append([int(h["owner"]), at])
		_hosts_was = now
	if not GATES.is_empty() and Engine.has_meta("stone_walls"):
		var walls: Node = Engine.get_meta("stone_walls")
		var gs: Array = walls.gates() if is_instance_valid(walls) and walls.has_method("gates") else []
		if gs.size() != _gates_sig:
			_gates_sig = gs.size()
			var out := float(GATES.get("out", 3.0))
			var half := float(GATES.get("half", 0.5))
			var worn := float(GATES.get("worn", 0.6))
			for g in gs:
				var at: Vector3 = g[0]
				var n: Vector3 = g[1]
				var gk := Vector3i((at * 10.0).round())
				if _gates_worn.has(gk):
					continue  # worn already: towns load one by one, and each new gate had every gate worn again (207 ms)
				_gates_worn[gk] = true
				_brush(at, half * 1.4, worn, true)
				var k := 4
				for i in k:
					var a := at + n * (out * float(i) / k)
					var b := at + n * (out * float(i + 1) / k)
					_band(a, b, half * lerpf(1.0, float(GATES.get("spread", 1.8)), float(i + 1) / k), worn * (1.0 - 0.5 * float(i) / k), true)
	if not ROADS.is_empty():
		var roads: Array = aw.rec("roads", [])
		if roads.size() != _roads_sig:
			_roads_sig = roads.size()
			_road_queue.clear()
			var on := {}
			for r in roads:
				on[Vector2i(int(r[0]), int(r[1]))] = true
			for t: Vector2i in on:
				for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, -1)]:
					if on.has(t + d):
						_road_queue.append([t, t + d])  # its points and bow worked out as it is laid, below
		# A few road links each reading, never the whole network in one frame: each link's world points and bow too
		# (worked out for every link when the roads changed, they were the rest of a turn's wear frame; G1, G6).
		var w := float(ROADS.get("width", 0.5))
		for i in mini(int(ROADS.get("per_reading", 12)), _road_queue.size()):
			var e: Array = _road_queue.pop_back()
			var a: Vector3 = terrain.world_pos(e[0].x, e[0].y)
			var b: Vector3 = terrain.world_pos(e[1].x, e[1].y)
			var bow: Vector3 = terrain.paths.road_bow(a, b)
			_band(a, bow, w, float(ROADS.get("worn", 0.45)), true)
			_band(bow, b, w, float(ROADS.get("worn", 0.45)), true)


## Wear along a segment, `half` units either side, soft at its edges; `hold` also raises the patch's floor there (a
## road's verges stay worn: growing back stops at the floor). Laid by the next job.
func _band(a: Vector3, b: Vector3, half: float, amount: float, hold: bool) -> void:
	band_ops(a, b, half, amount, hold, _ops)


## A band's soft brushes appended to `out` ([at, r, amount, hold] each): the one recipe, on the main thread (_band)
## and on the job's worker (Pixels.lay, a host's track).
static func band_ops(a: Vector3, b: Vector3, half: float, amount: float, hold: bool, out: Array) -> void:
	var n := maxi(1, ceili(a.distance_to(b) / maxf(half * 0.7, 0.1)))
	for i in n + 1:
		out.append([a.lerp(b, float(i) / n), half, amount / sqrt(float(n) * 0.2 + 1.0), hold])


## A host's track as an op: [TRACK, its route's query (NavWorld.ask, null while the map can't answer), half, amount].
## The job answers the query (NavWorld.answer, safe on any thread) and lays the route's bands in the op's place.
const TRACK := &"track"
var tracks_asked := 0  # tracks handed to the jobs (the probe: tools/wear_tracks_probe.gd)
static var tracks_answered := 0  # routes answered on a worker (the probe: none on the main thread)
static var tracks_answered_main := 0
static func track_ops(op: Array, out: Array) -> void:
	if OS.get_thread_caller_id() == OS.get_main_thread_id():
		tracks_answered_main += 1
	else:
		tracks_answered += 1
	var route: PackedVector3Array = NavWorld.answer(op[1])
	for i in route.size() - 1:
		band_ops(route[i], route[i + 1], float(op[2]), float(op[3]), false, out)


## Soft round wear, `r` units across its radius, strongest at its middle, never into laid stone. Laid by the next job.
func _brush(at: Vector3, r: float, amount: float, hold := false) -> void:
	_ops.append([at, r, amount, hold])


## How worn the ground is at a world point, 0..1 (snow tracks and mud read this).
func wear_at(at: Vector3) -> float:
	var key := Vector2i(floori(at.x / TILE), floori(at.z / TILE))
	if not _tiles.has(key):
		return 0.0
	var x := clampi(int((at.x / TILE - key.x) * PX), 0, PX - 1)
	var y := clampi(int((at.z / TILE - key.y) * PX), 0, PX - 1)
	return (_tiles[key]["img"] as Image).get_pixel(x, y).a


## A patch's decal (main thread, from a job's result): its image, white, how worn, drawn tinted the earth's colour.
func _new_tile(key: Vector2i, img: Image) -> void:
	var tex := ImageTexture.create_from_image(img)
	var centre := Vector3((key.x + 0.5) * TILE, 0.0, (key.y + 0.5) * TILE)
	centre.y = terrain.height_at(centre.x, centre.z) if terrain else 0.0
	var decal: Decal = terrain.paint(self, tex, centre, Vector2(TILE, TILE), 0.0, COLOUR, 12.0, 120.0)
	decal.sorting_offset = -2.0  # under the roads, the squares and their verges
	_tiles[key] = {"img": img, "tex": tex, "decal": decal}


## Each town's laid stone as [a, b, half] in the world (towns.gd _note_paved): handed to the job, which wears no earth
## into setts. Read again only when the towns or their paving changed (P9: each root, where it stands and how many
## stretches it has paved; _note_paved only appends), never every 5 s whatever had changed.
func _stone_list() -> Array:
	var sig := []
	for t in get_tree().get_nodes_in_group("town_roots"):
		sig.append([t.get_instance_id(), (t as Node3D).global_position, ((t as Node3D).get_meta("paved", []) as Array).size()])
	var h := hash(sig)
	if _stone_t < 0 or h != _stone_t:
		_stone_t = h
		_stone = []  # a new list: the job last sent still reads the old one
		for t in get_tree().get_nodes_in_group("town_roots"):
			var o := Vector2((t as Node3D).global_position.x, (t as Node3D).global_position.z)
			for p in (t as Node3D).get_meta("paved", []):
				_stone.append([o + (p[0] as Vector2), o + (p[1] as Vector2), float(p[2])])
	return _stone


## One patch's bytes, worker side: written in place through its own methods (a PackedByteArray read out of a
## Dictionary is a copy, and writing that copy copied the whole patch for every pixel).
class Patch extends RefCounted:
	var data := PackedByteArray()  # luminance-alpha: white, how worn
	var floor_ := PackedByteArray()  # the least wear each pixel keeps (a road's verges)
	var dirty := true

	func _init() -> void:
		data.resize(PX * PX * 2)
		for i in PX * PX:
			data[i * 2] = 255
		floor_.resize(PX * PX)

	func add(x: int, y: int, k: float) -> void:
		var i := (y * PX + x) * 2 + 1
		data[i] = mini(255, data[i] + int(round(k * 255.0)))
		dirty = true

	func hold(x: int, y: int, v: int) -> void:
		floor_[y * PX + x] = maxi(floor_[y * PX + x], v)

	func grow(less: int) -> void:
		for i in range(1, data.size(), 2):
			if data[i] > 0:
				data[i] = maxi(floor_[i >> 1], data[i] - less)
		dirty = true


## The wear's patches, laid on a Jobs worker (one job at a time owns them): footprints and brushes, a patch grown
## back a little each upload, the changed patches handed back as copies.
class Pixels extends RefCounted:
	const Wear := preload("res://scripts/wear.gd")  # band_ops and track_ops, shared with the main thread's path
	var tiles := {}  # Vector2i -> Patch
	var order: Array[Vector2i] = []
	var next := 0

	func lay(ops: Array, stone: Array, up: bool, cfg: Dictionary) -> Dictionary:
		for op: Array in ops:
			if op[0] is StringName:  # a host's track: its route answered here, its bands laid where the op stood
				var bands: Array = []
				Wear.track_ops(op, bands)
				for b: Array in bands:
					_op(b, stone, cfg)
			else:
				_op(op, stone, cfg)
		var changed := {}
		if not up:
			return {"changed": changed}
		var grow := float(cfg["grow"])
		if grow > 0.0 and not order.is_empty():
			next = (next + 1) % order.size()
			(tiles[order[next]] as Patch).grow(int(grow * 255.0 * order.size()) + 1)  # its share since its last turn
		for key: Vector2i in tiles:
			var t: Patch = tiles[key]
			if t.dirty:
				changed[key] = Image.create_from_data(PX, PX, false, Image.FORMAT_LA8, t.data)  # copies the bytes
				t.dirty = false
		return {"changed": changed}

	func _op(op: Array, stone: Array, cfg: Dictionary) -> void:
		var at: Vector3 = op[0]
		if _on_stone(at, stone):
			return
		if op.size() == 1:
			_stamp(at, float(cfg["step"]))
		else:
			_brush(at, float(op[1]), float(op[2]), bool(op[3]), float(cfg["floor"]))

	func _tile(key: Vector2i) -> Patch:
		var t: Patch = tiles.get(key)
		if t == null:
			t = Patch.new()
			tiles[key] = t
			order.append(key)
		return t

	func _stamp(at: Vector3, step: float) -> void:
		var key := Vector2i(floori(at.x / TILE), floori(at.z / TILE))
		var t := _tile(key)
		var cx := int((at.x / TILE - key.x) * PX)
		var cy := int((at.z / TILE - key.y) * PX)
		# A footprint a pixel or two across, strongest in the middle.
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var x := cx + dx
				var y := cy + dy
				if x < 0 or y < 0 or x >= PX or y >= PX:
					continue
				t.add(x, y, step * (1.0 if dx == 0 and dy == 0 else 0.4))

	func _brush(at: Vector3, r: float, amount: float, hold: bool, floor_k: float) -> void:
		var rp := maxi(1, int(r / TILE * PX))
		for oy in range(-rp, rp + 1, 1):
			for ox in range(-rp, rp + 1, 1):
				var d := Vector2(ox, oy).length() / float(rp)
				if d > 1.0:
					continue
				var p := at + Vector3(float(ox) / PX * TILE, 0.0, float(oy) / PX * TILE)
				var key := Vector2i(floori(p.x / TILE), floori(p.z / TILE))
				var t := _tile(key)
				var x := clampi(int((p.x / TILE - key.x) * PX), 0, PX - 1)
				var y := clampi(int((p.z / TILE - key.y) * PX), 0, PX - 1)
				var k := amount * (1.0 - d * d)
				t.add(x, y, k)
				if hold:
					t.hold(x, y, int(minf(1.0, k * 2.0) * 255.0 * floor_k))

	static func _on_stone(at: Vector3, stone: Array) -> bool:
		var q := Vector2(at.x, at.z)
		for p in stone:
			if q.distance_to(Geometry2D.get_closest_point_to_segment(q, p[0], p[1])) <= float(p[2]):
				return true
		return false
