extends Node
## The view's one store: what the realm is, what the townsfolk know, and the one way news reaches them.
##
## One direction, like Redux (docs/TOWN_LIFE.md, goc-cpto): Freeciv -> bridge -> /world -> this store. The store
## changes only by an action passed to `dispatch`; each slice has one reducer that decides it; everything else
## reads (the views through `rec` and the scopes, the minds up their blackboard chain) and never writes.
##
## The scopes are LimboAI Blackboards: a realm scope and a scope per town. Every mind's blackboard is parented to
## its town's scope, the town's to the realm's, so a tree reads "is my town at war" up the chain and nobody keeps
## a copy.
##
## The bus: each scene the realm plays (world.scenes: a sack, a feast, a rider, a vigil...) is one stimulus; so is
## someone struck in the street. Minds within its reach perceive it: it becomes what they've just seen, a memory,
## and a reaction (npc_mind's React). Casebook: RimWorld's thoughts, The Sims' advertised objects.

## The actions: the only ways the store changes. Nothing else writes it.
const SYNC := &"sync"  # {world}: a new /world from the bridge (the season turned, a ruling, a levy)
const STIMULUS := &"stimulus"  # {kind, at, house, strength}: an event with a place and a reach
const JOIN := &"join"  # {mind, town, vars}: a mind joins its town, with its own starting state
const ASSIGN := &"assign"  # {mind, vars}: a decider hands a mind its part (a talk, a fire line, a post, danger)

## The store has taken a /world: every view redraws from it (main.gd's _on_synced, the overview, the title).
signal synced
## A new chronicle: the records are cleared; every view lets the old realm go (main.gd's _on_realm_changed).
signal cleared
signal stimulus(kind: String, pos: Vector3, radius: float, house: String, strength: float)
## A new season in the realm (a Freeciv turn): sites rise a step, and so on.
signal season_turned(turn: int)
## One of the bridge's records with an id (CHANGES: a company, a town) changed in this /world: `now` is it as sent
## (empty: gone), `was` as it was (empty: new). Only records whose fields changed; fired once every slice is reduced,
## before `synced`, so a view keeps itself per record instead of walking the whole list each sync.
signal record_changed(kind: String, id: int, now: Dictionary, was: Dictionary)

var bridge: Node  # bridge.gd: its world_updated is the store's only way in from the realm
var terrain: Node3D
var towns: Node3D
var villagers: Node3D

var realm := Blackboard.new()
## The realm's rules as the bridge sends them in /world, each decided once there
## (docs/TUNING.md): the view reads these and never repeats the numbers.
## Static, so any script can read them through a preload, node or not.
static var season_seconds := 0.0  # world.turnSeconds: how long a season lasts (bridge/data/pace.json); 0 until the first world
static var bands := {}  # world.bands: the favour each band starts at, loyal/sworn/steady/cooling (bridge/data/favour.json)
static var civilian: Array = []  # world.civilian: Freeciv unit types that aren't soldiers (bridge campaigns.js CIVILIAN)
static var ships: Array = []  # world.ships: the hulls that carry hosts over water, never soldiers (bridge hosts.json ships)
static var tithe_high := 1.0  # world.crown.titheHigh: the tithe the houses grumble at (bridge crown.js TITHE_HIGH)
var _towns := {}  # town id -> Blackboard
var _seen := {}  # scene id -> true: each scene is news once
## The bridge's records the views draw, as /world sends them (bridge/view.js): the records slice. A view reads one
## with `rec`; nobody holds /world itself.
const RECORDS := ["cities", "players", "units", "roads", "scenes", "date", "reign", "story", "crown", "seatId",
	"crownId", "sitting", "counsel", "fallen", "effects", "peace", "prosperity", "souls", "goal", "threat", "turn", "royals", "promises", "trust", "rival", "works", "rebels", "vassals", "plague", "fate"]
var _records := {}
const CHANGES := ["units", "cities"]  # the records record_changed reports, by id
var _by_id := {}  # kind -> id -> the record as last sent (CHANGES)
var _changed: Array = []  # this /world's [kind, id, now, was], fired once it is reduced
## Every top-level key of /world (and "cities.place": the towns' ids, tiles, holders and seats) by its hash, as the
## last SYNC had them, and which of them that SYNC changed (2026-12-03: main.gd re-ran every view on every 1 s poll,
## 300-760 ms main-thread hitches in the ui.set_world stage; a view now runs only when what it reads changed).
var _sigs := {}
var dirty := {}  # key -> true: what the latest SYNC changed (read-only for the views)
var gen := 0  # bumped by every SYNC: a worker's prep made against an older store is stale and redone here

const SceneKinds := preload("res://scripts/scene_kinds.gd")  # reach, power and tone of each kind
const Data := preload("res://scripts/data.gd")
const WorldClock := preload("res://scripts/world_clock.gd")  # the realm's clock: stops while paused
const Happen := preload("res://scripts/happen.gd")  # the realm's one event stream: hostile news raises Danger through it


