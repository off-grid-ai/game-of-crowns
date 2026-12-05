extends Node3D
## Fire, v2 (docs/art/target/04-siege.jpg; the finesse catalogue's flames and ruins; Stronghold, Total War's
## sack, Manor Lords): a burning house has shaped flames licking off its roof and out of its front, embers, a
## dark sunlit smoke column leaning with the one wind, a scorch on the ground, and it chars as it burns, its roof
## falling in. Made of blocks: GDQuest's stylized fire shader (MIT) over Kenney's Particle Pack flame tongues,
## smoke and scorch sprites (CC0) on Godot's GPUParticles3D; the char is ruins.gd's charring as a shader.
##
## The one owner of the fire's look. Which houses stand burnt is the bridge's damage fact (/world cities[].damage:
## its burnt share, and the houses kindled, bridge/damage.js), read from the mirror (awareness.gd's town scope,
## "damage"), never a timer and never kept here. A sack or razing (scenes.gd) or a fire arrow sets houses alight;
## each house that catches is told to the bridge (kindled), so it stands burnt through a reload, and whole again
## as the realm rebuilds it. Knobs: data/fire.json. On with fire.json on.

const Danger := preload("res://scripts/danger.gd")  # who a house afire sends running (the bucket line takes the rest)
const Happen := preload("res://scripts/happen.gd")  # the realm's one event stream: a house catching is posted there
const Awareness := preload("res://scripts/awareness.gd")  # the view's one store: minds are written through its reducer (assign)
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
const Batch := preload("res://scripts/batch.gd")  # a town's batches own where each copy stands
const FLAME_SHADER := preload("res://scripts/stylized_fire.gdshader")
const CHAR_SHADER := preload("res://scripts/charred.gdshader")
const WeatherFx := preload("res://scripts/weather_fx.gd")
const DIR := "res://assets/fx/fire/"
const SMOKE_LAYER := 1 << 10  # smoke is lit by the sun, never by the fire's own light (it glowed orange)
static var FAR: float = preload("res://scripts/data.gd").num("fire", "far", 45.0)  # game units: beyond this a fire isn't drawn (fire.json far)

static var live: Node3D  # the one fire (main.gd adds it): scenes.gd's sacks and razings reach it here
static var _knobs = null
static var _cache := {}  # shared textures and materials, made once

var main: Node  # main.gd: its towns and its mirror (awareness)
var _burnt := {}  # "town:home" -> {shell, hidden: [[MultiMesh, index, transform]], box, root}
var _burning := {}  # "town:home" -> its fire node, while it burns (meta stage: catch, burn, collapse, smoulder)
var _spreads := {}  # town id -> {left: [homes still to catch], lit: [homes caught], root, pace, pick, timer}: a fire travelling
var _told := {}  # "town:home" -> true: a house that caught, told to the bridge, until the mirror has it (kindled)
var _lines := {}  # town id -> {key: the house it works at, folk: [their minds]}: the town's bucket line
var _tick := 0.0
## Only the towns whose fire may have changed are matched to the fact, and only while on screen (Mac 2026-12-04: work
## only on what changed, only within the view; the frame report had every town's houses sorted and shuffled each
## second). A town is due when its record changed (the store's record_changed: its burnt share, the houses kindled),
## it stood (raised, or built anew: towns.gd's town_stood), or a fire of its own went out or a spread ended; every
## town only on a new chronicle. A due town off the screen waits there till it's seen.
const ViewTier := preload("res://scripts/view_tier.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")  # next_frame
const SEEN_R := 6.0  # world units round a town's heart that count as the town being on screen
var _due := {}  # town id -> true
var _all := true
var _hooked: Node = null
var _g_was := Vector3.INF  # the wind's push the smoke was last given
var _shells_was := -1
var looked := 0  # towns matched to the fact so far (the probe counts them)
## Houses the fact names burnt, waiting to be charred: "town:home" -> [town id, its root, home]. Charred a few a frame
## under the one frame budget (ViewTier.spend_ok), once the sheets and the rubble are read (the opening's burnt towns
## all charred in one frame, 2026-12-04).
var _to_char := {}


static func knobs() -> Dictionary:
	if _knobs == null:
		_knobs = Data.read("fire")
	return _knobs


static func on() -> bool:
	return bool(knobs().get("on", false))


static func apply(m: Node) -> void:
	if not on():
		return
	var f := new()
	f.name = "Fire"
	f.main = m
	m.add_child(f)


func _ready() -> void:
	live = self
	warm()  # the sheets read (or made once) behind the loading card
	var rb: Dictionary = ((knobs().get("char", {}) as Dictionary).get("rubble", {}))
	if not rb.is_empty():
		preload("res://scripts/realistic.gd").ready(String(rb.get("model", "rubble_pile")))  # its read begun
	add_to_group(&"host_views")  # towns.gd tells this group each town that stands (town_stood)


## A town stood (raised, or built anew on a sack): its burnt houses are laid on it at the next look it's seen; the
## shells that went with its old root are let go.
func town_stood(root: Node3D) -> void:
	preload("res://scripts/perf_tools.gd").live("fire", self)  # the load inventory (perf_tools.gd, tools/load_builds_probe.gd)
	var id := int(root.get_meta("city", -1))
	if id < 0:
		return
	_due[id] = true
	var head := "%d:" % id
	for key in _burnt.keys():
		if String(key).begins_with(head) and not is_instance_valid(_burnt[key]["shell"]):
			_burnt.erase(key)


func _on_record(kind: String, id: int, _now: Dictionary, _was: Dictionary) -> void:
	if kind == "cities":
		_due[id] = true


## A house's fire out, or a town's spread over: the town is matched to the fact again.
func _town_of(key: String) -> int:
	return int(String(key).get_slice(":", 0))


func _exit_tree() -> void:
	if live == self:
		live = null


## A sack (or, razed, a razing) at `at`: the town's houses the damage fact marks burnt (if the fact hasn't
## come yet, fire.json's share of them) catch one after another, all within about `seconds` (the scene's
## length). False if there's no town there.
static func ignite(at: Vector3, seconds: float, razed: bool) -> bool:
	return live != null and live._ignite(at, seconds, razed)


## A fire arrow lands at `at`: the house nearest it (within reach) catches, unless it burns already, and stands
## burnt in the realm's damage fact (kindled) until the realm rebuilds it. False if no house was near.
static func kindle(at: Vector3, reach := 0.35) -> bool:
	return live != null and live._kindle(at, reach)


func _kindle(at: Vector3, reach: float) -> bool:
	for id in main.towns.towns:
		var root: Node3D = main.towns.towns[id].get("node")
		if root == null or not is_instance_valid(root):
			continue
		var homes: Array = root.get_meta("homes", [])
		var here := root.to_local(at)
		var best := -1
		var near := reach
		for i in homes.size():
			var p := _home_at(homes[i])
			var d := Vector2(p.x - here.x, p.z - here.z).length()
			if d < near:
				near = d
				best = i
		if best >= 0:
			var key := "%d:%d" % [id, best]
			if _burning.has(key) or _burnt.has(key):
				return false
			_alight(root, key, homes[best], int(id))
			return true
	return false


## Where a fire arrow loosed at a town aims: one of its houses within `spread` of `near` (world), picked by `rng`, so
## the arrows fall on roofs, not on the square (g15 siege: arrows at random points round the town's heart, a house
## within kindle's reach of few of them, and nothing burned). INF when no house stands there.
static func target(near: Vector3, spread: float, rng: RandomNumberGenerator) -> Vector3:
	if live == null or live.main == null or live.main.towns == null:
		return Vector3.INF
	var picks: Array[Vector3] = []
	for id in live.main.towns.towns:
		var root: Node3D = live.main.towns.towns[id].get("node")
		if root == null or not is_instance_valid(root):
			continue
		for h in root.get_meta("homes", []):
			var p := root.to_global(_home_at(h))
			if Vector2(p.x - near.x, p.z - near.z).length() < spread:
				picks.append(p)
	return picks[rng.randi() % picks.size()] if not picks.is_empty() else Vector3.INF


## The wall breached at `near` (world, just inside the gap): the `n` houses nearest it catch, as the stones and fire
## thrown over the wall find their roofs (04-siege: the houses behind the breach burning; g24: 50 s of fire arrows and
## not one caught, so the breach itself sets them alight). Each is told to the bridge (damage.kindled) as any house
## that catches is. Returns how many caught.
static func breach_fires(near: Vector3, n: int) -> int:
	return live._breach_fires(near, n) if live != null else 0


func _breach_fires(near: Vector3, n: int) -> int:
	if main == null or main.towns == null or n <= 0:
		return 0
	var best = null
	var far := INF
	for id in main.towns.towns:
		var root: Node3D = main.towns.towns[id].get("node")
		if root == null or not is_instance_valid(root) or (root.get_meta("homes", []) as Array).is_empty():
			continue
		var d := Vector2(root.global_position.x - near.x, root.global_position.z - near.z).length()
		if d < far:
			far = d
			best = id
	if best == null:
		return 0
	var root: Node3D = main.towns.towns[best]["node"]
	var homes: Array = root.get_meta("homes", [])
	var here := root.to_local(near)
	var order := range(homes.size())
	order.sort_custom(func(a, b): return Vector2(_home_at(homes[a]).x - here.x, _home_at(homes[a]).z - here.z).length() < Vector2(_home_at(homes[b]).x - here.x, _home_at(homes[b]).z - here.z).length())
	var lit := 0
	for h in order:
		if lit >= n:
			break
		var key := "%d:%d" % [int(best), int(h)]
		if _burning.has(key) or _burnt.has(key):
			continue
		if lit == 0:
			_alight(root, key, homes[h], int(best))
		else:
			_alight_paced(root, key, homes[h], int(best))  # the rest on later frames (scan.py rule 2, 2026-12-05)
		lit += 1
	return lit


