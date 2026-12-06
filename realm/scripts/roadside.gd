extends Node3D
const PerfTools := preload("res://scripts/perf_tools.gd")
## Life along the roads between the towns (art target 06-inn): coaching inns at crossroads and a day's
## ride apart with their stable yards, signs, smoke, horses and carts; hamlets of a few cottages with
## their fields; waystones, wayside shrines, woodcutters' camps; bridges and fords; a water mill; toll
## gates on the roads out of a castle town; a gallows at a crossroads near the crown's seat. Where each
## stands is roadside_plan.gd's to decide; this raises them from the catalogue (realm/data/assets.json,
## through realistic.gd), peoples them only near the camera, and sends travellers and herds to and
## from them. Reads roads.gd's drawn paths and the towns as they stand; edits neither.
## Every number is realm/data/roadside.json's (docs/TUNING.md). On with `on: true` there.

const Mover := preload("res://scripts/mover.gd")  # the one way to move (CLAUDE.md)
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
const Data := preload("res://scripts/data.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")  # the beasts read ahead and held
const Real := preload("res://scripts/realistic.gd")
const Plan := preload("res://scripts/roadside_plan.gd")
const Horse := preload("res://scripts/horse.gd")
const Scenes := preload("res://scripts/scenes.gd")
const Countryside := preload("res://scripts/countryside.gd")
const Mind := preload("res://scripts/npc_mind.gd")  # the people's one decider (LimboAI)
const Danger := preload("res://scripts/danger.gd")  # danger near a site: its folk and beasts run (minds' Flee, or bolt) and come back
const TownLife := preload("res://scripts/town_life.gd")  # minds_on: the --limbo switch
const Rivers := preload("res://scripts/rivers.gd")  # the realm's rivers, read once by their owner
const Bulk := preload("res://scripts/bulk.gd")  # the one drawer of repeated small things: the sites' small props
const Kept := preload("res://scripts/kept.gd")  # each site raised by the bake kept whole, read back at launch
const Chunks := preload("res://scripts/realm_chunks.gd")  # a kept site packed and read back (pack_kept, unpack)
const Loader := preload("res://scripts/jobs.gd")  # kept files read on Jobs' loader threads
const ViewTier := preload("res://scripts/view_tier.gd")  # the one frame budget every staged loop draws on
const CameraRig := preload("res://scripts/camera_rig.gd")
const SITE_V := "site-1"  # how a kept site is made: bumped when _raise or what it notes (_did) changes
const WorldStore := preload("res://scripts/world_store.gd")  # the opening restores the bake's plan; a later lay is an edit

var main: Node
var _d: Dictionary
var _sig := ""
var _busy := false
var _root: Node3D  # every site, rebuilt when the roads change
var _sites: Array = []  # the plan's sites, each with its "node" once raised
var _rivers: Array = []
## The sites by where they stand (Mac 2026-12-04: work only on what changed, only within the view; the frame report had
## _life filter every site and sort them by distance every half second): the life and the traffic ask the cells round
## the camera, and the life looks again only once the camera moved past life.move or a site was raised.
const CELL := 8.0  # world units a side of a cell
var _cells := {}  # Vector2i -> [site]
var _sites_gen := 0  # bumped as each site is raised
var _life_eye := Vector2.INF  # where the camera stood at the life's last look
var _life_gen := -1
var life_looks := 0  # looks the life made (the probe counts them)
var sites_seen := 0  # sites those looks asked about
var _rng := RandomNumberGenerator.new()
var _planned: Array = []  # the last lay's sites as planned, before any was raised: the bake keeps them (keep_sites)
var _restoring := false  # this lay is the first, restoring the bake's sites (a site raised in it was never kept)
var _by_key := {}  # plan key -> the site raised for it (_lay keeps those a new plan still has)
var _tracks_of := {}  # plan key -> the tracks its site laid
var _bulk_owner := ""  # the site being raised: owns its small props (Bulk), so one site goes alone
var _laid_once := false  # the first lay restores the bake's plan; every later one is an edit (roads or towns changed)


## On with realm/data/roadside.json's `on`.
static func on() -> bool:
	return bool(Data.value("roadside", "on", false))


func _init(owner: Node) -> void:
	main = owner
	name = "Roadside"
	_d = Data.read("roadside")


func _ready() -> void:
	_rng.seed = 1066  # the realm's own seed (bridge/chronicles.js): the same travellers' rolls every reign, never the clock
	_read_rivers()


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("roadside", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	var P := preload("res://scripts/perf_tools.gd")  # each part its own share under the probe: roadside.watch, .life, .traffic
	P.timed("roadside.watch", _watch.bind(delta))
	if _sites.is_empty():
		return
	P.timed("roadside.life", _life.bind(delta))
	P.timed("roadside.traffic", _traffic.bind(delta))


# --- when to lay it out ----------------------------------------------------------------------------

## The roads it follows, as their owners in roads.gd ("kings", "track:lords", "roads").
func _segs() -> Array:
	var out: Array = []
	var paths: Dictionary = main.roads.get("_paths") if main.roads else {}
	for owner in _d.get("roads", ["kings", "track:lords", "roads"]):
		for s in paths.get(owner, []):
			out.append([s[0], s[1]])
	return _by_text(out)  # the same order however they were laid


## Sorted by each one's text, worked out once each (audit 2026-12-05: str() of both sides in every comparison, ~3000
## road stretches, was the 156-250 ms roadside.watch frame); the same order as before.
static func _by_text(items: Array) -> Array:
	var keyed: Array = []
	keyed.resize(items.size())
	for i in items.size():
		keyed[i] = [str(items[i]), items[i]]
	keyed.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
	return keyed.map(func(k: Array) -> Variant: return k[1])


## Lays the roadside out once the realm stands whole: every road routed and painted or read back (roads.gd settled),
## the towns raised and the farms laid out; again only when the roads or the towns change. Never on a timer (Mac: the
## same world every time: a lay over half-painted roads gave each bake its own sites, 53, 24, 35).
var _watch_wait := 0.0  # seconds until the roads and towns are looked at again (W13: was every frame)
func _watch(delta: float) -> void:
	if _busy:
		return
	_watch_wait -= delta
	if _watch_wait > 0.0:
		return
	_watch_wait = 0.25
	var sig := _ready_sig()
	if sig == "" or sig == _sig:
		return
	_sig = sig
	if not sig.begins_with("0:"):
		_lay()


## What the roadside would be laid out for now (its roads and towns), or "" while the realm isn't whole yet.
func _ready_sig() -> String:
	if main.roads == null or main.towns == null or main.terrain == null or not main.terrain.built:
		return ""
	if not main.roads.settled() or main.towns.building():
		return ""
	if not _assets_in():  # its folk's, beasts' and carts' files asked now and still on the loader threads: laid out once in
		return ""
	var cs = main.get("countryside")
	if cs and not (cs.laid() and String(cs.get("_city_sig")) != ""):
		return ""
	var paths: Dictionary = main.roads.get("_paths")
	var n := 0
	for owner in _d.get("roads", []):
		n = n * 31 + paths.get(owner, []).size()
	return "%d:%d" % [n, main.towns.towns.size()]


## The roadside's ticket (assets.gd): its folk, horses, beasts and the tools in their hands (uses). Held for the
## roadside's life: its sites' life and herds come and go all play long. (The travellers' ticket is scenes.gd's.)
var _assets: RefCounted = null
func _assets_in() -> bool:
	if _assets == null:
		_assets = preload("res://scripts/assets.gd").want(uses(_d))
	return _assets.done()


## The files the roadside's life is made from (_people_site, _herd; P12: what it uses, not whole groups): each site
## kind's life (roadside.json kinds.<kind>.life: a horse at the rail, a beast of its `animal`, folk of their `role`
## with what they `hold`, the catalogue's), the herds' drovers (peasants) and beasts (traffic.herd.beasts), and every
## tool a move may put in hand (the folk's posts give them minds). A kit in hand is scenes.gd's own (Scenes.arm).
## `d`: roadside.json as read.
static func uses(d: Dictionary) -> PackedStringArray:
	var roles: Array = ["peasant"]
	var beasts: Array = []
	var horse := false
	var holds := PackedStringArray()
	for kind in (d.get("kinds", {}) as Dictionary).values():
		for spec in (kind as Dictionary).get("life", []) if kind is Dictionary else []:
			if not spec is Dictionary:
				continue
			var who := String((spec as Dictionary).get("who", "folk"))
			if who == "horse":
				horse = true
			elif who == "animal":
				beasts.append(String(spec.get("animal", "sheep")))
			else:
				roles.append(String(spec.get("role", "peasant")))
				if (spec as Dictionary).has("hold"):
					holds.append(Real.path_of(String(spec["hold"])))
	beasts.append_array(((d.get("traffic", {}) as Dictionary).get("herd", {}) as Dictionary).get("beasts", ["cow"]))
	var out := preload("res://scripts/people.gd").uses(roles)
	if horse:
		out.append_array(Horse.uses())
	out.append_array(preload("res://scripts/animals.gd").uses(beasts))
	out.append_array(holds)
	out.append_array(preload("res://scripts/weapons.gd").tools())
	return out


## Whether the roadside stands whole for the realm as it is: laid out over the whole network, every site raised or read
## back and its tracks laid (tools/bake.gd waits for it before the roadside is kept).
func stood() -> bool:
	return not _busy and _sig != "" and _ready_sig() == _sig


func _towns() -> Array:
	var out: Array = []
	for id in main.towns.towns:
		var node: Node3D = main.towns.towns[id]["node"]
		if not is_instance_valid(node):
			continue
		out.append({"id": id, "at": Vector2(node.position.x, node.position.z),
			"reach": maxf(float(node.get_meta("reach", 6.0)), float(node.get_meta("edge_r", 0.0))),
			"castle": node.has_meta("castle_poly"), "seat": bool(node.get_meta("crown_seat", false))})
	out.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return str(x["id"]) < str(y["id"]))
	return out