func _ready() -> void:
	Engine.set_meta("awareness", self)
	if bridge:
		# The bridge's worker already diffed and signed this /world against our snapshot (bridge.gd prep, 2026-12-03):
		# the main thread only applies it.
		bridge.world_updated.connect(func(w: Dictionary):
			var p: Variant = bridge.get("prep")
			dispatch(SYNC, {"world": w, "prep": p if p is Dictionary else {}}))
		bridge.realm_changed.connect(func(): dispatch(SYNC, {"world": {}}))


func _exit_tree() -> void:
	if Engine.has_meta("awareness") and Engine.get_meta("awareness") == self:
		Engine.remove_meta("awareness")


## The store, from anywhere (null before the realm is up).
static func store() -> Node:
	return Engine.get_meta("awareness") if Engine.has_meta("awareness") else null


## The one way in: an action and its payload, handed to the reducer of each slice it touches.
func dispatch(action: StringName, p: Dictionary) -> void:
	match action:
		SYNC:
			var world: Dictionary = p.get("world", {})
			_reduce_records(world, p.get("prep", {}))
			if world.is_empty():
				cleared.emit()
				_tell_changes()
				return  # a new chronicle: the records clear, the scopes wait for its first /world
			_reduce_realm(world)
			_reduce_towns(world)
			_reduce_land(world)
			_reduce_hosts(world)
			_reduce_news(world)
			_tell_changes()
			synced.emit()
		STIMULUS:
			_reduce_steel_near(String(p["kind"]), p["at"])
			_reduce_minds_perceive(String(p["kind"]), p["at"], String(p.get("house", "")), float(p.get("strength", -1.0)))
		JOIN:
			_reduce_minds_join(p["mind"], int(p["town"]), p.get("vars", {}))
		ASSIGN:
			_reduce_minds_assign(p["mind"], p.get("vars", {}))
		_:
			push_error("awareness: no such action %s" % action)


## Action creators: what callers say instead of building the payload by hand.

## One stimulus on the bus: every mind within its reach perceives it.
func emit(kind: String, pos: Vector3, house := "", strength := -1.0) -> void:
	dispatch(STIMULUS, {"kind": kind, "at": pos, "house": house, "strength": strength})


## A mind joins its town: its blackboard reads the town's and the realm's, and starts with `vars`.
func attach(player: BTPlayer, town_id: int, vars := {}) -> void:
	dispatch(JOIN, {"mind": player, "town": town_id, "vars": vars})


## A decider hands a mind its part, or a new mind its starting state: these vars land on its blackboard. Static,
## so a mind made where there's no realm (a probe, the title's crowd) is started the same way: the ASSIGN reducer
## needs nothing of the store's own state.
static func assign(player: BTPlayer, vars: Dictionary) -> void:
	_reduce_minds_assign(player, vars)


## Reads.

## One of the bridge's records (RECORDS), as the last /world sent it.
func rec(key: String, default: Variant = null) -> Variant:
	var v: Variant = _records.get(key)
	return default if v == null else v


## The King's hosts as the hosts slice holds them (bridge hosts.js, largest first): every reader asks here. They are
## not a record (RECORDS): rec("hosts") was always empty, so no host in the field was drawn as its column (g3).
func hosts() -> Array:
	var v: Variant = realm.get_var(&"hosts", [], false)
	return v if v is Array else []


## The banner men on the road (/world banners, bridge hosts.js; the realm blackboard's "banners" slice): a house's
## companies answering the King's summons, marching to his town to join him: [{owner, units, city, x, y}].
func banners() -> Array:
	var v: Variant = realm.get_var(&"banners", [], false)
	return v if v is Array else []


## The rival King beyond the realm as a house record for his men's colours (/world rival, bridge rivals.js: colour,
## sigil, his realm's name): {name, color, sigil, rival}, or {} while there is none. His raiders, his envoy's rider.
func rival_house() -> Dictionary:
	var r: Variant = rec("rival", {})
	if not r is Dictionary or (r as Dictionary).is_empty():
		return {}
	return {"name": String(r.get("realm", "")), "color": String(r.get("colour", "#5a3d6e")), "sigil": r.get("sigil", ""), "rival": true}


## The rival King's raiders still in the realm (/world rival.raiders, unit ids).
func rival_raiders() -> Array:
	var r: Variant = rec("rival", {})
	return (r as Dictionary).get("raiders", []) if r is Dictionary else []


## The houses' war hosts on the road (/world warhosts, bridge hosts.js warpath without join: a rebel lord's host
## marching on the King's seat, a house's war on a town; home, a host peace sends back to its seat):
## [{owner, units, city, x, y, rebel, home}], as banners.
func war_hosts() -> Array:
	var v: Variant = realm.get_var(&"warhosts", [], false)
	return v if v is Array else []


## Raids making for a royal work (/world raids, bridge raids.js; the realm blackboard's "raids" slice):
## [{town, goal, building, rising, x, y, units}]: the raid's town, the town whose work it goes at, the work, whether
## it is still going up, the goal town's tile and the raiders' unit ids.
func raids() -> Array:
	var v: Variant = realm.get_var(&"raids", [], false)
	return v if v is Array else []