## A yard fire's flames (towns.gd _hearth keeps its light and smoke): the same flames, small.
static func hearth(root: Node3D, pos: Vector3) -> void:
	var k: Dictionary = knobs().get("hearth", {})
	var sz: Array = k.get("size", [0.05, 0.08])
	var p := _flames(int(k.get("amount", 8)), float(k.get("life", 0.6)), sz, Vector2(0.15, 0.25), Vector3(0.02, 0.0, 0.02), _flame_material(true))
	p.visibility_range_end = 30.0
	p.position = pos + Vector3(0, 0.01, 0)
	root.add_child(p)


## A yard fire's light (towns.gd _hearth): warm, low and soft, held over the flames (fire.json hearth.light).
## It stood 0.12 over the ground at 0.5: the grass right under it lit to white and bloomed into a glowing
## orb beside the fire (batch 7 review #13, the bailey's campfire).
static func hearth_light(root: Node3D, pos: Vector3) -> void:
	var k: Dictionary = (knobs().get("hearth", {}) as Dictionary).get("light", {})
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.55, 0.25)
	light.light_energy = float(k.get("energy", 0.3))
	light.omni_range = float(k.get("range", 0.45))
	light.omni_attenuation = float(k.get("falloff", 1.6))
	light.light_specular = 0.0
	light.shadow_enabled = false
	light.position = pos + Vector3(0, float(k.get("height", 0.3)), 0)
	preload("res://scripts/fade.gd").light(light)  # dims out past fade.light_from, then culled (fade.gd)
	root.add_child(light)


func _ignite(at: Vector3, seconds: float, razed: bool) -> bool:
	var d := knobs()
	var best := -1
	var near := float(d.get("reach", 1.6))
	for id in main.towns.towns:
		var n: Node3D = main.towns.towns[id]["node"]
		if not is_instance_valid(n):
			continue
		var off: Vector3 = n.global_position - at
		if Vector2(off.x, off.z).length() < near:
			near = Vector2(off.x, off.z).length()
			best = id
	if best < 0:
		return false
	var root: Node3D = main.towns.towns[best]["node"]
	var homes: Array = root.get_meta("homes", [])
	if homes.is_empty():
		return false
	var share := maxf(_burnt_share(best), float(d.get("share_razed" if razed else "share_sack", 0.4)))
	# The houses that catch are the ones nearest what the King is looking at (a sack is a decision: its fire
	# must be seen); each that catches is told to the bridge, so those are the ones that stand burnt.
	var order := _nearest_first(root, homes)
	var left := []
	var least := int((d.get("spread", {}) as Dictionary).get("least", 4))  # a sack is seen to spread: a few houses at least
	for i in mini(homes.size(), maxi(mini(least, homes.size()), ceili(share * homes.size()))):
		if not _burning.has("%d:%d" % [best, order[i]]):
			left.append(order[i])
	if left.is_empty():
		return true
	# The raiders torch a few at once (fire.json spread.torched), never two neighbours; the rest catch one at a
	# time from the ones already burning (spread). A short scene (`seconds`) quickens the spread so every house
	# the fact names has caught before it ends.
	var sp: Dictionary = d.get("spread", {})
	var gap: Array = sp.get("gap_s", [3.0, 12.0])
	var mean := (float(gap[0]) + float(gap[1])) * 0.5
	var pace := clampf(seconds * 0.6 / maxf(1.0, (left.size() - 1) * mean), 0.25, 1.0) if seconds > 0.0 else 1.0
	var lit := []
	for h in left.duplicate():
		if lit.size() >= maxi(1, int(sp.get("torched", 3))):
			break
		var p := _home_at(homes[h])
		if lit.any(func(o): return _home_at(homes[o]).distance_to(p) < float(sp.get("torch_apart", 0.5))):
			continue
		lit.append(h)
		left.erase(h)
		# The first torch now, the others on the frames after (audit 2026-12-05, T9: three houses' flames, smoke and char
		# in one call, scenes.play.sack 176 ms).
		if lit.size() == 1:
			_alight(root, "%d:%d" % [best, h], homes[h], best)
		else:
			_alight_paced(root, "%d:%d" % [best, h], homes[h], best)
	_spreads[best] = {"left": left, "lit": lit, "root": root, "pace": pace}
	if not left.is_empty():
		_queue_next(best)
	return true


## A town's houses, the nearest first to where the camera looks (its rig's target, when it's on this town),
## else to the town's heart.
func _nearest_first(root: Node3D, homes: Array) -> Array:
	var eye := root.global_position
	var rig = main.get("rig")
	if rig != null and rig.get("target") is Vector3:
		var t: Vector3 = rig.target
		var reach := float(knobs().get("reach", 1.6)) * 4.0
		if Vector2(t.x - eye.x, t.z - eye.z).length() < reach:
			eye = t
	var here := root.to_local(eye)
	var idx := range(homes.size())
	idx.sort_custom(func(a, b): return Vector2(_home_at(homes[a]).x - here.x, _home_at(homes[a]).z - here.z).length() < Vector2(_home_at(homes[b]).x - here.x, _home_at(homes[b]).z - here.z).length())
	return idx


## A town's root as it stands now (towns.gd builds a town anew, for one when it's sacked), or null.
func _root_of(id: int) -> Node3D:
	if main == null or main.towns == null or not main.towns.towns.has(id):
		return null
	var n = main.towns.towns[id].get("node")
	return n if is_instance_valid(n) else null


# --- spread (Stronghold, Manor Lords: the fire travels house to house, and the player watches it go) ------

## The house that catches next in a town, and when: the one most exposed to those burning now (near them,
## downwind of them, and the more the readier its roof burns), after a gap that is shorter for a thatch roof
## and longer while a bucket line works.
func _queue_next(id: int) -> void:
	var s: Dictionary = _spreads[id]
	var root := _root_of(id)
	if root == null:
		_end_spread(id)
		return
	var homes: Array = root.get_meta("homes", [])
	# The town re-laid since the fire caught (grown, a layout redone): homes it no longer has drop out of the spread
	# (an index past its homes stopped the spread with a script error, Kingsmere 2026-11-17).
	s["left"] = (s["left"] as Array).filter(func(i): return int(i) < homes.size())
	if (s["left"] as Array).is_empty():
		_end_spread(id)
		return
	var sp: Dictionary = knobs().get("spread", {})
	var wind := _drift()
	var wd := Vector2(wind.x, wind.z)
	wd = wd.normalized() if wd.length() > 0.001 else Vector2.ZERO
	var bias := float(sp.get("wind_bias", 0.6))
	var pick := int(s["left"][0])
	var most := -1.0
	for i in s["left"]:
		var p := _home_at(homes[i])
		var exposed := 0.0
		for key in _burning:
			var b := int(String(key).get_slice(":", 1))
			if not String(key).begins_with("%d:" % id) or b >= homes.size():
				continue
			var q := _home_at(homes[b])
			var off := Vector2(p.x - q.x, p.z - q.z)
			var dd := maxf(off.length(), 0.05)
			exposed += (1.0 + bias * off.normalized().dot(wd)) / (dd * dd)
		exposed *= _burns(homes[i])
		if exposed > most:
			most = exposed
			pick = i
	var gap: Array = sp.get("gap_s", [3.0, 12.0])
	var wait := randf_range(float(gap[0]), float(gap[1])) / maxf(_burns(homes[pick]), 0.1) * float(s["pace"])
	wait = clampf(wait, float(gap[0]) * float(s["pace"]), float(gap[1]) * 2.0)
	if _lines.has(id):
		wait *= float((knobs().get("folk", {}) as Dictionary).get("slow", 1.6))
	# A wet town burns slower (the one wetness, weather_fx.gd; data/weather.json fire.slow).
	wait *= 1.0 + WeatherFx.wet * float(preload("res://scripts/data.gd").num("weather", "fire.slow", 1.2))
	s["pick"] = pick
	var t: Timer = s.get("timer")
	if t == null:
		t = Timer.new()
		t.one_shot = true
		t.timeout.connect(_catch_next.bind(id))
		add_child(t)
		s["timer"] = t
	t.start(wait)


## Its time come, the picked house catches, and the next is queued (fire.gd's timer per town, the engine's clock).
func _catch_next(id: int) -> void:
	var root := _follow(id)
	if root == null:
		return
	var s: Dictionary = _spreads[id]
	var homes: Array = root.get_meta("homes", [])
	var pick := int(s["pick"])
	(s["left"] as Array).erase(pick)
	if pick < homes.size() and not _burning.has("%d:%d" % [id, pick]):
		_alight(root, "%d:%d" % [id, pick], homes[pick], id)
		(s["lit"] as Array).append(pick)
	if not (s["left"] as Array).is_empty():
		_queue_next(id)


