extends Node
## The realm's one navigation (Mac 2026-11-15: "replace our hand-written where-can-a-body-go systems with the engine's"):
## Godot's NavigationServer3D and its Recast baker, the block Unity, Unreal and Godot games all stand on. One navigation
## map per body size (Godot's way for agents of different widths: ground.json nav.bodies walk, wide, host, engine) and one for
## the ships (nav.water), each made of chunks of nav.chunk world units, baked on worker threads and kept (kept.gd).
##
## A land chunk is baked from the land itself (Terrain3D's generate_nav_mesh_source_geometry: its triangles), less the
## sea, the lakes and the rivers' drawn water (terrain.gd: below the waterline, a Lake tile, in_river; a road's ford is
## open), less every slope steeper than nav.slope (Recast's own walkable slope), with everything standing carved out,
## grown by the body's radius: ground.gd obstacle_shapes, the engine's own shapes (a town's and a place's pieces, the
## woods' trunks, camps, the ground hosts and engines hold while they stand; a hedged field is walked). It is three
## layers at three travel costs: the ways (a town's streets, square and footpaths; the roads; cost 1), the open land
## (nav.open_cost) and, for a cart's or a host's map, a river's water where no road fords it (nav.river_cost). A water
## chunk is the sea and lakes deeper than nav.water.draft under the waterline, kept a hull's half beam off the shore.
##
## Kept: each chunk layer is written as its navmesh's vertices and polygons (plain bytes) under kept/nav, named by a hash of what it
## was baked from (the land's triangles, what stands, the ways); a restart reads it back instead of baking. A chunk is
## baked afresh only where what it is made of changed (terrain.ground_changed, a town's layout, a wood felled, a road
## laid, a host's ground) and has then held still nav.settle seconds from its LAST change (a debounce: a town rising
## step by step, a road painting stretch by stretch, is baked once when it stops, or every nav.settle_most seconds while
## it never does); until then its old mesh answers. Moving bodies don't rebake anything: they avoid each other with the
## server's RVO (agents and obstacles on the walk map, mover.gd); held ground is carved only once it stands (_hold).
## Bakes back from the workers are laid on their maps together, at most once every nav.land_every seconds: each region's
## new mesh makes the server rebuild its map's edge connections on its next sync (the physics step), so they come in one.
##
## Every route asks here (path(), query_path: thread-safe, so the roads route on a worker), through mover.gd.