## What already stands by the roads and must not be built over: the countryside's farmsteads and
## the inns roads.gd raises along the King's road.
func _keep_off() -> Array:
	var out: Array = []
	var cs = main.get("countryside")
	if cs:
		for s in cs.get("_sites"):
			out.append([Vector2((s["at"] as Vector3).x, (s["at"] as Vector3).z), float(_d.get("farm_room", 1.6))])
	for at: Vector3 in main.roads.waystones():
		out.append([Vector2(at.x, at.z), float(_d.get("inn_room", 1.8))])
	return _by_text(out)


func _read_rivers() -> void:
	for r in Rivers.lines():
		var pts := PackedVector2Array()
		var w := PackedFloat32Array()
		var lvl := PackedFloat32Array()
		for p in r["points"]:
			pts.append(Vector2(float(p[0]), float(p[2])))
			w.append(float(p[3]))
			lvl.append(float(p[1]))
		_rivers.append({"pts": pts, "w": w, "level": lvl})


func _lay() -> void:
	_busy = true
	while main.towns.building():
		await PerfTools.next_frame(&"roadside:135")
	var terrain: Node3D = main.terrain
	var roads: Node3D = main.roads
	var input := {
		"segs": _segs(), "towns": _towns(), "rivers": _rivers, "keep_off": _keep_off(),
		"is_land": func(v: Vector2) -> bool: return terrain.is_land(v.x, v.y),
		"tile": func(v: Vector2) -> String: return String(terrain.tile_at(int(v.x / terrain.TILE), int(v.y / terrain.TILE))),
		"on_road": func(v: Vector2, m: float) -> bool: return roads.on_path(Vector3(v.x, 0, v.y), m),
	}
	# The first lay restores the bake's own plan (world_store.gd: restore, never plan again): the same sites the bake
	# raised and kept, so each reads back by its record. Planned here only in the bake, or as an edit (a road laid or a
	# town gone in the reign).
	var sites: Array = []
	var plan_path := _plan_path()
	var restoring := not Kept.baking and not fresh and not _laid_once
	_restoring = restoring
	_laid_once = true
	if restoring and Kept.has(plan_path):
		var got: Variant = bytes_to_var(FileAccess.get_file_as_bytes(plan_path))
		sites = got if got is Array else []
	if sites.is_empty() and restoring:
		WorldStore.missing("roadside.plan", "no plan kept for this land" if not Kept.has(plan_path) else "its plan would not read")  # none planned in play
	elif sites.is_empty():
		if not Kept.baking and not fresh:
			WorldStore.edited("roadside.plan")
		sites = await Plan.plan(input, _d)
	_planned = sites.duplicate(true)
	print("ROADSIDE laid out: %d sites over %d stretches of road, %d towns" % [sites.size(), (input["segs"] as Array).size(), (input["towns"] as Array).size()])
	# Only what changed (audit 2026-12-05, T16/W13: a road laid or a town raised in the reign tore down and raised again
	# every site in the realm, 156 ms frames and every prop redrawn): a site the new plan still has, by its planned
	# record, stands as it is; those the plan dropped are taken away, a piece a frame on the budget; only new ones raised.
	var want := {}
	for s in sites:
		want[_plan_key(s)] = true
	var old := _by_key
	_by_key = {}
	if _root == null:
		_root = Node3D.new()
		_root.name = "Sites"
		add_child(_root)
	var redo_tracks := false
	for key: String in old:
		if want.has(key):
			continue
		await _pace()
		redo_tracks = redo_tracks or not (_tracks_of.get(key, []) as Array).is_empty()
		_drop_site(key, old[key])
	if redo_tracks:
		roads.clear_tracks("roadside")
	_bridges = []
	_sites = []
	_cells = {}
	_tracks_due = []
	# Each new site raised (or read back) a piece at a time on the one frame budget (ViewTier.spend_ok, _pace), not a
	# clock of its own.
	for s in sites:
		var key := _plan_key(s)
		if old.has(key):
			var had: Dictionary = old[key]
			_by_key[key] = had
			_sites.append(had)
			_file(had)
			if had.has("deck_half"):
				_bridges.append(had)
			if redo_tracks:
				_tracks_due.append_array(_tracks_of.get(key, []))
			continue
		await _pace()
		var before := _tracks_due.size()
		_bulk_owner = "roadside|" + key
		await _raise(s)
		_tracks_of[key] = _tracks_due.slice(before)
		_by_key[key] = s
		_sites.append(s)
		_file(s)
	# The hamlets' tracks laid once every site stands, in the sites' order: a track painted while the next site was
	# raised changed where that site's pieces could stand (on_path), so each run stood its own.
	for t in _tracks_due:
		roads.track(t[0], t[1], float(t[2]), "roadside")
	_tracks_due = []
	_busy = false