## A spreading fire follows its town as it stands now: towns.gd builds a sacked town anew, freeing the root the fire
## began on (batch 7: 178 errors and a fire that stopped at its first house). The fire goes on in the new one: the
## houses already caught are set alight again there, the rest still to come. The town's root, or null (the spread ends).
func _follow(id: int) -> Node3D:
	if not _spreads.has(id):
		return null
	var s: Dictionary = _spreads[id]
	var root := _root_of(id)
	if root == null:
		_end_spread(id)
		return null
	var homes: Array = root.get_meta("homes", [])
	if root != s.get("root"):
		s["root"] = root
		for h in s["lit"]:
			var key := "%d:%d" % [id, int(h)]
			if int(h) < homes.size() and not (_burning.has(key) and is_instance_valid(_burning[key])):  # its fire went with the old root
				_burning.erase(key)  # the old root's fire is gone: _alight_paced lights only what isn't burning
				_alight_paced(root, key, homes[int(h)], id)  # every caught house relit over frames, not in one (scan.py rule 2)
	return root


## Every spreading fire follows its town, and ends once every house caught has burnt out (kept till then, so a
## rebuild sets them alight again).
func _follow_spreads() -> void:
	for id in _spreads.keys():
		if _follow(id) == null:
			continue
		if (_spreads[id]["left"] as Array).is_empty() and not _burning.keys().any(func(k): return String(k).begins_with("%d:" % id)):
			_end_spread(id)


func _end_spread(id: int) -> void:
	_due[id] = true
	var t = _spreads[id].get("timer")
	if t != null and is_instance_valid(t):
		t.queue_free()
	_spreads.erase(id)


## Still waiting to catch in a spreading fire (the fact may already count it burnt: it isn't charred yet).
func _waiting(id: int, home: int) -> bool:
	return _spreads.has(id) and (_spreads[id]["left"] as Array).has(home)


## Where a house stands (its root's frame).
static func _home_at(h: Array) -> Vector3:
	return h[2] if h.size() >= 3 else h[0]


## How readily a house burns (fire.json spread.burns), by what its kit model's name says it is.
static func _burns(h: Array) -> float:
	var sp: Dictionary = knobs().get("spread", {})
	var burns: Dictionary = sp.get("burns", {})
	var kind := String(h[3]).to_lower() if h.size() >= 4 else ""
	var kinds: Dictionary = sp.get("kinds", {})
	for m in kinds:
		for word in kinds[m]:
			if kind.contains(String(word)):
				return float(burns.get(m, 0.7))
	return float(burns.get("timber", 0.7))


## How many of a town's houses are burning (not yet smouldering): each stands a full smoke column.
func _columns(id: int) -> int:
	var n := 0
	for key in _burning:
		var f: Variant = _burning[key]  # untyped: a fire put out meanwhile is a freed node (a typed read errors)
		if String(key).begins_with("%d:" % id) and is_instance_valid(f) and String((f as Node3D).get_meta("stage", "")) != "smoulder":
			n += 1
	return n


# --- the townsfolk answer a fire (Manor Lords: run from it, or run to the well) --------------------------

## A house catches: the townsfolk near it run (a hostile stimulus on the bus, scene_kinds "fire"), and if
## none is working yet, a bucket line forms from the well to its door.
func _alarm(id: int, root: Node3D, key: String, h: Array) -> void:
	var at := root.to_global(_home_at(h))
	Happen.post("fire", at)  # the one post: the news (the rest come to look, and to the bucket line) and Danger (the near run)
	if not _lines.has(id):
		_line(id, root, key, h)


## Up to folk.line of the townsfolk near a burning house (none who are fleeing, no children) stand in a
## line from the well to its door and pass pails (their minds' fire branch, npc_mind.villager_fire).
func _line(id: int, root: Node3D, key: String, h: Array) -> void:
	var fk: Dictionary = knobs().get("folk", {})
	var n := int(fk.get("line", 6))
	var vill = main.get("villagers")
	if n <= 0 or vill == null or not is_instance_valid(vill):
		return
	var crowd: Array = (vill.crowds as Dictionary).get(id, [])
	var door: Vector3 = root.to_global(Vector3(h[0]))
	var places: Dictionary = root.get_meta("places", {})
	var well: Vector3 = root.to_global(places["well"]) if places.has("well") else root.global_position
	var within := float(fk.get("pick_within", 4.0))
	var near := []
	for a in crowd:
		if not a.has("mind") or not is_instance_valid(a.get("node")) or not (a["node"] as Node3D).visible:
			continue
		if String(a.get("role", "")) == "child" or String(a.get("age", "")) == "child":
			continue
		var mind: BTPlayer = a["mind"]
		if mind.blackboard.get_var(&"danger", false, false) or mind.blackboard.get_var(&"firefight", false, false):
			continue
		var dd := (a["node"] as Node3D).global_position.distance_to(door)
		if dd < within and Danger.should_flee((a["node"] as Node3D).global_position).is_empty():  # not one Danger sends running
			near.append([dd, a])
	if near.is_empty():
		return
	near.sort_custom(func(x, y): return x[0] < y[0])
	var along := Vector3(well.x - door.x, 0, well.z - door.z)
	var from := door + along.normalized() * float(fk.get("clear", 0.3))
	var side := Vector3(-along.z, 0, along.x).normalized() * 0.04
	var folk := []
	for i in mini(n, near.size()):
		var a: Dictionary = near[i][1]
		# Into the bucket line through the store's one reducer for minds (awareness.gd assign).
		Awareness.assign(a["mind"], {"bucket_at": from.lerp(well, (i + 0.5) / float(n)) + side * (1.0 if i % 2 == 0 else -1.0), "fire_at": door, "firefight": true})
		folk.append(a["mind"])
	_lines[id] = {"key": key, "folk": folk}


## The house a line works at has fallen in: the line breaks up, and forms again at the next house still
## burning in the town, if there is one.
func _release(id: int, key: String) -> void:
	if not _lines.has(id) or String(_lines[id]["key"]) != key:
		return
	for m in _lines[id]["folk"]:
		if is_instance_valid(m):
			Awareness.assign(m, {"firefight": false})
	_lines.erase(id)
	for k in _burning:
		var f: Node3D = _burning[k]
		if String(k).begins_with("%d:" % id) and k != key and is_instance_valid(f) and String(f.get_meta("stage", "")) in ["catch", "burn"]:
			var root: Node3D = f.get_parent()
			var homes: Array = root.get_meta("homes", [])
			var home := int(String(k).get_slice(":", 1))
			if home < homes.size():
				_line(id, root, k, homes[home])
			return


## Which of a town's houses stand burnt (home number -> true): those the fact names (`named`, damage.kindled) and
## those just told it (`told`), then, in the town's fixed `order`, as many more as its burnt `share` counts past
## them. Nothing else: no session memory, so a reload shows the same ruins (tools/ground_truth_probe.gd).
static func burnt_homes(named: Array, told: Array, share: float, order: Array) -> Dictionary:
	var burnt := {}
	for h in named + told:
		if int(h) >= 0 and int(h) < order.size():
			burnt[int(h)] = true
	var n := roundi(share * order.size())
	for h in order:
		if burnt.size() >= n:
			break
		burnt[int(h)] = true
	return burnt


## A house's stable id (towns.gd home_id: where it stands in its town), "" for a record without one.
static func _id_of(h: Array) -> String:
	return String(h[5]) if h.size() > 5 else ""


## Which of a town's laid houses (`homes`, towns.gd's meta) the damage fact's ids name (damage.kindled): their places
## in this laying. An id no house has (a house a new layout moved) finds none.
static func named_homes(ids: Array, homes: Array) -> Array:
	var out := []
	for i in homes.size():
		if ids.has(_id_of(homes[i])):
			out.append(i)
	return out


## The houses the fact names burnt in a town (fire arrows, a sack's spread: damage.kindled: stable ids), as the mirror
## holds it.
func _kindled_of(id: int) -> Array:
	if main.awareness == null:
		return []
	var d = main.awareness.town(id).get_var(&"damage", {}, false)
	var k = d.get("kindled", []) if d is Dictionary else []
	return k if k is Array else []


## The town's burnt share, as the mirror holds it (the bridge's damage fact).
func _burnt_share(id: int) -> float:
	if main.awareness == null:
		return 0.0
	return float(main.awareness.town(id).get_var(&"burnt", 0.0, false))


## The houses the fact's burnt share means past those it names (kindled): the same every time, by the town's id and
## its houses' stable ids, however the houses were laid in order. Their places in this laying.
static func share_order(town: int, homes: Array) -> Array:
	var order := range(homes.size())
	order.sort_custom(func(a, b): return _id_of(homes[a]) < _id_of(homes[b]))
	var r := RandomNumberGenerator.new()
	r.seed = hash(town)
	for i in range(order.size() - 1, 0, -1):
		var j := r.randi_range(0, i)
		var t = order[i]
		order[i] = order[j]
		order[j] = t
	return order


