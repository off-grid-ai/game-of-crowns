extends Node3D
const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads (never the pool)
const PerfTools := preload("res://scripts/perf_tools.gd")
const WorldStore := preload("res://scripts/world_store.gd")  # what is built instead of restored, named in one inventory
const WorldClock := preload("res://scripts/world_clock.gd")  # the realm's clock: stops while paused
const ViewTier := preload("res://scripts/view_tier.gd")  # the one frame budget every staged loop draws on
## The land between the towns: farmsteads with their barns and fields, the
## hedgerows that divide the fields, crops in the fields and grass underfoot.
## Laid out from the map and the towns, the same every time for the same realm,
## and kept patch by patch: a town founded or razed redraws only the farms
## around it. Each patch is laid out once and kept (kept.gd 'farms', a PackedScene by what it holds: tools/bake.gd keeps
## every baked realm's), and read back on Godot's loader threads after that, made a node on a worker
## (realm_chunks.gd unpack); what it did to the land round it (the woods felled, the soil ploughed, its cart tracks,
## the fields it holds) is kept on it and done again as it joins (_settle_patch). Nothing is laid out again in play.

const Units := preload("res://scripts/world_units.gd")  # the world's one scale (Units.M)
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
const Real = preload("res://scripts/realistic.gd")
const Kept := preload("res://scripts/kept.gd")
const Batch := preload("res://scripts/batch.gd")
const S := Units.M  # game units per metre
static var NEAR_TOWN: float = preload("res://scripts/data.gd").num("countryside", "near_town", 2.4)  # tiles kept clear around a town for its own fields
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand
const CHUNK := 20.0  # farms are kept and batched by patch of land, so distant ones still cull
const Chunks := preload("res://scripts/realm_chunks.gd")  # a kept patch packed and read back (pack_kept, unpack)

var terrain: Node3D
var roads: Node3D
var towns: Node3D  # the towns, for their squares, lanes and doors (found beside us if unset)
var land_use: Node3D  # the towns' worked fields (land_use.gd): no tufts on them
const Bulk := preload("res://scripts/bulk.gd")  # the one drawer of repeated things
var _hedge: Mesh  # the hedgerows' bush as they draw it: its lighter level (bulk.gd lighter_plain), a kept mesh (_farm_meshes)
var _fruit: Array = []  # orchard trees: the catalogue's orchard_tree (the nature set's oaks, data/assets.json), grown small
const FIELDS := ["field-wheat", "field-green", "field-fallow"]  # the kinds of field a farmstead ploughs (field_ground paints each)

var _realm := ""  # the realm the farm sites were surveyed for
var _city_sig := ""  # the cities (ids and tiles) the farms were last laid out for: none changed, none laid again
var _sites: Array = []  # {tile, at, seed}: every farmstead the open land offers
var _patches := {}  # "cx|cz" -> {sig, node, steads}: the farms drawn, by patch of land
var _laid := 0  # goes up whenever a patch is laid or taken up
var _want = null  # the towns of the latest report, waiting for the current pass
var _busy := false


func _ready() -> void:
	warm_farm_meshes()  # the hedge and orchard meshes read on the loader threads while the loading card is up
	# The crops follow the seasons: a cheap look at the calendar now and then
	# rather than every frame.
	var t := Timer.new()
	t.wait_time = 1.0
	t.autostart = true
	t.timeout.connect(_check_season)
	add_child(t)
	# The people at work in the fields near the camera, and the flocks on the fallow (field_work.gd).
	if preload("res://scripts/field_work.gd").on():
		var fw := preload("res://scripts/field_work.gd").new()
		fw.name = "FieldWork"
		fw.land = self
		add_child(fw)


## Brings the countryside in line with the towns. A coroutine that gives the
## frame back every few milliseconds; reports arriving meanwhile are folded
## into one more pass at the end, so it never runs twice at once.
func build(cities: Array) -> void:
	_want = cities
	if _busy or terrain.width == 0:
		return
	_busy = true
	while _want != null:
		var next: Array = _want
		_want = null
		await _update(next)
	_busy = false


## Whether every farm the latest report asked for stands (the loading card waits for it: nothing laid in front of the player).
func laid() -> bool:
	return not _busy and _want == null


func _update(cities: Array) -> void:
	if towns == null:
		towns = get_parent().get("towns")
	if _hedge == null:
		await _farm_meshes()
	var realm := _realm_now()
	if realm != _realm:
		# A new realm: survey its open land once for where farms can stand.
		for p in _patches:
			if is_instance_valid(_patches[p]["node"]):
				_patches[p]["node"].queue_free()
		_patches.clear()
		_city_sig = ""
		if roads:
			roads.clear_tracks()
		_sites = await _survey()
		if realm != _realm_now():
			if _want == null:
				_want = cities  # the land changed under the survey: once more
			return
		_realm = realm
	# Which farms stand (none too close to a town) and where each one's track
	# leads, gathered by patch; a patch is redrawn only when that changes. Read only when a town came, went or moved
	# (the cities' ids and tiles): a world sync that changed none skips it (supervisor's battle run nav7: the
	# countryside walked every farm site against every town on each world sync).
	var city_sig := str(cities.map(func(c): return [c.get("id"), c.get("x"), c.get("y")]))
	if city_sig == _city_sig:
		await _grass(cities)
		return
	var want := {}
	# Every farm site against every town, on every reading: paced like the raising below (FPS P0: 'countryside'
	# held frames up to 360 ms before its first pause in the 6aaf2121 run).
	var gather := Time.get_ticks_msec()
	for s in _sites:
		if Time.get_ticks_msec() - gather > 8:
			await PerfTools.next_frame(&"countryside:97")
			if realm != _realm_now():
				if _want == null:
					_want = cities  # the land changed while gathering: once more
				return
			gather = Time.get_ticks_msec()
		var tile: Vector2i = s["tile"]
		if _near_town(cities, tile.x, tile.y):
			continue
		var near = null
		var near_d := 3.5  # tiles
		for c in cities:
			var cd := Vector2(float(c["x"]) - tile.x, float(c["y"]) - tile.y).length()
			if cd < near_d:
				near_d = cd
				near = terrain.world_pos(float(c["x"]), float(c["y"]))
		var at: Vector3 = s["at"]
		var key := "%d|%d" % [floori(at.x / CHUNK), floori(at.z / CHUNK)]
		if not want.has(key):
			want[key] = []
		want[key].append([s, near])
	for key in _patches.keys():
		if not want.has(key):
			_drop(key)
	for key in want:
		var sig := str(want[key].map(func(e): return [e[0]["tile"], e[1]]))
		if _patches.has(key) and _patches[key]["sig"] == sig:
			continue
		_drop(key)
		await _raise(key, want[key], sig)  # a farmstead at a time on the frame budget (_turn)
		if realm != _realm:
			return
	_city_sig = city_sig
	await _grass(cities)


## The farms' own models: [model path, kept path, drawn lighter], the hedgerows' bush first (the painted ground's
## fuller hedge, catalogue hedge_painted, drawn at its lighter level: bulk.gd), then each orchard tree.
static func farm_models() -> Array:
	var hedge := Real.path_of("hedge_painted")
	var out := [[hedge, _farm_kept(hedge, true), true]]
	for i in Real.variants("orchard_tree").size():
		var tree := Real.path_of("orchard_tree", i)
		out.append([tree, _farm_kept(tree, false), false])
	return out


## A farm model's kept mesh (kept.gd models), named by its model and the share it is drawn at (ground.json bulk.lighter).
static func _farm_kept(model: String, light: bool) -> String:
	return Kept.path("models", "farm_" + str([model, Bulk.share(model) if light else -1.0]).md5_text().substr(0, 16))


## The grass's own models: [model path, kept path, how much of it snow buries], each drawn at its lighter level
## (bulk.gd) and bending in the wind (_windy), kept as drawn (kept.gd models), so play reads them back like the farms'.
static func tuft_models() -> Array:
	var plants: Dictionary = preload("res://scripts/data.gd").value("weather", "plants", {})
	var out := []
	for n: String in TUFTS:
		var model := "res://assets/" + n
		var bury := float(plants.get("flowers", 1.0)) if n.begins_with("meshy/nt_flowers") else float(plants.get("grass", 0.6))
		out.append([model, Kept.path("models", "tuft_" + str([model, Bulk.share(model), bury]).md5_text().substr(0, 16)), bury])
	return out


## Every kept farm and grass mesh asked of Jobs' loader threads (the countryside made at boot, under the loading card).
static func warm_farm_meshes() -> void:
	for m: Array in farm_models() + tuft_models():
		if Kept.has(m[1]):
			preload("res://scripts/jobs.gd").request(m[1])