## The captain of a crown company (/world captains, bridge captains.js), or "".
func captain(unit_id: int) -> String:
	var v: Variant = realm.get_var(&"captains", {}, false)
	return String((v as Dictionary).get(str(unit_id), (v as Dictionary).get(unit_id, ""))) if v is Dictionary else ""


## How a great house now means to take town `town_id` it besieges (/world sieges, bridge siegecraft.js):
## {town, by, since, storms, approach: null|"mine"|"bribe"|"starve", dug}, or {} (no such siege).
func siege_of(town_id: int) -> Dictionary:
	var v: Variant = realm.get_var(&"sieges", [], false)
	for s in (v if v is Array else []):
		if s is Dictionary and int(s.get("town", -1)) == town_id:
			return s
	return {}


## The King's battles as result cards, newest first (/world battles, bridge battles.js; the realm blackboard's "battles"
## slice): [{id, turn, date, x, y, place, sides: [{house, name, men, lost, kinds}] the crown's first, victor, crown}].
func battles() -> Array:
	var v: Variant = realm.get_var(&"battles", [], false)
	return v if v is Array else []


## The houses by their Freeciv player id: pid -> the house record (name, colour, sigil, crown...).
func houses_by_id() -> Dictionary:
	var out := {}
	for pl in rec("players", []):
		out[int(pl["id"])] = pl["house"]
	return out


## A town's record by its id (empty when it's gone).
func city(id: int) -> Dictionary:
	for c in rec("cities", []):
		if int(c["id"]) == id:
			return c
	return {}


## The town's scope (made on first ask), parented to the realm's.
func town(id: int) -> Blackboard:
	if not _towns.has(id):
		var bb := Blackboard.new()
		bb.set_parent(realm)
		bb.set_var(&"town", id)
		_towns[id] = bb
	return _towns[id]


## Reducers: one per slice, each deciding only its own.

## The records slice: the bridge's records the views draw, each one key of /world. `prep` is this world already diffed
## and signed off the main thread (prepare, on the bridge's worker); one made against an older store is made again.
func _reduce_records(world: Dictionary, prep: Dictionary = {}) -> void:
	_records.clear()
	for k in RECORDS:
		if world.has(k):
			_records[k] = world[k]
	if prep.is_empty() or int(prep.get("gen", -1)) != gen:
		prep = prepare(world, _by_id, _sigs)
	gen += 1
	_by_id = prep["by_id"]
	_changed.append_array(prep["changed"])
	_sigs = prep["sigs"]
	dirty = prep["dirty"]


## What the store needs to diff a /world off the main thread: [gen, the records by id, the signatures]. Each is
## replaced whole on a SYNC, never changed in place, so a worker may read them while the main thread goes on.
func snapshot() -> Array:
	return [gen, _by_id.duplicate(), _sigs]


## The work of taking a /world, done on a worker (bridge.gd, 2026-12-03): which records (CHANGES, by id) are new,
## changed or gone since `by_id`, and which top-level keys changed since `sigs`. Pure: reads its arguments only.
static func prepare(world: Dictionary, by_id: Dictionary, sigs: Dictionary) -> Dictionary:
	var out_by := {}
	var changed: Array = []
	for k in CHANGES:
		var was: Dictionary = by_id.get(k, {})
		if not (world.is_empty() or world.get(k) is Array):
			out_by[k] = was
			continue
		var now := {}
		for r in world.get(k, []):
			if r is Dictionary and r.get("id") != null:
				var id := int(r["id"])
				now[id] = r
				var before: Dictionary = was.get(id, {})
				if before != r:
					changed.append([k, id, r, before])
		for id in was:
			if not now.has(id):
				changed.append([k, id, {}, was[id]])
		out_by[k] = now
	var now_sigs := {}
	for k in world:
		now_sigs[k] = hash(world[k])
	if world.get("cities") is Array:
		now_sigs["cities.place"] = hash((world["cities"] as Array).map(func(c): return [c.get("id"), c.get("x"), c.get("y"), c.get("owner"), c.get("capital"), c.get("title"), c.get("size")] if c is Dictionary else c))
	var d := {}
	for k in now_sigs:
		if sigs.get(k) != now_sigs[k]:
			d[k] = true
	for k in sigs:
		if not now_sigs.has(k):
			d[k] = true
	return {"by_id": out_by, "changed": changed, "sigs": now_sigs, "dirty": d}


func _tell_changes() -> void:
	var out := _changed
	_changed = []
	for c in out:
		record_changed.emit(c[0], c[1], c[2], c[3])