## Once a second: each town's burnt houses follow the fact (charred while it says so, whole again once
## rebuilt), and the smoke and embers follow the wind.
func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("fire", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	_char_some()
	_tick -= delta
	if _tick > 0.0:
		return
	_tick = 1.0
	if main == null or main.towns == null:
		return
	for key in _burning.keys():
		if not is_instance_valid(_burning[key]):
			_burning.erase(key)  # its town was built anew mid-fire
			_due[_town_of(key)] = true
	_follow_spreads()
	var st: Node = main.get("awareness")
	if st != _hooked:
		_hooked = st
		_all = true
		if st:
			st.record_changed.connect(_on_record)
			st.cleared.connect(func(): _all = true)
	if _all:
		_all = false
		for id in main.towns.towns:
			_due[id] = true
	var growing: Dictionary = main.towns.get("_queue") if main.towns.get("_queue") is Dictionary else {}
	for id in _due.keys():
		if not main.towns.towns.has(id):
			_due.erase(id)  # fallen: its shells went with it
			continue
		var root: Node3D = main.towns.towns[id]["node"]
		if not is_instance_valid(root):
			continue  # being built: town_stood says when it stands
		if not ViewTier.on_screen(root.global_position, SEEN_R):
			continue  # off the screen: matched once it's seen
		if not growing.has(id):
			_due.erase(id)  # a town with new pieces to lay stays due: its houses may be laid anew
		_match(id, root)
	# Fewer flames and embers on the far fires (data fire.json lod: full to near, down to far_share by far):
	# many houses can burn at once. The smoke keeps whole: it's what's seen across the town.
	var lk: Dictionary = knobs().get("lod", {})
	var cam := get_viewport().get_camera_3d()
	for key in _burning:
		var f: Node3D = _burning[key]
		if not is_instance_valid(f) or cam == null:
			continue
		var dd := cam.global_position.distance_to(f.global_position)
		var lod := lerpf(1.0, float(lk.get("far_share", 0.3)), smoothstep(float(lk.get("near", 8.0)), float(lk.get("far", 30.0)), dd))
		for p in f.get_children():
			if p is GPUParticles3D and p.has_meta("want") and p.get_meta("kind", "") != "smoke":
				p.set_meta("lod", lod)
				_ratio(p, float(p.get_meta("want")))
	var g := _drift()
	# The fires burning now each look; the smouldering shells only when the wind moved or a shell came or went.
	var lit: Array = _burning.values()
	if g.distance_to(_g_was) > 0.01 or _burnt.size() != _shells_was:
		_g_was = g
		_shells_was = _burnt.size()
		lit += _burnt.values().map(func(b): return b["shell"])
	for f in lit:
		if is_instance_valid(f):
			for p in (f as Node3D).get_children():
				if p is GPUParticles3D and p.has_meta("drift"):
					((p as GPUParticles3D).process_material as ParticleProcessMaterial).gravity = g * float(p.get_meta("drift")) + Vector3(0, float(p.get_meta("lift", 0.0)), 0)


## One town's burnt houses matched to the fact: the houses the fact names (kindled, and those just told it), then, by
## the town's own order, as many more as its burnt share counts past them, charred; the rest stand whole (the realm
## rebuilt them).
func _match(id: int, root: Node3D) -> void:
	looked += 1
	var homes: Array = root.get_meta("homes", [])
	if homes.is_empty():
		return
	var named: Array = named_homes(_kindled_of(id), homes)
	var told: Array = []
	for key in _told.keys():
		if String(key).begins_with("%d:" % id):
			if named.has(int(String(key).get_slice(":", 1))):
				_told.erase(key)  # the mirror has it now
			else:
				told.append(int(String(key).get_slice(":", 1)))
	var share := _burnt_share(id)
	if named.is_empty() and told.is_empty() and share <= 0.0 and not _burnt_in(id):
		return  # nothing burnt here, nothing to mend: no order to make
	var burnt := burnt_homes(named, told, share, share_order(id, homes))
	for h in homes.size():
		var key := "%d:%d" % [id, h]
		if _waiting(id, h) or _burning.has(key):
			continue  # its turn to catch hasn't come, or it burns now: as it stands
		if _burnt.has(key) and not is_instance_valid(_burnt[key]["shell"]):
			_burnt.erase(key)  # its town was built anew: charred again below
		if burnt.has(h):
			if not _burnt.has(key):
				_to_char[key] = [id, root, h]  # charred while the fact says so, a few a frame (_char_some)
		else:
			_to_char.erase(key)
			if _burnt.has(key):
				_mend(key)


## The houses waiting to be charred, as many as this frame's budget allows (at least one), once the sheets and the
## rubble are read. A house whose town stood anew, or that caught or waits its turn in a spread meanwhile, is left.
func _char_some() -> void:
	if _to_char.is_empty() or not sheets_ready():
		return
	var rb: Dictionary = ((knobs().get("char", {}) as Dictionary).get("rubble", {}))
	if not rb.is_empty() and not preload("res://scripts/realistic.gd").ready(String(rb.get("model", "rubble_pile"))):
		return
	var walked := {}  # a root's instance id -> its kit batches by kind, walked once a frame
	for key in _to_char.keys():
		if not ViewTier.spend_ok(&"fire"):
			return
		var e: Array = _to_char[key]
		_to_char.erase(key)
		var id := int(e[0])
		var h := int(e[2])
		var root = e[1]
		if not is_instance_valid(root) or _root_of(id) != root or _burning.has(key) or _waiting(id, h):
			continue
		var homes: Array = (root as Node3D).get_meta("homes", [])
		if h >= homes.size():
			continue
		var rid := (root as Node3D).get_instance_id()
		if not walked.has(rid):
			walked[rid] = _batches(root)
		_char(root, key, homes[h], walked[rid])


## A town's kit batches by the kind they draw (towns.gd: a batch's meta kind), the house models a burnt house is found in.
static func _batches(root: Node3D) -> Dictionary:
	var out := {}
	for g in root.get_children():
		if g is MultiMeshInstance3D and g.has_meta("kind"):
			var k := String(g.get_meta("kind"))
			if not out.has(k):
				out[k] = []
			(out[k] as Array).append(g)
	return out


## Whether any house of a town stands charred.
func _burnt_in(id: int) -> bool:
	var head := "%d:" % id
	for key in _burnt:
		if String(key).begins_with(head):
			return true
	return false


## The wind's push on smoke and embers (world units/s² per unit of drift), from the one wind.
static func _drift() -> Vector3:
	var w: Vector4 = WeatherFx.wind
	return Vector3(w.x, 0, w.z) * (0.25 + 0.75 * w.w)


## A house set alight, in four stages, each a visible change (docs/research/world-and-siege-rules.md, fire
## rule 5; Age of Empires' stepped fire): catching (smoke first, small flames on the roof, the soot creeping
## over it), burning (full flames on the roof, up the walls and out of the front, embers, the tall column, the
## roof falling in), collapse (the roof drops, a burst of sparks, the flames fall back), smouldering (a thin grey
## wisp, the char's embers glowing out); then out, the charred shell left standing.
## A house lit on a later frame, on the one frame budget; never twice.
func _alight_paced(root: Node3D, key: String, h: Array, town: int) -> void:
	await PerfTools.next_frame(&"fire:torch")
	while not ViewTier.spend_ok(&"fire"):
		await PerfTools.next_frame(&"fire:torch")
	if is_instance_valid(root) and not _burning.has(key):
		_alight(root, key, h, town)


func _alight(root: Node3D, key: String, h: Array, town: int) -> void:
	var d := knobs()
	var b: Dictionary = _char(root, key, h)
	var box: AABB = b["box"]
	var face: Vector3 = h[1]
	var c := box.get_center()
	var top := box.end.y
	var fire := Node3D.new()
	fire.name = "Burning"
	fire.add_to_group(&"sounding", true)  # heard by sound_v2.gd (SOUNDING): no walk of the scene to find it
	root.add_child(fire)
	_burning[key] = fire
	# A ruin stays a ruin until the realm rebuilds it (batch 9: it stood whole again by 90 s): the bridge keeps it.
	if not _kindled_of(town).has(_id_of(h)) and not _told.has(key):
		_told[key] = true
		if main.bridge and main.bridge.has_method("kindled") and _id_of(h) != "":
			main.bridge.kindled(town, _id_of(h))
	if OS.get_cmdline_user_args().has("--probe"):
		print("FIRE lit %s (burning %d in town %d)" % [key, _columns(town), town])
	var thin := _columns(town) >= int(d.get("columns", 6))  # past the town's full columns: a thin one
	var fk: Dictionary = d.get("flames", {})
	var soft := String(fk.get("look", "soft")) == "soft"  # flipbook flames, a soft body and a hot core (else GDQuest's toon bands)
	var roof := _flames(int(fk.get("amount", 26)), float(fk.get("life", 0.9)), fk.get("size", [0.2, 0.34]), _v2(fk.get("rise", [0.08, 0.18])), Vector3(box.size.x * 0.3, box.size.y * 0.1, box.size.z * 0.3), _flame_material(false), float(fk.get("aspect", 1.6)), float(fk.get("lift", 0.35)), soft)
	roof.position = Vector3(c.x, top - box.size.y * 0.3, c.z)
	fire.add_child(roof)
	var fr: Dictionary = d.get("front", {})
	var front := _flames(int(fr.get("amount", 10)), float(fk.get("life", 0.9)) * 0.8, fr.get("size", [0.09, 0.15]), _v2(fk.get("rise", [0.08, 0.18])) * 0.7, Vector3(box.size.x * 0.25, 0.01, box.size.z * 0.25), _flame_material(false), float(fk.get("aspect", 1.6)), float(fk.get("lift", 0.35)) * 0.5, soft)
	var lateral := Vector3(box.size.x, 0, box.size.z).length() * 0.3
	front.position = Vector3(c.x, box.position.y + box.size.y * float(fr.get("height", 0.35)), c.z) + Vector3(face.x, 0, face.z).normalized() * lateral
	fire.add_child(front)
	# Up the walls: tongues from the walls' upper half all round, licking up into the roof (Stronghold's
	# and Manor Lords' burning houses: the walls burn, not only the roof).
	var wk: Dictionary = d.get("walls", {})
	if int(wk.get("amount", 0)) > 0:
		var walls := _flames(int(wk.get("amount", 18)), float(fk.get("life", 0.9)), wk.get("size", [0.14, 0.26]), _v2(fk.get("rise", [0.08, 0.18])), Vector3(box.size.x * 0.5, box.size.y * 0.2, box.size.z * 0.5), _flame_material(false), float(fk.get("aspect", 1.6)), float(fk.get("lift", 0.35)), soft)
		walls.position = Vector3(c.x, box.position.y + box.size.y * float(wk.get("height", 0.55)), c.z)
		fire.add_child(walls)
	var ek: Dictionary = d.get("embers", {})
	var embers := _embers(ek, Vector3(box.size.x * 0.3, 0.02, box.size.z * 0.3))
	embers.position = Vector3(c.x, top, c.z)
	fire.add_child(embers)
	var smoke := _smoke(d.get("smoke", {}))
	smoke.set_meta("kind", "smoke")
	smoke.position = Vector3(c.x, top + 0.05, c.z)
	fire.add_child(smoke)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.55, 0.25)
	light.light_energy = float(d.get("light_energy", 1.4))
	light.omni_range = float(d.get("light_range", 1.1))
	light.light_cull_mask = 0xFFFFF & ~SMOKE_LAYER
	preload("res://scripts/fade.gd").light(light)  # dims out past fade.light_from, then culled (fade.gd)
	light.position = Vector3(c.x, box.position.y + box.size.y * 0.5, c.z) + Vector3(face.x, 0, face.z).normalized() * lateral * 1.6
	fire.add_child(light)
	var st: Dictionary = d.get("stages", {})
	var r := RandomNumberGenerator.new()
	r.seed = hash(key + "stages")
	var catch_s := float(st.get("catch_s", 5.0))
	var span: Array = st.get("burn_s", [25.0, 50.0])
	var burn_s := r.randf_range(float(span[0]), float(span[1]))
	var collapse_s := float(st.get("collapse_s", 2.5))
	var smoulder_s := float(st.get("smoulder_s", 25.0))
	var column := 0.35 if thin else 1.0
	var energy := light.light_energy
	# The fire's light flickers on the walls and the ground round it (never steady), at the stage's strength.
	light.set_meta("e", energy)
	var flick := light.create_tween().set_loops()
	flick.tween_method(func(t: float):
		light.light_energy = float(light.get_meta("e", energy)) * (0.84 + 0.1 * sin(t * 21.0) + 0.06 * sin(t * 47.0 + 1.3)), 0.0, TAU, 2.9)
	var flames := fire.get_children().filter(func(n): return n is GPUParticles3D and n != embers and n != smoke)
	var shell: Array = (b["shell"] as Node).get_children().filter(func(n): return n is GeometryInstance3D)
	var roof_in := func(v: float):  # 0 whole .. 1 fallen in as far as it will
		for mi in shell:
			if is_instance_valid(mi):
				mi.set_instance_shader_parameter("cut", lerpf(1.0, float(mi.get_meta("cut", 1.0)), v))
	var shade := func(param: String, v: float):
		for mi in shell:
			if is_instance_valid(mi):
				mi.set_instance_shader_parameter(param, v)
	# Catching: smoke first, a few small flames on the roof, the house not yet black.
	fire.set_meta("stage", "catch")
	for p in flames:
		_ratio(p, float(st.get("catch_flames", 0.25)) if p == roof else 0.0)
	_ratio(embers, 0.2)
	_ratio(smoke, column * 0.7)
	light.set_meta("e", energy * 0.3)
	roof_in.call(0.0)
	shade.call("sooted", 0.0)
	shade.call("glow", 0.0)
	_alarm(town, root, key, h)
	var tw := fire.create_tween()
	tw.tween_method(func(v: float): shade.call("sooted", v * 0.4), 0.0, 1.0, catch_s)
	# Burning: everything at full, the soot over it all, the roof sagging in.
	tw.tween_callback(func():
		fire.set_meta("stage", "burn")
		for p in flames:
			_ratio_live(p, 1.0)
		_ratio_live(embers, 1.0)
		_ratio_live(smoke, column)
		if is_instance_valid(light):
			light.set_meta("e", energy)
		shade.call("glow", 1.0))
	tw.tween_method(func(v: float):
		shade.call("sooted", lerpf(0.4, 1.0, v))
		roof_in.call(v * 0.4), 0.0, 1.0, burn_s)
	# Collapse: the roof drops, sparks burst up, the flames fall back.
	tw.tween_callback(func():
		fire.set_meta("stage", "collapse")
		var burst := _embers(d.get("burst", {}), Vector3(box.size.x * 0.35, 0.02, box.size.z * 0.35))
		burst.one_shot = true
		burst.explosiveness = 0.9
		burst.position = Vector3(c.x, top - box.size.y * 0.2, c.z)
		fire.add_child(burst)
		burst.emitting = true
		for p in flames:
			_ratio_live(p, float(st.get("collapse_flames", 0.35)))
		if is_instance_valid(light):
			light.set_meta("e", energy * 0.5)
		_release(town, key))
	tw.tween_method(func(v: float): roof_in.call(lerpf(0.4, 1.0, v)), 0.0, 1.0, collapse_s)
	# Smouldering: the flames out, a thin grey wisp, the char's embers glowing out.
	tw.tween_callback(func():
		fire.set_meta("stage", "smoulder")
		for p in flames:
			if is_instance_valid(p):
				(p as GPUParticles3D).emitting = false
		if is_instance_valid(embers):
			embers.emitting = false
		if is_instance_valid(light):
			light.queue_free()
		_ratio_live(smoke, float(st.get("smoulder_smoke", 0.3)))
		if not is_instance_valid(smoke):
			return
		var pm := smoke.process_material as ParticleProcessMaterial
		pm.scale_min *= 0.5
		pm.scale_max *= 0.5
		var tint := float(st.get("smoulder_tint", 2.2))
		pm.color = Color(tint, tint, tint * 0.97))
	tw.tween_method(func(v: float): shade.call("glow", v), 1.0, 0.0, smoulder_s)
	# Out: the smoke thins away; the shell stays while the realm's fact says so.
	tw.tween_callback(func():
		if is_instance_valid(smoke):
			smoke.emitting = false)
	tw.tween_interval(smoke.lifetime)
	tw.tween_callback(func():
		_burning.erase(key)
		_due[_town_of(key)] = true
		fire.queue_free())