const HouseBuilder := preload("res://scripts/house_builder.gd")  # a farm model's pieces gathered and its levels made (_make_farm)
const FarmLoader := preload("res://scripts/jobs.gd")  # the farm meshes read on Jobs' loader threads (_take)
var mesh_steps_ms: Array = []  # the main thread's ms between frames while the farm meshes came (tools/farm_mesh_probe.gd)
var mesh_made := 0  # how many were made here rather than read kept (the probe)
var _step_at := 0


## The hedge and the orchard trees as kept meshes with their detail levels (kept.gd, kept_mesh.gd): taken from the loader
## threads as they arrive (asked at boot: warm_farm_meshes), the main thread polling a frame at a time and never
## waiting (2026-12-04 frame report: 268 ms at the King's road step, house_builder bake_path's gather and its wait for
## the levels, in one frame). Where none is kept (the bake, tools/bake.gd, or a first run) each is made once (_make_farm).
func _farm_meshes() -> void:
	_step_at = Time.get_ticks_usec()
	var got: Array = []
	for m: Array in farm_models():
		got.append(await _farm_mesh(m[0], m[1], m[2]))
	_hedge = got[0]
	_fruit = got.slice(1).filter(func(x: Variant) -> bool: return x != null)
	mesh_steps_ms.append((Time.get_ticks_usec() - _step_at) / 1000.0)


## `dress` (a mesh in, the mesh to draw out: the grass's wind) is done before it is kept, so the kept file is it as drawn.
func _farm_mesh(model: String, kept: String, light: bool, dress := Callable(), what := "farm_mesh") -> Mesh:
	if Kept.has(kept):
		var read: Variant = await _take(kept)
		if read is Mesh:
			return read
		if kept.begins_with(Kept.USER):
			DirAccess.remove_absolute(kept)  # unreadable: made again
	return await _make_farm(model, kept, light, dress, what)


## Made once and kept: the model read on a loader thread, its pieces gathered into one mesh (house_builder.gd
## _bake_cpu), indexed and given its detail levels and lighter level on a worker (Jobs.run: _lods_of, bulk.gd
## lighter_plain), handed to the renderer and written from its plain arrays (Kept.keep).
func _make_farm(model: String, kept: String, light: bool, dress := Callable(), what := "farm_mesh") -> Mesh:
	if model == "" or not ResourceLoader.exists(model):
		return null
	if WorldStore.missing(what, model.get_file()):  # the bake's copy is missing: nothing made in play
		return null
	preload("res://scripts/jobs.gd").request(model)
	var scene: Variant = await _take(model)  # held through the gather, so its load() finds it read
	if scene == null:
		return null
	var gathered: ImporterMesh = HouseBuilder.new()._bake_cpu([[model, Transform3D()]])
	var surfs: Array = []
	for s in gathered.get_surface_count():
		surfs.append([gathered.get_surface_arrays(s).duplicate(), gathered.get_surface_material(s)])
	var out: Array = [null, false]
	var named := model if light else ""
	var work := func() -> ImporterMesh:
		var im := HouseBuilder._lods_of(surfs)
		return Bulk.lighter_plain(im, named) if named != "" else im
	var landed := func(im: Variant) -> void:
		out[0] = im
		out[1] = true
	get_node("/root/Jobs").run(work, landed, "farm_mesh")  # the Jobs autoload: its payload held until reaped there
	while not out[1]:
		await _tick(&"countryside:farm_mesh")
	var plain: ImporterMesh = out[0]
	if plain == null:
		return null
	var mesh := plain.get_mesh()
	mesh.set_meta("path", model)
	if dress.is_valid():
		mesh = dress.call(mesh)
	MeshCpu.keep(mesh, plain)  # measured from the plain arrays (nav_ground), never read back
	Kept.keep(mesh, kept, plain)
	mesh_made += 1
	return mesh


## A read asked of Jobs' loader threads, polled a frame at a time (asked again if another took it first: kept.gd poll).
func _take(path: String) -> Variant:
	while true:
		var st := FarmLoader.status(path)
		if st == ResourceLoader.THREAD_LOAD_LOADED or st == ResourceLoader.THREAD_LOAD_FAILED:
			return FarmLoader.take(path)
		if st == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			FarmLoader.request(path)
		await _tick(&"countryside:farm_read")
	return null


func _tick(who: StringName) -> void:
	mesh_steps_ms.append((Time.get_ticks_usec() - _step_at) / 1000.0)
	await PerfTools.next_frame(who)
	_step_at = Time.get_ticks_usec()


## Every tile of open grass or plain that holds a farmstead, decided by the
## tile alone, so one town more or less doesn't move every farm in the realm.
func _survey() -> Array:
	var sites: Array = []
	var slice := Time.get_ticks_msec()
	var rng := RandomNumberGenerator.new()
	for ty in terrain.height:
		if Time.get_ticks_msec() - slice > 10:
			await PerfTools.next_frame(&"countryside:144")
			slice = Time.get_ticks_msec()
		for tx in terrain.width:
			if not (terrain.tile_at(tx, ty) in ["Grassland", "Plains"]):
				continue
			rng.seed = hash(Vector3i(tx, ty, terrain.width * 7919 + terrain.height))
			if rng.randf() > 0.09:
				continue
			var at: Vector3 = terrain.world_pos(tx + rng.randf_range(-0.25, 0.25), ty + rng.randf_range(-0.25, 0.25))
			if terrain.is_land(at.x, at.z):
				sites.append({"tile": Vector2i(tx, ty), "at": at, "seed": rng.randi()})
	return sites


func _realm_now() -> String:
	return "%d:%d:%d" % [terrain.width, terrain.height, hash(terrain.terrain)]


func _near_town(cities: Array, tx: int, ty: int) -> bool:
	for c in cities:
		if Vector2(float(c["x"]) - tx, float(c["y"]) - ty).length() < NEAR_TOWN:
			return true
	return false


## The fallow fields within `r` of `p` (world, flat): [middle, size, yaw] each, read-only (the
## flocks graze them: field_work.gd).
func fallow_near(p: Vector2, r: float) -> Array:
	var out: Array = []
	for key in _patches:
		for stead in _patches[key]["steads"]:
			if Vector2((stead["at"] as Vector3).x, (stead["at"] as Vector3).z).distance_to(p) > r + 4.0:
				continue
			for f in stead["fields"]:
				if (f as Array).size() > 3 and String(f[3]) == "" and Vector2((f[0] as Vector3).x, (f[0] as Vector3).z).distance_to(p) < r:
					out.append([f[0], f[1], f[2]])
	return out


## Takes up a patch of farms: its buildings, fields, hedges and tracks.
func _drop(key: String) -> void:
	if not _patches.has(key):
		return
	if is_instance_valid(_patches[key]["node"]):
		Ground.gone(_patches[key]["node"])
		_patches[key]["node"].queue_free()
	for id in _patches[key].get("claims", []):
		Ground.release(id)
	_patches.erase(key)
	if roads:
		roads.clear_tracks(key)
	_laid += 1


## Lays out one patch of land's farms, each with a narrow cart track into a
## town close by. Farms out on their own make do with the fields: a track from
## each to a far town would criss-cross the land with straight lines.
## A patch is raised a piece at a time on the one frame budget (ViewTier.spend_ok, _turn): each farmstead, then its
## buildings' batches, its hedgerows and its orchards, then what stands and what is claimed (live12: resume.countryside:129
## 620 ms and 500 ms in one frame, a whole patch of farms raised between two 8 ms checks). Nothing drawn changes.
func _raise(key: String, farms: Array, sig: String) -> void:
	var path := Kept.path("farms", (sig + terrain.land_key()).md5_text(), "scn")
	var node: Node3D = await _read(path) if Kept.has(path) else null
	if node == null:
		if WorldStore.missing("countryside", key):  # the bake's patch is missing: nothing laid out in play
			return
		node = await _lay(key, farms)
		if node == null:
			return
		var scene := Chunks.pack_kept(node)
		if scene:
			Kept.keep(scene, path)  # the next start reads it back (written on a worker; at once while baking)
	else:
		await _turn()
		add_child(node)
		PerfTools.read("countryside", node)  # the load inventory (perf_tools.gd)
	node.set_meta("sig", sig)
	await _settle_patch(key, node)