## The realm slice: the season, the crown's purse, the King's name, the realm's rules, the weather.
func _reduce_realm(world: Dictionary) -> void:
	var turn := int(world.get("turn", 0))
	var turned := turn != int(realm.get_var(&"turn", turn, false))
	realm.set_var(&"turn", turn)
	if turned:
		season_turned.emit(turn)
	var date: Dictionary = _dict(world.get("date"))
	realm.set_var(&"season", String(date.get("season", "")))
	realm.set_var(&"hour", float(villagers.hour) if villagers else 12.0)
	# /world sends readings: null outside a running reign, so each step checks its type.
	var readings: Dictionary = _dict(_dict(world.get("reign")).get("readings"))
	realm.set_var(&"king_name", String(readings.get("name", "")))
	var crown: Dictionary = _dict(world.get("crown"))
	realm.set_var(&"treasury", int(crown.get("treasury", 0)))
	realm.set_var(&"tithe", float(crown.get("tithe", 0)) if crown.get("tithe") != null else 0.0)
	if world.get("turnSeconds") != null:
		season_seconds = float(world["turnSeconds"])
	if world.get("bands") is Dictionary:
		bands = world["bands"]
	if world.get("civilian") is Array:
		civilian = world["civilian"]
	if world.get("ships") is Array:
		ships = world["ships"]
	if crown.get("titheHigh") != null:
		tithe_high = float(crown["titheHigh"])
	# The weather, as the bridge reads it (/world's weather: clear, showers, rain,
	# storm or snow falling). Until the bridge sends it, falling snow in winter.
	var weather: Dictionary = _dict(world.get("weather"))
	realm.set_var(&"weather", String(weather.get("kind", "snow" if String(date.get("season", "")) == "winter" else "clear")))


## The towns slice: one scope per town, its state as the bridge reads it once for everyone (bridge/view.js townStates).
func _reduce_towns(world: Dictionary) -> void:
	var turn := int(world.get("turn", 0))
	var players := _players(world)
	var crown_id := _crown_id(players)
	var now_scenes: Array = world.get("scenes", [])
	var raided := _raided(world)
	var lean: Array = _dict(world.get("harvest")).get("lean", [])  # towns eating lean after a wet harvest (bridge harvest.js)
	var mourning := _king_mourned(world, turn)
	var word := _word_heard(world, turn)
	var rests := _king_rests(world, turn)
	var ids: Array[int] = []
	for c in world.get("cities", []):
		var id := int(c["id"])
		ids.append(id)
		var bb := town(id)
		var facts := town_facts(c)
		for k in facts:
			bb.set_var(StringName(k), facts[k])
		var owner: Dictionary = players.get(int(c.get("owner", -1)), {})
		var favour: float = float(owner.get("favour", 100.0)) if owner.get("favour") != null else 100.0
		# A levy raised here: the muster scene at the town this season or last (bridge crown.js levy).
		bb.set_var(&"levy", now_scenes.any(func(s): return String(s.get("kind", "")) == "muster" and int(s.get("city", -2)) == id and int(s.get("turn", turn)) >= turn - 1))
		bb.set_var(&"favour", favour)
		bb.set_var(&"royal_rest", rests if bool(c.get("capital", false)) and int(c.get("owner", -1)) == crown_id else [])  # the King's feast or pilgrimage, held from his seat
		bb.set_var(&"royal_funeral", mourning and bool(c.get("capital", false)) and int(c.get("owner", -1)) == crown_id)  # the King buried from his seat
		bb.set_var(&"promise_kept", word.get(id, "") == "kept")  # the King's word kept to this town, lately (bridge promises.js)
		bb.set_var(&"promise_broken", word.get(id, "") == "broken")
		bb.set_var(&"lean", lean.any(func(t): return int(t) == id))  # a wet harvest and no granary: short rations (harvest.js)
		bb.set_var(&"raid", raided.has(id))  # raiders at its edge (towns.json raid.near): its folk go in, the bell rings
		bb.set_var(&"crown_town", int(c.get("owner", -1)) == crown_id)
		bb.set_var(&"house", String((owner.get("house", {}) as Dictionary).get("name", "")))
	realm.set_var(&"towns", ids)


## Whether the realm mourns its King: the last of the crown's line (/world royals.line, bridge royals.js) died, not
## abdicated, within towns.json royal_funeral.seasons. His seat buries him (town_scenes.json royal_funeral).
static func _king_mourned(world: Dictionary, turn: int) -> bool:
	var line: Array = _dict(world.get("royals")).get("line", []) if _dict(world.get("royals")).get("line") is Array else []
	if line.is_empty():
		return false
	var last: Dictionary = _dict(line[line.size() - 1])
	return String(last.get("how", "")) == "died" and turn - int(last.get("to", -999)) < int(preload("res://scripts/data.gd").value("towns", "royal_funeral.seasons", 2))


## How the King rested lately (/world royals.rest, bridge royals.js rest: a hunt, a feast, a pilgrimage): the kinds he
## took within towns.json royal_rest.seasons, seen at his seat (a feast on its square, pilgrims at its sept).
static func _king_rests(world: Dictionary, turn: int) -> Array:
	var within := int(preload("res://scripts/data.gd").value("towns", "royal_rest.seasons", 1))
	var out: Array = []
	var rest: Dictionary = _dict(_dict(world.get("royals")).get("rest"))
	for kind in rest:
		var last: Variant = _dict(rest[kind]).get("last")
		if last != null and turn - int(last) <= within:
			out.append(String(kind))
	return out