## A house charred: its kit batches' copy of it hidden, a charred shell of the same meshes in its place
## (part of the roof gone), a scorch under it. Kept in _burnt until mended.
func _char(root: Node3D, key: String, h: Array, batches := {}) -> Dictionary:
	_to_char.erase(key)  # charred now (a house that caught): not again from the queue
	if _burnt.has(key) and is_instance_valid(_burnt[key]["shell"]):
		return _burnt[key]
	_burnt.erase(key)  # its shell went with a town built anew: charred again on this one
	var d := knobs()
	var shell := Node3D.new()
	shell.name = "Burnt"
	root.add_child(shell)
	var r := RandomNumberGenerator.new()
	r.seed = hash(key)
	# How far its roof falls in; one burnt house in three loses its roof outright (fire rule 6).
	var ck: Dictionary = d.get("char", {})
	var collapse: Array = ck.get("roofless" if r.randf() < float(ck.get("roofless_share", 0.0)) else "collapse", [0.45, 0.7])
	var cut := r.randf_range(float(collapse[0]), float(collapse[1]))
	var hidden := []
	var box := AABB()
	if h.size() >= 5:
		if batches.is_empty():
			batches = _batches(root)
		for g in batches.get(String(h[3]), []):
			if g.has_meta("cell") and g.get_meta("cell") != preload("res://scripts/towns.gd").cell_of(Vector3(h[2])):
				continue  # another cell's batch of the kind (towns.gd _flush): its copy at that place is another house
			var mm: MultiMesh = (g as MultiMeshInstance3D).multimesh
			var idx := int(h[4])
			var at: Array = g.get("xfs") if g.get_script() == Batch else []
			if mm == null or mm.mesh == null or idx >= at.size():
				continue
			var t: Transform3D = at[idx]  # the batch's own list, never the renderer's copy (batch.gd)
			hidden.append([mm, idx, t])
			mm.set_instance_transform(idx, Transform3D(Basis.from_scale(Vector3.ONE * 0.0001), t.origin))
			var mi := MeshInstance3D.new()
			mi.mesh = mm.mesh
			mi.transform = (g as Node3D).transform * t
			for s in mm.mesh.get_surface_count():
				mi.set_surface_override_material(s, _char_material(mm.mesh.surface_get_material(s)))
			var ab := mm.mesh.get_aabb()
			mi.set_instance_shader_parameter("lo", ab.position.y)
			mi.set_instance_shader_parameter("hi", ab.end.y)
			mi.set_instance_shader_parameter("cut", cut)
			mi.set_meta("cut", cut)
			mi.visibility_range_begin = (g as GeometryInstance3D).visibility_range_begin  # a low batch's shell past NEAR, the whole one's up close (towns.gd _hlod)
			mi.visibility_range_begin_margin = (g as GeometryInstance3D).visibility_range_begin_margin
			mi.visibility_range_end = (g as GeometryInstance3D).visibility_range_end
			mi.visibility_range_end_margin = (g as GeometryInstance3D).visibility_range_end_margin
			mi.visibility_range_fade_mode = (g as GeometryInstance3D).visibility_range_fade_mode
			shell.add_child(mi)
			var wb: AABB = mi.transform * ab
			box = wb if box.size == Vector3.ZERO else box.merge(wb)
	if box.size == Vector3.ZERO:  # a house we can't find in the batches: burn where it stands
		var face: Vector3 = h[1]
		var at: Vector3 = (h[2] if h.size() >= 3 else Vector3(h[0]) - face * 0.15)
		box = AABB(at - Vector3(0.12, 0.0, 0.12), Vector3(0.24, 0.3, 0.24))
	var scorch := Decal.new()
	var scorch_ref: WeakRef = weakref(scorch)  # held weakly: textured at once once the sheets are here (sheets_ready)
	_sheet("scorch", func(t):
		var sc: Decal = scorch_ref.get_ref()
		if sc != null:
			sc.texture_albedo = t)
	var sz := float(d.get("scorch_size", 1.7)) * maxf(box.size.x, box.size.z)
	scorch.size = Vector3(sz, 0.3, sz)
	scorch.rotation.y = r.randf() * TAU
	scorch.position = Vector3(box.get_center().x, box.position.y, box.get_center().z)
	scorch.distance_fade_enabled = true  # a Decal has no visibility range; it fades by distance instead
	scorch.distance_fade_begin = FAR * 0.8
	scorch.distance_fade_length = FAR * 0.2
	shell.add_child(scorch)
	# The rubble of a burnt house (04-siege: fallen stone and timber round the stormed town's shells; fire.json
	# char.rubble): a heap of its fallen stone beside a share of the shells, sized to the house, blackened by the fire.
	var rb: Dictionary = ck.get("rubble", {})
	if not rb.is_empty() and r.randf() < float(rb.get("share", 0.0)):
		const Real := preload("res://scripts/realistic.gd")
		var model := String(rb.get("model", "rubble_pile"))
		var heap: Node3D = Real.make(model)
		if heap:
			var fp: Vector2 = Real.footprint(model)
			var k := float(rb.get("size", 0.7)) * maxf(box.size.x, box.size.z) / maxf(maxf(fp.x, fp.y), 0.001)
			var side := 1.0 if r.randf() < 0.5 else -1.0
			heap.scale = Vector3(k, k * float(rb.get("flat", 0.6)), k)
			heap.rotation.y = r.randf() * TAU
			heap.position = Vector3(box.get_center().x + r.randf_range(-0.3, 0.3) * box.size.x, box.position.y - float(rb.get("sink", 0.02)), box.get_center().z + side * 0.5 * box.size.z)
			_soot(heap, Data.colour(rb.get("tint"), Color(0.45, 0.42, 0.4)))
			shell.add_child(heap)
	# A sacked town smoulders after its flames are out (04-siege: the stormed town reads by its smoke; fire.json
	# char.smoulder): most shells give a thin dark wisp from the fallen roof, for a while, then go cold.
	var sm: Dictionary = ck.get("smoulder", {})
	if not sm.is_empty() and r.randf() < float(sm.get("share", 0.0)):
		var sk: Dictionary = (d.get("smoke", {}) as Dictionary).duplicate()
		sk.merge(sm, true)
		var wisp := _smoke(sk)
		wisp.position = Vector3(box.get_center().x, box.position.y + box.size.y * cut, box.get_center().z)
		shell.add_child(wisp)
		var wisp_ref: WeakRef = weakref(wisp)  # held weakly: a town rebuilt frees it before the timer's out
		get_tree().create_timer(float(sm.get("seconds", 240.0)) * r.randf_range(0.6, 1.0), false).timeout.connect(func():
			var w: GPUParticles3D = wisp_ref.get_ref()
			if w != null:
				w.emitting = false)
	_burnt[key] = {"shell": shell, "hidden": hidden, "box": box}
	return _burnt[key]