## A site by its record as planned (before it was raised): the same site in two plans has the same key.
static func _plan_key(s: Dictionary) -> String:
	return var_to_str(s).md5_text()


## A site the new plan no longer has, taken away: its folk, its node, its small props, its tracks' record.
func _drop_site(key: String, s: Dictionary) -> void:
	_unpeople(s)
	var node: Variant = s.get("node")
	if node is Node3D and is_instance_valid(node):
		Ground.gone(node)
		(node as Node3D).queue_free()
	Bulk.remove_owner("roadside|" + key)
	_tracks_of.erase(key)


## Waits for the next frame when this one's staging pot is spent (ViewTier.spend_ok): asked before each piece.
func _pace() -> void:
	await ViewTier.pace(&"roadside", &"roadside:raise")


## A raised site into its cell.
func _file(s: Dictionary) -> void:
	var at: Vector2 = s["at"]
	var c := Vector2i(floori(at.x / CELL), floori(at.y / CELL))
	if not _cells.has(c):
		_cells[c] = []
	(_cells[c] as Array).append(s)
	_sites_gen += 1


## The sites within `r` of `eye`, from the cells round it only.
func _near(eye: Vector2, r: float) -> Array:
	var out: Array = []
	var lo := Vector2i(floori((eye.x - r) / CELL), floori((eye.y - r) / CELL))
	var hi := Vector2i(floori((eye.x + r) / CELL), floori((eye.y + r) / CELL))
	for x in range(lo.x, hi.x + 1):
		for y in range(lo.y, hi.y + 1):
			for s in _cells.get(Vector2i(x, y), []):
				sites_seen += 1
				if eye.distance_to(s["at"]) < r:
					out.append(s)
	return out


## Where the sites of a kind stand (inn, hamlet, bridge, mill...; "" for every kind): world points on
## the ground, read only (a film frames one: autoplay.gd's `site` step).
func sites(kind := "") -> Array:
	var out: Array = []
	for s in _sites:
		if kind == "" or String(s["kind"]) == kind:
			var at: Vector2 = s["at"]
			out.append(Vector3(at.x, main.terrain.height_at(at.x, at.y), at.y))
	return out


# --- raising a site --------------------------------------------------------------------------------

func _kind(s: Dictionary) -> Dictionary:
	if not s.has("_k"):  # read once a site: asked by every traveller's step and every life tick (9,846 calls a frame in play)
		s["_k"] = _d.get("kinds", {}).get(s["kind"], {})
	return s["_k"]


## Where a point given in a site's own frame (along the road, out from it) lies in the world.
func _world(s: Dictionary, a: float, o: float, from_road := true) -> Vector3:
	var base: Vector2 = s["road"] if from_road else s["at"]
	var v: Vector2 = base + (s["dir"] as Vector2) * a + (s["side"] as Vector2) * o
	return Vector3(v.x, main.terrain.height_at(v.x, v.y), v.y)


## The turn that faces a model's front (+z) toward the road, plus `deg`.
func _yaw(s: Dictionary, deg: float) -> float:
	var side: Vector2 = s["side"]
	return atan2(-side.x, -side.y) + deg_to_rad(deg)


## A site raised, a piece at a time on the frame budget; or, where the bake kept it, read back whole (_read_site: Mac
## 2026-12-04, "bake all of it, nothing built at load"): only a site the bake never saw (a road laid in the reign) is
## raised in play. What it does beyond its own node (the woods cleared, small props drawn in bulk, smoke, fires, its sign,
## soil ploughed, a track, where it stands) is noted (_did) so a read-back site does it again.
## Built off the tree (G16, spikes-towns.md): its pieces are made a piece at a time on the frame budget under a node no
## one sees, and the site joins the sites whole in one frame, its small props drawn in bulk with it (_join), so a site
## raised in play never shows piece by piece. Where it stands (Ground.stands) is read once it is in the world.
func _raise(s: Dictionary) -> void:
	var kept := _kept_site(s)
	if not Kept.baking and not fresh and Kept.has(kept) and await _read_site(s, kept):
		return
	if not Kept.baking and not fresh:
		if _restoring:
			WorldStore.missing("roadside", "%s at %s" % [s["kind"], s["at"]])  # the bake's record of it is missing: not raised in play
			return
		else:
			WorldStore.edited("roadside")
	sites_raised += 1
	if not Kept.baking and not fresh:  # which one, so a gate's log names it
		print("ROADSIDE raised live: %s at %s (%s)" % [s["kind"], s["at"], "its kept file would not read" if Kept.has(kept) else "never kept: %s" % kept.get_file()])
	_did = {"bulk": [], "smoke": [], "fire": [], "ploughs": [], "tracks": []}
	var did := _did
	var k := _kind(s)
	var node := Node3D.new()
	node.name = String(s["kind"]).capitalize()
	_building = node
	s["node"] = node
	var rng := RandomNumberGenerator.new()
	rng.seed = int(s["seed"])
	var clear := float(k.get("clear", 0.0))
	if clear > 0.0 and main.terrain.forest:
		var c: Vector2 = s["at"]
		main.terrain.forest.clear(Vector3(c.x, 0, c.y), clear)
		did["clear"] = [c, clear]
	match String(s["kind"]):
		"bridge":
			await _bridge(node, s, k)
		"ford":
			await _ford(node, s, k, rng)
		"hamlet":
			await _hamlet(node, s, k, rng)
		_:
			var made := {}  # component -> where its first piece stands (a sign hangs over the one the kind names)
			for p in k.get("pieces", []):
				await _pace()
				var n := _piece(node, s, p, rng)
				if n != Vector3.INF and not made.has(String(p.get("c", ""))):
					made[String(p.get("c", ""))] = n
			s["made"] = made
	if not s.has("node"):  # a hamlet with no cottage stood: nothing of it but what it did
		_building = null
		did["empty"] = true
		_note(kept, s, null, did)
		return
	for sm in k.get("smoke", []):
		_smoke(node, _world(s, float(sm[0]), float(sm[1])) + Vector3(0, float(sm[2]), 0))
	for f in k.get("fire", []):
		var at := _world(s, float(f[0]), float(f[1]))
		preload("res://scripts/fire.gd").hearth(node, at)
		(did["fire"] as Array).append(at)
	if k.has("sign") and bool(k["sign"].get("on", true)):
		_sign(node, s, k["sign"], rng)
	_join(node, did)
	# What the site set down is in the way (ground.gd, read off it the towns' way); a bridge or a ford is crossed.
	if not String(s["kind"]) in ["bridge", "ford"]:
		await _pace()
		var c: Vector2 = s["at"]
		var reach := float(_d.get("site_reach", 5.0))
		did["stands"] = Rect2(c.x - reach, c.y - reach, reach * 2.0, reach * 2.0)
		Ground.stands(node, did["stands"])
	_note(kept, s, node, did)