## A kept patch read back: on Godot's loader threads, then made a node on a worker (off the tree). Null if unreadable.
func _read(path: String) -> Node3D:
	Loader.request(path, "PackedScene")
	while Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await PerfTools.next_frame(&"countryside:read")
	var scene := Loader.take(path) as PackedScene
	if scene == null:
		if path.begins_with(Kept.USER):
			DirAccess.remove_absolute(path)  # unreadable: laid out again
		return null
	var lib := {"hedge": _hedge}
	for v in _fruit.size():
		lib["fruit:%d" % v] = _fruit[v]
	var out := []
	var task := preload("res://scripts/perf_tools.gd").task("countryside", func() -> void: out.append(Chunks.unpack(scene, func(k: String) -> Mesh: return lib.get(k))), false, "farms " + path.get_file())
	while not WorkerThreadPool.is_task_completed(task):
		await PerfTools.next_frame(&"countryside:read")
	WorkerThreadPool.wait_for_task_completion(task)
	return out[0] as Node3D if not out.is_empty() else null


## Lays out one patch of farms afresh (its patch never kept), in the tree under this: each farmstead, then its
## buildings' batches, its hedgerows and its orchards, a piece at a time on the one frame budget (_turn; live12:
## resume.countryside:129 620 ms and 500 ms in one frame, a whole patch of farms raised between two 8 ms checks). What
## it does to the land round it is noted on the patch (_did) to be done again whenever it is read back.
func _lay(key: String, farms: Array) -> Node3D:
	var node := Node3D.new()
	node.name = "Farms_" + key.replace("|", "_")
	add_child(node)
	_batch.clear()  # a patch given up part way left its buildings here
	_did = {"clears": [], "ploughs": [], "tracks": []}
	var hedges: Array = []
	var steads: Array = []
	var trees: Array = []
	for v in _fruit:
		trees.append([])
	for f in farms:
		await _turn()
		if not is_instance_valid(node):
			return null
		var site: Dictionary = f[0]
		var rng := RandomNumberGenerator.new()
		rng.seed = site["seed"]
		steads.append(_farmstead(node, site["at"], rng, hedges, trees))
		if f[1] != null:
			(_did["tracks"] as Array).append([site["at"], f[1]])
	await _turn()
	if not is_instance_valid(node):
		return null
	_flush(node)
	await _turn()
	if not is_instance_valid(node):
		return null
	_hedgerows(node, hedges, hash(key))
	await _turn()
	if not is_instance_valid(node):
		return null
	for v in trees.size():
		if trees[v].is_empty() or v >= _fruit.size():
			continue
		var mmi := Chunks.batch("fruit:%d" % v, trees[v])
		mmi.multimesh.mesh = _fruit[v]
		Chunks._fill(mmi)
		mmi.name = "Orchard"
		_fade(mmi, 45.0)
		node.add_child(mmi)
	for n in node.find_children("*", "", true, false):
		n.owner = node  # kept whole (Chunks.pack_kept)
	node.set_meta("steads", steads)
	node.set_meta("did", _did)
	node.set_meta("fresh", true)  # its groups and its land's marks are already made: _settle_patch keeps them
	return node


var _did := {}  # what the patch being laid out does to the land round it: {clears: [[at, r]], ploughs: [[c, size, yaw]], tracks: [[from, to]]}


## A patch standing in the tree: what it did to the land round it done (again, when read back: the woods felled, the
## soil ploughed under its fields, its cart tracks), its crops and painted fields marked for the seasons, and what it
## sets down taken as in the way, each hedged field held, hedge and all (Mac 2026-11-15: hosts in the cottages).
func _settle_patch(key: String, node: Node3D) -> void:
	var did: Dictionary = node.get_meta("did", {})
	if not node.get_meta("fresh", false):
		for c in did.get("clears", []):
			terrain.clear_around(c[0], float(c[1]))
		await _turn()
		if not is_instance_valid(node):
			return
		if terrain.land3d and terrain.land3d.land:
			for pl in did.get("ploughs", []):
				plough(terrain, pl[0], pl[1], float(pl[2]))
		for d in node.find_children("*", "Decal", true, false):
			if d.has_meta("ground"):
				d.add_to_group("field_ground")
				_ground_season(d as Decal, _season_name, _through() if _season_name != "" else 0.0)
		for c in node.find_children("*", "MultiMeshInstance3D", true, false):
			if c.has_meta("kind") and c.has_meta("field"):
				c.add_to_group("crops")
				_ripen(c as GeometryInstance3D, _season_name if _season_name != "" else String(terrain.season), _through() if _season_name != "" else 0.0)
		await _turn()
		if not is_instance_valid(node):
			return
	node.remove_meta("fresh")
	for b in Chunks._batches(node):
		if b.has_meta("lod_bias"):
			b.lod_bias = float(b.get_meta("lod_bias"))
	if roads:
		for t in did.get("tracks", []):
			roads.track(t[0], t[1], roads.WIDTH * 0.45, key)
	var kc := key.split("|")
	Ground.stands(node, Rect2(float(kc[0]) * CHUNK - CHUNK, float(kc[1]) * CHUNK - CHUNK, CHUNK * 3.0, CHUNK * 3.0))
	var claims: Array = []
	var steads: Array = node.get_meta("steads", [])
	for stead in steads:
		for f in stead["fields"]:
			var c := Vector2((f[0] as Vector3).x, (f[0] as Vector3).z)
			var half: Vector2 = (f[1] as Vector2) * 0.5 + Vector2(0.12, 0.12)  # the hedge round it
			var poly := PackedVector2Array()
			for corner in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
				poly.append(c + (corner as Vector2).rotated(-float(f[2])))
			var id := "field %s %d" % [key, claims.size()]
			Ground.claim(id, poly, "field")
			claims.append(id)
	_patches[key] = {"sig": node.get_meta("sig", ""), "node": node, "steads": steads, "claims": claims}
	_laid += 1


## Waits for the next frame when this one's staging pot is spent (ViewTier.spend_ok, the one frame budget).
func _turn() -> void:
	if not ViewTier.spend_ok(&"countryside"):
		await PerfTools.next_frame(&"countryside:129")