## The towns that heard lately how the King kept his word (/world promises, bridge promises.js): a promise kept or
## broken within towns.json promise.seasons, at the town it was made for, or for a house's grain at the house's seat.
## {town id: "kept" | "broken"}, the latest promise's word winning.
static func _word_heard(world: Dictionary, turn: int) -> Dictionary:
	var within := int(preload("res://scripts/data.gd").value("towns", "promise.seasons", 2))
	var seat := {}
	for c in world.get("cities", []):
		if bool(c.get("capital", false)):
			seat[int(c.get("owner", -1))] = int(c["id"])
	var out := {}
	var when := {}
	for p in world.get("promises", []) if world.get("promises") is Array else []:
		var t: Variant = p.get("kept") if p.get("kept") != null else p.get("broken")
		if t == null or turn - int(t) >= within:
			continue
		var town := int(p.get("town")) if p.get("town") != null else int(seat.get(int(p.get("house", -1)), -1))
		if town < 0 or int(t) < int(when.get(town, -1)):
			continue
		when[town] = int(t)
		out[town] = "kept" if p.get("kept") != null else "broken"
	return out


## The towns raiders are at (the raids slice, bridge raids.js): a raid's goal town with any of its men within
## towns.json raid.near tiles of it. {town id: true}.
static func _raided(world: Dictionary) -> Dictionary:
	var near := float(preload("res://scripts/data.gd").value("towns", "raid.near", 3))
	var at := {}
	for u in world.get("units", []):
		at[int(u.get("id", -1))] = Vector2(float(u.get("x", 0)), float(u.get("y", 0)))
	var out := {}
	for r in world.get("raids", []) if world.get("raids") is Array else []:
		var goal := Vector2(float(r.get("x", 0)), float(r.get("y", 0)))
		for id in r.get("units", []):
			var p: Variant = at.get(int(id))
			if p != null and maxf(absf((p as Vector2).x - goal.x), absf((p as Vector2).y - goal.y)) <= near:
				out[int(r.get("goal", -1))] = true
				break
	return out


## A town's own facts as its scope keeps them, from one /world city: the one translation (the reducer above; and
## Works.states, for a town dressed from the city it is given).
static func town_facts(c: Dictionary) -> Dictionary:
	return {
		"tile": Vector2i(int(c.get("x", 0)), int(c.get("y", 0))),
		"owner": int(c.get("owner", -1)),
		"besieged": bool(c.get("besieged", false)),
		"siege": _dict(c.get("siege")),  # the King starving it out: {starve, hungry, since}, else {} (bridge view.js, campaigns.js starve)
		"mood": String(c.get("mood", "")),  # the bridge's one word: riot (Freeciv disorder), hunger, feast
		"state": String(c.get("state", "")),  # the bridge's one decision (view.js townStates, data/townstate.json order): sacked, riot, hunger, plague, siege, war, mourning, feast, dread, prosperous or calm; "" from an older bridge
		"states": c.get("states") if c.get("states") is Array else [],  # every state that holds, strongest first (the secondary flags)
		"granary_word": String(c.get("granaryWord", "")) if c.get("granaryWord") != null else "",  # empty, low, half, full (bridge view.js granaryWord, the one cut)
		"famine": bool(c.get("famine", false)),  # under the one word: a starving town in riot is hungry too
		"celebrating": bool(c.get("celebrating", false)),
		"at_war": bool(c.get("atWar", false)),
		"grief": bool(c.get("grief", false)),
		"plague": bool(c.get("plague", false)),  # sick, the seasons after plague struck (bridge view.js: Freeciv's plague turn, stories.json plagueSeasons)
		"closed": bool(c.get("closed", false)),  # its roads shut against the plague (bridge contagion.js): town_dress/shut_roads.gd
		"prosperity": bool(c.get("prosperity", false)),
		"grasping": bool(c.get("grasping", false)),
		"granary_low": bool(c.get("granaryLow", false)),  # under a quarter full (bridge view.js townStates)
		"garrison": int(_dict(c.get("garrison")).get("left", 0)),  # seasons a royal company still stands here (bridge garrison.js)
		"ruling": String(_dict(c.get("ruling")).get("kind", "")),  # the King's latest ruling here while it stands (bridge rulings.js)
		"rising": _dict(c.get("rising")),  # a house split in a rising: {side rebels|lord, house, rebel, claimant}, else {} (bridge risings.js)
		"damage": c.get("damage") if c.get("damage") is Dictionary else {},  # its walls' wear and burnt share (bridge damage.js): stone walls read it
		"burnt": float(_dict(c.get("damage")).get("burnt", 0.0)),  # the share of its houses burnt (bridge damage.js)
		"wedding": int(_dict(c.get("lives")).get("weddings", 0)) > 0,  # this season's weddings, births, burials (bridge households.js)
		"birth": int(_dict(c.get("lives")).get("births", 0)) > 0,
		"burial": int(_dict(c.get("lives")).get("burials", 0)) > 0,
		"market": _dict(c.get("market")),  # its prices against normal {food, goods} (1 normal, >1 dear, <1 cheap; bridge prices.js)
		"leaving": not (_dict(c.get("lives")).get("leaving", []) as Array).is_empty(),  # a household packing a cart this season (households.js)
	}