var _tracks_due: Array = []  # [from, to, width]: the hamlets' tracks, laid once every site stands (_lay)
var _building: Node3D  # the site being raised, off the tree until it joins whole (_join)
var _did := {}  # what the site being raised does beyond its node: {clear, bulk, smoke, fire, sign, stands, ploughs, tracks, empty}
var _done: Array = []  # [kept path, site, its node (null: nothing stood), what it did]: raised here, for keep_sites
static var keeping := false  # note every site for keep_sites outside the bake too (tools/roadside_kept_probe.gd)
static var fresh := false  # raise every site, kept or not, as the bake does (tools/roads_order_probe.gd)
static var sites_raised := 0  # sites raised (built) here
static var sites_read := 0  # sites read back whole


## Where the bake keeps the plan its sites were raised from (one per land).
func _plan_path() -> String:
	return Kept.path("roadside", "plan_" + main.terrain.land_key(), "bin")


## Where a site is kept: by the plan's own record of it (kind, place, road, seed...) and the land.
func _kept_site(s: Dictionary) -> String:
	return Kept.path("roadside", var_to_bytes([SITE_V, _site_record(s), main.terrain.land_key()]).hex_encode().md5_text(), "scn")


func _note(kept: String, s: Dictionary, node: Node3D, did: Dictionary) -> void:
	if Kept.baking or keeping:
		_done.append([kept, s, node, did])


## A site built off the tree put under the sites whole, in one frame, with its small props drawn in bulk.
func _join(node: Node3D, did: Dictionary) -> void:
	_building = null
	_root.add_child(node)
	for b in did["bulk"]:
		_bulk(b)


## One small prop of a site drawn in bulk, as _piece noted it: [model, place, reach].
func _bulk(b: Array) -> void:
	for pt: Array in Real.parts(String(b[0])):
		Bulk.add(pt[0], (b[1] as Transform3D) * (pt[1] as Transform3D), _bulk_owner, float(b[2]))


## A site still being built off the tree goes with the roadside if the roadside goes first (nothing else holds it).
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and is_instance_valid(_building) and _building.get_parent() == null:
		_building.free()


## The fields a raised site set on its record (made, homes, fields, a bridge's deck), kept with it.
static func _site_record(s: Dictionary) -> Dictionary:
	var out := {}
	for key in s:
		if not String(key) in ["node", "_k", "life", "holder"]:
			out[key] = s[key]
	return out


## Every site raised here kept whole as it stands (tools/bake.gd, once the opening stands), each in its own file: its
## node packed (its particles left out: they are lit again as it is read) with what it did and its record. How many.
func keep_sites() -> int:
	Kept.keep_bytes(_plan_path(), var_to_bytes(_planned))  # the plan, so the opening lays these sites and never plans again
	var n := 0
	for e in _done:
		var path := String(e[0])
		var node: Variant = e[2]
		var root: Node3D
		if node == null:
			root = Node3D.new()
		elif is_instance_valid(node):
			root = node
		else:
			continue
		_own(root, root)
		root.set_meta("did", e[3])
		root.set_meta("site", _site_record(e[1]))
		var scene := Chunks.pack_kept(root)
		if node == null:
			root.free()
		if scene:
			Kept.keep(scene, path)
			n += 1
	return n


## Every node under `n` owned by `root` so it is packed, but its particles (never kept: a kept town's particles drew
## torn sheets, town_store.gd; lit again on reading).
static func _own(n: Node, root: Node) -> void:
	for c in n.get_children():
		if c is GPUParticles3D or c is CPUParticles3D:
			c.owner = null
			continue
		c.owner = root
		_own(c, root)


## A kept site read back: on Jobs' loader threads, made a node on a worker, put under the sites, and what it did done
## again (paced on the frame budget). False if it won't read (then it is raised).
func _read_site(s: Dictionary, path: String) -> bool:
	Loader.request(path, "PackedScene")
	while Loader.status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await PerfTools.next_frame(&"roadside:read")
	var scene := Loader.take(path) as PackedScene
	if scene == null:
		return false
	var out := []
	var task := preload("res://scripts/perf_tools.gd").task("roadside", func() -> void: out.append(Chunks.unpack(scene, func(_k: String) -> Mesh: return null)), false, "roadside " + path.get_file())
	while not WorkerThreadPool.is_task_completed(task):
		await PerfTools.next_frame(&"roadside:read")
	WorkerThreadPool.wait_for_task_completion(task)
	var node: Node3D = out[0] as Node3D if not out.is_empty() else null
	if node == null:
		return false
	var did: Dictionary = node.get_meta("did", {})
	var site: Dictionary = node.get_meta("site", {})
	for key in site:
		s[key] = site[key]
	var c: Vector2 = s["at"]
	if did.has("clear") and main.terrain.forest:
		main.terrain.forest.clear(Vector3(c.x, 0, c.y), float(did["clear"][1]))
	for b in did.get("bulk", []):
		await _pace()
		_bulk(b)
	if did.get("empty", false):
		node.free()
		s.erase("node")
		sites_read += 1
		return true
	_root.add_child(node)
	PerfTools.read("roadside", node)  # the load inventory (perf_tools.gd)
	s["node"] = node
	for at in did.get("smoke", []):
		_smoke(node, at, false)
	for at in did.get("fire", []):
		preload("res://scripts/fire.gd").hearth(node, at)
	var sign := node.get_node_or_null("Sign") as Label3D
	if sign:
		CameraRig.sign_over(sign, node)
	var terrain: Node3D = main.terrain
	var season := Countryside._season_name if Countryside._season_name != "" else String(terrain.season)
	var through := Countryside._through() if Countryside._season_name != "" else 0.0
	for d in node.find_children("*", "Decal", true, false):
		(terrain.get("_painted") as Array).append(d)  # under winter's snow (terrain.gd paint_snow)
		if d.has_meta("ground"):
			Countryside.mark_field(d as Decal, String(d.get_meta("ground")), (d as Decal).position)
	for m in node.find_children("*", "MultiMeshInstance3D", true, false):
		if m.has_meta("kind") and m.has_meta("field"):
			m.add_to_group("crops")
			Countryside._ripen(m as GeometryInstance3D, season, through)
	if terrain.land3d and terrain.land3d.land:
		for pl in did.get("ploughs", []):
			Countryside.plough(terrain, pl[0], pl[1], float(pl[2]))
	if String(s["kind"]) == "bridge":
		_bridges.append(s)
	if did.has("stands"):
		Ground.stands(node, did["stands"])
	_tracks_due.append_array(did.get("tracks", []))
	sites_read += 1
	return true