## One family's holding: a house, often a barn with hay heaped by it, a
## haystack, and two to four fields around it bounded by hedges. Returns what
## its grass keeps off: {at, fields, yard}.
func _farmstead(node: Node3D, at: Vector3, rng: RandomNumberGenerator, hedges: Array, trees: Array) -> Dictionary:
	var yaw := rng.randf() * TAU
	var face := Vector3(sin(yaw), 0, cos(yaw))
	var side := Vector3(face.z, 0, -face.x)
	var yard: Array = [[at, 0.55]]  # [where, how far round it]: the house and what stands by it
	# A farmstead is a cottage or a hovel (towns.json tiers.ladder's two poorest), never a town's merchant house.
	var houses: Array = (Real.variants("house_hovel") + Real.variants("house_poor")).filter(func(n): return Real.footprint(String(n)) != Vector2.ZERO)
	if houses.is_empty():
		houses = Real.names_of("house").filter(func(n): return not n in Real.variants("tavern"))
	if not houses.is_empty():
		_place(houses[rng.randi() % houses.size()], at, yaw)
	if rng.randf() < 0.6 and not Real.names_of("barn").is_empty():
		var barn := at + side * 1.6 + face * 0.3
		_place(Real.names_of("barn")[0], barn, yaw + PI / 2)
		yard.append([barn, 0.6])
		var heap := barn + face * 0.75 + side * rng.randf_range(-0.2, 0.2)
		if terrain.is_land(heap.x, heap.z):
			# A stacked bale by the barn door: the scanned loose-hay pile lay flat as a pale orange
			# disc from any height (a flat stand-in, batch 5's army stills).
			_place(Real.one("haystack"), heap, rng.randf() * TAU)
			yard.append([heap, 0.25])
	if rng.randf() < 0.7:
		_place(Real.one("haystack"), at - side * 1.2 + face * 0.6, rng.randf() * TAU)
		yard.append([at - side * 1.2 + face * 0.6, 0.25])
	if rng.randf() < 0.5:
		_place(Real.one("cart"), at + face * 1.0 - side * 0.4, yaw + rng.randf_range(-0.8, 0.8))
	if rng.randf() < 0.6:
		_place(Real.one("woodpile"), at - side * 0.75 - face * 0.2, yaw + PI / 2)  # the winter's firewood against the wall
		yard.append([at - side * 0.75 - face * 0.2, 0.25])
	# Fields beyond the yard, each a strip with a hedge along its edges.
	var fields: Array = []
	# A kitchen garden by the door: cabbages and beans in rows.
	if rng.randf() < 0.55:
		var g := at + face * 0.9 + side * rng.randf_range(0.3, 0.6)
		if terrain.is_land(g.x, g.z):
			var gsize := Vector2(0.6, 0.4)
			g = on_furrows(terrain, g, gsize)
			if terrain.land3d and terrain.land3d.land:
				plough(terrain, g, gsize, yaw)
			(_did["ploughs"] as Array).append([g, gsize, yaw])
			var veg: String = ["cabbage", "beans"][rng.randi() % 2]
			sow(node, terrain, Vector3.ZERO, veg, g, gsize, yaw, rng)
			fields.append([g, gsize, yaw, veg])
	# An orchard in rows behind the house, its trees small and round.
	if rng.randf() < 0.4 and not _fruit.is_empty():
		var o := at - face * 0.6 - side * 1.5
		for r in 3:
			for c in 3:
				var t: Vector3 = o + side * (c - 1) * 0.42 + face * (r - 1) * -0.42 + Vector3(rng.randf_range(-0.05, 0.05), 0, rng.randf_range(-0.05, 0.05))
				if not terrain.is_land(t.x, t.z):
					continue
				var k := S * rng.randf_range(0.38, 0.5)  # 4-5.4 m (the oaks are about 10.5 m at scale 1), narrowed across so a row's crowns just touch
				trees[rng.randi() % _fruit.size()].append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(k * 0.75, k * rng.randf_range(0.85, 1.1), k * 0.75)), Vector3(t.x, terrain.height_at(t.x, t.z) - 0.02, t.z)))
		yard.append([o, 0.6])
	# Now and then a mill, where the farms around bring their grain.
	if rng.randf() < 0.08 and Real.footprint(Real.one("mill")) != Vector2.ZERO:
		var m := at + face * 2.1 + side * 0.9
		if terrain.is_land(m.x, m.z):
			_place(Real.one("mill"), m, yaw + PI)
			yard.append([m, 0.85])
	for i in rng.randi_range(2, 4):
		var ang := yaw + PI + rng.randf_range(-1.2, 1.2)
		var dist := rng.randf_range(2.2, 3.4)
		var c := at + Vector3(sin(ang), 0, cos(ang)) * dist
		if not terrain.is_land(c.x, c.z):
			continue
		var size := Vector2(rng.randf_range(1.4, 2.4), rng.randf_range(0.8, 1.3))
		var fyaw := ang + rng.randf_range(-0.2, 0.2)
		# Only on open, dry, gentle ground: a field painted over a slope steeper than its paint's
		# depth was cut off in a triangle, and one laid in the woods showed as an orange quad among
		# the trees. The woods are felled where a field is ploughed (realm/data/towns.json farms.*).
		var rise := _rise(c, size, fyaw)
		if rise < 0.0 or rise > FIELD_RISE:
			continue
		terrain.clear_around(c, size.length() * 0.5 + 0.1)
		(_did["clears"] as Array).append([c, size.length() * 0.5 + 0.1])
		var field: String = FIELDS[rng.randi() % FIELDS.size()]
		var tex := field_ground(field)
		c = on_furrows(terrain, c, size)
		var crop: Decal = terrain.paint(node, terrain.tiled(tex, roundi(size.x * 1.5), roundi(size.y * 1.5), preload("res://scripts/land_use.gd").field_edge()), Vector3(c.x, terrain.height_at(c.x, c.z), c.z), size, fyaw)  # its paint 1.5 deep: wider than any rise a field may have (FIELD_RISE)
		mark_field(crop, field, c)
		if terrain.land3d and terrain.land3d.land:
			plough(terrain, c, size, fyaw)  # ploughed soil under the crop
			crop.albedo_mix = FIELD_MIX
		(_did["ploughs"] as Array).append([c, size, fyaw])
		var grows := crop_for(field, rng)
		sow(node, terrain, Vector3.ZERO, grows, c, size, fyaw, rng)
		hedges.append([c, size, fyaw])
		fields.append([c, size, fyaw, grows])  # [middle, size, yaw, crop ("" lies fallow)]
	return {"at": at, "fields": fields, "yard": yard}


var _batch := {}  # model -> transforms, for the patch being laid out
static var FIELD_RISE: float = preload("res://scripts/data.gd").num("towns", "farms.fieldRise", 0.35)  # the most a farm field's ground may rise across it (game units)


## How far the ground rises across a field (its middle, corners and the middles of its sides),
## or -1 when any of them is water.
func _rise(c: Vector3, size: Vector2, yaw: float) -> float:
	var b := Basis(Vector3.UP, yaw)
	var lo := INF
	var hi := -INF
	for o in [Vector2.ZERO, Vector2(-0.5, -0.5), Vector2(0.5, -0.5), Vector2(0.5, 0.5), Vector2(-0.5, 0.5), Vector2(0, -0.5), Vector2(0.5, 0), Vector2(0, 0.5), Vector2(-0.5, 0)]:
		var w: Vector3 = c + b * Vector3(o.x * size.x, 0, o.y * size.y)
		if not terrain.is_land(w.x, w.z):
			return -1.0
		var y: float = terrain.height_at(w.x, w.z)
		lo = minf(lo, y)
		hi = maxf(hi, y)
	return hi - lo


func _place(kind: String, at: Vector3, yaw: float) -> void:
	if not terrain.is_land(at.x, at.z):
		return
	if not _batch.has(kind):
		_batch[kind] = []
	_batch[kind].append(Transform3D(Basis(Vector3.UP, yaw), Vector3(at.x, terrain.height_at(at.x, at.z) - 0.02, at.z)))


## Draws a patch's farm buildings, one batch per model.
func _flush(node: Node3D) -> void:
	for kind in _batch:
		var xfs: Array = _batch[kind]
		for part in Real.parts(kind):
			var mmi := Batch.make("", part[0], xfs.map(func(t: Transform3D): return t * part[1]))  # kept with its patch
			# Out in the country a cart or a woodpile is a speck past a short
			# walk, a farmhouse past a valley: no frame spent on them beyond.
			var m: float = float(Real.KIT.get(kind, ["", 10.0])[1])
			_fade(mmi, 18.0 if m < 4.0 else (45.0 if m < 15.0 else 70.0))
			node.add_child(mmi)
	_batch.clear()


func _fade(g: GeometryInstance3D, end: float) -> void:
	preload("res://scripts/fade.gd").out(g, end)  # fades, never pops


## Bushes planted shoulder to shoulder along the edges of every field.
func _hedgerows(node: Node3D, fields: Array, seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var xf: Array = []
	for f in fields:
		var c: Vector3 = f[0]
		var size: Vector2 = f[1]
		var b := Basis(Vector3.UP, float(f[2]))
		var corners := [Vector3(-0.5, 0, -0.5), Vector3(0.5, 0, -0.5), Vector3(0.5, 0, 0.5), Vector3(-0.5, 0, 0.5)]
		for e in 4:
			if e == 3:
				continue  # one side open: the gate onto the track
			var a: Vector3 = c + b * Vector3(corners[e].x * size.x, 0, corners[e].z * size.y)
			var z: Vector3 = c + b * Vector3(corners[(e + 1) % 4].x * size.x, 0, corners[(e + 1) % 4].z * size.y)
			var steps := int(a.distance_to(z) / 0.09)
			for i in steps:
				var p := a.lerp(z, (i + 0.5) / steps)
				if not terrain.is_land(p.x, p.z):
					continue
				var s := 0.11 * rng.randf_range(0.85, 1.25)
				xf.append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(s, s * rng.randf_range(0.9, 1.3), s)), Vector3(p.x, terrain.height_at(p.x, p.z) - 0.02, p.z)))
	if xf.is_empty():
		return
	# One batch for the patch, kept with it: the bush's lighter level (bulk.gd lighter), its detail picked by the size
	# it is drawn at (bulk.gd LOD_PX), as the one drawer draws it.
	var mmi := Chunks.batch("hedge", xf)
	mmi.multimesh.mesh = _hedge
	Chunks._fill(mmi)
	mmi.name = "Hedges"
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_fade(mmi, 35.0)
	mmi.set_meta("lod_bias", minf(0.11 * 1.25 * Bulk._lod_k, 1.0))  # set as it stands (_settle_patch), over batch.gd's own
	node.add_child(mmi)


# --- fields and crops (towns sow theirs with these too) ------------------------------

