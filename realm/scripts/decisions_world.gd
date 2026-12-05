extends Node3D
## Decisions seen in the world (North Star: docs/art/target/07-unrest.jpg and 08-reinforce.jpg;
## docs/review/decisions-in-the-world.md; Warcraft III: an order is something on the map; CK3's county
## unrest; Total War's reinforcements). What the King decides stays visible where it lands, for as long
## as it's true:
##   unrest    a displeased house's seat: a crowd in the square round a speaker, its banner lowered, shops
##             barred; angry: smoke, a burned cart and rubble, guards doubled before the crowd
##   feast     lanterns round the square and the holder's banners
##   levy      a sergeant, a table and a line of recruits under the royal standard at the gate
##   garrison  the royal standard and a guard at the gate of a town the King's men stand at (the bridge's garrison.js)
## The one owner of these marks. It decides nothing: every reading comes from the realm as the view
## mirrors it (awareness.gd's town scopes and the world's scenes); the people are the scenes' own
## (scenes.people), the props come from the asset catalogue (realistic.gd), the banners from heraldry.
## The moving parts are already others': the muster's column on the road (scenes.gd), the riot of a
## town in disorder and the feast's fire (town_life.gd), the levy at the armoury and the crier (works.gd).
## Always on: the one way the King's decisions show at the towns they land on. Numbers: realm/data/decisions.json.