## One catalogue piece: {c: component, at: [along, out], yaw: degrees, chance, squash: [x, y, z],
## road: true (it may stand on the road: a toll's bar, a bridge's rail), lift: units}. Returns where it stands
## (Vector3.INF if it wasn't set down). A small piece (a barrel, crate, bench, fence, haystack, woodpile, lamp post: no
## bigger than roadside.json fade.big_from) is drawn in bulk (bulk.gd, Mac: "draw repeated things in bulk"), no node
## of its own; a building stays a node.
func _piece(node: Node3D, s: Dictionary, p: Dictionary, rng: RandomNumberGenerator, at := Vector3.INF, yaw := INF) -> Vector3:
	if rng.randf() > float(p.get("chance", 1.0)):
		return Vector3.INF
	var vs := Real.variants(String(p.get("c", "")))
	if vs.is_empty():
		return Vector3.INF
	var at_v: Array = p.get("at", [0, 0])
	var j := float(p.get("jitter", 0.0))
	var w: Vector3 = at if at != Vector3.INF else _world(s, float(at_v[0]) + rng.randf_range(-j, j), float(at_v[1]) + rng.randf_range(-j, j), not p.get("from_site", false))
	if not main.terrain.is_land(w.x, w.z):
		return Vector3.INF
	if not p.get("road", false) and main.roads.on_path(w, float(_d.get("road_margin", 0.04))):
		return Vector3.INF
	var model := String(vs[rng.randi() % vs.size()])
	var pos := Vector3(w.x, (main.terrain.height_at(w.x, w.z) if at == Vector3.INF else w.y) - float(_d.get("sink", 0.02)) + float(p.get("lift", 0.0)), w.z)
	var rot := Vector3(deg_to_rad(float(p["tilt"])) if p.has("tilt") else 0.0, (yaw if yaw != INF else _yaw(s, float(p.get("yaw", 0.0)))) + deg_to_rad(rng.randf_range(-1.0, 1.0) * float(p.get("turn", 0.0))), 0.0)
	var q: Array = p.get("squash", [1.0, 1.0, 1.0])
	var place := Transform3D(Basis.from_euler(rot).scaled_local(Vector3(float(q[0]), float(q[1]), float(q[2]))), pos)
	var foot := Real.footprint(model)
	var size := maxf(maxf(foot.x, foot.y), Real.height(model))
	var f: Dictionary = _d.get("fade", {})
	if size <= float(f.get("big_from", 0.6)):
		if Real.parts(model).is_empty():
			return Vector3.INF
		(_did.get("bulk", []) as Array).append([model, place, float(f.get("small", 22.0))])  # drawn as the site joins (_join), and again when read back
		return pos
	var n: Node3D = Real.make(model)
	if n == null:
		return Vector3.INF
	n.transform = place
	_fade(n, size)
	node.add_child(n)
	return pos


## Out in the country a sack or a stool is a speck past a short walk, a house past a valley.
func _fade(n: Node3D, size: float) -> void:
	var f: Dictionary = _d.get("fade", {})
	var end := float(f.get("big", 70.0)) if size > float(f.get("big_from", 0.6)) else float(f.get("small", 22.0))
	for g in n.find_children("*", "GeometryInstance3D", true, false):
		preload("res://scripts/fade.gd").out(g as GeometryInstance3D, end)  # fades, never pops


## A thread of chimney smoke: the towns' own smoke (towns.gd smoke_material), thin and drifting.
func _smoke(node: Node3D, at: Vector3, note := true) -> void:
	if note:
		(_did.get("smoke", []) as Array).append(at)  # lit again when read back (particles are never kept)
	var gpu := preload("res://scripts/particles.gd").chimney(_d.get("smoke", {}), preload("res://scripts/towns.gd").smoke_material())
	gpu.position = at
	node.add_child(gpu)


## The inn's name over its roof, read only close by: the realm's one wayside-inn sign (roads.gd builds none). It hangs
## centred over the piece the kind names (sign.over: the tavern), where that piece stands, at any yaw (Mac: "not
## centered": measured out from the road, it hung over the grass in front of the inn); none if that piece didn't stand.
func _sign(node: Node3D, s: Dictionary, k: Dictionary, rng: RandomNumberGenerator) -> void:
	var names: Array = k.get("names", [])
	var w: Vector3 = (s.get("made", {}) as Dictionary).get(String(k.get("over", "")), Vector3.INF)
	if names.is_empty() or w == Vector3.INF:
		return
	var l := Label3D.new()
	l.name = "Sign"  # found again when read back (_read_site)
	l.text = String(names[rng.randi() % names.size()])
	l.font_size = int(k.get("font", 34))
	l.pixel_size = float(k.get("pixel", 0.003))
	l.outline_size = 8
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.modulate = Color(0.95, 0.85, 0.6)
	l.position = w + Vector3(0, float(k.get("lift", 1.1)), 0)
	preload("res://scripts/fade.gd").out(l, float(k.get("far", 14.0)))  # fades in and out, never pops
	l.visibility_range_begin = float(k.get("near", 1.6))
	l.visibility_range_begin_margin = l.visibility_range_begin * preload("res://scripts/fade.gd").SHARE
	node.add_child(l)
	preload("res://scripts/camera_rig.gd").sign_over(l, node)  # clarity: over its roofs, hidden behind others


## A timber bridge over a narrow river: kit planks laid across at the height of the higher bank, a
## rail along each side. Travellers still follow the ground (scenes.gd); roadside.deck_at() says how
## high the deck stands, for the one-line hook that would carry them over it.
func _bridge(node: Node3D, s: Dictionary, k: Dictionary) -> void:
	var w := float(s["width"])
	var span := w * float(k.get("span", 1.6)) + 2.0 * float(k.get("apron", 0.25))
	var plank := Real.footprint(Real.one("plank"))
	var step := maxf(plank.x, 0.05)
	var n := maxi(1, ceili(span / step))
	var across := maxi(1, int(k.get("across", 2)))
	var a0 := -span * 0.5 + step * 0.5
	var h := maxf(_world(s, -span * 0.5, 0).y, _world(s, span * 0.5, 0).y) + float(k.get("lift", 0.03))
	s["deck"] = h
	# Its deck's half length along the road and half width across, worked out once (deck_at is asked at every step of a
	# traveller's road), and the circle round it, so a walker nowhere near is passed by on one test.
	var dh := Vector2(w * float(k.get("span", 1.6)) * 0.5 + float(k.get("apron", 0.25)), float(k.get("half_width", 0.3)))
	s["deck_half"] = dh
	s["deck_r2"] = dh.length_squared()
	_bridges.append(s)
	var yaw := atan2((s["dir"] as Vector2).x, (s["dir"] as Vector2).y)
	var rng := RandomNumberGenerator.new()
	for i in n:
		await _pace()
		for c in across:
			var o := (c - (across - 1) * 0.5) * step
			var w3 := _world(s, a0 + i * step, o)
			_piece(node, s, {"c": "plank", "road": true}, rng, Vector3(w3.x, h, w3.z), yaw)
	var rail := Real.footprint(Real.one("rail"))
	var rstep := maxf(maxf(rail.x, rail.y), 0.05)
	var half := across * step * 0.5
	for sgn in [-1.0, 1.0]:
		var m := maxi(1, ceili(span / rstep))
		for i in m:
			await _pace()
			var w3 := _world(s, -span * 0.5 + rstep * (i + 0.5), sgn * half)
			_piece(node, s, {"c": "rail", "road": true}, rng, Vector3(w3.x, h, w3.z), yaw + PI / 2)


## A ford over a broad river: stepping stones across beside the road's way, boulders on the banks.
func _ford(node: Node3D, s: Dictionary, k: Dictionary, rng: RandomNumberGenerator) -> void:
	var w := float(s["width"])
	var span := w * float(k.get("span", 1.4))
	var gap := float(k.get("stone_gap", 0.12))
	var o := float(k.get("stones_out", 0.32))
	var t := -span * 0.5
	while t <= span * 0.5:
		await _pace()
		var w3 := _world(s, t, o + rng.randf_range(-0.03, 0.03))
		# a stepping stone: the nature set's small boulder laid flat
		_piece(node, s, {"c": "stepping_stone", "road": true, "turn": 180, "squash": [1.0, 0.12, 1.0]}, rng, Vector3(w3.x, maxf(w3.y, _level(s)) - 0.01, w3.z))
		t += gap
	for p in k.get("pieces", []):
		await _pace()
		_piece(node, s, p, rng)