## The crops, each fitted once to the realm's scale: wheat about a metre
## tall, barley a little shorter, flax (the nature kit's tall wispy grass) and
## beans (its small leafy plant) knee-high, cabbages a third of a metre across,
## hay heaped two and a half metres long.
static var CROP_MODELS := {"wheat": Real.path_of("crop_wheat"), "barley": Real.path_of("crop_barley"), "flax": Real.path_of("crop_flax"), "beans": Real.path_of("crop_beans"), "cabbage": Real.path_of("crop_cabbage"), "hay": Real.path_of("crop_hay")}  # by component (realm/data/assets.json)
const CROP_SIZE := {"wheat": 0.15, "barley": 0.12, "flax": 0.09, "beans": 0.06, "cabbage": 0.04, "hay": 0.3}  # cereals and flax by height, the rest by their longest side
## Standing grain sown close (batch 8b look2: the wheat read as flat ochre squares from roof height: its
## cards are 84% cut away, so a sparse field showed its painted ground), swaying in the one wind as the
## grass does (plant_wind.gdshader; CROP_SWAY the bend), its cards cut a little fuller (CROP_CUT).
static var CROP_SWAY: float = preload("res://scripts/data.gd").num("countryside", "crop.sway", 1.2)  # the ears move about a fifth of their height in a fresh breeze (h² law in the shader)
static var CROP_CUT: float = preload("res://scripts/data.gd").num("countryside", "crop.cut", 0.32)
const CROP_ROWS := {"wheat": [0.03, 0.028], "barley": [0.032, 0.026], "flax": [0.05, 0.04], "beans": [0.08, 0.06], "cabbage": [0.09, 0.08]}  # [between rows, along a row]
const STANDING := ["wheat", "barley", "flax"]  # cut at harvest and left as stubble; the rest are lifted
## How much a ploughed field's painted crop covers its soil (countryside.json field_mix; was 0.55 in three places): lower,
## more of the land's own ground shows through, so a field sits in the land, not on it (g37: hard bright blocks).
static var FIELD_MIX: float = preload("res://scripts/data.gd").num("countryside", "field_mix", 0.55)
static var CROP_REACH: float = preload("res://scripts/data.gd").num("countryside", "crop.reach", 25.0)  # crops are drawn this near the camera; the field's painted colour does beyond
## kind -> its crop mesh (null: none made), on the one cache (cache.gd): let go once no field draws it and none has
## asked in 120 s (it reads back from its kept file).
static var _crop_meshes: RefCounted = preload("res://scripts/cache.gd").make("crop meshes", 120.0)


## A kind of field's painted ground (data/countryside.json field_ground; the painted earth for a kind it doesn't name).
static func field_ground(field: String) -> String:
	var path := String((preload("res://scripts/data.gd").value("countryside", "field_ground", {}) as Dictionary).get(field, ""))
	return path if path != "" and ResourceLoader.exists(path) else "res://assets/ground/terrain3d/dirt-paint.png"


## What a field grows, by the colour painted under it: gold fields wheat or
## barley, green ones cabbages, beans or flax; fallow fields rest.
static func crop_for(field: String, rng: RandomNumberGenerator) -> String:
	if field == "field-wheat":
		return "wheat" if rng.randf() < 0.6 else "barley"
	if field == "field-green":
		return ["cabbage", "beans", "flax"][rng.randi() % 3]
	return ""


static func crop_mesh(kind: String) -> Mesh:
	if _crop_meshes.has(kind):
		var had: Mesh = _crop_meshes.get_or(kind)
		return had
	var kept := Kept.path("crops", kind)  # made once and kept in a file of its own: a kept town's crops point at it
	var mesh: Mesh = load(kept) as Mesh if Kept.has(kept) else null
	if mesh == null and ResourceLoader.exists(CROP_MODELS[kind]) and not preload("res://scripts/world_store.gd").missing("crops", kind):  # made only by the bake
		var baked: ArrayMesh = preload("res://scripts/house_builder.gd").new().bake_path(CROP_MODELS[kind])
		var box := baked.get_aabb()
		var k: float = CROP_SIZE[kind] / (box.size.y if kind in STANDING else maxf(box.size.x, box.size.z))
		# Standing on its own base, at the centre, at the realm's scale.
		var shift := Vector3(box.get_center().x, box.position.y, box.get_center().z)
		var im := ImporterMesh.new()
		for i in baked.get_surface_count():
			var arr := MeshCpu.arrays(baked, i).duplicate(true)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			for v in verts.size():
				verts[v] = (verts[v] - shift) * k
			arr[Mesh.ARRAY_VERTEX] = verts
			var mat := baked.surface_get_material(i)
			if mat is BaseMaterial3D:
				mat = mat.duplicate()
				if not kind in STANDING:  # a lifted crop's own colours calmed to the land's (countryside.json crop.rows_tint; g35 siege: raw scanned greens read as bright blocks)
					mat.albedo_color *= preload("res://scripts/data.gd").colour(preload("res://scripts/data.gd").value("countryside", "crop.rows_tint", []), Color.WHITE)
				# Cut out, never blended: blended leaves sort badly and cost a pass.
				if mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
					mat.alpha_scissor_threshold = 0.5
					mat.cull_mode = BaseMaterial3D.CULL_DISABLED
			im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, mat)
		if kind in ["cabbage", "hay"]:
			im.generate_lods(25.0, 60.0, [])  # the scanned cabbage and hay are dense up close
		mesh = im.get_mesh()
		if kind in STANDING and mesh is ArrayMesh:
			mesh = _windy(mesh)  # the stalks bend in the wind, the ears first
			for i in mesh.get_surface_count():
				var sm := mesh.surface_get_material(i) as ShaderMaterial
				if sm:
					sm.set_shader_parameter("sway", CROP_SWAY)
					sm.set_shader_parameter("alpha_cut", CROP_CUT)
		if mesh:
			Kept.keep(mesh, kept, im)  # written from its plain arrays (the wind's materials from the mesh), never read back
	_crop_meshes.put(kind, mesh)
	return mesh


## Where a field's centre must sit for its ploughed soil to land on the
## ground's own vertices: the soil is then drawn exactly where the field's
## painted crop lies, not up to half a vertex beside it. Moves it at most a few
## centimetres.
static func on_furrows(land: Node3D, c: Vector3, size: Vector2) -> Vector3:
	if land.land3d == null or land.land3d.land == null:
		return c
	var step: float = land.land3d.land.vertex_spacing
	var reach := _soil(size).length() * 0.5 + 0.2  # where paint_field starts its walk
	var snap := func(v: float) -> float: return roundf((v - reach) / step) * step + step * 0.01 + reach
	return Vector3(snap.call(c.x), c.y, snap.call(c.z))


## Ploughed soil into the ground under a field. The soil fades out over the
## last stretch past its edge; it is laid a little smaller, so that fade is
## centred on the field's painted edge.
static func plough(land: Node3D, c: Vector3, size: Vector2, yaw: float) -> void:
	land.land3d.paint_field(c, _soil(size), yaw)


static func _soil(size: Vector2) -> Vector2:
	return size - Vector2(0.12, 0.12)


## Sows a field in rows along its length: one batch of plants, drawn only near
## the camera and casting no shadow. `origin` is where `parent` stands in the
## world. The batch stands at the field's lowest ground, so a young field is
## shown by squashing it down there (the taller plants sink in).
static func sow(parent: Node3D, land: Node3D, origin: Vector3, kind: String, c: Vector3, size: Vector2, yaw: float, rng: RandomNumberGenerator, grow := 1.0) -> void:
	if kind == "":
		return
	var mesh := crop_mesh(kind)
	if mesh == null:
		return
	# spread (countryside.json crop.spread): plants that many times further apart and that much wider, the field as full
	# with a ninth of the plants (Mac's fps card, 2026-11-15: wheat every 0.03 units, ~9,000 a field, one tile 2.8M triangles).
	var spread := float(preload("res://scripts/data.gd").num("countryside", "crop.spread", 1.0))
	var gap: float = CROP_ROWS[kind][0] * grow * spread  # grow: a kitchen garden's crops drawn larger to read from roof height (towns.gd _croft)
	var step: float = CROP_ROWS[kind][1] * grow * spread
	var inset := 0.05
	var rows := maxi(1, int((size.y - inset * 2.0) / gap))
	var per := maxi(1, int((size.x - inset * 2.0) / step))
	var b := Basis(Vector3.UP, yaw)
	var pts: Array = []
	var low := INF
	for r in rows:
		var lz := -size.y * 0.5 + inset + (r + 0.5) * (size.y - inset * 2.0) / rows
		for i in per:
			var lx := -size.x * 0.5 + inset + (i + 0.5) * (size.x - inset * 2.0) / per
			var w: Vector3 = c + b * Vector3(lx + rng.randf_range(-0.3, 0.3) * step, 0, lz + rng.randf_range(-0.15, 0.15) * gap)
			if not land.is_land(w.x, w.z):
				continue
			w.y = land.height_at(w.x, w.z)
			low = minf(low, w.y)
			pts.append(w)
	if pts.is_empty():
		return
	var at := Vector3(c.x, low, c.z)
	var xfs: Array = []
	for i in pts.size():
		var k := rng.randf_range(0.85, 1.15) * grow
		var wide := k * lerpf(1.0, spread, 0.85)  # wider, not taller: the stand reads as dense as before
		xfs.append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(wide, k * rng.randf_range(0.9, 1.1), wide)), pts[i] - at - Vector3(0, 0.01, 0)))
	var mmi := Batch.make("Crop", mesh, xfs)  # it owns where each plant stands: a kept town keeps that, not the renderer's copy
	mmi.position = at - origin
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	preload("res://scripts/fade.gd").out(mmi, CROP_REACH)  # the crop fades into its field's painted colour, never pops
	mmi.set_meta("kind", kind)
	mmi.set_meta("lag", rng.randf())  # each field ripens and is reaped on a day of its own
	mmi.set_meta("field", [c, size, yaw])  # where it lies, for the work in it (field_work.gd)
	mmi.add_to_group("crops")
	_ripen(mmi, _season_name if _season_name != "" else String(land.season), _through() if _season_name != "" else 0.0)
	parent.add_child(mmi)