const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
const Later := preload("res://scripts/later.gd")
const Realistic := preload("res://scripts/realistic.gd")
const Heraldry := preload("res://scripts/heraldry.gd")
const Awareness := preload("res://scripts/awareness.gd")
const Scenes := preload("res://scripts/scenes.gd")
const Mover := preload("res://scripts/mover.gd")
const Particles := preload("res://scripts/particles.gd")
const Towns := preload("res://scripts/towns.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's one budget
const PerfTools := preload("res://scripts/perf_tools.gd")  # the one way a staged loop waits for the next frame
const CROWN := {"name": "The Crown", "crown": true}
const CROWN_RED := Color(0.72, 0.13, 0.16)
const PLANTED := 0.45  # a planted standard's height, as the scenes plant theirs
const BAR_TURN := 0.42  # how far each of a barred door's two boards is turned off level (radians), so they cross
static var BOARD := BoxMesh.new()  # a unit box, scaled into each board

static var CFG: Dictionary = _read()

var main: Node
var _marks := {}  # "town:kind" -> {root, sig}
var _t := 0.0


static func _read() -> Dictionary:
	return Data.read("decisions")


static func apply(m: Node) -> void:
	var d := new()
	d.name = "Decisions"
	d.main = m
	m.add_child(d)


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("decisions_world", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


## Only the towns whose readings changed are read again (Mac 2026-12-04: work only on what changed; the frame report had
## every city's scope read on any sync). A town is looked at again when its record changed (the store's record_changed:
## its mood, its garrison, its holder, its seat), its holder's favour moved (players) or a levy came or went at it
## (scenes, turn); every town only on a new chronicle or new bands. With nothing changed and nothing waiting to rise,
## a look does nothing.
static var DEMO: PackedStringArray = _demo_args()
static func _demo_args() -> PackedStringArray:
	var out := PackedStringArray()
	for a in OS.get_cmdline_user_args():
		if String(a).begins_with("--decisions-demo="):
			out.append(String(a))
	return out
var _hooked: Node = null
var _all := true  # every town read again at the next look
var _todo := {}  # town id -> true: read again at the next look (kept while the town isn't raised yet)
var _city := {}  # town id -> its record, as record_changed last sent it
var _towns_of := {}  # holder id -> {town id: true}
var _fav := {}  # holder id -> the favour its towns were last read with
var _musters := {}  # town id -> true: a levy at it this season or last
var _want_of := {}  # town id -> {"town:kind": [town id, kind, level]}: what it wanted when last read
var _raise_q := {}  # "town:kind" -> [town id, kind, level]: wanted, not standing yet
var _demo_at := -1
var reads := 0  # towns read so far (the probe counts them)


func _hook(st: Node) -> void:
	_hooked = st
	_all = true
	st.record_changed.connect(_on_record)
	st.synced.connect(_on_synced)
	st.cleared.connect(func(): _all = true)


func _on_record(kind: String, id: int, now: Dictionary, was: Dictionary) -> void:
	if kind != "cities":
		return
	_todo[id] = true
	(_towns_of.get(int(was.get("owner", -1)), {}) as Dictionary).erase(id)
	if now.is_empty():
		_city.erase(id)
		return
	_city[id] = now
	if not _towns_of.has(int(now.get("owner", -1))):
		_towns_of[int(now.get("owner", -1))] = {}
	_towns_of[int(now.get("owner", -1))][id] = true


## What a /world changed besides the towns' own records: a holder's favour (its towns only), the levies (the towns
## that gained or lost one), the bands (every town). A store without a dirty set says everything changed.
func _on_synced() -> void:
	var d: Variant = _hooked.get("dirty")
	var any := not (d is Dictionary)
	if any or (d as Dictionary).has("bands"):
		_all = true
		return
	if (d as Dictionary).has("players"):
		for p in _hooked.rec("players", []):
			var pid := int(p.get("id", -1))
			var f: Variant = p.get("favour")
			if _fav.get(pid) != f:
				_fav[pid] = f
				_todo.merge(_towns_of.get(pid, {}))
	if (d as Dictionary).has("scenes") or (d as Dictionary).has("turn"):
		var now := _muster_towns()
		for id in now:
			if not _musters.has(id):
				_todo[id] = true
		for id in _musters:
			if not now.has(id):
				_todo[id] = true
		_musters = now


func _muster_towns() -> Dictionary:
	var turn := int(_hooked.rec("turn", 0))
	var out := {}
	for sc in _hooked.rec("scenes", []):
		if sc is Dictionary and String(sc.get("kind", "")) == "muster" and int(sc.get("turn", turn)) >= turn - 1:
			out[int(sc.get("city", -2))] = true
	return out


## Every town afresh: a new chronicle, new bands, the first look.
func _read_all() -> void:
	_all = false
	_city.clear()
	_towns_of.clear()
	for c in _hooked.rec("cities", []):
		var id := int(c.get("id", -1))
		_city[id] = c
		if not _towns_of.has(int(c.get("owner", -1))):
			_towns_of[int(c.get("owner", -1))] = {}
		_towns_of[int(c.get("owner", -1))][id] = true
		_todo[id] = true
	for p in _hooked.rec("players", []):
		_fav[int(p.get("id", -1))] = p.get("favour")
	_musters = _muster_towns()
	for id in _want_of.keys():
		if not _city.has(id):
			_todo[id] = true  # gone: its marks are lowered
	# A test aid for one batched render (off in play): --decisions-demo=unrest,unrest2,feast,levy,garrison
	# raises those marks at --city's town (else the King's seat), whatever the realm says.
	_demo_at = -1
	if not DEMO.is_empty():
		_demo_at = int(_hooked.rec("seatId", -1))
		for c in _city.values():
			if String(c.get("name", "")) == String(main._shot.get("city", "")) or String(c.get("title", "")) == String(main._shot.get("city", "")):
				_demo_at = int(c.get("id", -1))


## What one town wants standing, read off its scope (awareness.gd town()).
func _read_town(id: int, c: Dictionary) -> Dictionary:
	reads += 1
	var want := {}
	if c.is_empty():
		return want
	var bands: Dictionary = Awareness.bands
	var bb: Blackboard = _hooked.town(id)
	var house: Dictionary = main._houses.get(int(c.get("owner", -1)), {})
	# Unrest: a great house's own seat, by its favour band (the bridge's reading).
	if bool(c.get("capital", false)) and not house.is_empty() and not house.get("crown", false) and not house.get("wild", false) and not bands.is_empty():
		var favour := float(bb.get_var(&"favour", 100.0, false))
		var level := 2 if favour < float(bands.get("cooling", 25)) else (1 if favour < float(bands.get("steady", 35)) else 0)
		if level > 0:
			want["%d:unrest" % id] = [id, "unrest", level]
	if String(bb.get_var(&"mood", "", false)) == "feast":
		want["%d:feast" % id] = [id, "feast", 1]
	if bool(bb.get_var(&"levy", false, false)):
		want["%d:levy" % id] = [id, "levy", 1]
	if int(bb.get_var(&"garrison", 0, false)) > 0:  # the bridge's own reading (garrison.js): it survives a restart
		want["%d:garrison" % id] = [id, "garrison", 1]
	if id == _demo_at:
		for a in DEMO:
			for kind in String(a).trim_prefix("--decisions-demo=").split(","):
				var k := "unrest" if kind == "unrest2" else String(kind)
				if k in ["unrest", "feast", "levy", "garrison"]:
					want["%d:%s" % [id, k]] = [id, k, 2 if kind == "unrest2" else 1]
	return want


func _process_timed(delta: float) -> void:
	_t += delta
	if _t < float(CFG.get("every", 1.0)):
		return
	_t = 0.0
	if main.awareness == null or main.towns == null or main.terrain == null or main.scenes == null:
		return
	if _hooked != main.awareness:
		_hook(main.awareness)
	if _all:
		_read_all()
	if _todo.is_empty() and _raise_q.is_empty():
		return
	var raised_towns: Dictionary = main.towns.towns
	for id in _todo.keys():
		if not raised_towns.has(id) and _city.has(id):
			continue  # not raised yet: read once it is
		_todo.erase(id)
		var want := _read_town(id, _city.get(id, {}))
		# What's no longer true goes; what's new, or changed its level, is raised.
		var was: Dictionary = _want_of.get(id, {})
		for key in was:
			var w = want.get(key)
			if w == null or int(w[2]) != int(was[key][2]):
				_raise_q.erase(key)
				if _marks.has(key):
					_lower(key)
		for key in want:
			if not _marks.has(key):
				_raise_q[key] = want[key]
		if want.is_empty():
			_want_of.erase(id)
		else:
			_want_of[id] = want
	# One mark a frame at least, more while the frame's budget lasts; the rest the next frame (a start raised every
	# town's marks in one tick: 229-244 ms, 2026-11-20).
	var raised := 0
	for key in _raise_q.keys():
		if _raising or (raised > 0 and not ViewTier.spend_ok(&"decisions")):
			_t = float(CFG.get("every", 1.0))  # looked over again next frame
			break
		_raise(key, _raise_q[key])
		raised += 1
		if _marks.has(key):
			_raise_q.erase(key)  # else its town's node isn't there yet: tried again next second, as before


# --- raising and lowering a mark -------------------------------------------------------------------

func _raise(key: String, w: Array) -> void:
	preload("res://scripts/perf_tools.gd").per_reign("decisions_world", self)  # the load inventory (perf_tools.gd, tools/load_builds_probe.gd)
	var id := int(w[0])
	var town: Dictionary = main.towns.towns.get(id, {})
	var node = town.get("node")
	if not (node is Node3D) or not is_instance_valid(node):
		return
	var root := Node3D.new()
	root.name = "Decision_%s" % key.replace(":", "_")
	add_child(root)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(key)
	var centre: Vector3 = (node as Node3D).global_position
	var house: Dictionary = main._houses.get(int((town.get("data", {}) as Dictionary).get("owner", -1)), {})
	# Built a piece at a time on the frame's budget (a garrison's twenty men in one frame were 230-500 ms on Mac's
	# screen, 2026-12-04): hidden while it is built, then eased in whole. One mark is built at a time.
	_marks[key] = {"root": root, "sig": int(w[2])}
	root.visible = false
	_raising = true
	match String(w[1]):
		"unrest":
			await _unrest(root, node, centre, house, int(w[2]), rng)
		"feast":
			await _feast(root, node, centre, house, rng)
		"levy":
			await _levy(root, node, centre, id, rng)
		"garrison":
			await _garrison(root, node, centre, id, rng)
	_raising = false
	if not is_instance_valid(root) or root.is_queued_for_deletion() or root.has_meta("lowered"):
		return
	root.visible = true
	_near_only(root)
	_fade(root, 1.0, 0.0)


## Before each piece of a mark: the frame's budget spent, the rest waits for the next frame. False once the mark was
## lowered meanwhile (_lower marks its root, or it is gone): its building stops.
var _raising := false
func _step(root: Node3D) -> bool:
	if not ViewTier.spend_ok(&"decisions"):
		await PerfTools.next_frame(&"decisions")
	# Its folk's and arms' files on the scenes' ticket (scenes.gd assets_in): every piece waits for them, never reads.
	while main.scenes != null and not main.scenes.assets_in() and is_instance_valid(root):
		await PerfTools.next_frame(&"decisions")
	return is_instance_valid(root) and not root.is_queued_for_deletion() and not root.has_meta("lowered")


func _lower(key: String) -> void:
	var m: Dictionary = _marks[key]
	_marks.erase(key)
	var root: Node3D = m["root"]
	if not is_instance_valid(root):
		return
	root.set_meta("lowered", true)  # a mark still being built stops at its next piece (_step)
	_fade(root, 0.0, 1.0)
	Later.after(root, float(CFG.get("ease", 1.2)) + 0.1, func():
		if is_instance_valid(root):
			root.queue_free())


## Every mark eases in and out (nothing pops): its geometry's transparency over `ease` seconds.
func _fade(root: Node3D, from: float, to: float) -> void:
	var secs := float(CFG.get("ease", 1.2))
	for g in root.find_children("*", "GeometryInstance3D", true, false):
		var gi: GeometryInstance3D = g
		gi.transparency = from
		var tw := gi.create_tween()
		tw.tween_property(gi, "transparency", to, secs)


## Street-level detail: drawn only within `near` of the camera, like a town's own life.
func _near_only(root: Node3D) -> void:
	var near := float(CFG.get("near", 40.0))
	for g in root.find_children("*", "GeometryInstance3D", true, false):
		var gi: GeometryInstance3D = g
		if gi.visibility_range_end == 0.0:
			gi.visibility_range_end = near
			gi.visibility_range_end_margin = 4.0


# --- the marks ------------------------------------------------------------------------------------

## A displeased house's seat (07-unrest): the crowd round a speaker, the banner lowered, shops barred;
## angry: smoke, a burned cart, guards doubled before the crowd.
func _unrest(root: Node3D, node: Node3D, centre: Vector3, house: Dictionary, level: int, rng: RandomNumberGenerator) -> void:
	var u: Dictionary = CFG.get("unrest", {})
	var i := clampi(level - 1, 0, 1)
	var pick := func(key: String, fallback) -> Variant:
		var a = u.get(key)
		return a[i] if a is Array and a.size() > i else fallback
	var square_r := float(node.get_meta("square_r", 1.2))
	var ring := square_r * float(u.get("ring", 0.45))
	# The speaker, on the side of the square, and the crowd facing him in a loose half ring.
	var side := rng.randf() * TAU
	var speaker_at := centre + Vector3(cos(side), 0, sin(side)) * ring
	if not await _step(root):
		return
	var speaker := _person(root, rng, "peasant", Color.WHITE, speaker_at, centre)
	_play(speaker, "Yelling", rng)
	# 07-unrest: a packed crowd shaking fists at him, torches held up among them.
	var n := int(pick.call("crowd", 6))
	var torch_every := int(pick.call("torch_every", 0))
	for k in n:
		var a := side + PI + (float(k) / maxf(1.0, n - 1) - 0.5) * 2.2
		var r := ring * rng.randf_range(0.35, float(u.get("depth", 1.3)))
		if not await _step(root):
			return
		var p := _person(root, rng, "peasant", Color.WHITE, centre + Vector3(cos(a), 0, sin(a)) * r, speaker_at)
		if torch_every > 0 and k % torch_every == 0:
			_torch(p)
		_play(p, ["Battlecry", "Yelling", "Arguing", "Battlecry", "Yelling", "Idle_Talking"][k % 6], rng)
	# The house's own banner, lowered and askew, beside the speaker.
	if not await _step(root):
		return
	var banner: Node3D = Heraldry.standard(house, Heraldry.colour(house, Color.GRAY, "#888"), PLANTED * 0.7)
	banner.position = main.scenes.ground(speaker_at + Vector3(cos(side + 1.2), 0, sin(side + 1.2)) * 0.18)
	banner.rotation.z = float(u.get("banner_tilt", 0.5))
	root.add_child(banner)
	# Shops barred (07-unrest: the shopfronts boarded shut): two boards nailed crossways over each door nearest the
	# square, flat on the door itself (towns.gd's door record: its wall and the way it looks).
	var doors: Array = (node.get_meta("doors", []) as Array).filter(func(d: Dictionary) -> bool: return d.has("wall"))
	doors.sort_custom(func(a, b): return (a["wall"] as Vector3).length() < (b["wall"] as Vector3).length())
	var wood := Realistic.dyed(null, {"like": "Floor_WoodDark", "triplanar": 2.0})
	for d in doors.slice(0, int(pick.call("barred", 3))):
		var w: Vector3 = d["wall"]
		var base: Vector3 = main.scenes.ground(centre + Vector3(w.x, 0, w.z)) - centre - Vector3(w.x, 0, w.z)
		for t: Transform3D in bar_boards(d):
			var board := MeshInstance3D.new()
			board.mesh = BOARD
			board.material_override = wood
			board.transform = Transform3D(t.basis, centre + t.origin + base)
			root.add_child(board)
	# Angry: smoke, a burned cart with rubble, and the guard doubled between the crowd and the keep.
	for k in int(pick.call("smoke", 0)):
		if not await _step(root):
			return
		_smoke(root, centre + Vector3(rng.randf_range(-1.0, 1.0), 0, rng.randf_range(-1.0, 1.0)) * square_r)
	if bool(pick.call("cart", false)):
		var ca := side + 2.4
		var cart_at := centre + Vector3(cos(ca), 0, sin(ca)) * ring * 1.3
		if not await _step(root):
			return
		var cart := _prop(root, "cart", cart_at, rng.randf() * TAU)
		if cart:
			cart.rotation.z = 0.45  # tipped on its side
			_char(cart)
		if not await _step(root):
			return
		_prop(root, "rubble", cart_at + Vector3(0.12, 0, 0.08), rng.randf() * TAU)
		if not await _step(root):
			return
		_smoke(root, cart_at)
	var guards := int(pick.call("guards", 0))
	var col: Color = Heraldry.colour(house, Color.GRAY, "#888")
	for k in guards:
		var a := side + (float(k) / maxf(1.0, guards - 1) - 0.5) * 0.9
		if not await _step(root):
			return
		var g := _person(root, rng, "soldier", col, centre + Vector3(cos(a), 0, sin(a)) * ring * float(u.get("guard_ring", 1.6)), centre)
		Scenes.arm(g, "spear")
		_play(g, "Sword_Idle", rng)


## A feast (the holder's banners and lanterns round the square; the fire and the revels are town_life's).
func _feast(root: Node3D, node: Node3D, centre: Vector3, house: Dictionary, rng: RandomNumberGenerator) -> void:
	var f: Dictionary = CFG.get("feast", {})
	var r := float(node.get_meta("square_r", 1.2)) * float(f.get("ring", 0.85))
	var n := int(f.get("lanterns", 10))
	var light: Dictionary = f.get("light", {})
	var lc: Array = light.get("color", [1.0, 0.72, 0.38])
	for k in n:
		var a := TAU * float(k) / maxf(1.0, n)
		var at := centre + Vector3(cos(a), 0, sin(a)) * r
		if not await _step(root):
			return
		var post := _prop(root, "lamp_post", at, a)
		if post == null:
			if not await _step(root):
				return
			post = _prop(root, "lantern", at, a)
		if post and k % maxi(1, int(f.get("light_every", 3))) == 0:
			var l := OmniLight3D.new()
			l.light_color = Color(float(lc[0]), float(lc[1]), float(lc[2]))
			l.light_energy = float(light.get("energy", 0.9))
			l.omni_range = float(light.get("range", 0.8))
			l.shadow_enabled = false
			l.position = Vector3(0, 2.4 * Realistic.S, 0)
			l.distance_fade_enabled = true
			l.distance_fade_begin = float(CFG.get("near", 40.0)) * 0.6
			l.distance_fade_length = 6.0
			post.add_child(l)
	var b := int(f.get("banners", 4))
	var col: Color = Heraldry.colour(house, Color.GRAY, "#888")
	for k in b:
		var a := TAU * (float(k) + 0.5) / maxf(1.0, b)
		if not await _step(root):
			return
		var s: Node3D = Heraldry.standard(house, col, PLANTED)
		s.position = main.scenes.ground(centre + Vector3(cos(a), 0, sin(a)) * r * 1.05)
		s.rotation.y = rng.randf() * TAU
		root.add_child(s)


## A levy raised (the gate): a sergeant at a table under the royal standard, and the recruits in line.
func _levy(root: Node3D, node: Node3D, centre: Vector3, id: int, rng: RandomNumberGenerator) -> void:
	var l: Dictionary = CFG.get("levy", {})
	var gate := _gate(node, centre, id)
	var out := (gate - centre)
	out.y = 0.0
	out = out.normalized() if out.length() > 0.001 else Vector3.FORWARD
	var side := Vector3(-out.z, 0, out.x)
	if not await _step(root):
		return
	_prop(root, "table", gate, atan2(side.x, side.z))
	if not await _step(root):
		return
	var sergeant := _person(root, rng, "soldier", CROWN_RED.lerp(Color.WHITE, 0.25), gate + out * 0.12, gate - out)
	Scenes.arm(sergeant, "sword")
	_play(sergeant, "Idle_Talking", rng)
	if not await _step(root):
		return
	var std: Node3D = Heraldry.standard(CROWN, CROWN_RED.lerp(Color.WHITE, 0.25), PLANTED)
	std.position = main.scenes.ground(gate + side * 0.2 + out * 0.1)
	root.add_child(std)
	var gap := float(l.get("spacing", 0.14))
	for k in int(l.get("recruits", 6)):
		if not await _step(root):
			return
		var p := _person(root, rng, "peasant", Color.WHITE, gate - out * (0.16 + gap * k) + side * rng.randf_range(-0.02, 0.02), gate)
		_play(p, "Idle" if k % 3 else "Idle_Talking", rng)


## Reinforcements (08-reinforce): the royal standard and a guard at the gate of the town the King's men
## marched to, for the garrison's seasons. (The column on the road is the muster scene's.)
func _garrison(root: Node3D, node: Node3D, centre: Vector3, id: int, rng: RandomNumberGenerator) -> void:
	var g: Dictionary = CFG.get("garrison", {})
	var gate := _gate(node, centre, id)
	var out := (gate - centre)
	out.y = 0.0
	out = out.normalized() if out.length() > 0.001 else Vector3.FORWARD
	var side := Vector3(-out.z, 0, out.x)
	var col := CROWN_RED.lerp(Color.WHITE, 0.25)
	var n := int(g.get("guards", 6))
	var gap := float(g.get("spacing", 0.13))
	# 08-reinforce: the King's men come up the road and in at the gate in two files, then stand to it; the townsfolk
	# at the gate cheer them in. Each walks by his Mover, the way every body travels.
	var from := float(g.get("march_from", 2.5))
	for k in n:
		var file := k % 2
		var rank := k / 2
		var at := gate + side * ((float(file) - 0.5) * gap * 2.4) - out * (rank * gap)  # two files, ranks back toward the town
		if not await _step(root):
			return
		var s := _person(root, rng, "soldier", col, at + out * (from + rank * gap), at)
		Scenes.arm(s, "spear")
		var mo: Node = Mover.of(s)
		mo.speed = float(g.get("march_pace", 0.22))
		mo.stride = true
		mo.go(main.scenes.stand(at), func():
			s.rotation.y = atan2(out.x, out.z)
			_play(s, "Sword_Idle", rng))
	var cheer := int(g.get("cheer", 8))
	for k in cheer:
		var a := (float(k) / maxf(1.0, cheer - 1) - 0.5) * 2.0
		if not await _step(root):
			return
		var p := _person(root, rng, "peasant", Color.WHITE, gate - out * float(g.get("cheer_back", 0.35)) + side * a * gap * 3.0 + out * rng.randf_range(-0.05, 0.05), gate + out)
		_play(p, ["Cheering", "Cheering", "Salute", "Cheering"][k % 4], rng)
		Later.after(p, float(g.get("cheer_s", 25.0)) + rng.randf_range(0.0, 4.0), func():
			if is_instance_valid(p):
				_play(p, "Idle_Talking" if k % 2 else "Idle", rng))
	for k in int(g.get("standards", 2)):
		if not await _step(root):
			return
		var std: Node3D = Heraldry.standard(CROWN, col, PLANTED)
		std.position = main.scenes.ground(gate + side * ((float(k) - 0.5) * gap * 4.5) + out * 0.08)
		root.add_child(std)


# --- building blocks (the scenes' people, the catalogue's props) -----------------------------------

## Where a town's gate party stands: at its edge, on the side facing the King's seat (the seat faces its
## nearest town), set down clear of buildings.
func _gate(node: Node3D, centre: Vector3, id: int) -> Vector3:
	var toward := centre + Vector3.FORWARD
	var best := INF
	var seat_id := int(main.awareness.rec("seatId", -1))
	for other_id in main.towns.towns:
		var o = main.towns.towns[other_id].get("node")
		if int(other_id) == id or not (o is Node3D) or not is_instance_valid(o):
			continue
		var d := centre.distance_to((o as Node3D).global_position)
		if int(other_id) == seat_id and id != seat_id:
			toward = (o as Node3D).global_position
			break
		if d < best:
			best = d
			toward = (o as Node3D).global_position
	var dir := toward - centre
	dir.y = 0.0
	dir = dir.normalized() if dir.length() > 0.001 else Vector3.FORWARD
	var r := float(node.get_meta("edge_r", float(node.get_meta("square_r", 1.2)) * 3.0)) * float((CFG.get("gate", {}) as Dictionary).get("at", 0.95))
	return main.scenes.stand(centre + dir * r)


func _person(root: Node3D, rng: RandomNumberGenerator, role: String, tint: Color, at: Vector3, face: Vector3) -> Node3D:
	var p: Node3D = main.scenes.people.make(rng, role, tint, "adult")
	p.position = main.scenes.stand(at)
	var d := face - p.position
	if Vector2(d.x, d.z).length() > 0.001:
		p.rotation.y = atan2(d.x, d.z)
	root.add_child(p)
	return p


## A lit torch held up in the off hand, whatever the body plays (motion.gd errand_load, as a raider's).
func _torch(p: Node3D) -> void:
	var mo = main.scenes.people.motion(p)
	if mo:
		mo.errand_load = "Idle_Torch_Loop"


func _play(p: Node3D, clip: String, rng: RandomNumberGenerator) -> void:
	main.scenes.people.play(p, clip, rng.randf_range(0.9, 1.1))


## A prop from the asset catalogue (a component, never a file), on the ground; null if the catalogue has none.
func _prop(root: Node3D, component: String, at: Vector3, yaw: float) -> Node3D:
	var model := Realistic.one(component)
	var n: Node3D = Realistic.make(model) if model != "" else null
	if n == null:
		return null
	n.position = main.scenes.ground(at)
	n.rotation.y = yaw
	root.add_child(n)
	return n


## A barred door's boards (town-local, standing on the ground at y 0): two planks crossed over the door, flat on
## its wall, each a unit box scaled to a board (1.7 m by 0.22 m, 4 cm thick) and turned BAR_TURN either way.
static func bar_boards(door: Dictionary) -> Array:
	var face: Vector3 = (door["face"] as Vector3).normalized()
	var along := Vector3(-face.z, 0, face.x)
	var out: Array = []
	for turn in [BAR_TURN, -BAR_TURN]:
		var x := along.rotated(face, turn)
		var z := Vector3.UP.rotated(face, turn)
		var b := Basis(x * 1.7 * Realistic.S, face * 0.04 * Realistic.S, z * 0.22 * Realistic.S)
		var at: Vector3 = (door["wall"] as Vector3) + face * 0.03 * Realistic.S + Vector3.UP * 1.1 * Realistic.S
		out.append(Transform3D(b, Vector3(at.x, at.y, at.z)))
	return out


## Burnt: every surface a dull char, the shape still a cart.
func _char(n: Node3D) -> void:
	var burnt := StandardMaterial3D.new()
	burnt.albedo_color = Color(0.07, 0.06, 0.055)
	burnt.roughness = 1.0
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).material_override = burnt


## A thin column of dark smoke (the towns' own smoke material, as their unrest uses).
func _smoke(root: Node3D, at: Vector3) -> void:
	var p := CPUParticles3D.new()
	p.amount = 24
	p.lifetime = 4.0
	p.direction = Vector3.UP
	p.spread = 10
	p.initial_velocity_min = 0.2
	p.initial_velocity_max = 0.35
	p.scale_amount_min = 0.15
	p.scale_amount_max = 0.35
	var grad := Gradient.new()
	grad.set_color(0, Color(0.15, 0.13, 0.12, 0.7))
	grad.set_color(1, Color(0.2, 0.2, 0.2, 0.0))
	p.color_ramp = grad
	p.angle_min = -180.0
	p.angle_max = 180.0
	var q := QuadMesh.new()
	q.size = Vector2(0.6, 0.6)
	q.material = Towns.smoke_material(true)
	p.mesh = q
	p.position = main.scenes.ground(at) + Vector3(0, 0.3, 0)
	root.add_child(Particles.to_gpu(p))