## Whether a town holds one of the bridge's states (sacked, riot, hunger, plague, siege, war, mourning, feast, dread,
## prosperous: view.js townStates, data/townstate.json; duplication audit M6), read off a /world city: its `states`,
## decided once on the bridge in its one order (joy dropped while a joyless state holds). The realm works out no
## precedence of its own; a bridge too old to send `state` has its flags read as they were (_OLD_FLAGS).
static func city_in(c: Dictionary, state: String) -> bool:
	if String(c.get("state", "")) != "" and c.get("states") is Array:
		return state in (c["states"] as Array)
	return _old_flag(state, String(c.get("mood", "")), func(k: String) -> bool: return bool(c.get(k, false)), "")


## The same off a town's scope (town_facts' names: state, states, mood, famine, ...).
static func town_in(bb: Blackboard, state: String) -> bool:
	if bb == null:
		return false
	if String(bb.get_var(&"state", "", false)) != "":
		return state in (bb.get_var(&"states", [], false) as Array)
	return _old_flag(state, String(bb.get_var(&"mood", "", false)), func(k: String) -> bool: return bool(bb.get_var(StringName(k), false, false)), "snake")


## An older bridge's flags for a state: /world names (atWar) or the scope's (at_war, case "snake").
static func _old_flag(state: String, mood: String, has: Callable, case: String) -> bool:
	match state:
		"riot":
			return mood == "riot" or bool(has.call("disorder"))
		"hunger":
			return mood == "hunger" or bool(has.call("famine"))
		"feast":
			return mood == "feast" or bool(has.call("celebrating"))
		"war":
			return bool(has.call("at_war" if case == "snake" else "atWar"))
		"siege":
			return bool(has.call("besieged"))
		"mourning":
			return bool(has.call("grief"))
		"prosperous":
			return bool(has.call("prosperity"))
		"plague":
			return bool(has.call("plague"))
	return false


## A /world player's stance toward another (bridge stance.js, the one stance: "war", "truce", "peace" or "allied"),
## read off its `stance` {other id: word} (view.js); an older bridge's Freeciv atWarWith reads as war or peace.
static func stance_of(p: Dictionary, other: int) -> String:
	var st: Variant = p.get("stance")
	if st is Dictionary and not (st as Dictionary).is_empty():
		return String((st as Dictionary).get(str(other), (st as Dictionary).get(other, "peace")))
	return "war" if (p.get("atWarWith", []) as Array).any(func(x): return int(x) == other) else "peace"


## The ids a /world player is at war with by the one stance (stance_of), in id order; a truce is never war.
static func foes_of(p: Dictionary) -> Array:
	var out: Array = []
	var st: Variant = p.get("stance")
	if st is Dictionary and not (st as Dictionary).is_empty():
		for k in st:
			if String(st[k]) == "war":
				out.append(int(k))
		out.sort()
		return out
	for x in p.get("atWarWith", []):
		out.append(int(x))
	return out


## The land slice: what the view draws on the land (terrain, ruins): who holds each tile, each house's standing
## (wars, truces, sworn), the scars, the seams and the schemes.
func _reduce_land(world: Dictionary) -> void:
	realm.set_var(&"owners", world.get("owners", []))
	realm.set_var(&"houses", world.get("players", []))
	realm.set_var(&"marks", world.get("marks", []))
	realm.set_var(&"gold", world.get("gold") if world.get("gold") is Array else [])  # gold seams [x, y, owner] (bridge snapshot.lua; Freeciv owns them): gold_mines.gd
	realm.set_var(&"spent_seams", world.get("spentSeams") if world.get("spentSeams") is Array else [])  # seams worked out [x, y, turn] (bridge mines.js): the old workings
	realm.set_var(&"intrigue", world.get("intrigue", []))  # the houses' schemes, seat to seat (bridge intrigue.js)
	realm.set_var(&"vassals", world.get("vassals") if world.get("vassals") is Array else [])  # the great houses' sworn vassals {town, house, lord, id, liege, owner} (bridge characters.js): political_overlay.gd draws their holdings
	realm.set_var(&"worked", world.get("worked", []))  # which town works each tile: one "-,297,..." row per map line (Freeciv's worked map; bridge savefile.js): land_use.gd
	realm.set_var(&"tilled", world.get("tilled", []))  # each tile's tilling: one ".if" string per map line, f farmland, i irrigated (bridge savefile.js): land_use.gd