## A model blackened by the fire (a burnt house's rubble): each of its materials once, its colour multiplied by `tint`.
## A burnt piece's sooty copy of each material, by the material, on the one cache (cache.gd): let go when no piece wears
## it and nobody has asked for 120 s (the source material and its textures go with it).
static var _sooty: RefCounted = preload("res://scripts/cache.gd").make("sooty looks", 120.0)
static func _soot(n: Node, tint: Color) -> void:
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		for s in (m.mesh.get_surface_count() if m.mesh else 0):
			var src := m.get_active_material(s) as BaseMaterial3D
			if src == null:
				continue
			var c0: Variant = _sooty.get_or(src)
			if c0 == null:
				var c: BaseMaterial3D = src.duplicate()
				c.albedo_color = src.albedo_color * tint
				_sooty.put(src, c)
				c0 = c
			m.set_surface_override_material(s, c0)


## A burnt house rebuilt (the fact says so): the shell gone, the house back in its batch.
func _mend(key: String) -> void:
	var b: Dictionary = _burnt[key]
	for e in b["hidden"]:
		(e[0] as MultiMesh).set_instance_transform(int(e[1]), e[2])
	if is_instance_valid(b["shell"]):
		b["shell"].queue_free()
	_burnt.erase(key)


static func _v2(a: Array) -> Vector2:
	return Vector2(float(a[0]), float(a[1]))


## Flames: tall billboards of the flame shader, born small, swelling, then eaten away from the edges as
## they rise (alpha erosion), each a random frame of the tongues.
static func _flames(amount: int, life: float, size: Array, rise: Vector2, box: Vector3, mat: Material, aspect := 1.6, lift := 0.35, soft := false) -> GPUParticles3D:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = box
	pm.direction = Vector3.UP
	pm.spread = 6.0
	pm.initial_velocity_min = rise.x
	pm.initial_velocity_max = rise.y
	pm.gravity = Vector3(0, lift, 0)
	pm.scale_min = float(size[0])
	pm.scale_max = float(size[1])
	var curve := Curve.new()
	curve.add_point(Vector2(0, 0.45))
	curve.add_point(Vector2(0.3, 1.0))
	curve.add_point(Vector2(1, 0.7))
	var ct := CurveTexture.new()
	ct.curve = curve
	pm.scale_curve = ct
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.2, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 0.8), Color(1, 1, 1, 1.0), Color(1, 1, 1, 0.3)])
	var gt := GradientTexture1D.new()
	gt.gradient = g
	pm.color_ramp = gt
	pm.anim_offset_min = 0.0
	pm.anim_offset_max = 1.0
	if soft:
		# Each flame plays through the tongues as it rises (a flipbook), white-yellow at its foot, orange, then
		# deep red as it thins away; HDR, so the hot part glows under the grade.
		pm.anim_offset_max = 0.3
		pm.anim_speed_min = 1.0
		pm.anim_speed_max = 1.0
		pm.color_ramp = _ramp(knobs().get("soft", {}).get("body", []), [[1.0, 0.8, 0.4, 0.0], [1.6, 0.85, 0.3, 0.9], [1.3, 0.42, 0.08, 0.75], [0.5, 0.1, 0.03, 0.0]])
		mat = _soft_material(false, aspect)
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.randomness = 0.5
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(1.0, aspect)
	q.center_offset = Vector3(0, aspect * 0.35, 0)  # the flame's foot at its particle: it rises from the roof
	q.material = mat
	p.draw_pass_1 = q
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.visibility_aabb = AABB(-box - Vector3(0.6, 0.2, 0.6), box * 2.0 + Vector3(1.2, 1.6, 1.2))
	p.visibility_range_end = FAR
	if soft:
		# The hot core: smaller, brighter, added on (light adds to light), inside the body.
		var core := GPUParticles3D.new()
		var cm: ParticleProcessMaterial = pm.duplicate()
		var ck: Dictionary = knobs().get("soft", {})
		cm.scale_min = pm.scale_min * float(ck.get("core_size", 0.55))
		cm.scale_max = pm.scale_max * float(ck.get("core_size", 0.55))
		cm.color_ramp = _ramp(ck.get("core", []), [[1.0, 0.9, 0.6, 0.0], [1.5, 1.15, 0.6, 0.8], [1.2, 0.55, 0.15, 0.4], [0.6, 0.15, 0.02, 0.0]])
		core.amount = maxi(1, int(amount * float(ck.get("core_share", 0.6))))
		core.lifetime = life * 0.8
		core.randomness = 0.5
		core.process_material = cm
		var cq := QuadMesh.new()
		cq.size = Vector2(1.0, aspect)
		cq.center_offset = Vector3(0, aspect * 0.35, 0)
		cq.material = _soft_material(true, aspect)
		core.draw_pass_1 = cq
		core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		core.visibility_aabb = p.visibility_aabb
		core.visibility_range_end = FAR
		core.name = "Core"
		p.add_child(core)
	return p