## The farming year, field by field. Spring: green shoots rising. Summer: the
## crop stands full and green, the grain yellowing toward the season's end.
## Autumn: gold until the field's harvest day, then stubble (or, for cabbages
## and beans, bare earth once lifted). Winter: bare, under the snow.
const Awareness := preload("res://scripts/awareness.gd")  # the realm's rules as the bridge sends them (season length, bands)
## The standing grain's colour at each stage (data/countryside.json crop.tints; g33 landuse: the old bright lime and
## full gold read as hard bright blocks beside the calmed ground; WC3's and AoE2's farms sit muted in the land).
static var TINTS := _tints("crop.tints", {"green": Color(0.5, 0.95, 0.32), "yellowing": Color(0.85, 0.95, 0.5), "gold": Color.WHITE, "stubble": Color(0.78, 0.66, 0.46)})


static func _tints(path: String, fallback: Dictionary) -> Dictionary:
	var D := preload("res://scripts/data.gd")
	var t: Dictionary = D.value("countryside", path, {})
	var out := {}
	for k in fallback:
		out[k] = D.colour(t.get(k, []), fallback[k])
	return out
static var FLAX_TINTS := _tints("crop.flax_tints", {"green": Color(0.8, 1.0, 0.8), "yellowing": Color(1.0, 0.95, 0.6), "gold": Color(1.25, 0.9, 0.5), "stubble": Color(1.0, 0.8, 0.55)})  # flax's own, by stage (countryside.json crop.flax_tints)
static var _season_name := ""
static var _season_from := 0
static var _held := false  # a film's season held (hold_season), whatever the realm's own


## A film aid (autoplay's field step; off in play): the fields' year set to `season`, `t` of the
## way through it, and held there from the realm's own season changes; their crops ripen to it and
## their work follows (field_work.gd).
static func hold_season(season: String, t: float) -> void:
	_held = true
	_season_name = season
	_season_from = WorldClock.msec() - int(clampf(t, 0.0, 1.0) * maxf(Awareness.season_seconds, 1.0) * 1000.0)
static var _tinted := {}  # "kind|stage" -> the crop's material in that colour


## How far through the season the realm is, 0 to 1.
static func _through() -> float:
	return clampf((WorldClock.msec() - _season_from) / 1000.0 / maxf(Awareness.season_seconds, 1.0), 0.0, 1.0)  # the realm's own season (bridge pace)


static func _stage(kind: String, season: String, t: float, lag: float) -> Array:
	match season:
		"winter":
			return ["", 0.0]
		"spring":
			return ["green", lerpf(0.4, 0.7, t)]
		"autumn":
			if t < 0.25 + lag * 0.6:
				return ["gold" if kind in STANDING else "green", 1.0]
			return ["stubble", 0.14] if kind in STANDING else ["", 0.0]
	# Summer, and a realm with no season yet.
	if kind in STANDING and t > 0.55 + lag * 0.35:
		return ["yellowing", 1.0]
	return ["green", lerpf(0.6, 1.0, minf(1.0, t * 2.5))]


## Puts one field's crop at its stage: its height, and its colour for the
## grain and flax (cabbages and beans keep their own green).
static func _ripen(crop: GeometryInstance3D, season: String, t: float) -> void:
	var kind: String = crop.get_meta("kind", "wheat")
	var st := _stage(kind, season, t, float(crop.get_meta("lag", 0.5)))
	var key := "%s|%s|%.2f" % [kind, st[0], st[1]]
	if crop.get_meta("stage", "") == key:
		return
	crop.set_meta("stage", key)
	crop.visible = st[0] != ""
	if st[0] == "":
		return
	crop.scale = Vector3(1.0, float(st[1]), 1.0)
	if kind in STANDING:
		crop.material_override = _tint(kind, st[0])


static func _tint(kind: String, stage: String) -> Material:
	var key := kind + "|" + stage
	if not _tinted.has(key):
		var mat: Material = crop_mesh(kind).surface_get_material(0).duplicate()
		var tint: Color = (FLAX_TINTS if kind == "flax" else TINTS)[stage]
		if kind == "barley":
			tint *= Color(1.05, 1.0, 0.92)  # paler, greyer than wheat
		if mat is ShaderMaterial:
			mat.set_shader_parameter("albedo_color", tint)  # the windy stalks keep their sway, take the stage's colour
		else:
			mat.albedo_color = tint
		_tinted[key] = mat
	return _tinted[key]


## Once a second: a new season starts its clock, and every field moves on to
## the stage it has reached (only those that changed are touched).
func _check_season() -> void:
	if terrain == null:
		return
	if terrain.season != _season_name and not _held:
		_season_name = terrain.season
		_season_from = WorldClock.msec()
	var t := _through()
	for crop in get_tree().get_nodes_in_group("crops"):
		_ripen(crop, _season_name, t)
	for d in get_tree().get_nodes_in_group("field_ground"):
		_ground_season(d as Decal, _season_name, t)


## A strip's painted crop, the field as it reads past the crops' reach (the drawn-back views; WC3's and AoE2's farms
## turn gold and bare with the year): tinted by the same stage its crop stands at (_stage): green in spring and
## summer, yellowing, gold, stubble after the harvest, bare earth in winter. A fallow strip keeps its own.
## data/countryside.json field_ground_tints.<stage>.
## Every field's painted strip, whoever lays it (land_use.gd's worked strips, the farmsteads here, roadside.gd's
## crofts): marked with its kind and its own harvest day, and turned to the season at once and every season after
## (g36: the farmsteads' and crofts' strips were never marked and kept the full paint, bright blocks from afar).
static func mark_field(d: Decal, field: String, at: Vector3) -> void:
	d.set_meta("ground", field)
	d.set_meta("lag", fposmod(at.x * 0.37 + at.z * 0.71, 1.0))  # its own harvest day, from where it lies
	d.add_to_group("field_ground")
	_ground_season(d, _season_name, _through() if _season_name != "" else 0.0)


static func _ground_season(d: Decal, season: String, t: float) -> void:
	if d == null:
		return
	var field := String(d.get_meta("ground", ""))
	var kind := "wheat" if field == "field-wheat" else ("cabbage" if field == "field-green" else "")
	var stage := "fallow"  # a resting strip keeps its own, muted (field_ground_tints.fallow)
	if kind != "":
		var st := _stage(kind, season, t, float(d.get_meta("lag", 0.5)))
		stage = String(st[0]) if String(st[0]) != "" else "bare"
	if d.get_meta("stage", "") == stage:
		return
	d.set_meta("stage", stage)
	var D := preload("res://scripts/data.gd")
	d.modulate = D.colour((D.value("countryside", "field_ground_tints", {}) as Dictionary).get(stage, []), Color.WHITE)
	preload("res://scripts/ground_paint.gd").changed(d)  # the land paints it again in its new tint (W2)


# --- grass ----------------------------------------------------------------------------