## The water's level where a site meets its river (rivers.json), or -INF.
func _level(s: Dictionary) -> float:
	var best := INF
	var lvl := -INF
	for r in _rivers:
		var pts: PackedVector2Array = r["pts"]
		for i in range(0, pts.size(), 2):
			var d: float = pts[i].distance_squared_to(s["road"])
			if d < best:
				best = d
				lvl = r["level"][i]
	return lvl


## A hamlet: a few cottages round a green with its well, their fields beyond, a haystack and a pen,
## and a track down to the road.
func _hamlet(node: Node3D, s: Dictionary, k: Dictionary, rng: RandomNumberGenerator) -> void:
	var c: Vector2 = s["at"]
	var centre := Vector3(c.x, main.terrain.height_at(c.x, c.y), c.y)
	var nr: Array = k.get("cottages", [3, 6])
	var count := rng.randi_range(int(nr[0]), int(nr[1]))
	var house_kind := String(k.get("house", "house_poor"))
	# However big the catalogue's cottage is (a kit cottage, or the pack's whole thatched cluster), the
	# ring grows to fit them shoulder to shoulder, and the fields move out with it.
	var foot := Real.footprint(Real.one(house_kind))
	var ring := maxf(float(k.get("ring", 0.9)), maxf(foot.x, foot.y) * count / TAU * float(k.get("ring_room", 1.15)))
	var grown := ring - float(k.get("ring", 0.9))
	var start := rng.randf() * TAU
	var homes: Array = []
	for i in count:
		var ang := start + TAU * i / count + rng.randf_range(-0.25, 0.25)
		var at := centre + Vector3(sin(ang), 0, cos(ang)) * ring * rng.randf_range(0.9, 1.15)
		# Never a cottage in the road's way: the side toward the road stays open as the green's mouth.
		if Vector2(sin(ang), cos(ang)).dot(-(s["side"] as Vector2)) > float(k.get("mouth", 0.7)):
			continue
		await _pace()
		var house := _piece(node, s, {"c": house_kind}, rng, Vector3(at.x, main.terrain.height_at(at.x, at.z), at.z), atan2(centre.x - at.x, centre.z - at.z))
		if house != Vector3.INF:
			homes.append(at)
	if homes.is_empty():
		node.queue_free()
		s.erase("node")
		return
	s["homes"] = homes
	for i in mini(homes.size(), int(k.get("smoking", 2))):
		var h: Vector3 = homes[i]
		_smoke(node, h + Vector3(0, float(k.get("smoke_lift", 0.55)), 0))
	for p in k.get("pieces", []):
		await _pace()
		_piece(node, s, p, rng)
	# Fields beyond the cottages, on the side away from the road (the countryside's own crops and soil).
	var fields: Array = []
	var fr: Array = k.get("fields", [2, 4])
	var far: Array = k.get("field_ring", [2.0, 2.8])
	var size_lo: Array = k.get("field_min", [1.2, 0.7])
	var size_hi: Array = k.get("field_max", [2.0, 1.1])
	var away := atan2((s["side"] as Vector2).x, (s["side"] as Vector2).y)
	var kinds: Array = k.get("field_kinds", ["field-wheat", "field-green"])  # countryside.json field_ground paints each kind
	for i in rng.randi_range(int(fr[0]), int(fr[1])):
		await _pace()
		var ang := away + rng.randf_range(-1.3, 1.3)
		var f := centre + Vector3(sin(ang), 0, cos(ang)) * (grown + rng.randf_range(float(far[0]), float(far[1])))
		var size := Vector2(rng.randf_range(float(size_lo[0]), float(size_hi[0])), rng.randf_range(float(size_lo[1]), float(size_hi[1])))
		if not main.terrain.is_land(f.x, f.z) or main.roads.on_path(f, maxf(size.x, size.y) * 0.5):
			continue
		var kind := String(kinds[rng.randi() % kinds.size()])
		var tx: String = Countryside.field_ground(kind)
		var yaw := ang + rng.randf_range(-0.2, 0.2)
		f = Countryside.on_furrows(main.terrain, f, size)
		# A field is three pieces on the pot, not one: its ground painted, the land ploughed under it, its crop sown
		# (gate r6: resume.roadside:raise 144 ms, a hamlet's field laid whole in a lap; ISSUES T16). A length the bake
		# never made is drawn on a worker meanwhile (W1: drawn on the main thread it was part of those frames).
		var ftex: Texture2D = await main.terrain.tiled_ready(tx, roundi(size.x * 1.5), roundi(size.y * 1.5), "", &"roadside:raise")
		if not is_instance_valid(node):
			return
		var p0 := Time.get_ticks_usec()
		var crop: Decal = main.terrain.paint(node, ftex, Vector3(f.x, main.terrain.height_at(f.x, f.z), f.z), size, yaw)
		PerfTools.add("roadside.field.paint", Time.get_ticks_usec() - p0)
		if main.terrain.land3d and main.terrain.land3d.land:
			await _pace()
			p0 = Time.get_ticks_usec()
			Countryside.plough(main.terrain, f, size, yaw)
			PerfTools.add("roadside.field.plough", Time.get_ticks_usec() - p0)
			(_did["ploughs"] as Array).append([f, size, yaw])
			crop.albedo_mix = Countryside.FIELD_MIX
		Countryside.mark_field(crop, kind, f)
		await _pace()
		p0 = Time.get_ticks_usec()
		Countryside.sow(node, main.terrain, Vector3.ZERO, Countryside.crop_for(kind, rng), f, size, yaw, rng)
		PerfTools.add("roadside.field.sow", Time.get_ticks_usec() - p0)
		fields.append(f)
	s["fields"] = fields
	if bool(k.get("track", true)):
		var r: Vector2 = s["road"]
		var track := [centre, Vector3(r.x, main.terrain.height_at(r.x, r.y), r.y), main.roads.WIDTH * float(k.get("track_width", 0.45))]
		(_did["tracks"] as Array).append(track)
		_tracks_due.append(track)


## How high a bridge's deck stands at a world spot, or -INF where there is none: for the walkers'
## ground (scenes.gd ground()) to take, so travellers cross over the deck and not through the river.
var _bridges: Array = []  # the bridge sites raised, for deck_at (asked at every step of a traveller's road)
func deck_at(x: float, z: float) -> float:
	for s in _bridges:
		var rel := Vector2(x, z) - (s["road"] as Vector2)
		if rel.length_squared() > float(s["deck_r2"]):
			continue
		var dh: Vector2 = s["deck_half"]
		if absf(rel.dot(s["dir"])) <= dh.x and absf(rel.dot(s["side"])) <= dh.y:
			return float(s["deck"])
	return -INF


# --- the people, horses and beasts, near the camera only -------------------------------------------

var _life_wait := 0.0
var _alive: Array = []  # sites peopled now