## A colour ramp from rows of [r, g, b, a] spread evenly over a particle's life (data, else `fallback`).
static func _ramp(rows: Array, fallback: Array) -> GradientTexture1D:
	var use: Array = rows if rows.size() >= 2 else fallback
	var g := Gradient.new()
	var offs := PackedFloat32Array()
	var cols := PackedColorArray()
	for i in use.size():
		var c: Array = use[i]
		offs.append(i / float(use.size() - 1))
		cols.append(Color(float(c[0]), float(c[1]), float(c[2]), float(c[3])))
	g.offsets = offs
	g.colors = cols
	var t := GradientTexture1D.new()
	t.gradient = g
	t.use_hdr = true
	return t


## The soft flames' material: Kenney's six flame tongues as one flipbook, soft-edged where they meet a wall or
## a roof (proximity fade), unshaded (they give light, they don't take it); the core added on.
static func _soft_material(core: bool, _aspect: float) -> StandardMaterial3D:
	var key := "soft_core" if core else "soft_body"
	if _cache.has(key):
		return _cache[key]
	var m := StandardMaterial3D.new()
	_sheet("soft", func(t): m.albedo_texture = t)  # kept, read off the main thread (warm)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if core else BaseMaterial3D.BLEND_MODE_MIX
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.particles_anim_h_frames = 6
	m.particles_anim_v_frames = 1
	m.particles_anim_loop = false
	m.proximity_fade_enabled = true
	m.proximity_fade_distance = float((knobs().get("soft", {}) as Dictionary).get("soft_edge", 0.08))
	m.disable_receive_shadows = true
	# Thin at the lens as the smoke is (particles.gd near_fade): the camera looks down, the flames rise toward it, and
	# a roof's flames under a close camera filled the view with cream blobs (Mac's siege shots, 2026-12-05).
	preload("res://scripts/particles.gd").near_fade(m)
	_cache[key] = m
	return m


## _ratio for a tween's later step: the emitter may be freed by then (a pooled flame taken back, the house mended);
## typed, a freed one was a SCRIPT ERROR at the call (gate r4: fire.gd:876 and :894).
static func _ratio_live(p: Variant, v: float) -> void:
	if is_instance_valid(p):
		_ratio(p as GPUParticles3D, v)


## A burning house's emitter at `v` of its stage's strength, times its distance's share (the LOD), and its core.
static func _ratio(p: GPUParticles3D, v: float) -> void:
	p.set_meta("want", v)
	p.amount_ratio = v * float(p.get_meta("lod", 1.0))
	for c in p.get_children():
		if c is GPUParticles3D:
			(c as GPUParticles3D).amount_ratio = p.amount_ratio


static func _embers(k: Dictionary, box: Vector3) -> GPUParticles3D:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = box
	pm.direction = Vector3.UP
	pm.spread = 25.0
	var rise: Array = k.get("rise", [0.25, 0.5])
	pm.initial_velocity_min = float(rise[0])
	pm.initial_velocity_max = float(rise[1])
	pm.turbulence_enabled = true
	pm.turbulence_noise_strength = 0.4
	pm.turbulence_noise_scale = 1.5
	pm.gravity = _drift() * 0.5
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(1.0, 0.85, 0.4, 1.0), Color(1.0, 0.3, 0.05, 0.0)])
	var gt := GradientTexture1D.new()
	gt.gradient = g
	pm.color_ramp = gt
	var p := GPUParticles3D.new()
	p.amount = int(k.get("amount", 14))
	p.lifetime = float(k.get("life", 2.2))
	p.process_material = pm
	p.set_meta("drift", 0.5)
	var q := QuadMesh.new()
	var s := float(k.get("size", 0.014))
	q.size = Vector2(s, s)
	var m := StandardMaterial3D.new()
	m.albedo_texture = load("res://scripts/towns.gd").soft_dot()  # load, not preload: towns.gd preloads this file
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	q.material = m
	p.draw_pass_1 = q
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.visibility_aabb = AABB(Vector3(-2, -0.5, -2), Vector3(4, 4, 4))
	p.visibility_range_end = FAR
	return p


## The smoke column: Kenney's billowing smoke sprites, dark and lit by the sun (not by the fire), swelling
## as they rise and drifting downwind.
static func _smoke(k: Dictionary) -> GPUParticles3D:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.05
	pm.direction = Vector3.UP
	pm.spread = 10.0
	var rise: Array = k.get("rise", [0.12, 0.22])
	pm.initial_velocity_min = float(rise[0])
	pm.initial_velocity_max = float(rise[1])
	var drift := float(k.get("drift", 0.18))
	pm.gravity = _drift() * drift
	pm.damping_min = 0.02
	pm.damping_max = 0.05
	var sz: Array = k.get("size", [0.35, 0.8])
	pm.scale_min = float(sz[0])
	pm.scale_max = float(sz[1])
	var curve := Curve.new()
	curve.add_point(Vector2(0, 1.0 / float(k.get("grow", 3.0))))
	curve.add_point(Vector2(1, 1.0))
	var ct := CurveTexture.new()
	ct.curve = curve
	pm.scale_curve = ct
	pm.angle_min = -180.0
	pm.angle_max = 180.0
	pm.angular_velocity_min = -8.0
	pm.angular_velocity_max = 8.0
	var c: Array = k.get("colour", [0.12, 0.11, 0.1, 0.85])
	var col := Color(float(c[0]), float(c[1]), float(c[2]), float(c[3]))
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.12, 0.6, 1.0])
	g.colors = PackedColorArray([Color(col, 0.0), col, Color(col.lightened(0.25), col.a * 0.7), Color(col.lightened(0.4), 0.0)])
	var gt := GradientTexture1D.new()
	gt.gradient = g
	pm.color_ramp = gt
	pm.anim_offset_min = 0.0
	pm.anim_offset_max = 1.0
	var p := GPUParticles3D.new()
	p.amount = int(k.get("amount", 26))
	p.lifetime = float(k.get("life", 7.0))
	p.preprocess = 2.0
	p.process_material = pm
	p.set_meta("drift", drift)
	p.layers = SMOKE_LAYER
	p.draw_order = GPUParticles3D.DRAW_ORDER_VIEW_DEPTH
	var q := QuadMesh.new()
	q.size = Vector2(1, 1)
	q.material = _smoke_material()
	p.draw_pass_1 = q
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# A column three houses tall and more, seen from as far as the town is (fire rule 1: the far read).
	p.visibility_aabb = AABB(Vector3(-6, -0.5, -6), Vector3(12, 10, 12))
	p.visibility_range_end = float(k.get("far", FAR + 20.0))
	return p


static func _smoke_material() -> StandardMaterial3D:
	if _cache.has("smoke"):
		return _cache["smoke"]
	var m := StandardMaterial3D.new()
	_sheet("smoke", func(t): m.albedo_texture = t)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.particles_anim_h_frames = 4
	m.particles_anim_v_frames = 1
	m.particles_anim_loop = false
	m.roughness = 1.0
	m.proximity_fade_enabled = true
	m.proximity_fade_distance = 0.15
	preload("res://scripts/particles.gd").near_fade(m)  # thin at the lens, never filling the view
	_cache["smoke"] = m
	return m


## The flame material: hearth (small flames, finer noise) or house.
static func _flame_material(small: bool) -> ShaderMaterial:
	var key := "flame_small" if small else "flame"
	if _cache.has(key):
		return _cache[key]
	var d := knobs()
	var fk: Dictionary = d.get("flames", {})
	var ck: Dictionary = d.get("colours", {})
	var m := ShaderMaterial.new()
	m.shader = FLAME_SHADER
	_sheet("mask", func(t): m.set_shader_parameter("texture_mask", t))
	m.set_shader_parameter("noise_texture", _noise())
	m.set_shader_parameter("frames", 4)
	m.set_shader_parameter("texture_scale", float(fk.get("noise_scale", 7.0)) * (3.0 if small else 1.0))
	m.set_shader_parameter("lean", float(fk.get("lean", 0.7)))
	for band in ["core", "body", "edge"]:
		var a: Array = ck.get(band, [1, 1, 1])
		m.set_shader_parameter(band, Color(float(a[0]), float(a[1]), float(a[2])))
	m.set_shader_parameter("brightness", float(ck.get("brightness", 1.25)))
	_cache[key] = m
	return m