## The hosts slice: the King's hosts and their orders, every house's hosts in the field, the live threat.
func _reduce_hosts(world: Dictionary) -> void:
	realm.set_var(&"threat", _dict(world.get("crown")).get("threat"))  # the director's live threat, or null (bridge director.js)
	realm.set_var(&"hosts", world.get("hosts") if world.get("hosts") is Array else [])  # the King's hosts and their orders (bridge hosts.js)
	realm.set_var(&"banners", world.get("banners") if world.get("banners") is Array else [])  # houses' men on the road to join the King (bridge hosts.js)
	realm.set_var(&"warhosts", world.get("warhosts") if world.get("warhosts") is Array else [])  # houses' war hosts on the road: a rebel lord's on the King's seat (bridge hosts.js)
	realm.set_var(&"raids", world.get("raids") if world.get("raids") is Array else [])  # raiders making for a royal work (bridge raids.js)
	realm.set_var(&"captains", world.get("captains") if world.get("captains") is Dictionary else {})  # each crown company's captain, unit id -> name (bridge captains.js)
	realm.set_var(&"sieges", world.get("sieges") if world.get("sieges") is Array else [])  # the great houses' sieges and how each now means to take its town (bridge siegecraft.js)
	realm.set_var(&"battles", world.get("battles") if world.get("battles") is Array else [])  # the King's battles' result cards, newest first (bridge battles.js)
	realm.set_var(&"armies", _armies(world))  # every house's hosts in the field (the map's banners, map_look.gd)


## The news slice: each scene is news once, and the bus carries it to whoever is near. It waits for the land:
## a scene that comes before the map stays news until there's ground to place it on.
func _reduce_news(world: Dictionary) -> void:
	if terrain == null or terrain.width == 0:
		return
	var players := _players(world)
	var crown_id := _crown_id(players)
	for s in world.get("scenes", []):
		var key := String(s.get("id", "%s:%d:%d:%d:%d" % [s.get("kind", ""), int(s.get("x", 0)), int(s.get("y", 0)), int(s.get("turn", 0)), int(s.get("city", -1))]))
		if _seen.has(key):
			continue
		_seen[key] = true
		var kind := String(s.get("kind", ""))
		var owner_p: Dictionary = players.get(int(s.get("owner", -1)), {})
		var house := String((owner_p.get("house", {}) as Dictionary).get("name", ""))
		if kind == "rider" and int(s.get("owner", -2)) == crown_id:
			kind = "king"  # the King's own rider: his banner passing
		# Through the realm's one event stream (happen.gd post): the bus as before, and a danger kind (siege, storm,
		# battle: happenings.json danger) raises Danger once per event. Its source is the event's: a town's siege or
		# storm is "<kind>:<city>", the key the siege camp's alarm renews (scene_kinds/siege.gd), so one entry each.
		var at: Vector3 = terrain.world_pos(float(s.get("x", 0)), float(s.get("y", 0)))
		var city := int(s.get("city", -1))
		var src := ("%s:%d" % [kind, city]) if city >= 0 else "news:%s" % key
		if store() == self:
			Happen.post(kind, at, house, float(s.get("strength", -1.0)), src)
		else:
			emit(kind, at, house, float(s.get("strength", -1.0)))  # a store not the realm's (a probe's): the bus only


## The realm slice, on a battle fought in sight (army_field.gd _alarm): where steel is out now, [{at, reach, until}]
## (until: WorldClock msec, towns.json raid.battle_hold seconds on), so the towns within its reach go indoors as
## for raiders (villagers.gd _raid_indoors). Old ones drop off as they pass.
func _reduce_steel_near(kind: String, pos: Vector3) -> void:
	if kind != "battle":
		return
	var now := WorldClock.msec()
	var keep: Array = (realm.get_var(&"steel_near", [], false) as Array).filter(func(b): return int(b["until"]) > now and (b["at"] as Vector3).distance_to(pos) > 0.5)
	keep.append({"at": pos, "reach": float(SceneKinds.of(kind)["reach"]), "until": now + int(Data.num("towns", "raid.battle_hold", 12.0) * 1000.0)})
	realm.set_var(&"steel_near", keep)


## The minds slice, on a stimulus: every mind within its reach perceives it.
func _reduce_minds_perceive(kind: String, pos: Vector3, house: String, strength: float) -> void:
	var row := SceneKinds.of(kind)
	var radius: float = row["reach"]
	var power: float = strength if strength >= 0.0 else float(row["power"])
	# War at the walls frightens the whole quarter, not only those within a stone's throw, and every one of them runs:
	# a battle, a siege, a storm or a sack reaches towns.json panic.war_reach times its own reach, and fire everyone
	# within its reach (Mac 2026-12-05: "why aren't people panicking and running away"; before, a battle beside
	# Kingsmere sent the square to look, and only those within half its reach ran).
	var war := kind in ["battle", "siege", "storm", "sack", "razed"]
	if war:
		radius *= Data.num("towns", "panic.war_reach", 2.0)
	var all_run := war or kind == "fire"
	stimulus.emit(kind, pos, radius, house, power)
	var told := 0
	for m in get_tree().get_nodes_in_group("minds"):
		var player := m as BTPlayer
		var who := player.get_parent() as Node3D
		if who == null or not who.is_inside_tree():
			continue
		var d := who.global_position.distance_to(pos)
		if d > radius:
			continue
		perceive(player.blackboard, kind, pos, house, power, minf(d / radius, 0.4) if all_run else d / radius)
		preload("res://scripts/anim_lod.gd").wake(player)  # reacts now, not on its next turn
		told += 1
	if OS.get_cmdline_user_args().has("--probe"):
		print("AWARE %s at %s r=%.1f: %d perceived" % [kind, pos, radius, told])