func _life(delta: float) -> void:
	_life_wait -= delta
	if _life_wait > 0.0:
		return
	var L: Dictionary = _d.get("life", {})
	_life_wait = float(L.get("every_sec", 0.5))
	var cam := get_viewport().get_camera_3d()
	if cam == null or main.get("scenes") == null:
		return
	var eye := Vector2(cam.global_position.x, cam.global_position.z)
	var reach := float(L.get("reach", 16.0))
	var keep := float(L.get("keep", 22.0))
	# Who is peopled changes only with the camera or the sites: still, and none raised since, the last look stands.
	if eye.distance_to(_life_eye) > float(L.get("move", 2.0)) or _sites_gen != _life_gen:
		_life_eye = eye
		_life_gen = _sites_gen
		life_looks += 1
		for s in _alive.duplicate():
			if not is_instance_valid(s.get("node")) or eye.distance_to(s["at"]) > keep:
				_unpeople(s)
		var near: Array = _near(eye, reach).filter(func(s): return s.has("node") and not s.has("life") and not _kind(s).get("life", []).is_empty())
		near.sort_custom(func(a, b): return eye.distance_to(a["at"]) < eye.distance_to(b["at"]))
		# One site's folk at a time on the frame budget, the rest on the frames after (a look again next frame): every
		# near site peopled in one call, bodies and minds and all, was a 140 ms frame (audit 2026-12-05, T16).
		var made := false
		for s in near:
			if _alive.size() >= int(L.get("most_sites", 6)):
				break
			if made and not ViewTier.spend_ok(&"roadside"):
				_life_gen = -1
				break
			_people(s)
			made = true
	# Each one moves on to another thing to do now and then, never the same twice running.
	for s in _alive:
		for m in s["life"]:
			m["left"] -= _life_wait
			if m["left"] <= 0.0 and m.has("clips") and not Danger.fleeing(m["node"]):
				_next_clip(m)


func _people(s: Dictionary) -> void:
	var scenes: Node = main.scenes
	var holder := Node3D.new()
	holder.name = "Life"
	s["node"].add_child(holder)
	var life: Array = []
	var rng := RandomNumberGenerator.new()
	rng.seed = int(s["seed"]) + Time.get_ticks_msec()
	var spots: Array = _kind(s).get("life", [])
	for spec in spots:
		if rng.randf() > float(spec.get("chance", 1.0)):
			continue
		var at := _spot(s, spec, rng)
		if at == Vector3.INF:
			continue
		var face: Vector3 = at + Vector3(-(s["side"] as Vector2).x, 0, -(s["side"] as Vector2).y)
		if spec.has("face"):
			var fv: Array = spec["face"]
			face = _world(s, float(fv[0]), float(fv[1]))
		var who := String(spec.get("who", "folk"))
		var n: Node3D
		if who == "horse":
			n = Horse.new()
			n.ready.connect(n.live_idle.bind(rng), CONNECT_ONE_SHOT)  # head down to graze at the rail now and then (animals.gd), once it stands
		elif who == "animal":
			n = _animal(String(spec.get("animal", "sheep")), rng)
		else:
			var role := String(spec.get("role", "peasant"))
			var cloth: Array = preload("res://scripts/people.gd").cloth_of(role)
			n = scenes.people.make(rng, role, cloth[rng.randi() % cloth.size()] if not cloth.is_empty() else Color.WHITE)
			if spec.has("kit"):
				Scenes.arm(n, String(spec["kit"]))
			if spec.has("hold"):
				_hold(n, String(spec["hold"]))
		if n == null:
			continue
		holder.add_child(n)
		n.global_position = at
		n.rotation.y = atan2(face.x - at.x, face.z - at.z)
		var m := {"node": n, "left": rng.randf_range(0.5, 3.0)}
		# One decider for what people do: a spec naming a post (an inn's host, its yard's drinkers, a
		# woodcutter, a pilgrim) gets the townsfolk's mind on LimboAI (npc_mind.gd); the site is a work
		# site like a town's. Without one, or with minds off (--limbo=none), the old clip timer.
		if (who == "folk" or who == "soldier") and spec.has("post") and TownLife.minds_on(-1) \
				and Mind.give(n, String(spec["post"]), func(q: Vector3) -> float: return main.terrain.height_at(q.x, q.z), rng.randi()):
			pass
		elif who == "folk" or who == "soldier":
			m["clips"] = spec.get("clips", ["Idle"])
			m["last"] = ""
			_next_clip(m)
			Danger.watch(n, func(b: Node3D, f: Dictionary) -> void: Danger.bolt(b, f, _next_clip.bind(m)))  # no mind: the same run, then back to their clips
		else:
			Danger.watch(n, func(b: Node3D, f: Dictionary) -> void: Danger.bolt(b, f, Callable(), "horse" if who == "horse" else "beast"))
		life.append(m)
	s["life"] = life
	s["holder"] = holder
	_alive.append(s)


## Where one of a site's people stands: their spot in the site's frame, set down where a person may
## stand (scenes.stand: on the ground and in no building); a hamlet's folk by its homes or fields.
func _spot(s: Dictionary, spec: Dictionary, rng: RandomNumberGenerator) -> Vector3:
	var p: Vector3
	var near := String(spec.get("near", ""))
	if near != "" and s.has(near) and not (s[near] as Array).is_empty():
		var base: Vector3 = s[near][rng.randi() % (s[near] as Array).size()]
		var r := float(spec.get("spread", 0.4))
		p = base + Vector3(rng.randf_range(-r, r), 0, rng.randf_range(-r, r))
	else:
		var a: Array = spec.get("at", [0, 0.5])
		var j := float(spec.get("jitter", 0.06))
		p = _world(s, float(a[0]) + rng.randf_range(-j, j), float(a[1]) + rng.randf_range(-j, j))
	if not main.terrain.is_land(p.x, p.z):
		return Vector3.INF
	if String(spec.get("who", "folk")) in ["folk", "soldier"]:
		return main.scenes.stand(p)
	return Vector3(p.x, main.terrain.height_at(p.x, p.z), p.z)


func _next_clip(m: Dictionary) -> void:
	var pool: Array = (m["clips"] as Array).filter(func(c): return c != m["last"])
	if pool.is_empty():
		pool = m["clips"]
	var clip := String(pool[randi() % pool.size()])
	m["last"] = clip
	var sw: Array = _d.get("life", {}).get("swap_sec", [5.0, 11.0])
	m["left"] = randf_range(float(sw[0]), float(sw[1]))
	if is_instance_valid(m["node"]):
		preload("res://scripts/people.gd").play(m["node"], clip, randf_range(0.9, 1.1))


func _unpeople(s: Dictionary) -> void:
	if s.has("holder") and is_instance_valid(s["holder"]):
		s["holder"].queue_free()
	s.erase("holder")
	s.erase("life")
	_alive.erase(s)


## A tool in a worker's right hand (an axe at the woodcutters'), held as a soldier holds his sword.
func _hold(person: Node3D, component: String) -> void:
	var skel: Skeleton3D = person.get_node_or_null("Armature/GeneralSkeleton")
	var path := Real.path_of(component)
	if skel == null or path == "" or not ResourceLoader.exists(path):
		return
	Scenes._hold(skel, "RightHand", (SceneCache.of(path) as PackedScene).instantiate(), Scenes.SWORD_GRIP)  # on the ticket (_assets_in)