## Grass underfoot around every town and farmstead: the nature kit's own grass
## tufts, from the edge of a town's trodden ground outward, drawn only near the
## camera, and never on a road or track, in a town where its people walk, in
## front of a door, in a field or under a building.
var _grass_nodes := {}  # place -> its grass batches, kept while the place stands unchanged
var grass_places := {}  # place -> [p, r, town, stead, seed, kept key, read kept]: what each grew from (tools/kept_load_probe.gd)
var _grass_root: Node3D
var _grass_sig := ""
var _tuft_meshes: Array = []
## The nature kit's low plants, and how often each grows: mostly grass, with
## clover and wildflowers among it.
const TUFTS := ["meshy/nt_grass_clump/nt_grass_clump.glb", "meshy/nt_flowers/nt_flowers.glb"]  # under assets/: the nature set's grass clump (0.5 m at scale 1) and wildflowers (0.4 m)
static var TUFT_ODDS := PackedFloat32Array(preload("res://scripts/data.gd").value("countryside", "tuft_odds", [0.88, 0.12]))  # grass, wildflowers (countryside.json; g33: the town's grass one flat green, the target's meadows full of flowers)
static var TUFT_REACH: float = preload("res://scripts/data.gd").num("countryside", "tuft_reach", 22.0)  # drawn only this near the camera
const PLANT_WIND := preload("res://scripts/plant_wind.gdshader")  # cut out by the texture's alpha (cards)
const PLANT_WIND_SOLID := preload("res://scripts/plant_wind_solid.gdshader")  # whole meshes: no alpha test, early depth culls hidden grass


## A plant mesh that bends in the wind: each surface keeps its own texture and colour.
## `mesh` (the caller's own copy: a bake's, house_builder.gd _once) given the wind's materials. Never a duplicate():
## an ArrayMesh's copy reads every surface back from the GPU.
static func _windy(mesh: ArrayMesh, bury := -1.0) -> ArrayMesh:
	var out := mesh
	for i in out.get_surface_count():
		var src := out.surface_get_material(i) as BaseMaterial3D
		var m := ShaderMaterial.new()
		var cut := src != null and src.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		m.shader = PLANT_WIND if cut else PLANT_WIND_SOLID
		if src:
			m.set_shader_parameter("albedo_tex", src.albedo_texture)
			m.set_shader_parameter("albedo_color", src.albedo_color)
			if cut:
				m.set_shader_parameter("alpha_cut", src.alpha_scissor_threshold)
		if bury >= 0.0:
			m.set_shader_parameter("bury", bury)  # under snow: this share of the plants is gone (plant_wind.gdshader)
		out.surface_set_material(i, m)
	return out


var _grass_seen := {}  # place key -> true: grown or read once (a later growing is an edit)
func _grass(cities: Array) -> void:
	if _tuft_meshes.is_empty():
		var got: Array = []
		for t: Array in tuft_models():  # kept as drawn (_farm_mesh), so play reads them back; the bake makes and keeps them
			got.append(await _farm_mesh(t[0], t[1], true, func(m: ArrayMesh) -> ArrayMesh: return _windy(m, float(t[2])), "tuft_mesh"))
		_tuft_meshes = got
	# Every road and cart track laid first: a place's grass is kept by the ways round it (_ways_near), so one keyed while
	# the King's road was still being routed would never match the bake's.
	while roads and not roads.laid():
		await PerfTools.next_frame(&"countryside:grass_roads")
	if not Kept.baking and (_grass_root == null or not is_instance_valid(_grass_root)):
		_grass_nodes.clear()  # a new realm took the old batches with it
		_grass_sig = ""
		_grass_root = Node3D.new()
		_grass_root.name = "GrassBatches"
		terrain.add_child(_grass_root)  # beside the land it grows on
	# Nothing to do unless a town, a patch of farms or a road has changed.
	var raised: Array = []
	for c in cities:
		var t = towns.towns.get(int(c["id"])) if towns else null
		if t != null and is_instance_valid(t["node"]):
			raised.append([c, t["node"], String(t.get("path", ""))])  # one not raised yet gets its grass with a later report
	var sig := "%d:%d:%s" % [_laid, roads.version if roads else 0, str(raised.map(func(r): return r[1].get_instance_id()))]
	if sig == _grass_sig:
		return
	_grass_sig = sig
	# Each place is keyed by everything its grass keeps off, so a town rebuilt
	# as it grows, or a track laid past a farm, re-grows that place alone. Its kept key (_kept_grass) is the same
	# from world facts alone: its land, its tile and town file (with its edition), or the farmstead's spot, and the ways
	# round it; the bake keeps every opening place's tufts under it, so a new reign reads them back.
	var land: String = terrain.land_key()
	var places := {}
	for r in raised:
		var p: Vector3 = terrain.world_pos(float(r[0]["x"]), float(r[0]["y"]))
		var ways := _ways_near(p, 5.5)
		var key := "town:%d:%d:%d" % [int(r[0]["id"]), r[1].get_instance_id(), ways]
		var file := preload("res://scripts/town_store.gd").kept_name(r[1], r[2])
		var kept := "" if file == "" else "town_%d_%d_%s" % [int(r[0]["x"]), int(r[0]["y"]), str([file, land, ways]).md5_text().substr(0, 16)]
		places[key] = [p, 5.5, r[1], null, "town:%d" % int(r[0]["id"]), kept]
	for patch in _patches.values():
		for s in patch["steads"]:
			var p: Vector3 = s["at"]
			var at := "farm:%d:%d" % [roundi(p.x * 10.0), roundi(p.z * 10.0)]
			var ways := _ways_near(p, 3.0)
			var kept := "farm_%d_%d_%s" % [roundi(p.x * 10.0), roundi(p.z * 10.0), str([land, ways, str(s["fields"]), str(s["yard"])]).md5_text().substr(0, 16)]
			places["%s:%d" % [at, ways]] = [p, 3.0, null, s, at, kept]
		if not ViewTier.spend_ok(&"countryside"):  # every farm's road count asked: on the one frame budget, as the growing below
			await PerfTools.next_frame(&"countryside:grass_keys")
			if not Kept.baking and (_grass_root == null or not is_instance_valid(_grass_root)):
				_grass_sig = ""
				return
	for key in _grass_nodes.keys():
		if not places.has(key):
			for n in _grass_nodes[key]:
				if is_instance_valid(n):
					n.queue_free()
			_grass_nodes.erase(key)
			grass_places.erase(key)
	# Every kept place's tufts asked of a worker at once (read, and kept off the town's worked fields: _unfield); the
	# main thread only hands each its batches as it lands.
	var reads := {}  # key -> [done, the tufts by kind or null]
	for key in places:
		if _grass_nodes.has(key) or Kept.baking:
			continue
		var place: Array = places[key]
		var path := Kept.path("grass", String(place[5]), "bin") if String(place[5]) != "" else ""
		if path == "" or not Kept.has(path):
			continue
		var fields := _town_fields(place[2])
		var got: Array = [false, null]
		reads[key] = got
		var landed := func(r: Variant) -> void:
			got[1] = r
			got[0] = true
		get_node("/root/Jobs").run(func() -> Variant: return _unfield(_kept_grass(path), fields), landed, "grass_read")
	for key in places:
		if _grass_nodes.has(key):
			continue
		var place: Array = places[key]
		if place[3] == null and not is_instance_valid(place[2]):  # a town (a freed one reads as null)
			_grass_sig = ""  # rebuilt while the grass grew: next report
			continue
		var tufts: Variant = null
		if reads.has(key):
			while not reads[key][0]:
				await PerfTools.next_frame(&"countryside:grass_read")
			if not Kept.baking and (_grass_root == null or not is_instance_valid(_grass_root)):
				_grass_sig = ""
				return
			tufts = reads[key][1]
		if tufts == null:  # none kept for it: grown here (a place changed in this reign; the bake grows and keeps them all)
			if place[3] == null and not is_instance_valid(place[2]):
				_grass_sig = ""
				continue
			if WorldStore.made("grass", not _grass_seen.has(key), String(key)):  # first: the bake's tufts are missing, none grown; later: the place changed
				continue
			var grown := _grow(place[4], place[0], place[1], _bare_ground(place[0], place[1], place[2], place[3]))
			if String(place[5]) != "":
				Kept.keep_bytes_off(Kept.path("grass", String(place[5]), "bin"), func() -> PackedByteArray: return var_to_bytes(grown))
			tufts = grown if Kept.baking else _unfield(grown, _town_fields(place[2]))
		grass_places[key] = place + [reads.has(key) and reads[key][1] != null]
		_grass_seen[key] = true
		_grass_nodes[key] = [] if Kept.baking else _batches(tufts)  # the bake only keeps them
		if reads.has(key) and reads[key][1] != null:
			PerfTools.read("grass", _grass_root)  # the load inventory (perf_tools.gd)
		if not ViewTier.spend_ok(&"countryside"):  # the one frame budget (ViewTier), never a clock of its own
			await PerfTools.next_frame(&"countryside:805")
			if not Kept.baking and (_grass_root == null or not is_instance_valid(_grass_root)):
				_grass_sig = ""
				return