## The minds slice, on a join: the mind's blackboard reads its town's scope, and starts with its own state.
func _reduce_minds_join(player: BTPlayer, town_id: int, vars: Dictionary) -> void:
	player.blackboard.set_parent(town(town_id))
	player.add_to_group("minds")
	player.set_meta("town", town_id)
	_reduce_minds_assign(player, vars)


## The minds slice, on an assignment: the vars land on that one mind's blackboard.
static func _reduce_minds_assign(player: BTPlayer, vars: Dictionary) -> void:
	if not is_instance_valid(player):
		return
	for k in vars:
		player.blackboard.set_var(StringName(k), vars[k])
	preload("res://scripts/anim_lod.gd").wake(player)  # its new state is acted on now


## One person takes in news: what they've just seen (for React), and a memory
## of their last three things seen (the topic when they meet someone).
static func perceive(bb: Blackboard, kind: String, pos: Vector3, house: String, power: float, near: float) -> void:
	var seen := {"kind": kind, "at": pos, "house": house, "power": power, "near": near, "ms": Time.get_ticks_msec()}
	bb.set_var(&"seen", seen)
	bb.set_var(&"alert", true)
	var memory: Array = bb.get_var(&"memory", []) if bb.has_var(&"memory") else []
	memory = memory.filter(func(m): return m.get("kind") != kind)  # the same news once, the freshest
	memory.push_front(seen)
	bb.set_var(&"memory", memory.slice(0, 3))


## A house's favour as a word anyone would say, by the bridge's bands and the bridge's words (/world bands, bands.words:
## favour.js band and word, bridge/data/favour.json): Loyal, Sworn, Content, Cold, Angry. No mapping of its own: the
## bands and their words are the bridge's, so the realm says "Sworn" exactly where the bridge does.
static func mood_of(f: float) -> String:
	if bands.is_empty():
		return ""
	var b := "angry"
	for k in ["loyal", "sworn", "steady", "cooling"]:
		if bands.has(k) and f >= float(bands[k]):
			b = k
			break
	var words: Dictionary = bands.get("words", {}) if bands.get("words") is Dictionary else {}
	return String(words.get(b, {"loyal": "Loyal", "sworn": "Sworn", "steady": "Content", "cooling": "Cold", "angry": "Angry"}[b]))


## A /world player's word toward the crown: the bridge's own (players[].word, view.js), else its favour by mood_of.
static func word_of(p: Dictionary) -> String:
	if p.get("word") != null and String(p["word"]) != "":
		return String(p["word"])
	return mood_of(float(p["favour"])) if p.get("favour") != null else ""


static func _players(world: Dictionary) -> Dictionary:
	var players := {}
	for pl in world.get("players", []):
		players[int(pl["id"])] = pl
	return players


static func _crown_id(players: Dictionary) -> int:
	var crown_id := -1
	for pid in players:
		if (players[pid].get("house", {}) as Dictionary).get("crown", false):
			crown_id = pid
	return crown_id


## Every house's hosts in the field: its soldiers out of town, a company within two tiles of another as one host
## (as the bridge groups them for the realm's map, routes_realm.js). [{owner, x, y, companies, men, goal}], x and y
## the companies' middle, men their summed men (the bridge's per company), goal the tile Freeciv sends them to or null. Ships and the civilian kinds (world.civilian) aren't hosts; a garrison isn't in the field.
static func _armies(world: Dictionary) -> Array:
	var towns := {}
	for c in world.get("cities", []):
		towns[Vector2i(int(c.get("x", 0)), int(c.get("y", 0)))] = true
	var out: Array = []
	for u in world.get("units", []):
		var kind := String(u.get("type", ""))
		if kind in civilian or kind in ["Trireme", "Caravel", "Galleon", "Frigate", "Transport"]:
			continue
		var t := Vector2i(int(u.get("x", 0)), int(u.get("y", 0)))
		if towns.has(t):
			continue
		var owner := int(u.get("owner", -1))
		var men := int(u.get("men", 0))  # the company's men by its kind and health (bridge hosts.js menOf)
		var g0: Variant = u.get("goto")
		var goal: Variant = Vector2i(int(g0.get("x", t.x)), int(g0.get("y", t.y))) if g0 is Dictionary else null
		if goal == t:
			goal = null  # dug in where it stands
		var joined := false
		for g in out:
			if int(g["owner"]) == owner and maxf(absf(float(g["x"]) - t.x), absf(float(g["y"]) - t.y)) <= 2.0:
				var n := int(g["companies"])
				g["x"] = (float(g["x"]) * n + t.x) / (n + 1)
				g["y"] = (float(g["y"]) * n + t.y) / (n + 1)
				g["companies"] = n + 1
				g["men"] = int(g["men"]) + men
				if g["goal"] == null:
					g["goal"] = goal
				joined = true
				break
		if not joined:
			out.append({"owner": owner, "x": float(t.x), "y": float(t.y), "companies": 1, "men": men, "goal": goal})
	return out


## A value from /world that should be a record: an empty one when it's missing or null
## (outside a running reign the bridge sends nulls).
static func _dict(v) -> Dictionary:
	return v if v is Dictionary else {}