const Data := preload("res://scripts/data.gd")
const Kept := preload("res://scripts/kept.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const WorldClock := preload("res://scripts/world_clock.gd")
const Ground := preload("res://scripts/ground.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const Jobs := preload("res://scripts/jobs.gd")  # the chunk bakes, reads and packs on workers (Jobs.start)
const WorldStore := preload("res://scripts/world_store.gd")  # the pack is restored; only the realm's edits rebuild a chunk

const LAND_KINDS: Array[StringName] = [&"host", &"wide", &"walk", &"engine"]  # baked in this order: the roads and hosts first
const WATER: StringName = &"water"
const LAYERS: Array[StringName] = [&"ways", &"open", &"river"]
const PARTITIONS := {"watershed": NavigationMesh.SAMPLE_PARTITION_WATERSHED, "monotone": NavigationMesh.SAMPLE_PARTITION_MONOTONE, "layers": NavigationMesh.SAMPLE_PARTITION_LAYERS}
const BLOCKING_CLAIMS := ["host", "body", "engine"]  # held ground carved out of the maps (ground.gd claims) once it stands

static var terrain: Node3D  # terrain.gd: the land, its water and its Terrain3D
static var roads: Node  # roads.gd: the ways laid between towns (segments())
static var _maps := {}  # kind -> map RID
static var _cells := {}  # kind -> the map's cell size
static var _chunks := {}  # kind -> {chunk: {regions: {layer: RID}, sig, want, seen_at, out, landed}}
static var _all: Array[Vector2i] = []  # every chunk of the realm
## Chunks to judge (_watch): what one is made of changed (ground.gd's changed cells, the roads' and the towns' ways by
## cell, the land, held ground carved or let go), or a bake of it landed. Nothing in it, the watch does nothing: no
## round-robin over the realm (2026-12-04 frame report: nav_world.watch and .shapes peaks of 140 ms a frame).
static var _dirty := {}
static var _wake := {}  # chunk -> when (s) it is judged again: differing, waiting out its settle (_judge)
static var _roads_seen := -1  # roads.version when the roads' cells were last compared
static var _roads_revs := {}  # cell -> the roads' change count there as last seen
static var _towns_at := -1.0e9  # when the towns' layouts were last looked at (s)
static var _deferred := {}  # chunk -> since when (s) its judging waits for ground.gd to read what was set down over it
static var _queue: Array = []  # [kind, chunk] waiting for a worker
static var _queued := {}  # the same jobs as a set: [kind, chunk] -> true (_judge asked _queue.has, a walk of 4,830 jobs per kind per chunk)
static var _out := 0  # bakes on workers now
static var _done: Array = []  # bakes back from workers: [kind, chunk, sig, {layer: NavigationMesh}, worker usec, gen]
static var _landing: Array = []  # those taken off the workers, waiting to be laid on their maps together (_land_done)
static var _landed_at := -1.0e9  # when bakes were last laid on their maps (ms)
static var landings := 0  # how many times bakes were laid on their maps (each a map rebuild on the server's next sync)
static var _lock := Mutex.new()
static var _pending := {}  # kind -> chunks not yet landed once
static var _await := {}  # kind -> {regs: [[region, its iteration when set]], map_at: the map's iteration once all were built}
static var _answers := {}  # kind -> true once the map answers for every chunk (read on any thread)
static var _land_rev := {}  # chunk -> how many times its land was changed (terrain.ground_changed)
static var _town_polys := {}  # root instance id -> [signature, the cells its ways were kept in]
static var _town_cells := {}  # cell (Vector2i, the chunk) -> {root instance id: [world way poly]}: the towns' ways by cell
static var _town_rev := {}  # cell (Vector2i) -> how many times the towns' ways over it changed
static var _towns_read_at := -1  # the frame the towns' layouts were last looked at (_index_towns)
static var _faces_kept := {}  # chunk -> [its land's change count, its LandFaces]: the chunks baked lately (_faces)
static var _faces_order: Array = []  # those chunks, the least lately baked first
const FACES_KEPT := 24
static var _base := {}  # chunk -> [what it was read at (key), its base signature, obstacles, ways, parts, the frame it came back]: read again only on change
static var _reads := {}  # chunk -> true: what stands over it out being read on a worker (_read_base)
static var _read_back: Array = []  # reads back from the workers: [chunk, its base as _base keeps it, gen]
static var _land_sigs := {}  # chunk -> [its land's change count, _land_sig]: the heights asked again only when the land changed
static var _still := {}  # claim id -> [its outline when last seen, since when (s) it has held it]
static var _carved := {}  # claim id -> true: held still nav.hold_still seconds, so carved out of the maps
static var _still_at := 0.0  # when the claims were last looked over (_hold, on the game's clock)
static var _waiting := {}  # claim id -> true: standing, not yet carved (held still less than nav.hold_still)
static var _started := false
## Restore, then edit (world_store.gd): a map laid from the pack is never judged against what stands as the realm is
## restored round it (towns streaming in, roads read back, ground read); a chunk is judged only once the realm edits
## it: a town changed or gone (awareness.gd record_changed after the first /world), a road laid once the roads stand,
## or held ground (claims, _hold). _from_pack: the maps came from the pack; _open: chunk -> until when (s) an edit
## keeps it open to change.
static var _from_pack := false
static var _open := {}
static var _aw: Node = null  # the store (awareness.gd) whose record changes are the realm's edits
static var _synced := false  # the first /world is in: from now a town's change is an edit, not the opening
static var _road_tiles := {}  # the bridge's road tiles as last synced (Vector2i -> true): a road laid or lost is an edit
static var _gen := 0  # a start's number: a bake still out from an earlier one is dropped when it comes back
static var baked := 0  # chunk layers Recast baked since start (a restart with everything kept bakes none)
static var judged := 0  # chunks the watch judged since start (tools/nav_quiet_probe.gd: none in a quiet frame)
static var gathered := 0  # chunks whose standing shapes were gathered on the main thread since start
static var read_back := 0  # chunk layers read back from their kept files


## Lets every map and region go and forgets what was baked (a new realm; tools/nav_probe.gd's second start).
static func stop() -> void:
	for kind in _chunks:
		for c in _chunks[kind]:
			for reg in (_chunks[kind][c]["regions"] as Dictionary).values():
				NavigationServer3D.free_rid(reg)
	for m in _maps.values():
		NavigationServer3D.free_rid(m)
	if terrain and is_instance_valid(terrain) and terrain.ground_changed.is_connected(_on_ground_changed):
		terrain.ground_changed.disconnect(_on_ground_changed)
	_maps.clear()
	_chunks.clear()
	_pending.clear()
	_await.clear()
	_answers.clear()
	_queue.clear()
	_queued.clear()
	_landing.clear()
	_edited = 0
	_landed_at = -1.0e9
	landings = 0
	_town_polys.clear()
	_town_cells.clear()
	_town_rev.clear()
	_towns_read_at = -1
	_land_rev.clear()
	_base.clear()
	_reads.clear()
	_lock.lock()
	_read_back.clear()
	_lock.unlock()
	_land_sigs.clear()
	_still.clear()
	_carved.clear()
	_faces_kept.clear()
	_faces_order.clear()
	_dirty.clear()
	_wake.clear()
	_deferred.clear()
	_roads_seen = -1
	_roads_revs.clear()
	_towns_at = -1.0e9
	_waiting.clear()
	_all.clear()
	_started = false
	_from_pack = false
	_open.clear()
	_synced = false
	_road_tiles.clear()
	if _aw and is_instance_valid(_aw):
		if _aw.record_changed.is_connected(_on_record):
			_aw.record_changed.disconnect(_on_record)
		if _aw.synced.is_connected(_on_synced):
			_aw.synced.disconnect(_on_synced)
	_aw = null
	_out = 0
	_gen += 1
	baked = 0
	read_back = 0
	judged = 0
	gathered = 0


## Starts the navigation once the land is built (main.gd): every chunk of every map queued for its bake (or its kept
## file), and the land watched for change.
static func start(land: Node3D, ways: Node) -> void:
	terrain = land
	roads = ways
	if _started:
		return
	_started = true
	Kept.code()  # the kept fingerprint, made on the main thread before any worker asks for a path
	var chunk := _chunk_size()
	var span := Vector2(float(land.width) * land.TILE, float(land.height) * land.TILE)
	_all.clear()
	for cz in ceili(span.y / chunk):
		for cx in ceili(span.x / chunk):
			_all.append(Vector2i(cx, cz))
	for kind in [WATER] + LAND_KINDS:
		var map := NavigationServer3D.map_create()
		var cell := _cell(kind)
		NavigationServer3D.map_set_cell_size(map, cell)
		NavigationServer3D.map_set_cell_height(map, _cell_height())
		NavigationServer3D.map_set_edge_connection_margin(map, cell * 2.5)
		NavigationServer3D.map_set_link_connection_radius(map, cell * 2.5)
		NavigationServer3D.map_set_active(map, true)
		_maps[kind] = map
		_cells[kind] = cell
		_chunks[kind] = {}
		_pending[kind] = {}
		for c in _all:
			_chunks[kind][c] = {"regions": {}, "sig": "", "want": "", "seen_at": 0.0, "out": false, "landed": false}
			_pending[kind][c] = true
	land.ground_changed.connect(_on_ground_changed)
	Ground._sp()  # Ground's frame tick lays what its keepers forget (nav no longer lays it on the ask); its changes come back as cells_changed
	Ground.cells_changed.clear()  # what stood before this start is in the first look over every chunk
	for id in Ground._claims:
		Ground.claims_changed[id] = true  # held ground already standing is looked at once (_hold)
	if not Kept.baking:
		preload("res://scripts/perf_tools.gd").loose("nav_world", _sweep_chunk_files, false, "nav sweep")
	var pack := reign_pack_path()
	if pack == "" or not FileAccess.file_exists(pack):
		pack = pack_path()
	if not Kept.baking and FileAccess.file_exists(pack):
		# Build once, load only: the bake's whole navigation for this land, every chunk of every map, laid from one file
		# on a worker (no Recast, nothing read off the ground just to name a file). Launch 2026-11-20: ~90 s of chunk
		# bakes after Continue before the roads' map answered; the watch rebakes only what changes after.
		# The pack is the truth (docs/perf/WORLD_LOAD_DESIGN.md): no chunk is judged against what stands as the realm
		# is restored round it, only when the realm edits it (_on_record, the roads, held ground: _open).
		for kind in _chunks:
			for c in _all:
				_chunks[kind][c]["out"] = true
				_out += 1
		_from_pack = true
		var main: Node = land.get_parent()
		_aw = main.get("awareness") if main else null
		if _aw:
			_aw.record_changed.connect(_on_record)
			_aw.synced.connect(_on_synced)
		preload("res://scripts/perf_tools.gd").loose("nav_world", _unpack.bind(_gen, pack, _chunks.keys(), _all.duplicate()), false, "nav pack")  # copies: stop() clears both while it may still run
		return
	for c in _all:
		_dirty[c] = true  # no pack (the bake, a probe): each chunk judged, so baked
	for kind in [WATER] + LAND_KINDS:
		for c in _all:
			_enqueue([kind, c])


static func _enqueue(job: Array) -> void:
	if not _queued.has(job):
		_queued[job] = true
		_queue.append(job)


## The chunk files an older game wrote one by one (never read since the pack), gone from the player's folder.
static func _sweep_chunk_files() -> void:
	var dir := Kept.USER + "nav/"
	if not DirAccess.dir_exists_absolute(dir):
		return
	for f in DirAccess.get_files_at(dir):
		if not f.begins_with("pack_"):
			DirAccess.remove_absolute(dir + f)


## Where the bake keeps this land's whole navigation (by the land's fingerprint, terrain.gd land_key).
static func pack_path() -> String:
	return Kept.path("nav", "pack_" + String(terrain.land_key()).md5_text().substr(0, 12), "bin")


## Where this reign keeps its own navigation once its ground has moved on from the bake's (towns grown, roads laid):
## the player's folder, by the land and the reign. "" while no reign is known (the bake, a probe).
static func reign_pack_path() -> String:
	var st: Variant = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	var r: Variant = st.rec("reign", {}) if st else {}
	var id := str((r as Dictionary).get("id", "")) if r is Dictionary and (r as Dictionary).get("id") != null else ""
	if id == "":
		return ""
	return Kept.USER + "nav/pack_%s_%s_%s.bin" % [String(terrain.land_key()).md5_text().substr(0, 12), id.validate_filename(), Kept.code()]


## Every map's every chunk as it stands now (its layers and what they were baked from), written in one file (tools/bake.gd,
## once the maps have settled with the realm's towns and roads). How many chunk layers it holds.
static func write_pack(path := "") -> int:
	return _write_snapshot(_snapshot(), pack_path() if path == "" else path)


## What write_pack writes, taken on the main thread: each chunk's signature, its layers' meshes (never changed once
## baked, so a worker may read them) and what each input hashed to (_why): a chunk laid from the pack and later found
## to differ names which input moved (2026-12-03: every rebake of a packed chunk counted only as nav_world.why.start).
static func _snapshot() -> Dictionary:
	var snap := {}
	for kind: StringName in _chunks:
		var per := {}
		for c: Vector2i in _chunks[kind]:
			var ch: Dictionary = _chunks[kind][c]
			per[c] = [String(ch["sig"]), (ch.get("meshes", {}) as Dictionary).duplicate(), (ch.get("from", {}) as Dictionary).duplicate()]
		snap[kind] = per
	return snap


static func _write_snapshot(snap: Dictionary, path: String) -> int:
	var out := {}
	var n := 0
	for kind: StringName in snap:
		var per := {}
		for c: Vector2i in snap[kind]:
			var e: Array = snap[kind][c]
			var layers := {}
			for layer: StringName in e[1]:
				var nm: NavigationMesh = e[1][layer]
				var polys: Array = []
				for i in nm.get_polygon_count():
					polys.append(nm.get_polygon(i))
				layers[String(layer)] = [nm.get_vertices(), polys]
				n += 1
			per[c] = [String(e[0]), layers, e[2]]
		out[String(kind)] = per
	Kept.keep_bytes(path, var_to_bytes(out), true)  # the bake's pack, or the reign's own after its edits (_write_reign_pack)
	return n


## On a worker: the pack at `path` handed back chunk by chunk as if each were just baked (_land_done lays them).
static func _unpack(gen: int, path: String, kinds: Array, every: Array[Vector2i]) -> void:
	var t0 := Time.get_ticks_usec()
	var data: Variant = bytes_to_var(FileAccess.get_file_as_bytes(path))
	var got := {}
	if data is Dictionary:
		for kind_s: String in data:
			var kind := StringName(kind_s)
			if not kinds.has(kind):
				continue
			for c: Vector2i in data[kind_s]:
				var e: Array = data[kind_s][c]
				var layers := {}
				for layer_s: String in e[1]:
					var nm := _recast(kind, c)
					nm.vertices = e[1][layer_s][0]
					for poly: PackedInt32Array in e[1][layer_s][1]:
						nm.add_polygon(poly)
					layers[StringName(layer_s)] = nm
				got[[kind, c]] = true
				_lock.lock()
				read_back += layers.size()
				PerfTools.read("nav")  # the load inventory
				_done.append([kind, c, String(e[0]), layers, 0, gen, true, e[2] if e.size() > 2 else {}])
				_lock.unlock()
	# A chunk the pack lacks (a map added since the bake): named at the opening and left unbaked (_dispatch:
	# WorldStore.missing): play never bakes what the pack should hold.
	_lock.lock()
	for kind in kinds:
		for c in every:
			if not got.has([kind, c]):
				_done.append([kind, c, "", {}, 0, gen])
	_lock.unlock()
	print_verbose("NAV pack %d chunks in %d ms" % [got.size(), (Time.get_ticks_usec() - t0) / 1000])


## Whether every map has every chunk laid and the watch has looked the realm over since with nothing left to bake.
static func settled() -> bool:
	if not _started:
		return false
	_collect()
	if not _queue.is_empty() or _out > 0 or not _landing.is_empty() or not _reads.is_empty() or not _dirty.is_empty() or not _wake.is_empty():
		return false
	for kind in _pending:
		if not (_pending[kind] as Dictionary).is_empty():
			return false
	return true


static func _chunk_size() -> float:
	return Data.num("ground", "nav.chunk", 16.0)


static func _cell(kind: StringName) -> float:
	if kind == WATER:
		return Data.num("ground", "nav.water.cell", 0.1)
	return Data.num("ground", "nav.bodies.%s.cell" % kind, 0.05)


static func radius(kind: StringName) -> float:
	if kind == WATER:
		return Data.num("ground", "nav.water.radius", 0.3)
	return Data.num("ground", "nav.bodies.%s.radius" % kind, 0.05)


static func _cell_height() -> float:
	return 0.01


# --- asking ----------------------------------------------------------------------------------------------------------

## The navigation map of a body kind (walk, wide, host, water); an invalid RID before start().
static func map(kind: StringName) -> RID:
	return _maps.get(kind, RID())


## Whether `kind`'s map answers for every chunk: each baked or read back once, its region built (the server builds
## regions and maps asynchronously) and a map iteration made since that holds them all.
static func ready(kind: StringName) -> bool:
	return bool(_answers.get(kind, false))


## On the main thread: a map whose every chunk has landed waits for its regions' builds (the server builds regions and
## maps asynchronously), then for two map iterations after that: the first may have begun before the last region was
## built, the second began after, so it holds them all (or the first, when no other followed it nav.confirm_frames). Godot's own counters (region and map iteration ids), a few
## cheap calls a frame. (It asked the map's nearest point to each region's middle every frame before: a regiment's
## carved block over a middle never passed, and the ask ran on every region forever, 275 ms a frame in a battle.)
static func _confirm() -> void:
	for kind in _await.keys():
		var w: Dictionary = _await[kind]
		var map_rid: RID = _maps[kind]
		if int(w["map_at"]) < 0:
			var regs: Array = w["regs"]
			if regs.all(func(e: Array) -> bool: return NavigationServer3D.region_get_iteration_id(e[0]) > int(e[1])):
				w["map_at"] = NavigationServer3D.map_get_iteration_id(map_rid)
			continue
		var it := NavigationServer3D.map_get_iteration_id(map_rid)
		if it != int(w.get("seen", -1)):
			w["seen"] = it
			w["still"] = 0
		w["still"] = int(w["still"]) + 1
		# A region built while an iteration was under way leaves the map dirty, so another follows at once; an
		# iteration that stood still a while (nav.confirm_frames) after the regions were built holds them: a built
		# region dirties its map, so had they been left out a new iteration would have come. 2026-12-03 bake: every
		# map stood at its map_at with all regions built for 3,000+ frames and was never called ready (the old rule
		# asked for one iteration more, which comes only if something else changes), so the roads waited ~250 s.
		if it >= int(w["map_at"]) + 2 or int(w["still"]) >= int(Data.num("ground", "nav.confirm_frames", 30)):
			_await.erase(kind)
			_answers[kind] = true


## The way from `from` to `to` (world) on `kind`'s map: Godot's query on the navmesh, the corridor pulled straight
## (funnel), from the navmesh point nearest `from` to the one nearest `to`. Empty while the map isn't ready. Safe on
## any thread (NavigationServer3D's map queries are).
static func path(from: Vector3, to: Vector3, kind: StringName = &"walk") -> PackedVector3Array:
	return answer(ask(from, to, kind))


## The query for path() from `from` to `to` on `kind`'s map, or null while the map can't answer it: on the main thread
## (it reads what has landed), cheap. A route needs the ground it crosses, not the whole realm (Mac 2026-11-16, the field
## battle: every foot block stood 24 s with an empty route while far chunks were still baking): the chunks under its
## start and end have landed. `landed`: path_landed's query instead (only the chunk under `from` need have landed).
## answer() runs it on any thread: mover.gd asks its routes on WorkerThreadPool (Godot's profiler in play, Mac
## 2026-11-19: query_path on the main thread, 11 ms a call, 43 ms a frame).
static func ask(from: Vector3, to: Vector3, kind: StringName = &"walk", landed := false) -> NavigationPathQueryParameters3D:
	if not _maps.has(kind):
		return null
	if landed:
		if not _chunk_landed(from, kind):
			return null
	elif not ready(kind) and not (_chunk_landed(from, kind) and _chunk_landed(to, kind)):
		return null
	var q := NavigationPathQueryParameters3D.new()
	q.map = _maps[kind]
	q.start_position = from
	q.target_position = to
	q.pathfinding_algorithm = NavigationPathQueryParameters3D.PATHFINDING_ALGORITHM_ASTAR
	q.path_postprocessing = NavigationPathQueryParameters3D.PATH_POSTPROCESSING_CORRIDORFUNNEL
	q.simplify_path = false  # the funnel's corners are the route; simplifying cut them into what stands
	return q


## The way a query asks for (Godot's query on the navmesh, the corridor pulled straight), empty for none. Safe on any
## thread: it touches only the server (NavigationServer3D's map queries are thread-safe), nothing of ours.
static func answer(q: NavigationPathQueryParameters3D) -> PackedVector3Array:
	if q == null:
		return PackedVector3Array()
	var r := NavigationPathQueryResult3D.new()
	NavigationServer3D.query_path(q, r)
	return r.path


## The route from `from` toward `to` over what of `kind`'s map has landed, as soon as the chunk under `from` has: to
## `to`, or to the nearest point to it the landed map holds (a mark on ground still streaming). mover.gd walks it when
## path() can't answer yet, then asks again from its end.
static func path_landed(from: Vector3, to: Vector3, kind: StringName = &"walk") -> PackedVector3Array:
	return answer(ask(from, to, kind, true))


## Whether the chunk under `p` (world) has its first mesh on `kind`'s map (baked or read back once).
static func _chunk_landed(p: Vector3, kind: StringName) -> bool:
	if not _chunks.has(kind):
		return false
	var chunk := _chunk_size()
	var c := Vector2i(floori(p.x / chunk), floori(p.z / chunk))
	return (_chunks[kind] as Dictionary).has(c) and not (_pending.get(kind, {}) as Dictionary).has(c)


## The point of `kind`'s map nearest `p` (world); `p` itself while the map isn't ready.
static func closest(p: Vector3, kind: StringName = &"walk") -> Vector3:
	if not ready(kind):
		return p
	return _nearest(p, kind)


## The map's point nearest `p`, asked of the chunks round it ring by ring (Godot's region_get_closest_point: one
## chunk's polygons), not of the whole map: map_get_closest_point walks every polygon of the realm, 8 ms a call
## (Godot's profiler in play, Mac 2026-11-19: 58 ms of a frame on 7 calls). A ring is enough once the nearest found
## lies nearer than any chunk beyond it can be; ground with no map within nav.closest_rings chunks asks the map.
static func _nearest(p: Vector3, kind: StringName) -> Vector3:
	var chunk := _chunk_size()
	var at := Vector2i(floori(p.x / chunk), floori(p.z / chunk))
	var chunks: Dictionary = _chunks.get(kind, {})
	var best := Vector3.ZERO
	var best_d := INF
	for r in int(Data.num("ground", "nav.closest_rings", 3)) + 1:
		for dx in range(-r, r + 1):
			for dz in range(-r, r + 1):
				if maxi(absi(dx), absi(dz)) != r:
					continue  # this ring's edge only: the inner rings were asked
				var ch: Dictionary = chunks.get(at + Vector2i(dx, dz), {})
				for reg in (ch.get("regions", {}) as Dictionary).values():
					var q := NavigationServer3D.region_get_closest_point(reg, p)
					var d := q.distance_squared_to(p)
					if d < best_d:
						best_d = d
						best = q
		# Anything in a farther ring lies at least r chunks' widths (less p's offset in its own chunk) away.
		if best_d < INF and sqrt(best_d) <= float(r) * chunk - maxf(absf(p.x - (at.x + 0.5) * chunk), absf(p.z - (at.y + 0.5) * chunk)) + chunk * 0.5:
			return best
	return NavigationServer3D.map_get_closest_point(_maps[kind], p) if best_d == INF else best


## Whether `p` (world) is as far off every siege engine's ground as `kind`'s map keeps a body (a host's: its radius and
## nav.engine_room, its block being wider than its middle; others: their radius).
static func off_engines(p: Vector3, kind: StringName) -> bool:
	var room := radius(kind) + (Data.num("ground", "nav.engine_room", 0.5) if kind == &"host" else 0.0)
	var q := Vector2(p.x, p.z)
	var near: Dictionary = Ground.claims_in(Rect2(q - Vector2.ONE * room, Vector2.ONE * room * 2.0), ["engine"])
	for id in near:
		var poly: PackedVector2Array = near[id][1]
		if Geometry2D.is_point_in_polygon(q, poly):
			return false
		for i in poly.size():
			if q.distance_to(Geometry2D.get_closest_point_to_segment(q, poly[i], poly[(i + 1) % poly.size()])) < room:
				return false
	return true


## Whether `p` (world, its x and z) lies on `kind`'s map: a body of that kind may stand there as navigation sees it.
static func on_map(p: Vector3, kind: StringName = &"walk") -> bool:
	if not ready(kind):
		return false
	var q := _nearest(p, kind)
	return Vector2(q.x - p.x, q.z - p.z).length() <= float(_cells[kind]) * 2.0


# --- keeping the maps up ---------------------------------------------------------------------------------------------

func _ready() -> void:
	name = "NavWorld"
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(_delta: float) -> void:
	if not _started:
		return
	var t0 := Time.get_ticks_usec()
	_collect()
	if _idle():
		return  # nothing changed, nothing out, nothing waiting: no work this frame
	_land_done()
	var t1 := Time.get_ticks_usec()
	if not _await.is_empty():
		_confirm()
	_hold()
	_take_reads()
	var t2 := Time.get_ticks_usec()
	_watch()
	var t3 := Time.get_ticks_usec()
	_dispatch()
	var t4 := Time.get_ticks_usec()
	PerfTools.add("nav_world.landed", t1 - t0)
	PerfTools.add("nav_world.confirm", t2 - t1)
	PerfTools.add("nav_world.watch", t3 - t2)
	PerfTools.add("nav_world.dispatch", t4 - t3)
	PerfTools.add("nav_world", t4 - t0)


static func _on_ground_changed(area: Rect2) -> void:
	var chunk := _chunk_size()
	for cz in range(floori(area.position.y / chunk), floori(area.end.y / chunk) + 1):
		for cx in range(floori(area.position.x / chunk), floori(area.end.x / chunk) + 1):
			var c := Vector2i(cx, cz)
			_land_rev[c] = int(_land_rev.get(c, 0)) + 1
			_dirty_cell(c)


## A cell (nav.chunk world units, as ground.gd SHAPES_CELL and roads.gd WAYS_CELL) changed: its chunk and those round
## it (each chunk reads a unit past its edge, _area) are judged again. Its key (_key_of) says at once if one wasn't moved.
static func _dirty_cell(cell: Vector2i) -> void:
	if _from_pack and not Kept.baking and not _is_open(cell):
		return  # the realm restored round a packed map: already in the pack
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			_dirty[cell + Vector2i(dx, dz)] = true


## Whether chunk `c` (or one beside it: a chunk reads a unit past its edge) is open to change: an edit touched it lately.
static func _is_open(c: Vector2i) -> bool:
	var now := Time.get_ticks_msec() / 1000.0
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			if now < float(_open.get(c + Vector2i(dx, dz), -1.0)):
				return true
	return false


## Chunks within `reach` world units of `at` opened to change for nav.edit_open seconds, and judged.
static func _open_round(at: Vector3, reach: float) -> void:
	var chunk := _chunk_size()
	var until := Time.get_ticks_msec() / 1000.0 + Data.num("ground", "nav.edit_open", 60.0)
	for cz in range(floori((at.z - reach) / chunk), floori((at.z + reach) / chunk) + 1):
		for cx in range(floori((at.x - reach) / chunk), floori((at.x + reach) / chunk) + 1):
			var c := Vector2i(cx, cz)
			_open[c] = maxf(float(_open.get(c, -1.0)), until)
			_dirty[c] = true
			_held_cells.erase(c)  # the realm changed it: an edit, whatever stands on it


## A town changed, rose or fell after the first /world: an edit (world_store.gd). Its ground opened to change.
static func _on_record(kind: String, _id: int, now: Dictionary, was: Dictionary) -> void:
	if kind != "cities" or not _synced or not terrain or not is_instance_valid(terrain):
		return
	if not now.is_empty() and not was.is_empty() and int(now.get("size", 0)) == int(was.get("size", 0)) and str(now.get("buildings", [])) == str(was.get("buildings", [])):
		return  # its stores, its holder, its mood: nothing that stands moved (towns.gd: only size and buildings change a town)
	var c: Dictionary = now if not now.is_empty() else was
	_say_edit("town %s: size %s -> %s, buildings %s -> %s" % [c.get("name", _id), was.get("size", "-"), now.get("size", "-"), str(was.get("buildings", "-")).length(), str(now.get("buildings", "-")).length()])
	_open_round(terrain.world_pos(float(c.get("x", 0)), float(c.get("y", 0))), Data.num("ground", "nav.edit_reach", 24.0))


## The first few edits named in the log (NAV edit: ...), so a run that rebuilds says why.
static var _said := 0
static func _say_edit(what: String) -> void:
	if _said < 12:
		_said += 1
		print("NAV edit: %s" % what)


## Each /world in: the first is the opening; after it, the bridge's road tiles compared with the last, and the ground
## round every tile gained or lost opened to change (an edit). Roads painted, read back or tracked for a restored site
## move no map: they are in the pack (2026-12-04 load probe: 92 chunks rebuilt as the opening's tracks were laid).
static func _on_synced() -> void:
	var now := {}
	for r in _aw.rec("roads", []):
		now[Vector2i(int(r[0]), int(r[1]))] = true
	if _synced and terrain and is_instance_valid(terrain):
		var reach := Data.num("ground", "nav.edit_reach_road", 4.0)
		for t: Vector2i in now:
			if not _road_tiles.has(t):
				_say_edit("road laid at %s" % t)
				_open_round(terrain.world_pos(float(t.x), float(t.y)), reach)
		for t: Vector2i in _road_tiles:
			if not now.has(t):
				_say_edit("road gone at %s" % t)
				_open_round(terrain.world_pos(float(t.x), float(t.y)), reach)
	_road_tiles = now
	_synced = true


## Every chunk under `r` (world XZ, a unit round it) judged again.
static var _held_cells := {}  # chunks opened by held ground (_dirty_rect); a realm edit there (_open_round) takes it back


static func _dirty_rect(r: Rect2) -> void:
	var chunk := _chunk_size()
	var g := r.grow(1.0)
	for cz in range(floori(g.position.y / chunk), floori(g.end.y / chunk) + 1):
		for cx in range(floori(g.position.x / chunk), floori(g.end.x / chunk) + 1):
			_dirty[Vector2i(cx, cz)] = true
			_held_cells[Vector2i(cx, cz)] = true  # rebuilt round held ground: WorldStore.played_on, not an edit


## What changed since the last frame, by cell, into the chunks to judge: ground.gd's cells whose shapes changed (its
## cells_changed, drained here), the roads' cells (compared only when roads.gd's version moved), the towns' ways (looked
## at every nav.towns_scan seconds: _index_towns). The land and held ground mark their own (_on_ground_changed, _hold).
static func _collect() -> void:
	if not Ground.cells_changed.is_empty():
		for cell: Vector2i in Ground.cells_changed:
			_dirty_cell(cell)
		Ground.cells_changed.clear()
	var v := _roads_n()
	if v != _roads_seen:
		_roads_seen = v
		var revs: Variant = roads.get("_way_rev") if roads and is_instance_valid(roads) else null
		if revs is Dictionary:
			for cell: Vector2i in revs:
				var n := int(revs[cell])
				if n != int(_roads_revs.get(cell, -1)):
					_roads_revs[cell] = n
					_dirty_cell(cell)  # only where an edit opened it, on a packed map (_on_synced: the bridge's roads)
	var now := Time.get_ticks_msec() / 1000.0
	if Kept.baking or now - _towns_at >= Data.num("ground", "nav.towns_scan", 0.25):
		_towns_at = now
		_index_towns()


## Nothing to do this frame: no chunk to judge or waiting out its settle, nothing queued, out on a worker, landing or
## waiting to be called ready, no drift to put right, and the held ground unchanged with none waiting to count as standing.
static func _idle() -> bool:
	if not (_dirty.is_empty() and _wake.is_empty() and _queue.is_empty() and _out == 0 and _landing.is_empty() and _await.is_empty() and _reads.is_empty()):
		return false
	if _edited > 0:
		return false  # the reign's pack is still to be written (_write_reign_pack)
	return Ground.claims_changed.is_empty() and _waiting.is_empty()


## Held ground is carved out of the maps only once it stands (Godot's rule: a navmesh is baked for what stays put; what
## moves is an avoidance obstacle, army_melee.gd _hold_out): a claim (a regiment's block, an engine) that has held the
## same outline nav.hold_still seconds is carved, and is no longer the moment it moves or goes. A marching or fighting
## host is never baked round (the battle run: every moving block rebaked on four maps each second, nav_world 5-8 ms a
## frame and up to 1.4 cores baking). Looked over every nav.hold_scan seconds, and only when the claims changed or one
## still waits to count as standing.
static func _hold() -> void:
	var now := WorldClock.seconds()  # game time (world_clock.gd): a player at 4x sees a block stand as long in the game as at 1x
	if now - _still_at < Data.num("ground", "nav.hold_scan", 0.25):
		return
	if Ground.claims_changed.is_empty() and _waiting.is_empty():
		return  # no claim made, moved or let go, and none waiting to count as standing
	_still_at = now
	var hold := Data.num("ground", "nav.hold_still", 2.0)
	# An engine (a camp's built tower or catapult, a parked ram) is carved as soon as it stands (nav.hold_still_engine):
	# hosts route round it from the start, as they did before moving blocks left the maps (siege_activity_probe: a
	# regiment through a guard tower carved two seconds late). A rolling one restamps its ground as it goes.
	var hold_engine := Data.num("ground", "nav.hold_still_engine", 0.0)
	# A standing regiment shuffles (its men dress the ranks, its block re-claimed as it is drawn): within nav.hold_slop of
	# where it began to stand it still stands, and it is carved where it began (its first outline: no rebake for a sway).
	var slop := Data.num("ground", "nav.hold_slop", 0.15)
	# Only the claims made, moved or let go since the last look (ground.gd claims_changed) and those still waiting to
	# count as standing: never every claim of the realm.
	var ids: Dictionary = Ground.claims_changed.duplicate()
	Ground.claims_changed.clear()
	ids.merge(_waiting)
	for id in ids:
		var c: Array = Ground._claims.get(id, [])
		if c.is_empty() or not _blocking(String(c[0])):
			_waiting.erase(id)
			if _carved.erase(id):
				_dirty_rect(_poly_box((_still[id] as Array)[0]))  # gone: the maps open again
			_still.erase(id)
			continue
		var poly: PackedVector2Array = c[1]
		var was: Array = _still.get(id, [])
		if was.is_empty() or _shifted(was[0], poly, slop):
			if _carved.erase(id):
				_dirty_rect(_poly_box(was[0]))  # it moves: avoidance steps round it now, the maps open again
			_still[id] = [poly, now]
			_waiting[id] = true
		elif not _carved.has(id) and now - float(was[1]) >= (hold_engine if String(c[0]) == "engine" else hold):
			_carved[id] = true
			_waiting.erase(id)
			_dirty_rect(_poly_box(was[0]))


## Whether a claim of `kind` is held ground the maps carve once it stands (BLOCKING_CLAIMS; "host <id>" is a host's).
static func _blocking(kind: String) -> bool:
	return kind in BLOCKING_CLAIMS or kind.begins_with("host ")


static func _poly_box(poly: PackedVector2Array) -> Rect2:
	var r := Rect2(poly[0], Vector2.ZERO) if poly.size() > 0 else Rect2()
	for p in poly:
		r = r.expand(p)
	return r


## Whether outline `b` lies further than `slop` from `a` at any corner (or has other corners).
static func _shifted(a: PackedVector2Array, b: PackedVector2Array, slop: float) -> bool:
	if a.size() != b.size():
		return true
	for i in a.size():
		if a[i].distance_to(b[i]) > slop:
			return true
	return false


## Whether claim `id` stands carved out of the maps (held still nav.hold_still seconds).
static func carved(id: Variant) -> bool:
	return _carved.has(id)


static func _roads_n() -> int:
	return int(roads.get("version")) if roads and is_instance_valid(roads) else 0


## The roads' stretches over `area` changed this many times (roads.gd ways_rev_in): a chunk's own cells only.
static func _roads_rev_in(area: Rect2) -> int:
	return int(roads.ways_rev_in(area)) if roads and is_instance_valid(roads) else 0


## The towns' ways over `area` changed this many times (_index_towns).
static func _towns_rev_in(area: Rect2) -> int:
	var n := 0
	var chunk := _chunk_size()
	for x in range(floori(area.position.x / chunk), floori(area.end.x / chunk) + 1):
		for z in range(floori(area.position.y / chunk), floori(area.end.y / chunk) + 1):
			n += int(_town_rev.get(Vector2i(x, z), 0))
	return n


## The chunks something changed in (_dirty), a few a frame (nav.watch) on the frame's budget: what each is made of, by
## its signature (_judge). A debounce (Godot's rule: a navmesh is baked for what stays put): a chunk whose signature
## changed waits until it has held still nav.settle seconds since the LAST change seen (nav.claims_settle when only
## held ground differs: a block carved or let go, already standing), then is baked once (_wake brings it back when its
## wait is out); one whose inputs never stop changing (a town still rising) is baked every nav.settle_most seconds from
## its first. Held ground that moves is never baked round (_hold carves only what stands; a moving block is avoidance
## only). A chunk ground.gd has not yet read what was set down over waits for it (_ground_busy), so the watch never
## reads a town or a wood on ground.gd's behalf in one frame.
static func _watch() -> void:
	if _all.is_empty():
		return
	var now := Time.get_ticks_msec() / 1000.0
	if not _wake.is_empty():
		for c: Vector2i in _wake.keys():
			if now >= float(_wake[c]):
				_wake.erase(c)
				_dirty[c] = true
	if _dirty.is_empty():
		return  # nothing changed
	# The bake (Kept.baking) looks over nav.bake_watch chunks a frame, off the frame's budget: nothing is drawn.
	var n := int(Data.num("ground", "nav.bake_watch", 128)) if Kept.baking else int(Data.num("ground", "nav.watch", 4))
	var walk: Dictionary = _chunks.get(&"walk", {})
	var looked := 0
	for c: Vector2i in _dirty.keys():
		if looked >= n:
			break
		if not Kept.baking and not ViewTier.spend_ok(&"nav_world"):
			break
		if not walk.has(c):
			_dirty.erase(c)  # off the realm (a cell on its edge marks the chunks round it)
			continue
		if _ground_busy(c, now):
			continue  # judged once ground.gd has read it on its own budget
		_dirty.erase(c)
		looked += 1
		judged += 1
		var inputs := _inputs(c, false)
		if inputs.is_empty():
			if not _reads.has(c):
				_dirty[c] = true  # nav.reads_at_once are out: read in a later frame
			continue  # out being read on a worker: judged when it comes back (_take_reads)
		_judge(c, inputs, now)


## Whether ground.gd has yet to read what was set down over chunk `c` (a root marked dirty over it, a wood's chunk to lay):
## it does so on its own budget (_tick); the watch waits for it, at most nav.settle_most seconds.
static func _ground_busy(c: Vector2i, now: float) -> bool:
	var area := _area(c)
	var busy := false
	for k: Vector2i in Ground._chunks(area):
		if Ground._src_dirty.has(k):
			busy = true
			break
	if not busy:
		for iid in Ground._dirty:
			var rec: Dictionary = Ground._roots.get(iid, {})
			if rec.is_empty() or (rec["clip"] as Rect2).intersects(area, true):
				busy = true
				break
	if not busy:
		_deferred.erase(c)
		return false
	var since := float(_deferred.get(c, now))
	_deferred[c] = since
	if now - since >= Data.num("ground", "nav.settle_most", 20.0):
		_deferred.erase(c)
		return false
	return true


## Chunk `c`'s maps held against what it is made of now (`inputs`): a land map whose signature differs is queued once
## its change has settled (_watch). A packed map's chunk is judged only once an edit opened it (_dirty_cell, _open).
static func _judge(c: Vector2i, inputs: Dictionary, now: float) -> void:
	var most := Data.num("ground", "nav.settle_most", 20.0)
	var sig := String(inputs["sig"])
	for kind in LAND_KINDS:
		var ch: Dictionary = _chunks[kind][c]
		if ch["out"] or (_pending[kind] as Dictionary).has(c) or sig == String(ch["sig"]):
			continue
		if sig != String(ch["want"]):
			if String(ch["want"]) == String(ch["sig"]):
				ch["first_at"] = now  # a run of changes begins
			ch["want"] = sig
			ch["seen_at"] = now  # the settle counts from the last change
		var wait := Data.num("ground", "nav.claims_settle", 1.0) if bool(inputs["claims_only"]) else Data.num("ground", "nav.settle", 3.0)
		# The bake waits for no settle (2026-12-03): every core is free and nothing is drawn, so a chunk is baked the
		# moment it differs; one a road paints over again is simply baked again when its last bake lands.
		var due := Kept.baking or now - float(ch["seen_at"]) >= wait or now - float(ch.get("first_at", now)) >= most
		if due:
			_enqueue([kind, c])
		else:
			var at := minf(float(ch["seen_at"]) + wait, float(ch.get("first_at", now)) + most)
			_wake[c] = minf(float(_wake.get(c, at)), at)  # judged again when its wait is out


## Bakes handed to workers, nav.at_once at a time: the land's triangles (Terrain3D) taken here on the main thread, what
## stands and the ways from the chunk's base (read on a worker, _base_of); a chunk whose base is still out waits.
static var _edited := 0  # chunks rebuilt since the reign's pack was last written (an edit: the realm changed)
static var _reign_writing: Jobs.Ticket = null  # the worker writing the reign's pack


## Once the edits are all in (nothing queued or out), the reign's own pack written on a worker, so its next launch
## lays it whole (a saved chronicle is the opening world plus its edits).
static func _write_reign_pack() -> void:
	if Kept.baking or _edited == 0 or not _queue.is_empty() or _out > 0:
		return
	if _reign_writing != null and not _reign_writing.done():
		return
	var path := reign_pack_path()
	_edited = 0  # no reign (a probe): nothing to write
	if path != "":
		var snap := _snapshot()
		_reign_writing = Jobs.start("nav_world", func() -> void: _write_snapshot(snap, path), "nav reign pack")


## Measured 2026-12-03 in the bake (32 threads): 3-6 chunks a second with "0 baking" in every log line, 1,644 of 4,830
## chunk layers in the 300 s cap. The workers starved on the main thread: reads were capped at nav.reads_at_once (8), so
## at most 8 chunks a frame could ever go; every other chunk then waited, and _next_job walked the whole queue again for
## each one (966 chunks x ~4,000 jobs a frame) until the frame's budget (1 s under the bake's loading pot) ran out. Now
## the queue is ordered once a frame (_in_turn) and walked once. The bake (Kept.baking) spends off the frame's budget,
## keeps nav.bake_at_once_per_core jobs per core on the pool (one waiting behind each running, so the pool never idles
## between frames) and sends every read at once (_base_of). Play keeps the budget, with as many out as the machine has
## cores (nav.at_once is the least).
static func _dispatch() -> void:
	_write_reign_pack()
	if _queue.is_empty():
		return  # nothing to send: no walk
	var cores := OS.get_processor_count()
	# Play: half the cores at most (H1, G8). A bake per core filled every lane the pool gives our tasks, so the
	# navigation server's own high-priority region and map builds that each landed bake starts found no idle worker
	# and ran on the render thread while it waited (project.godot [threading]); half leaves lanes for the rest.
	var most := cores * int(Data.num("ground", "nav.bake_at_once_per_core", 2)) if Kept.baking else maxi(int(Data.num("ground", "nav.at_once", 3)), cores / 2)
	if _out >= most or _queue.is_empty():
		return
	var waiting := {}  # chunks whose ground is out being read: their jobs stay queued, the next nearest goes
	var gone := {}  # queue indices sent (or found already out) this frame
	var fords: Array = []  # the fords, copied once a frame, read (never written) by every bake sent in it
	var fords_read := false
	var wet := {}  # the land's water as values (_water_of), taken with the fords: the bakes never read the terrain node
	for i: int in _in_turn():
		if _out >= most:
			break
		if not Kept.baking and not ViewTier.spend_ok(&"nav_world"):
			break
		var job: Array = _queue[i]
		var kind: StringName = job[0]
		var c: Vector2i = job[1]
		if kind != WATER and waiting.has(c):
			continue  # the ships' map needs nothing read: it never waits behind its chunk's land read
		var ch: Dictionary = _chunks[kind][c]
		if ch["out"]:
			gone[i] = true
			continue
		var f0 := Time.get_ticks_usec()
		var inputs := _inputs(c, false) if kind != WATER else {"sig": "", "obstacles": [], "engines": [], "ways": [], "claims_only": false}
		var f1 := Time.get_ticks_usec()
		PerfTools.add("nav_world.inputs", f1 - f0)
		if inputs.is_empty():
			waiting[c] = true
			continue
		gone[i] = true
		var faces := _faces(c)
		PerfTools.add("nav_world.faces", Time.get_ticks_usec() - f1)  # the land's heights copied (LandFaces): its triangles are made on the worker
		if _from_pack and String(ch["sig"]) == "" and WorldStore.missing("nav", "%s %s not in the pack" % [kind, c]):
			continue  # the pack lacks it, a stale bake: nothing baked in play
		if not Kept.baking:
			_edited += 1
			if _from_pack and _held_cells.has(c):
				WorldStore.played_on("nav")  # a host at rest carved out (_hold): play, not the world
			elif _from_pack:
				WorldStore.edited("nav")  # the realm changed it
		if kind == &"walk":
			_why(ch, inputs)
		ch["out"] = true
		ch["want"] = inputs["sig"]
		_out += 1
		if not fords_read:
			var d0 := Time.get_ticks_usec()
			fords = (terrain.get("_fords") as Dictionary).values().duplicate(true)
			wet = _water_of(terrain)
			fords_read = true
			PerfTools.add("nav_world.fords", Time.get_ticks_usec() - d0)
		preload("res://scripts/perf_tools.gd").loose("nav_world", _bake.bind(_gen, kind, c, faces, inputs, fords, wet), false, "nav %s %s" % [kind, c])
	if gone.is_empty():
		return
	var left: Array = []
	for i in _queue.size():
		if gone.has(i):
			_queued.erase(_queue[i])
		else:
			left.append(_queue[i])
	_queue = left


## The queue's jobs in the order they go (indices into _queue): the chunk nearest where the camera stands first (rings of
## chunks round it), as a streaming world loads round the player (Minecraft's chunk queue, Unreal's World Partition): the
## ground the King looks at answers routes first (Kingsmere 2026-11-17: the castle's own chunk had not landed 60 s in,
## row by row across the realm, and its guards stood asking). A chunk's jobs go together, the kinds in LAND_KINDS order
## and water last, so its land's triangles are asked of Terrain3D once for all five maps (_faces keeps FACES_KEPT
## chunks). No camera (the bake): the chunks in the order they were queued. One pass and a sort of the rings a frame.
static func _in_turn() -> Array:
	var cam: Camera3D = (Engine.get_main_loop() as SceneTree).root.get_camera_3d() if Engine.get_main_loop() is SceneTree else null
	var chunk := _chunk_size()
	var at := Vector2i(floori(cam.global_position.x / chunk), floori(cam.global_position.z / chunk)) if cam else Vector2i.ZERO
	var slots := LAND_KINDS.size() + 1
	var by_chunk := {}  # chunk -> its jobs' queue indices, one slot per kind (-1 none)
	var rings := {}  # ring -> its chunks, in queue order
	for i in _queue.size():
		var c: Vector2i = _queue[i][1]
		var js: Array = by_chunk.get(c, [])
		if js.is_empty():
			js.resize(slots)
			js.fill(-1)
			by_chunk[c] = js
			var ring := maxi(absi(c.x - at.x), absi(c.y - at.y)) if cam else 0
			if not rings.has(ring):
				rings[ring] = []
			(rings[ring] as Array).append(c)
		var k := LAND_KINDS.find(_queue[i][0])
		js[k if k >= 0 else LAND_KINDS.size()] = i
	var order: Array = []
	var keys := rings.keys()
	keys.sort()
	for r in keys:
		for c in rings[r]:
			for i in by_chunk[c]:
				if int(i) >= 0:
					order.append(i)
	return order


## What changed in chunk `ch` since its last bake, counted by cause (GOC_PERF_PROBE, nav_world.why.<cause>: shapes what
## stands, towns a town's ways, roads the roads laid, land the land itself, claims held ground carved or let go; start
## its first bake or read back): which trigger drives the bakes. Once per chunk (its walk map's bake; the others follow).
static func _why(ch: Dictionary, inputs: Dictionary) -> void:
	var from: Dictionary = ch.get("from", {})
	var parts: Dictionary = inputs["parts"]
	ch["from"] = parts
	if from.is_empty():
		PerfTools.add("nav_world.why.start", 0)
		return
	for k in parts:
		if parts[k] != from.get(k):
			PerfTools.add("nav_world.why." + String(k), 0)


## The land under chunk `c` and a little round it, for its bakes on every map: its heights copied here (LandFaces.copy:
## a few small Image copies), its triangles made on the first worker that bakes it. Kept for the chunks baked lately (a
## chunk is baked on every land map in turn), taken again only when its land changed. (Terrain3D's own
## generate_nav_mesh_source_geometry made them here on the main thread: nav_world.faces up to 18 ms a frame, 2026-12-04.)
static func _faces(c: Vector2i) -> LandFaces:
	var rev := int(_land_rev.get(c, 0))
	var kept: Array = _faces_kept.get(c, [])
	if not kept.is_empty() and int(kept[0]) == rev:
		_faces_order.erase(c)
		_faces_order.append(c)
		return kept[1]
	var chunk := _chunk_size()
	var pad := 1.0
	var land: Variant = terrain.land3d.land if terrain and terrain.get("land3d") and terrain.land3d.get("land") else null
	var faces := LandFaces.copy(land, Rect2(c.x * chunk - pad, c.y * chunk - pad, chunk + pad * 2.0, chunk + pad * 2.0))
	_faces_kept[c] = [rev, faces]
	_faces_order.erase(c)
	_faces_order.append(c)
	while _faces_order.size() > FACES_KEPT:
		_faces_kept.erase(_faces_order.pop_front())
	return faces


## The land's triangles over a box, as Terrain3D's generate_nav_mesh_source_geometry(box, false) makes them (every
## vertex of its grid in the box: two triangles a cell, none where a corner is a hole or off every region), made off
## the main thread from a copy of its height and control maps over the box (copy, on the main thread), once (faces,
## on any thread; the jobs of one chunk's maps share it). tools/nav_faces_probe.gd holds them to Terrain3D's own.
class LandFaces extends RefCounted:
	var vs := 1.0  # Terrain3D's vertex spacing (world units a pixel)
	var rs := 256  # its region size (pixels)
	var g0 := Vector2i.ZERO  # the box's first grid vertex
	var g1 := Vector2i.ZERO  # its last (a cell from it reaches one vertex past the box, as Terrain3D's do)
	var maps := {}  # region location -> [heights (PackedFloat32Array), control (PackedInt32Array), the copy's first pixel, its width]
	var _made := false
	var _faces := PackedVector3Array()
	var _m := Mutex.new()

	## On the main thread: the heights and control bits over `box` (world XZ) copied from `land` (a Terrain3D).
	static func copy(land: Variant, box: Rect2) -> LandFaces:
		var f := LandFaces.new()
		if land == null:
			f._made = true
			return f
		f.vs = land.vertex_spacing
		f.rs = int(land.region_size)
		f.g0 = Vector2i(ceili(box.position.x / f.vs - 1e-4), ceili(box.position.y / f.vs - 1e-4))
		f.g1 = Vector2i(floori(box.end.x / f.vs + 1e-4), floori(box.end.y / f.vs + 1e-4))
		var data: Variant = land.data
		for rz in range(floori(float(f.g0.y) / f.rs), floori(float(f.g1.y + 1) / f.rs) + 1):
			for rx in range(floori(float(f.g0.x) / f.rs), floori(float(f.g1.x + 1) / f.rs) + 1):
				var loc := Vector2i(rx, rz)
				var reg: Variant = data.get_region(loc)
				if reg == null:
					continue
				# This region's pixels the box's vertices (and one past, a cell's far corners) fall on.
				var lo := Vector2i(maxi(f.g0.x - rx * f.rs, 0), maxi(f.g0.y - rz * f.rs, 0))
				var hi := Vector2i(mini(f.g1.x + 1 - rx * f.rs, f.rs - 1), mini(f.g1.y + 1 - rz * f.rs, f.rs - 1))
				if hi.x < lo.x or hi.y < lo.y:
					continue
				var rect := Rect2i(lo, hi - lo + Vector2i.ONE)
				var h: Image = (reg.get_map(Terrain3DRegion.TYPE_HEIGHT) as Image).get_region(rect)
				var k: Image = (reg.get_map(Terrain3DRegion.TYPE_CONTROL) as Image).get_region(rect)
				f.maps[loc] = [h.get_data().to_float32_array(), k.get_data().to_int32_array(), lo, rect.size.x]
		return f

	## The triangles, made once on whichever thread asks first.
	func faces() -> PackedVector3Array:
		_m.lock()
		if not _made:
			_faces = _make()
			_made = true
		_m.unlock()
		return _faces

	## The height at grid vertex `g` (NAN off every region or on a hole).
	func _at(g: Vector2i) -> float:
		var loc := Vector2i(floori(float(g.x) / rs), floori(float(g.y) / rs))
		var e: Array = maps.get(loc, [])
		if e.is_empty():
			return NAN
		var lo: Vector2i = e[2]
		var i := (g.y - loc.y * rs - lo.y) * int(e[3]) + (g.x - loc.x * rs - lo.x)
		if i < 0 or i >= (e[0] as PackedFloat32Array).size():
			return NAN
		if (int((e[1] as PackedInt32Array)[i]) >> 2) & 1:
			return NAN  # a hole (Terrain3D's control bit 2)
		return (e[0] as PackedFloat32Array)[i]

	func _make() -> PackedVector3Array:
		# Each vertex's height asked once (a cell's four corners are shared with its neighbours'), then the cells.
		var w := g1.x - g0.x + 2
		var d := g1.y - g0.y + 2
		var hs := PackedFloat32Array()
		hs.resize(w * d)
		for z in d:
			for x in w:
				hs[z * w + x] = _at(Vector2i(g0.x + x, g0.y + z))
		var out := PackedVector3Array()
		for z in d - 1:
			for x in w - 1:
				var h1 := hs[z * w + x]
				var h2 := hs[(z + 1) * w + x + 1]
				var h3 := hs[(z + 1) * w + x]
				var h4 := hs[z * w + x + 1]
				if is_nan(h1) or is_nan(h2) or is_nan(h3) or is_nan(h4):
					continue
				var x0 := (g0.x + x) * vs
				var z0 := (g0.y + z) * vs
				var x1 := (g0.x + x + 1) * vs
				var z1 := (g0.y + z + 1) * vs
				var v1 := Vector3(x0, h1, z0)
				var v2 := Vector3(x1, h2, z1)
				out.append_array([v1, v2, Vector3(x0, h3, z1), v1, Vector3(x1, h4, z0), v2])
		return out


## What a chunk's land maps are made of besides the land: every shape standing over it (ground.gd obstacle_shapes: the
## engine's own bodies for the towns' and places' pieces, the woods' trunks, camps, and the ground hosts and engines
## hold), as world XZ outlines, the ways over it, and its signature (with the land's changes). claims_only: only the
## held ground (hosts, bodies, engines) differs from what it was last baked from. parts: each input's own hash (_why).
## Empty while what stands over it is out being read on a worker and `wait` is off (the watch and the dispatch: they
## come back to it); `wait` reads it here and now (the probes).
static func _inputs(c: Vector2i, wait := true) -> Dictionary:
	var kept := _base_of(c, wait)
	if kept.is_empty():
		return {}
	return _with_held(c, kept)


static func _area(c: Vector2i) -> Rect2:
	var chunk := _chunk_size()
	return Rect2(c.x * chunk - 1.0, c.y * chunk - 1.0, chunk + 2.0, chunk + 2.0)


## What chunk `c` was read at: what stands over it, the roads, the towns' ways and the land there, each by its change
## count. What stands is asked only over this chunk (ground.gd shapes_rev_in): a town's life put away or a wood's
## trunks laid elsewhere never has this chunk read again (the battle run: every chunk re-read each look, 218 ms a frame).
static func _key_of(c: Vector2i, area: Rect2) -> Array:
	_index_towns()
	return [Ground.shapes_rev_in(area), _roads_rev_in(area), _towns_rev_in(area), int(_land_rev.get(c, 0))]


## What stands over chunk `c` and its ways as last read, while it holds: read at the chunk's key as it is now, or back
## from its read this very frame (a chunk that never stops changing, a town still rising, is still judged and baked
## on each read: nav.settle_most). Else its read sent to a worker (nav.reads_at_once out at a time) and [] for now.
## Mac 2026-12-03, "nothing heavy on the main thread": the outlines (shape_get_data), their order and the hashes were
## 18 ms a frame of nav_world._inputs at Kingsmere; the main thread now only gathers which shapes stand (_gather).
static func _base_of(c: Vector2i, wait: bool) -> Array:
	var area := _area(c)
	if wait:  # a probe's read, here and now: what stands brought up to date first (play waits for ground.gd: _ground_busy)
		Ground._fresh(area)
		Ground._clean_sources(area)
	var kept: Array = _base.get(c, [])
	if not kept.is_empty() and (kept[0] == _key_of(c, area) or int(kept[5]) == Engine.get_process_frames()):
		return kept
	if _reads.has(c):
		return []
	# The bake sends every read at once (2026-12-03: 8 out at a time held the whole bake to 8 chunks a frame).
	if not wait and not Kept.baking and _reads.size() >= int(Data.num("ground", "nav.reads_at_once", 8)):
		return []
	var r0 := Time.get_ticks_usec()
	gathered += 1
	var snap := _gather(c, area)
	PerfTools.add("nav_world.shapes", Time.get_ticks_usec() - r0)  # what stands, gathered on the main thread
	if wait:
		kept = _read_base(snap)
		kept[5] = Engine.get_process_frames()
		_base[c] = kept
		return kept
	_reads[c] = true
	preload("res://scripts/perf_tools.gd").loose("nav_world", _read_task.bind(_gen, c, snap), false, "nav read %s" % c)
	return []


## On the main thread, cheaply: what a worker needs to read chunk `c` (ground.gd's records and the towns' and roads'
## ways are dictionaries the main thread writes, the scene tree is the main thread's): the shapes standing over it as
## [transform, shape, bounds] (each with its [type, data] as ground.gd kept it: a worker never asks PhysicsServer3D, which waits on the main thread), the
## towns' ways over it, the roads' stretches, the land's signature and the key it was gathered at.
static func _gather(c: Vector2i, area: Rect2) -> Dictionary:
	var chunk := _chunk_size()
	var L: Dictionary = Data.value("ground", "physics.layers", {})
	var mask := 0
	for k in L:
		if String(k).begins_with("_") or String(k) in NOT_CARVED or String(k) in BLOCKING_CLAIMS:
			continue  # a hedged field is walked into by those who work it; held ground is read in _with_held
		mask |= 1 << (int(L[k]) - 1)
	var shapes := _standing(area, mask)
	# The ways kept by cell (the towns' here, the roads' in roads.gd): only this chunk's own cells are read.
	var town_ways: Array = []
	var a0 := Vector2i(floori(area.position.x / chunk), floori(area.position.y / chunk))
	for x in range(a0.x, floori(area.end.x / chunk) + 1):
		for z in range(a0.y, floori(area.end.y / chunk) + 1):
			var at: Dictionary = _town_cells.get(Vector2i(x, z), {})
			for id in at:
				for e: Array in at[id]:
					var r: Rect2 = e[1]
					# once: from the first of its cells inside the area
					if r.intersects(area) and x == maxi(floori(r.position.x / chunk), a0.x) and z == maxi(floori(r.position.y / chunk), a0.y):
						town_ways.append(e[0])
	var segs: Array = []
	if roads and is_instance_valid(roads):
		for s in roads.segments_in(area):
			segs.append([s[0], s[1], float(s[2])])
	# as read: the read itself may lay a wood's trunks (_standing), so the key is taken after it
	return {"key": _key_of(c, area), "area": area, "shapes": shapes, "towns": town_ways, "roads": segs, "land": _land_of(c, area)}


## On a worker: chunk `c`'s read (_read_base) handed back to the main thread (_take_reads).
static func _read_task(gen: int, c: Vector2i, snap: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var kept := _read_base(snap)
	_lock.lock()
	_read_back.append([c, kept, gen, Time.get_ticks_usec() - t0])
	_lock.unlock()


## On any thread, from what _gather took: the shapes' outlines, the roads' stretches as outlines, each in one order,
## and the base signature, as _base keeps it.
static func _read_base(snap: Dictionary) -> Array:
	var area: Rect2 = snap["area"]
	var obstacles: Array = []
	for e: Array in snap["shapes"]:
		var o := _outline(e[3], e[0], e[2])
		if o.size() >= 3:
			obstacles.append(o)
	var o_sig := _snap_sig(obstacles)
	var road_ways: Array = []
	for s: Array in snap["roads"]:
		var a: Vector2 = s[0]
		var b: Vector2 = s[1]
		var half := float(s[2])
		var lo := a.min(b) - Vector2.ONE * half
		if not Rect2(lo, a.max(b) - lo + Vector2.ONE * half).intersects(area):
			continue
		var side := (b - a).normalized().orthogonal() * half
		if side == Vector2.ZERO:
			continue
		road_ways.append(PackedVector2Array([a + side, b + side, b - side, a - side]))
	var town_ways: Array = (snap["towns"] as Array).duplicate()
	var t_sig := _snap_sig(town_ways)
	var r_sig := _snap_sig(road_ways)
	var ways: Array = town_ways + road_ways
	var land := int(snap["land"])
	var parts := {"shapes": o_sig, "towns": t_sig, "roads": r_sig, "land": land}
	return [snap["key"], str(hash([land, o_sig, t_sig, r_sig])), obstacles, ways, parts, -1]


## The reads back from the workers kept as each chunk's base, and each chunk judged on it at once (_judge).
static func _take_reads() -> void:
	_lock.lock()
	var back := _read_back.duplicate()
	_read_back.clear()
	_lock.unlock()
	if back.is_empty():
		return
	var now := Time.get_ticks_msec() / 1000.0
	var frame := Engine.get_process_frames()
	for r: Array in back:
		if int(r[2]) != _gen:
			continue  # read for an earlier start
		var c: Vector2i = r[0]
		_reads.erase(c)
		var kept: Array = r[1]
		kept[5] = frame
		_base[c] = kept
		PerfTools.add("nav_world.read", int(r[3]))  # on a worker: outlines, their order, the hashes
		_judge(c, _with_held(c, kept), now)


## A chunk's base with the held ground over it (a regiment's block, an engine): the claims' own outlines, cheap to
## read every look, so they stay on the main thread.
static func _with_held(c: Vector2i, kept: Array) -> Dictionary:
	var area := _area(c)
	var held: Array = []
	var engines: Array = []  # an engine's ground: a host's block keeps its own half-width off it too (nav.engine_room)
	var claims: Dictionary = Ground.claims_in(area, BLOCKING_CLAIMS)
	var ids := claims.keys().filter(func(id) -> bool: return _carved.has(id))  # only held ground that stands (_hold)
	ids.sort_custom(func(x, y) -> bool: return str(x) < str(y))
	for id in ids:  # where it began to stand (_hold): a standing block's sway never rebakes
		var at: PackedVector2Array = (_still[id] as Array)[0] if _still.has(id) else claims[id][1]
		(engines if String(claims[id][0]) == "engine" else held).append(at)
	var base: String = kept[1]
	var sig := base + ":" + str(hash([held, engines]))
	var was: String = String(_chunks[&"walk"][c]["sig"]) if _chunks.has(&"walk") else ""
	var parts: Dictionary = (kept[4] as Dictionary).duplicate()
	parts["claims"] = hash([held, engines])
	return {"sig": sig, "obstacles": (kept[2] as Array) + held, "engines": engines, "ways": kept[3], "parts": parts, "claims_only": was.get_slice(":", 0) == base, "held": not (held.is_empty() and engines.is_empty())}


## Ground layers never carved out of the maps: a hedged field is walked into by those who work it; a town's life (its
## people's stalls, crates, carts and posts) comes and goes with the view (staged NEAR only) and is stepped round by
## avoidance (Godot's rule: a navmesh for what stays put). Carved, play's chunks never matched the bake's (which stages
## no life) and were baked again and again (2026-11-20: nav_world.bake 3-16 s a 10 s, fps 8-24 while panning).
const NOT_CARVED := ["field", "life"]


## What stands over `area` on `mask`'s layers (ground.gd's records: its bodies by cell, its claims), whether its town is
## shown or hidden: ground.gd obstacle_shapes leaves out a body out of the space (a town hidden past the view), so the
## maps changed as the camera moved, and the bake (towns FAR) carved fewer towns than play. Each as [transform, shape,
## bounds]: on the main thread (ground.gd's records), its outline read on a worker (_read_base).
static func _standing(area: Rect2, mask: int) -> Array:
	# What ground.gd has read so far, never read here on its behalf (Ground._fresh in the frame was the 140 ms
	# nav_world.shapes peaks): the watch waits for ground.gd's own budget (_ground_busy); its changed cells mark the chunk.
	var out := []
	var seen := {}
	var cell := Ground.SHAPES_CELL
	for x in range(floori(area.position.x / cell), floori(area.end.x / cell) + 1):
		for z in range(floori(area.position.y / cell), floori(area.end.y / cell) + 1):
			for body: RID in (Ground._cell_bodies.get(Vector2i(x, z), {}) as Dictionary):
				if seen.has(body):
					continue
				seen[body] = true
				var layer: int = Ground._layer_of.get(body, 0)
				if layer & mask == 0 or not Ground._owner.has(body) or not (Ground._owner[body][2] as Rect2).intersects(area, true):
					continue
				for sh: Array in Ground._body_shapes.get(body, []):
					if (sh[2] as Rect2).intersects(area, true):
						out.append([sh[0], sh[1], sh[2], Ground.shape_info(sh[1])])
	for id in Ground._claims_over(area):
		var c: Array = Ground._claims[id]
		var layer: int = Ground._layer_of.get(c[3], 0)
		if layer & mask != 0 and (c[2] as Rect2).intersects(area, true):
			for sh: Array in c[4]:
				out.append([sh[0], sh[1], sh[2], Ground.shape_info(sh[1])])
	return out



## `polys` snapped to the centimetre in place, and one signature for them whatever order they were read in (ground.gd's
## records and the towns' cells are dictionaries, filled in the order things were set down): each outline's own hash,
## those sorted as plain integers. No outline is sorted or written out as text (it was var_to_str of each and a string
## sort, nav_world.read up to 57 ms a chunk); Recast carves them in any order alike.
static func _snap_sig(polys: Array) -> int:
	var hs := PackedInt64Array()
	hs.resize(polys.size())
	for k in polys.size():
		var poly: PackedVector2Array = polys[k]
		var snapped := PackedVector2Array()
		snapped.resize(poly.size())
		for i in poly.size():
			snapped[i] = poly[i].snapped(Vector2(0.01, 0.01))
		polys[k] = snapped
		hs[k] = hash(snapped)
	hs.sort()
	return hash(hs)


## The land under a chunk by what it is: its heights on a 1-unit grid, to the millimetre (terrain.gd height_at). Equal
## ground signs alike whenever and however often it was graded (the change count, _land_rev, only says when to look).
## Kept by chunk and asked again only when its land changed (Terrain3D's heights are the main thread's: a town's
## shapes changing never has its land read again).
static func _land_of(c: Vector2i, area: Rect2) -> int:
	var rev := int(_land_rev.get(c, 0))
	var kept: Array = _land_sigs.get(c, [])
	if not kept.is_empty() and int(kept[0]) == rev:
		return int(kept[1])
	var sig := _land_sig(area)
	_land_sigs[c] = [rev, sig]
	return sig


static func _land_sig(area: Rect2) -> int:
	if terrain == null or not is_instance_valid(terrain):
		return 0
	var hs := PackedInt32Array()
	var x := ceilf(area.position.x)
	while x <= area.end.x:
		var z := ceilf(area.position.y)
		while z <= area.end.y:
			hs.append(roundi(float(terrain.height_at(x, z)) * 1000.0))
			z += 1.0
		x += 1.0
	return hash(hs)


## A shape standing in the ground's space (ground.gd: prisms, boxes, a trunk's cylinder) as its outline on the ground,
## world XZ: what Recast carves.
## `bounds` (world XZ, as ground.gd made the shape) answers for a trunk and a box without reading the shape back.
static func _outline(info: Array, xf: Transform3D, bounds := Rect2()) -> PackedVector2Array:
	var kind: int = info[0]
	if bounds.has_area():
		if kind == PhysicsServer3D.SHAPE_CYLINDER:
			return _disc(bounds.get_center(), bounds.size.x * 0.5)
		if kind == PhysicsServer3D.SHAPE_BOX:
			# A box turned by its basis (unit axes): its bounds are |c|hx + |s|hz across and |s|hx + |c|hz deep.
			var c := absf(xf.basis.x.x)
			var sn := absf(xf.basis.x.z)
			var det := c * c - sn * sn
			if absf(det) > 0.05:
				var w := bounds.size.x * 0.5
				var h := bounds.size.y * 0.5
				var hx := (w * c - h * sn) / det
				var hz := (h * c - w * sn) / det
				var out := PackedVector2Array()
				for v in [Vector3(-hx, 0, -hz), Vector3(hx, 0, -hz), Vector3(hx, 0, hz), Vector3(-hx, 0, hz)]:
					var p: Vector3 = xf * v
					out.append(Vector2(p.x, p.z))
				return out
	var data: Variant = info[1]
	var pts := PackedVector2Array()
	match kind:
		PhysicsServer3D.SHAPE_BOX:
			var h: Vector3 = data
			for v in [Vector3(-h.x, 0, -h.z), Vector3(h.x, 0, -h.z), Vector3(h.x, 0, h.z), Vector3(-h.x, 0, h.z)]:
				var w: Vector3 = xf * v
				pts.append(Vector2(w.x, w.z))
		PhysicsServer3D.SHAPE_CONVEX_POLYGON:
			for v: Vector3 in (data as PackedVector3Array):
				var w: Vector3 = xf * v
				pts.append(Vector2(w.x, w.z))
			pts = Geometry2D.convex_hull(pts)
		PhysicsServer3D.SHAPE_CYLINDER, PhysicsServer3D.SHAPE_CAPSULE:
			pts = _disc(Vector2(xf.origin.x, xf.origin.z), float((data as Dictionary).get("radius", 0.05)))
		PhysicsServer3D.SHAPE_SPHERE:
			pts = _disc(Vector2(xf.origin.x, xf.origin.z), float(data))
	return pts


## The towns' ways kept by chunk cell, looked at once a frame: a town whose layout or place changed (its lanes, doors,
## square, transform) has its ways taken out of the cells they were in and put in the cells they cover now, and a town
## gone has them taken out. _inputs then reads only its chunk's cells (run 9: every town walked for every chunk).
static func _index_towns() -> void:
	var frame := Engine.get_process_frames()
	if frame == _towns_read_at:
		return
	_towns_read_at = frame
	var live := {}
	var towns: Node = Ground.towns
	if towns and is_instance_valid(towns) and towns.get("towns") is Dictionary:
		for t: Dictionary in (towns.get("towns") as Dictionary).values():
			var root: Node3D = t.get("node") if t.get("node") is Node3D and is_instance_valid(t.get("node")) else null
			if root == null or not root.is_inside_tree():
				continue
			var id := root.get_instance_id()
			live[id] = true
			var sig := [root.get_meta("lanes", []).size(), root.get_meta("doors", []).size(), root.get_meta("square_r", 0.0), root.global_transform]
			var kept: Array = _town_polys.get(id, [])
			if not kept.is_empty() and kept[0] == sig:
				continue
			_unindex_town(id)
			var ways: Array = []
			for w: PackedVector2Array in town_ways(root):
				ways.append(_placed(w, root.global_transform))
			var cells: Array = []
			var chunk := _chunk_size()
			for e: Array in ways:
				var r: Rect2 = e[1]
				for x in range(floori(r.position.x / chunk), floori(r.end.x / chunk) + 1):
					for z in range(floori(r.position.y / chunk), floori(r.end.y / chunk) + 1):
						var c := Vector2i(x, z)
						if not _town_cells.has(c):
							_town_cells[c] = {}
						if not (_town_cells[c] as Dictionary).has(id):
							_town_cells[c][id] = []
							cells.append(c)
							_town_rev[c] = int(_town_rev.get(c, 0)) + 1
							_dirty_cell(c)
						(_town_cells[c][id] as Array).append(e)
			_town_polys[id] = [sig, cells]
	for id in _town_polys.keys():
		if not live.has(id):
			_unindex_town(id)
			_town_polys.erase(id)


static func _unindex_town(id: int) -> void:
	var kept: Array = _town_polys.get(id, [])
	if kept.is_empty():
		return
	for c: Vector2i in kept[1]:
		var at: Dictionary = _town_cells.get(c, {})
		at.erase(id)
		if at.is_empty():
			_town_cells.erase(c)
		_town_rev[c] = int(_town_rev.get(c, 0)) + 1
		_dirty_cell(c)
	kept[1] = []


## A town-local outline in world XZ, with its bounds: [poly, Rect2].
static func _placed(fp: PackedVector2Array, xf: Transform3D) -> Array:
	var w := PackedVector2Array()
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p in fp:
		var g := xf * Vector3(p.x, 0, p.y)
		w.append(Vector2(g.x, g.z))
		lo = lo.min(Vector2(g.x, g.z))
		hi = hi.max(Vector2(g.x, g.z))
	return [w, Rect2(lo, hi - lo)]


static func _disc(c: Vector2, r: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in 8:
		out.append(c + Vector2.from_angle(TAU * i / 8.0) * r)
	return out


## A town's streets, footpaths, square and worked fields, as outlines in town-local XZ (its metas: lanes, square_r,
## doors, homes, places, fields, gardens): the ways layer, where walking costs least.
static func town_ways(root: Node3D) -> Array:
	var out: Array = []
	for lane in root.get_meta("lanes", []):
		var a: Vector2 = lane[0]
		var b: Vector2 = lane[1]
		if a.distance_to(b) < 0.05:
			continue
		var side: Vector2 = (b - a).normalized().orthogonal() * 0.16  # a street is about 0.34 wide
		out.append(PackedVector2Array([a + side, b + side, b - side, a - side]))
	var sq: float = root.get_meta("square_r", 0.0)
	if sq > 0.0:
		var ring := PackedVector2Array()
		for i in 20:
			ring.append(Vector2.from_angle(TAU * i / 20) * sq)
		out.append(ring)
	# Every place people go is joined to the streets by a short worn path: each door, the well, the market, the keep,
	# and the near edge of each field and garden (whose ground is walked in full, by those who work it).
	var segs: Array = []
	for lane in root.get_meta("lanes", []):
		segs.append([lane[0], lane[1]])
	var goals: Array = []
	for d in root.get_meta("doors", []):
		var at = d.get("at") if d is Dictionary else null
		if at is Vector3:
			goals.append(Vector2(at.x, at.z))
	for h in root.get_meta("homes", []):
		if h is Array and h.size() > 0 and h[0] is Vector3:
			goals.append(Vector2(h[0].x, h[0].z))
	var places = root.get_meta("places", {})
	if places is Dictionary:
		for k in places:
			if places[k] is Vector3:
				goals.append(Vector2(places[k].x, places[k].z))
	for key in ["fields", "gardens"]:
		for f in root.get_meta(key, []):
			if not (f is Array) or f.size() < 3 or not (f[0] is Vector3) or not (f[1] is Vector2):
				continue
			var c := Vector2(f[0].x, f[0].z)
			var half: Vector2 = f[1] * 0.5
			var b := Basis(Vector3.UP, float(f[2]))
			var rect := PackedVector2Array()
			for corner in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
				var w: Vector3 = b * Vector3(corner.x, 0, corner.y)
				rect.append(c + Vector2(w.x, w.z))
			out.append(rect)
			goals.append(c - c.normalized() * minf(half.x, half.y))
	for g: Vector2 in goals:
		var best_d := maxf(0.0, g.length() - sq) if sq > 0.0 else INF
		var near := g.normalized() * sq
		for seg in segs:
			var q := Geometry2D.get_closest_point_to_segment(g, seg[0], seg[1])
			if g.distance_to(q) < best_d:
				best_d = g.distance_to(q)
				near = q
		if best_d < 0.02 or best_d == INF:
			continue
		var side := (near - g).normalized().orthogonal() * 0.07  # a footpath, about 0.15 wide
		out.append(PackedVector2Array([g + side, near + side, near - side, g - side]))
		var o := 0.09
		out.append(PackedVector2Array([g + Vector2(-o, -o), g + Vector2(o, -o), g + Vector2(o, o), g + Vector2(-o, o)]))
	return out


# --- on a worker -------------------------------------------------------------------------------------------------------

## One chunk of one map baked by Recast and handed back. Never written on its own: the launch lays the bake's whole
## pack (write_pack, one file per land), so a chunk file was never read again (8,018 files, 145 MB in one player's
## folder, 2026-11-20). On a worker thread: it reads the land's water (terrain.gd: tile kinds, the river mask, an
## Image) and nothing the main thread writes (fords come copied).
static func _bake(gen: int, kind: StringName, c: Vector2i, land: LandFaces, inputs: Dictionary, fords: Array, wet: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var layers := {}
	var parts := _split(kind, land.faces(), fords, wet)  # layer -> faces
	if kind != WATER and not (inputs["ways"] as Array).is_empty():
		var ways := ways_faces(parts[&"open"], inputs["ways"])
		if not ways.is_empty():
			parts[&"ways"] = ways
	for layer: StringName in parts:
		if (parts[layer] as PackedVector3Array).is_empty():
			continue  # no ground of this layer here (a chunk of dry land on the ships' map)
		var nm := _recast(kind, c)
		var src := NavigationMeshSourceGeometryData3D.new()
		src.add_faces(parts[layer], Transform3D.IDENTITY)
		if kind != WATER:
			_carve(src, kind, layer, inputs)
		NavigationServer3D.bake_from_source_geometry_data(nm, src)
		_lock.lock()
		baked += 1
		_lock.unlock()
		layers[layer] = nm
	_lock.lock()
	_done.append([kind, c, String(inputs["sig"]), layers, Time.get_ticks_usec() - t0, gen])
	_lock.unlock()


## The chunk's land triangles sorted by layer: for the land maps, the ways (cut out of the land under them, at the
## land's own heights), the open dry land, and (wide and host) a river's water; for the water map, the sea and lakes
## deeper than the draft, laid flat at the waterline.
## The land's water as plain values for a worker (main thread, once per dispatch): the tile kinds and the river mask
## are packed arrays, copied on write, so a terrain rebuilt meanwhile never changes what a running bake reads
## (thread_safe_apis: a node in the tree is the main thread's; the bake once read terrain.tile_at/in_river directly).
static func _water_of(land: Node3D) -> Dictionary:
	return {"tiles": land.get("_tiles"), "w": int(land.width), "h": int(land.height), "river": land.get("_river"),
		"rw": int(land.get("_rw")), "rh": int(land.get("_rh")), "per": float(land.land_per_unit), "wet": int(land.get("_wet_from")),
		"sea": float(land.SEA_LEVEL), "dry": float(land.SEA_LEVEL + land.DRY_ABOVE), "tile": float(land.TILE)}


## terrain.tile_at(..) == "Lake" on _water_of's values.
static func _lake(wet: Dictionary, wx: float, wz: float) -> bool:
	var tiles: PackedStringArray = wet["tiles"]
	if tiles.is_empty():
		return false
	var w: int = wet["w"]
	var x := clampi(floori(wx / float(wet["tile"])), 0, w - 1)
	var y := clampi(floori(wz / float(wet["tile"])), 0, int(wet["h"]) - 1)
	return tiles[y * w + x] == "Lake"


## terrain.in_river on _water_of's values.
static func _river(wet: Dictionary, wx: float, wz: float) -> bool:
	var mask: PackedByteArray = wet["river"]
	if mask.is_empty():
		return false
	var rw: int = wet["rw"]
	var rh: int = wet["rh"]
	var x := int(wx * float(wet["per"]))
	var z := int(wz * float(wet["per"]))
	x = 0 if x < 0 else (rw - 1 if x >= rw else x)
	z = 0 if z < 0 else (rh - 1 if z >= rh else z)
	return mask[z * rw + x] >= int(wet["wet"])


static func _split(kind: StringName, faces: PackedVector3Array, fords: Array, wet: Dictionary) -> Dictionary:
	var sea: float = wet["sea"]
	var dry: float = wet["dry"]
	var deep: float = sea - Data.num("ground", "nav.water.draft", 0.12)
	var open := PackedVector3Array()
	var river := PackedVector3Array()
	var water := PackedVector3Array()
	for i in range(0, faces.size() - 2, 3):
		var a := faces[i]
		var b := faces[i + 1]
		var c := faces[i + 2]
		var m := (a + b + c) / 3.0
		if kind == WATER:
			if a.y < deep and b.y < deep and c.y < deep:
				water.append_array([Vector3(a.x, sea, a.z), Vector3(b.x, sea, b.z), Vector3(c.x, sea, c.z)])
			continue
		var lake := _lake(wet, m.x, m.z)
		if a.y <= dry or b.y <= dry or c.y <= dry or lake:
			continue  # the sea or a lake
		if _river(wet, m.x, m.z) and not _ford(Vector2(m.x, m.z), fords):
			if kind != &"walk":
				river.append_array([a, b, c])
			continue
		open.append_array([a, b, c])
	if kind == WATER:
		return {&"ways": water}  # one layer, at the ways' cost
	var out := {&"open": open}
	if not river.is_empty():
		out[&"river"] = river
	return out


static func _ford(q: Vector2, fords: Array) -> bool:
	for f in fords:
		if q.distance_to(Geometry2D.get_closest_point_to_segment(q, f[0], f[1])) <= float(f[2]):
			return true
	return false


## Recast's settings for a chunk of `kind`'s map: its cell, no radius of its own on the land (what stands comes grown
## by the body's radius, so the layers' edges meet), the hull's half beam on the water, cut to the chunk's square.
static func _recast(kind: StringName, c: Vector2i) -> NavigationMesh:
	var chunk := _chunk_size()
	var nm := NavigationMesh.new()
	nm.cell_size = _cell(kind)
	nm.cell_height = _cell_height()
	nm.agent_radius = radius(kind) if kind == WATER else 0.0
	nm.agent_height = Data.num("ground", "nav.height", 0.2)
	nm.agent_max_climb = Data.num("ground", "nav.climb", 0.06)
	nm.agent_max_slope = Data.num("ground", "nav.slope", 40.0)
	nm.region_min_size = 2.0
	nm.region_merge_size = 20.0
	nm.edge_max_error = 1.3
	nm.detail_sample_distance = 6.0
	nm.detail_sample_max_error = 1.0
	# Recast's partition (ground.json nav.partition): watershed. Measured on a walk chunk (tools/nav_partition_bench.gd):
	# watershed 33 ms and 936 polygons, monotone 26 ms but twice the polygons, layers 1,060 ms.
	nm.sample_partition_type = PARTITIONS.get(String(Data.value("ground", "nav.partition", "watershed")), NavigationMesh.SAMPLE_PARTITION_WATERSHED)
	nm.filter_baking_aabb = AABB(Vector3(c.x * chunk, -50.0, c.y * chunk), Vector3(chunk, 100.0, chunk))
	return nm


## What stands carved out of a land layer, grown by the body's radius; the ways carved out of the open land and the
## river (they are their own layer), and the ways layer laid where they run.
static func _carve(src: NavigationMeshSourceGeometryData3D, kind: StringName, layer: StringName, inputs: Dictionary) -> void:
	var r := radius(kind)
	for o: PackedVector2Array in inputs["obstacles"]:
		_obstruct(src, o, r)
	var room := r + (Data.num("ground", "nav.engine_room", 0.5) if kind == &"host" else 0.0)
	for o: PackedVector2Array in inputs.get("engines", []):
		_obstruct(src, o, room)
	if layer != &"ways":
		for w: PackedVector2Array in inputs["ways"]:
			_obstruct(src, w, 0.0)


static func _obstruct(src: NavigationMeshSourceGeometryData3D, o: PackedVector2Array, grow: float) -> void:
	if o.size() < 3:
		return
	var ccw := o
	if Geometry2D.is_polygon_clockwise(o):
		ccw = o.duplicate()
		ccw.reverse()
	var grown: Array = Geometry2D.offset_polygon(ccw, grow, Geometry2D.JOIN_MITER) if grow > 0.0 else [ccw]
	for g: PackedVector2Array in grown:
		if Geometry2D.is_polygon_clockwise(g):
			continue
		for part in Ground.convex_parts(g):
			var v := PackedVector3Array()
			for p in part:
				v.append(Vector3(p.x, 0, p.y))
			src.add_projected_obstruction(v, -50.0, 100.0, true)


## The ways layer's faces: the land's own triangles cut to the ways' outlines, each piece lifted onto its triangle.
## The ways kept in a grid of WAYS_GRID cells first, so a triangle is tested only against the ways over its own cells
## (every triangle against every way was the workers' largest cost at Kingsmere, 2026-12-03: ways_faces 79 ms of a
## 163 ms bake, a town chunk's hundreds of lanes, paths and doorsteps against each of its triangles).
const WAYS_GRID := 1.0  # world units: about a land triangle's span, a street's few widths
static func ways_faces(open: PackedVector3Array, ways: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	if ways.is_empty():
		return out
	var boxes: Array[Rect2] = []
	var grid := {}  # cell (Vector2i) -> PackedInt32Array: the ways whose bounds cover it
	for k in ways.size():
		var w: PackedVector2Array = ways[k]
		var lo := w[0]
		var hi := w[0]
		for p in w:
			lo = lo.min(p)
			hi = hi.max(p)
		boxes.append(Rect2(lo, hi - lo))
		for x in range(floori(lo.x / WAYS_GRID), floori(hi.x / WAYS_GRID) + 1):
			for z in range(floori(lo.y / WAYS_GRID), floori(hi.y / WAYS_GRID) + 1):
				var cell := Vector2i(x, z)
				var at: PackedInt32Array = grid.get(cell, PackedInt32Array())
				at.append(k)
				grid[cell] = at
	var seen := PackedInt32Array()  # way -> the last triangle it was tested against (a way over several cells, once)
	seen.resize(ways.size())
	seen.fill(-1)
	for i in range(0, open.size() - 2, 3):
		var a := open[i]
		var b := open[i + 1]
		var c := open[i + 2]
		var tri := PackedVector2Array([Vector2(a.x, a.z), Vector2(b.x, b.z), Vector2(c.x, c.z)])
		var tb := Rect2(tri[0], Vector2.ZERO).expand(tri[1]).expand(tri[2])
		for x in range(floori(tb.position.x / WAYS_GRID), floori(tb.end.x / WAYS_GRID) + 1):
			for z in range(floori(tb.position.y / WAYS_GRID), floori(tb.end.y / WAYS_GRID) + 1):
				var at: Variant = grid.get(Vector2i(x, z))
				if at == null:
					continue
				for k: int in (at as PackedInt32Array):
					if seen[k] == i:
						continue
					seen[k] = i
					if not boxes[k].intersects(tb):
						continue
					for piece in Geometry2D.intersect_polygons(tri, ways[k]):
						var idx := Geometry2D.triangulate_polygon(piece)
						for t in range(0, idx.size() - 2, 3):
							var p0 := _lift(piece[idx[t]], a, b, c)
							var p1 := _lift(piece[idx[t + 1]], a, b, c)
							var p2 := _lift(piece[idx[t + 2]], a, b, c)
							# Godot's winding for source faces (as Terrain3D gives them): clockwise seen from above, the
							# right-hand normal pointing down; the other way Recast takes the face for a ceiling and bakes nothing.
							if (p1 - p0).cross(p2 - p0).y > 0.0:
								out.append_array([p0, p2, p1])
							else:
								out.append_array([p0, p1, p2])
	return out


## `q` (XZ) on the plane of the triangle a, b, c: its height by the triangle's barycentric weights.
static func _lift(q: Vector2, a: Vector3, b: Vector3, c: Vector3) -> Vector3:
	var w := Geometry3D.get_triangle_barycentric_coords(Vector3(q.x, 0, q.y), Vector3(a.x, 0, a.z), Vector3(b.x, 0, b.z), Vector3(c.x, 0, c.z))
	return Vector3(q.x, a.y * w.x + b.y * w.y + c.y * w.z, q.y)


# --- back on the main thread ---------------------------------------------------------------------------------------

## Bakes back from the workers laid on their maps, one region per layer at its travel cost; what was baked afresh kept.
## Taken off the workers at once (another bake may go out), laid on the maps together at most every nav.land_every
## seconds: every region given a new mesh dirties its map, and the server rebuilds the map's edge connections on its
## next sync in the physics step (live13: 66-89 bakes landing one by one, physics 162 ms a frame, worst 1.1 s).
static func _land_done() -> void:
	_lock.lock()
	var done := _done.duplicate()
	_done.clear()
	_lock.unlock()
	for d in done:
		if int(d[5]) != _gen:
			continue  # baked for an earlier start
		_out -= 1
		_landing.append(d)
	var now := float(Time.get_ticks_msec())
	if _landing.is_empty() or now - _landed_at < Data.num("ground", "nav.land_every", 0.5) * 1000.0:
		return
	_landed_at = now
	landings += 1
	for d in _landing:
		var kind: StringName = d[0]
		var c: Vector2i = d[1]
		var ch: Dictionary = _chunks[kind][c]
		ch["out"] = false
		ch["sig"] = d[2]
		var regions: Dictionary = ch["regions"]
		var layers: Dictionary = d[3]
		ch["meshes"] = layers  # write_pack and the reign's pack (the server keeps no copy to read back)
		if d.size() > 7 and not (d[7] as Dictionary).is_empty():
			ch["from"] = d[7]  # what the bake's inputs hashed to: _why names what play changed
		for layer: StringName in LAYERS:
			if not layers.has(layer) or (layers[layer] as NavigationMesh).get_polygon_count() == 0:
				if regions.has(layer):
					NavigationServer3D.free_rid(regions[layer])
					regions.erase(layer)
				continue
			if not regions.has(layer):
				var reg := NavigationServer3D.region_create()
				NavigationServer3D.region_set_map(reg, _maps[kind])
				NavigationServer3D.region_set_travel_cost(reg, _cost(layer))
				regions[layer] = reg
			var built := ch.get("built", {}) as Dictionary  # layer -> the region's iteration before this mesh was set
			built[layer] = NavigationServer3D.region_get_iteration_id(regions[layer])
			ch["built"] = built
			NavigationServer3D.region_set_navigation_mesh(regions[layer], layers[layer])
		PerfTools.worker("nav_world.bake", int(d[4]))  # worker time: kept out of the frame it lands in (audit 2026-12-05)
		if d.size() <= 6:
			_dirty[c] = true  # a bake: judged again against what stands now, so a change while it was out is baked in turn
		if (_pending[kind] as Dictionary).erase(c) and (_pending[kind] as Dictionary).is_empty():
			var regs: Array = []
			for cc in _chunks[kind]:
				var cd: Dictionary = _chunks[kind][cc]
				for layer in cd["regions"]:
					regs.append([cd["regions"][layer], int((cd.get("built", {}) as Dictionary).get(layer, -1))])
			_await[kind] = {"regs": regs, "map_at": -1}
	_landing.clear()


static func _cost(layer: StringName) -> float:
	match layer:
		&"open":
			return Data.num("ground", "nav.open_cost", 2.5)
		&"river":
			return Data.num("ground", "nav.river_cost", 12.0)
	return 1.0