## What every road and cart track within `r` of `p` is, as one number that does not hang on the order they were laid
## in (roads.gd paths_near hashes its cells' lists as laid: a kept road read back in another order read as changed).
func _ways_near(p: Vector3, r: float) -> int:
	if roads == null:
		return 0
	var cells: Dictionary = roads._cells()
	var seen := {}
	var cell: float = preload("res://scripts/roads.gd").CELL
	for cx in range(floori((p.x - r) / cell), floori((p.x + r) / cell) + 1):
		for cz in range(floori((p.z - r) / cell), floori((p.z + r) / cell) + 1):
			for s in cells.get(Vector2i(cx, cz), []):
				seen[str([s[0], s[1], s[2]])] = true
	var all := seen.keys()
	all.sort()
	return hash(all)


## The fields a town works (land_use.gd), in the world: [middle, size, yaw] each. None for a farmstead (its own are in
## its bare ground). Read as they are laid, so the grass keeps off them whether its tufts were grown or kept.
func _town_fields(town: Variant) -> Array:
	var out: Array = []
	if land_use == null or town == null or not is_instance_valid(town):
		return out
	for f in land_use.fields_of(int((town as Node3D).get_meta("city", -1)), (town as Node3D).position):
		out.append([(town as Node3D).position + f[0], f[1], f[2]])
	return out


## A kept place's tufts read (on a worker): its tufts by kind (_grow), or null when unreadable.
static func _kept_grass(path: String) -> Variant:
	var bytes := FileAccess.get_file_as_bytes(path)
	var got: Variant = bytes_to_var(bytes) if bytes.size() > 0 else null
	if not got is Array or (got as Array).size() != TUFTS.size():
		return null
	return got


## Tufts by kind (MultiMesh buffers, 12 floats each) with any standing in one of `fields` taken out. Plain data: a worker
## may run it.
static func _unfield(tufts: Variant, fields: Array) -> Variant:
	if tufts == null or fields.is_empty():
		return tufts
	var boxes: Array = []
	for f in fields:
		var c: Vector3 = f[0]
		var half: Vector2 = f[1] * 0.5 + Vector2(0.05, 0.05)
		boxes.append([Vector2(c.x, c.z), half, Basis(Vector3.UP, -float(f[2])), half.length()])  # as _bare_ground marks a field
	var out: Array = []
	for buf: PackedFloat32Array in tufts:
		var keep := PackedFloat32Array()
		for i in range(0, buf.size(), 12):
			var q := Vector2(buf[i + 3], buf[i + 11])
			var inside := false
			for b in boxes:
				var d: Vector2 = q - b[0]
				if d.length() > b[3]:
					continue
				var l: Vector3 = (b[2] as Basis) * Vector3(d.x, 0, d.y)  # into the field's own frame
				if absf(l.x) < b[1].x and absf(l.z) < b[1].y:
					inside = true
					break
			if not inside:
				keep.append_array(buf.slice(i, i + 12))
		out.append(keep)
	return out


const BARE := 0.1  # the grain, in game units, of the ground kept bare of grass


## The ground round a place where no grass grows, as a set of small cells:
## a town's square, lanes, doors and houses; a farm's yard and fields. A town's worked fields (land_use.gd) are laid as
## the reign goes, so they are kept off after, from what is laid then (_unfield), never part of what is kept.
func _bare_ground(p: Vector3, r: float, town: Node3D, stead) -> Dictionary:
	var bare := {}
	var mark := func(lo: Vector2, hi: Vector2, inside: Callable) -> void:
		for cx in range(floori(lo.x / BARE), floori(hi.x / BARE) + 1):
			for cz in range(floori(lo.y / BARE), floori(hi.y / BARE) + 1):
				var q := Vector2((cx + 0.5) * BARE, (cz + 0.5) * BARE)
				if inside.call(q):
					bare[Vector2i(cx, cz)] = true
	var fields: Array = []
	var rounds: Array = []  # [where, radius]
	if town:
		var o := Vector2(town.position.x, town.position.z)
		var square: float = float(town.get_meta("square_r", 0.75)) * 1.6
		rounds.append([o, square])  # the cobbles and the trodden earth round them
		# Where townsfolk walk, the ground is trodden bare: tufts that come to a
		# man's shin hid people's legs (they looked sunk into the ground).
		rounds.append([o, float(town.get_meta("trodden", 0.0))])
		for d in town.get_meta("doors", []):
			rounds.append([o + Vector2(d["at"].x, d["at"].z), 0.3])
		for lane in town.get_meta("lanes", []):
			var a: Vector2 = o + lane[0]
			var b: Vector2 = o + lane[1]
			mark.call(a.min(b) - Vector2.ONE * 0.3, a.max(b) + Vector2.ONE * 0.3, func(q: Vector2) -> bool: return q.distance_to(Geometry2D.get_closest_point_to_segment(q, a, b)) < 0.27)
		for fp in town.get_meta("footprints", []):
			var poly := PackedVector2Array()
			for v in fp:
				poly.append(o + v)
			var box := Rect2(poly[0], Vector2.ZERO)
			for v in poly:
				box = box.expand(v)
			mark.call(box.position, box.end, func(q: Vector2) -> bool: return Geometry2D.is_point_in_polygon(q, poly))
	if stead:
		fields.append_array(stead["fields"])
		for y in stead["yard"]:
			rounds.append([Vector2(y[0].x, y[0].z), y[1]])
	for rd in rounds:
		var at: Vector2 = rd[0]
		var rr: float = rd[1]
		mark.call(at - Vector2.ONE * rr, at + Vector2.ONE * rr, func(q: Vector2) -> bool: return q.distance_to(at) < rr)
	for f in fields:
		var c: Vector3 = f[0]
		var half: Vector2 = f[1] * 0.5 + Vector2(0.05, 0.05)
		var into := Basis(Vector3.UP, -float(f[2]))
		var span := half.length()
		mark.call(Vector2(c.x, c.z) - Vector2.ONE * span, Vector2(c.x, c.z) + Vector2.ONE * span, func(q: Vector2) -> bool:
			var l: Vector3 = into * Vector3(q.x - c.x, 0, q.y - c.z)
			return absf(l.x) < half.x and absf(l.z) < half.y)
	return bare


## One place's tufts, scattered the same way every time: by kind (TUFTS), each a MultiMesh buffer (12 floats a tuft:
## its transform's rows), plain data, so it is kept as it is (_grass) and read back on a worker.
func _grow(seed: String, p: Vector3, r: float, bare: Dictionary) -> Array:
	var mine := []
	for t in TUFTS:
		mine.append([])
	var prng := RandomNumberGenerator.new()
	prng.seed = hash(seed)
	for i in int(r * r * 45.0):
		var ang := prng.randf() * TAU
		var d := sqrt(prng.randf()) * r
		var q := p + Vector3(cos(ang), 0, sin(ang)) * d
		var k := S * prng.randf_range(0.5, 1.0)
		var v := prng.rand_weighted(TUFT_ODDS)
		var turn := prng.randf() * TAU
		var tall := prng.randf_range(0.8, 1.3)
		if bare.has(Vector2i(floori(q.x / BARE), floori(q.z / BARE))):
			continue
		if not terrain.is_land(q.x, q.z) or (roads and roads.on_path(q, 0.1)):
			continue
		var b := Basis(Vector3.UP, turn).scaled(Vector3(k, k * tall, k))
		var o := Vector3(q.x, terrain.height_at(q.x, q.z) - 0.01, q.z)
		(mine[v] as Array).append_array([b.x.x, b.y.x, b.z.x, o.x, b.x.y, b.y.y, b.z.y, o.y, b.x.z, b.y.z, b.z.z, o.z])
	return mine.map(func(m: Array) -> PackedFloat32Array: return PackedFloat32Array(m))


## A place's tufts drawn: a few small batches, each drawn within TUFT_REACH (the engine culls a batch off screen or out of
## range at no cost per frame), handed their kept buffers whole.
func _batches(tufts: Array) -> Array:
	var nodes := []
	for v in mini(tufts.size(), _tuft_meshes.size()):
		var buf: PackedFloat32Array = tufts[v]
		if buf.is_empty() or _tuft_meshes[v] == null:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = _tuft_meshes[v]
		mm.instance_count = buf.size() / 12
		mm.buffer = buf
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		preload("res://scripts/fade.gd").out(mmi, TUFT_REACH)  # fades, never pops
		mmi.name = "Grass"
		_grass_root.add_child(mmi)
		nodes.append(mmi)
	return nodes