## The charred copy of a house material (its texture and colour kept under the soot).
## A house material's charred copy, by the material, on the one cache (cache.gd): let go when no burning house wears it
## and nobody has asked for 120 s (house materials come and go with towns: held here for good, they kept their textures).
static var _charred: RefCounted = preload("res://scripts/cache.gd").make("charred looks", 120.0)
static func _char_material(src: Material) -> ShaderMaterial:
	var had: Variant = _charred.get_or(src)
	if had != null:
		return had
	var m := ShaderMaterial.new()
	m.shader = CHAR_SHADER
	m.set_shader_parameter("noise_texture", _noise())
	m.set_shader_parameter("ember_power", float((knobs().get("char", {}) as Dictionary).get("ember", 1.4)))
	var tex: Texture2D = null
	var col := Color.WHITE
	if src is BaseMaterial3D:
		tex = (src as BaseMaterial3D).albedo_texture
		col = (src as BaseMaterial3D).albedo_color
	elif src is ShaderMaterial:  # a kit material already in its holder's colours (team_colour.gd)
		var t = (src as ShaderMaterial).get_shader_parameter("albedo_tex")
		tex = t if t is Texture2D else null
		var a = (src as ShaderMaterial).get_shader_parameter("albedo")
		col = a if a is Color else Color.WHITE
	m.set_shader_parameter("albedo_tex", tex)
	m.set_shader_parameter("has_albedo_tex", tex != null)
	m.set_shader_parameter("albedo", col)
	_charred.put(src, m)
	return m


static func _noise() -> Texture2D:
	if not _cache.has("noise"):
		var n := FastNoiseLite.new()
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.fractal_octaves = 3
		n.frequency = 0.02
		var t := NoiseTexture2D.new()
		t.noise = n
		t.seamless = true
		t.width = 128
		t.height = 128
		_cache["noise"] = t
	return _cache["noise"]

# --- the fire's own textures: made once off the main thread, kept, then only read (Mac 2026-12-04: the main thread only
# applies finished results). They were painted on the main thread the first time a house charred: each of ~15 Kenney
# sprites read back from the GPU (get_image: a render-thread sync and a GPU stall each) and redrawn pixel by pixel, the
# new chronicle's 1.41 s in one frame. Now kept.gd's way (res://baked/ by tools/bake.gd via bake(), else the player's
# own copy, else made once on a thread of their own and kept): a run reads them on Jobs' loader threads, and a material
# takes its texture when it arrives.

const Kept := preload("res://scripts/kept.gd")
const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads
const SHEETS := ["soft", "smoke", "mask", "scorch"]
static var _tex := {}  # kept name -> its Texture2D, once read or made
static var _want := {}  # kept name -> [Callable(texture)] waiting for it
static var _asked := {}  # kept name -> true: read or being made
static var _maker: Thread  # a thread of its own (never the worker pool: it waits on the render thread, jobs.gd)


## What a sheet is made of: [kept name, sprites, width, height, mirror]; the scorch's sprites are its one.
static func _spec(sheet: String) -> Array:
	var aspect := float((knobs().get("flames", {}) as Dictionary).get("aspect", 1.6))
	match sheet:
		"soft":  # the soft flames' flipbook (_soft_material)
			return ["soft_%dx%d" % [96, int(96 * aspect)], ["flame_01", "flame_02", "flame_03", "flame_04", "flame_05", "flame_06"], 96, int(96 * aspect), false]
		"smoke":
			return ["smoke_128x128", ["smoke_04", "smoke_05", "smoke_07", "smoke_08"], 128, 128, false]
		"mask":  # the flame shader's mask (_flame_material)
			return ["mask_%dx%d" % [128, int(128 * aspect)], ["flame_05", "flame_06", "flame_05", "flame_06"], 128, int(128 * aspect), true]
	return ["scorch_256", ["scorch_03"], 256, 256, false]


## `then`(texture) with the sheet's texture: at once if it is here, else when it arrives (main thread).
static func _sheet(sheet: String, then: Callable) -> void:
	var name := String(_spec(sheet)[0])
	if _tex.has(name):
		then.call(_tex[name])
		return
	if not _want.has(name):
		_want[name] = []
	(_want[name] as Array).append(then)
	warm()


## Every sheet asked for: a kept one read on Jobs' loader threads, the rest made on a thread of their own (once: kept
## after). The fire calls it as it comes up, behind the loading card.
static func warm() -> void:
	var make := []
	for sheet in SHEETS:
		var spec := _spec(sheet)
		var name := String(spec[0])
		if _asked.has(name):
			continue
		_asked[name] = true
		var path := Kept.path("fire", name)
		if Kept.has(path):
			Loader.load(path, func(t): _arrive(name, t))
		elif not preload("res://scripts/world_store.gd").missing("fire.sheets", name):  # painted only by the bake
			make.append(spec)
	if make.is_empty():
		return
	if _maker != null and _maker.is_alive():
		for spec in make:
			_asked.erase(String(spec[0]))  # a maker still out: asked again at the next warm(), never waited on here
		return
	if _maker != null:
		_maker.wait_to_finish()  # finished: let go at once
	_maker = Thread.new()
	_maker.start(_make.bind(make), Thread.PRIORITY_LOW)


## On the maker's thread: each sheet painted, handed to the main thread.
static func _make(specs: Array) -> void:
	for spec in specs:
		var img := _paint(spec)
		if img != null:
			_made.call_deferred(String(spec[0]), img)
		else:
			_asked.erase.call_deferred(String(spec[0]))  # a sprite not read: asked again at the next warm()
	_joined.call_deferred()


## The maker's thread let go once its work is handed over (main thread).
static func _joined() -> void:
	if _maker != null:
		_maker.wait_to_finish()
		_maker = null


## A sheet made (main thread): drawn, kept for the next run (written on a worker, kept.gd), handed out.
static func _made(name: String, img: Image) -> void:
	var t := ImageTexture.create_from_image(img)
	Kept.keep(t, Kept.path("fire", name), img)
	_arrive(name, t)


static func _arrive(name: String, t: Texture2D) -> void:
	_tex[name] = t
	for then: Callable in _want.get(name, []):
		then.call(t)
	_want.erase(name)


## Whether every sheet is here (charring waits for them: a scorch is never laid untextured).
static func sheets_ready() -> bool:
	for sheet in SHEETS:
		if not _tex.has(String(_spec(sheet)[0])):
			return false
	return true


## tools/bake.gd (Kept.baking): every sheet made and kept into the game, so a run only reads them. How many.
static func bake() -> int:
	for sheet in SHEETS:
		var spec := _spec(sheet)
		var img := _paint(spec)
		if img == null:
			return 0
		Kept.keep(ImageTexture.create_from_image(img), Kept.path("fire", String(spec[0])), img)
	return SHEETS.size()


## A sheet painted (never on the main thread: get_image waits on the renderer). Kenney's sprites (black backgrounds:
## brightness is the shape) side by side as one flipbook strip, each cropped to its shape and fitted to w x h, the
## second half mirrored for variety; alpha from brightness, colour white (the shader or the particle colour gives it).
## The scorch: black, its brightness the soot's reach.
static var painted_on_main := 0  # sheets painted on the main thread outside a bake (tools/fire_opening_probe.gd: none)
static func _paint(spec: Array) -> Image:
	if OS.get_thread_caller_id() == OS.get_main_thread_id() and not Kept.baking:
		painted_on_main += 1
	var names: Array = spec[1]
	var w := int(spec[2])
	var h := int(spec[3])
	var src := {}
	for n in names:
		if not src.has(n):
			Loader.request(DIR + String(n) + ".png")
			src[n] = null
	for n in src:
		var tex: Texture2D = Loader.take(DIR + String(n) + ".png")
		var img: Image = tex.get_image() if tex else null
		if img == null or img.is_empty():
			push_warning("FIRE sheet %s: %s not read" % [spec[0], n])
			return null
		if img.is_compressed():
			img.decompress()
		img.convert(Image.FORMAT_RGBA8)
		src[n] = img
	if String(spec[0]).begins_with("scorch"):
		var s: Image = (src[names[0]] as Image).duplicate()
		s.resize(w, h)
		for y in h:
			for x in w:
				var v := s.get_pixel(x, y).get_luminance()
				s.set_pixel(x, y, Color(0.03, 0.025, 0.02, clampf(v * 1.6, 0.0, 0.92)))
		s.generate_mipmaps()
		return s
	var out := Image.create_empty(w * names.size(), h, false, Image.FORMAT_RGBA8)
	for i in names.size():
		var img: Image = (src[names[i]] as Image).duplicate()
		img.resize(128, 128)
		var part := img.get_region(_bright_rect(img))
		part.resize(w, h)
		if bool(spec[4]) and i >= names.size() / 2:
			part.flip_x()
		for y in h:
			for x in w:
				out.set_pixel(i * w + x, y, Color(1, 1, 1, part.get_pixel(x, y).get_luminance()))
	out.generate_mipmaps()
	return out


## Where a black-backed sprite's shape lies (brighter than a trace), a little padded.
static func _bright_rect(img: Image) -> Rect2i:
	var lo := Vector2i(img.get_width(), img.get_height())
	var hi := Vector2i(0, 0)
	for y in img.get_height():
		for x in img.get_width():
			if img.get_pixel(x, y).get_luminance() > 0.04:
				lo = Vector2i(mini(lo.x, x), mini(lo.y, y))
				hi = Vector2i(maxi(hi.x, x), maxi(hi.y, y))
	if hi.x <= lo.x or hi.y <= lo.y:
		return Rect2i(Vector2i.ZERO, img.get_size())
	return Rect2i(lo - Vector2i(2, 2), hi - lo + Vector2i(5, 5)).intersection(Rect2i(Vector2i.ZERO, img.get_size()))