## A beast of the farm, standing about living its idle life or walking (animals.gd make, the one
## place a beast is made).
func _animal(kind: String, rng: RandomNumberGenerator, walking := false) -> Node3D:
	return preload("res://scripts/animals.gd").make(kind, rng, walking)


## [scale, lift] for an animated beast: its skinned meshes measured as they stand at rest, each
## vertex carried by its bones (skin bind poses times the skeleton's rest), not by their bind-pose
## boxes, which the Quaternius rigs' armature turn and hundredfold scale throw out. Scale fits its
## longest side to `metres`; lift stands its lowest point on the ground. Needs no scene tree.
static func beast_fit(kind: String, metres: float, model_path := "") -> Array:
	var path := model_path if model_path != "" else Real.path_of(kind)
	if path == "" or not ResourceLoader.exists(path):
		return [0.0, 0.0]
	var model: Node3D = (SceneCache.of(path) as PackedScene).instantiate()
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		if m.mesh == null:
			continue
		var xf := _rel(model, m)
		var skel := m.get_node_or_null(m.skeleton) as Skeleton3D if m.skin else null
		var bones: Array[Transform3D] = []
		if skel:
			var sx := _rel(model, skel)
			for b in m.skin.get_bind_count():
				var bi := m.skin.get_bind_bone(b)
				if bi < 0:
					bi = skel.find_bone(m.skin.get_bind_name(b))
				bones.append(sx * (skel.get_bone_global_rest(bi) if bi >= 0 else Transform3D.IDENTITY) * m.skin.get_bind_pose(b))
		for sf in m.mesh.get_surface_count():
			var a := MeshCpu.arrays(m.mesh, sf)
			var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var bi: Variant = a[Mesh.ARRAY_BONES]
			var wt: Variant = a[Mesh.ARRAY_WEIGHTS]
			var per := 0 if bones.is_empty() or bi == null or wt == null else (bi as PackedInt32Array).size() / maxi(verts.size(), 1)
			for v in verts.size():
				var p: Vector3
				if per > 0:
					p = Vector3.ZERO
					for k in per:
						var w: float = (wt as PackedFloat32Array)[v * per + k]
						var bone: int = (bi as PackedInt32Array)[v * per + k]
						if w > 0.0 and bone < bones.size():
							p += (bones[bone] * verts[v]) * w
				else:
					p = xf * verts[v]
				lo = lo.min(p)
				hi = hi.max(p)
	model.free()
	var size := hi - lo
	var longest := maxf(size.x, size.z)
	if lo == Vector3.INF or longest <= 0.0:
		return [0.0, 0.0]
	var k := metres * Real.S / longest
	return [k, -lo.y * k]


## Where a node stands within `top` (its transforms multiplied up), with no scene tree needed.
static func _rel(top: Node, n: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var p: Node = n
	while p != null and p != top:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


# --- travellers to and from the roadside -----------------------------------------------------------

var _travel_wait := 6.0
var _out := 0


## Now and then someone sets out between a town and an inn, hamlet, mill or camp near the camera.
## Who goes is traffic.gd's rule (_who: soldiers only in war, refugees from grief, thin roads in
## winter and hunger, wagons between thriving places); scenes.gd builds and walks them.
func _traffic(delta: float) -> void:
	_travel_wait -= delta
	if _travel_wait > 0.0:
		return
	var T: Dictionary = _d.get("traffic", {})
	var gap: Array = T.get("gap", [6.0, 12.0])
	_travel_wait = _rng.randf_range(float(gap[0]), float(gap[1]))
	if _out >= int(T.get("most", 4)):
		return
	var aw: Object = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	var traffic: Node = main.get_node_or_null("Traffic")
	var cam := get_viewport().get_camera_3d()
	if aw == null or traffic == null or cam == null or main.scenes == null:
		return
	var eye := Vector2(cam.global_position.x, cam.global_position.z)
	var stops: Array = _near(eye, float(T.get("reach", 20.0))).filter(func(s): return s.has("node") and bool(_kind(s).get("stop", false)))
	if stops.is_empty():
		return
	var s: Dictionary = stops[_rng.randi() % stops.size()]
	# The nearest town by road to it, as the mirror knows it.
	var best: Blackboard = null
	var best_at := Vector3.ZERO
	var best_d := float(T.get("town_reach", 24.0))
	for id in aw.realm.get_var(&"towns", [], false):
		var bb: Blackboard = aw.town(int(id))
		var tile: Vector2i = bb.get_var(&"tile", Vector2i(-1, -1))
		if tile.x < 0:
			continue
		var at: Vector3 = main.terrain.world_pos(float(tile.x), float(tile.y))
		var dd := Vector2(at.x, at.z).distance_to(s["road"])
		if dd < best_d:
			best_d = dd
			best = bb
			best_at = at
	if best == null:
		return
	var kind: String = traffic._who(best, best, String(aw.realm.get_var(&"season", "", false)))
	if kind == "":
		return
	var r: Vector2 = s["road"]
	var stop := Vector3(r.x, main.terrain.height_at(r.x, r.y), r.y)
	var home := _rng.randf() < 0.5
	if s["kind"] == "hamlet" and kind in ["walker", "cart"] and _rng.randf() < float(T.get("herd_chance", 0.3)):
		# A herd stops at the town's edge (batch 8b #15: boxy cows walked through the market): driven to the
		# road's end short of the town by herd.stop_short (world units), never into its square.
		var edge := best_at + (stop - best_at).normalized() * float((T.get("herd", {}) as Dictionary).get("stop_short", 3.2))
		if _herd(stop if home else edge, edge if home else stop):
			return
	if traffic.go(stop if home else best_at, best_at if home else stop, kind, func(): _out -= 1):
		_out += 1


## A herd driven along the road between a hamlet and its market town: a herder in front, his beasts
## strung out behind, all on the road's own curve (Godot's PathFollow3D, as travellers ride it).
func _herd(from: Vector3, to: Vector3) -> bool:
	var H: Dictionary = _d.get("traffic", {}).get("herd", {})
	var way: PackedVector3Array = main.roads.route(from, to)
	if way.size() <= 2:
		return false
	var rng := RandomNumberGenerator.new()
	rng.seed = Time.get_ticks_msec()
	var kinds: Array = H.get("beasts", ["cow"])
	var beast := String(kinds[rng.randi() % kinds.size()])
	var n := rng.randi_range(int(H.get("count", [3, 6])[0]), int(H.get("count", [3, 6])[1]))
	var gap := float(H.get("gap", 0.1))
	var lead := gap * (n + 1)
	var herder: Node3D = main.scenes.people.make(rng, "peasant", Color(0.5, 0.44, 0.36))
	preload("res://scripts/people.gd").play(herder, "Walk", rng.randf_range(0.85, 0.95))
	var members: Array = [[herder, lead]]
	for i in n:
		var a := _animal(beast, rng, true)
		if a == null:
			break
		members.append([a, gap * (n - i) + rng.randf_range(-0.03, 0.03), rng.randf_range(-0.05, 0.05)])
	# The herd in file behind its herder, along the road the navigation gave (Mover.road).
	if Mover.road(self, way, members, float(H.get("pace", 0.16)), {"name": "Herd", "min": 15.0, "max": 120.0}, func(): _out -= 1) == null:
		return false
	_out += 1
	return true
