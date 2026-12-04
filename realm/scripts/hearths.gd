extends Node
## Chimney smoke only where someone's home (the finesse catalogue; Manor Lords and Tiny Glade, where a
## house smokes because a family is in). Reads the shared fact villagers.who_is_home and lights or
## damps each house's chimney (towns.gd tags each with its doorstep, group "hearths"). It decides
## nothing about the people; towns with no townsfolk drawn keep their smoke as built.
## A starving town (the mirror's town mood, from the bridge's famine) burns little: only a share
## of its hearths smoke even with someone home, and those thinly (hearths.json hunger).
## It only reacts (frame report 2026-12-04: the main thread never calculates): a town's chimneys are set again only
## when its people come home or go out (village_registry home_changed), its mood changes (the store's
## record_changed), a chimney of it is lit (chimney()), or the meal hour or the season moves the cooking share.
## The fade with the lens's distance is the GPU's (each chimney's visibility range, fade SELF), never a CPU walk.
## Knobs: realm/data/hearths.json. --hearths=off leaves every chimney as built.
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
const WeatherFx := preload("res://scripts/weather_fx.gd")
const Works := preload("res://scripts/works.gd")  # the village clock (Works.hour)
const Particles := preload("res://scripts/particles.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # the one frame budget every staged loop draws on

var main: Node
var _d := {"on": true, "every_sec": 1.0, "door_match": 0.35}
var _wait := 0.0
var _dirty := {}  # town id -> true: its chimneys are set again on the next frames (within the budget)
var _share := -1.0  # the cooking/winter share the towns were last set with
var _lean := Vector3(INF, 0, 0)  # the wind's lean last set on the one smoke look
var _heard: Array = []  # the signals listened to, once each
var sets := 0  # chimneys set since start (the probe reads it: only a changed town's are touched)

static var _template: GPUParticles3D = null  # the one styled chimney every hearth copies (shared look, shared material)
static var _fresh: Array = []  # chimneys lit since Hearths last looked (weakrefs): their towns are set again
static var listening := false  # a Hearths is running: chimney() notes what it lights


func _init(owner: Node) -> void:
	main = owner
	name = "Hearths"


func _ready() -> void:
	_d.merge(Data.read("hearths"), true)
	listening = bool(_d.get("on", true))


func _exit_tree() -> void:
	listening = false
	_fresh.clear()


## A house's chimney smoke (towns.gd _make_smoke): a copy of the one styled thread (hearths.json look), sharing its
## process material and its quad, so every chimney in the realm draws with one material and one wind. It fades with
## the lens's distance on the GPU (hearths.json far: whole within `near`, gone at `gone`; GeometryInstance3D fade SELF).
static func chimney() -> GPUParticles3D:
	if _template == null:
		_template = _make_template()
	var c := Particles.copy_of(_template)
	if listening:
		_fresh.append(weakref(c))
	return c


static func _make_template() -> GPUParticles3D:
	var d := Data.read("hearths")
	var L: Dictionary = d.get("look", {})
	var mat := preload("res://scripts/towns.gd").smoke_material(true)
	var q := QuadMesh.new()
	q.size = Vector2(0.6, 0.6)
	q.material = mat
	var g := Particles.make(int(L.get("amount", 16)), float(L.get("life", 6.0)), q)  # near_fade on its material: smoke right at the lens fades out
	var pm := g.process_material as ParticleProcessMaterial
	pm.direction = Vector3(0.3, 1, 0)
	pm.gravity = Vector3(0.05, 0.01, 0)
	pm.angle_min = -180.0
	pm.angle_max = 180.0
	# A thin, soft thread of grey-brown wood smoke: more, smaller puffs that spread as they rise and thin to nothing,
	# drawn unlit so the sun can't blow them to white.
	var c: Array = L.get("colour", [0.36, 0.33, 0.3])
	var a: Array = L.get("alpha", [0.16, 0.0])
	var grad := Gradient.new()
	grad.set_color(0, Color(float(c[0]), float(c[1]), float(c[2]), float(a[0])))
	grad.set_color(1, Color(float(c[0]) * 1.1, float(c[1]) * 1.1, float(c[2]) * 1.1, float(a[1])))
	grad.add_point(0.15, Color(float(c[0]), float(c[1]), float(c[2]), float(a[0])))
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	var sz: Array = L.get("size", [0.05, 0.09])
	pm.scale_min = float(sz[0])
	pm.scale_max = float(sz[1])
	pm.scale_curve = Particles.grow(0.4, float(L.get("spread", 2.2)))
	var rise: Array = L.get("rise", [0.06, 0.12])
	pm.initial_velocity_min = float(rise[0])
	pm.initial_velocity_max = float(rise[1])
	pm.spread = float(L.get("cone", 8.0))
	Particles.fit(g, float(L.get("drift", 0.06)) * g.lifetime * g.lifetime)  # room for the wind's lean
	# Smoke thins as the lens draws back (g28 landuse: from the drawn-back view every chimney threw a long thick streak
	# and together they veiled half the roofs, where 01-town has a few pale wisps): whole within `near` world units of
	# the camera, faded out by `gone`, on the GPU (fade SELF runs from end - margin to end + margin).
	var fr: Dictionary = d.get("far", {})
	var near := float(fr.get("near", 4.0))
	var gone := maxf(float(fr.get("gone", 10.5)), near + 0.1)
	g.visibility_range_end = (near + gone) * 0.5
	g.visibility_range_end_margin = (gone - near) * 0.5
	g.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	return g


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("hearths", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	if not bool(_d.get("on", true)) or main.towns == null or main.villagers == null:
		return
	_listen()
	if not _fresh.is_empty():
		_take_fresh()
	_wait -= delta
	if _wait <= 0.0:
		_wait = float(_d.get("every_sec", 1.0))
		_drift()
		var share := maxf(_cooking_share(), _winter_share())
		if share != _share:  # a meal began or ended, or the season turned: every drawn town's hearths again
			_share = share
			for id in main.villagers.crowds:
				_dirty[id] = true
	while not _dirty.is_empty() and ViewTier.spend_ok(&"hearths"):
		var id: int = _dirty.keys()[0]
		_dirty.erase(id)
		set_town(id)


## Hear the people come home and go out (village_registry home_changed) and a town's mood change (the store's
## record_changed), once each.
func _listen() -> void:
	var reg: Object = main.villagers.registry
	if reg and reg.has_signal("home_changed") and not reg in _heard:
		reg.home_changed.connect(func(id: int) -> void: _dirty[id] = true)
		_heard.append(reg)
	var aw: Object = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	if aw and aw.has_signal("record_changed") and not aw in _heard:
		aw.record_changed.connect(_on_record)
		_heard.append(aw)


func _on_record(kind: String, id: int, now: Dictionary, was: Dictionary) -> void:
	if kind == "cities" and String(now.get("mood", "")) != String(was.get("mood", "")):
		_dirty[id] = true  # fed or starving: its hearths again


## Chimneys just lit (a town raised or read back and relit): their towns are set again.
func _take_fresh() -> void:
	var town_of := {}
	for id in main.towns.towns:
		town_of[main.towns.towns[id].get("node")] = id
	var keep: Array = []
	for r in _fresh:
		var s: Node = (r as WeakRef).get_ref()
		if s == null:
			continue
		if not s.is_inside_tree():
			keep.append(r)  # made, not yet in its town
			continue
		var id = town_of.get(s.get_parent())
		if id != null:
			_dirty[id] = true
	_fresh = keep


## Set one town's chimneys from who is home now, its mood, the hour and the boarded doors.
func set_town(id: int) -> void:
	preload("res://scripts/perf_tools.gd").live("hearths", self)  # the load inventory (perf_tools.gd, tools/load_builds_probe.gd)
	var t: Dictionary = main.towns.towns.get(id, {})
	var root := t.get("node") as Node3D
	if not is_instance_valid(root) or not main.villagers.crowds.has(id):
		return  # no townsfolk drawn here: the chimneys stay as built
	var match_r := float(_d.get("door_match", 0.35))
	var homes := _home_grid(main.villagers.registry.who_is_home(id).keys(), match_r)
	var aw: Object = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	var hungry := aw != null and String(aw.town(id).get_var(&"mood", "", false)) == "hunger"
	var hg: Dictionary = _d.get("hunger", {})
	var share := maxf(_cooking_share(), _winter_share())
	var shut: Array = []
	var life := root.get_node_or_null("Life")
	if life != null:
		for q in life.get_meta("shut", []):  # a house left, its door boarded (town_dress/leaving.gd): its hearth cold
			shut.append(root.global_transform * (q as Vector3))
	for c in root.get_children():
		var smoke := c as GPUParticles3D
		if smoke == null or not smoke.is_in_group("hearths"):
			continue
		sets += 1
		var door: Vector3 = root.global_transform * (smoke.get_meta("door") as Vector3)
		var lit := _home_near(homes, door, match_r)
		# A cooking fire burns whoever's in (01-town: thin wisps from a few chimneys): hearths.json cooking, a share of
		# the town's hearths chosen by doorstep, so the same houses keep theirs; more at mealtimes, few between.
		var pick := float(absi(hash(Vector2i(roundi(door.x * 100.0), roundi(door.z * 100.0)))) % 1000) / 1000.0
		if pick < share:
			lit = true
		var thin := 1.0
		if hungry:
			if pick >= float(hg.get("share", 0.5)):
				lit = false  # nothing to cook: this hearth stays cold
			thin = float(hg.get("thin", 0.35))
		for sd in shut:
			if Vector2(sd.x - door.x, sd.z - door.z).length() < match_r:
				lit = false
		if absf(smoke.amount_ratio - thin) > 0.01:
			smoke.amount_ratio = thin
		if smoke.emitting != lit:
			smoke.emitting = lit


## Who is home, by cells of `r` (world XZ): a hearth asks only its own cell and the eight round it (every hearth
## against every person was most of 'hearths', 2.4 s per 10 s while a realm streamed in, 2026-11-20).
static func _home_grid(at: Array, r: float) -> Dictionary:
	var g := {}
	for a in at:
		var v := a as Vector3
		var c := Vector2i(floori(v.x / r), floori(v.z / r))
		if not g.has(c):
			g[c] = []
		(g[c] as Array).append(Vector2(v.x, v.z))
	return g


static func _home_near(g: Dictionary, door: Vector3, r: float) -> bool:
	var c := Vector2i(floori(door.x / r), floori(door.z / r))
	var d := Vector2(door.x, door.z)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			for v in g.get(c + Vector2i(dx, dz), []):
				if (v as Vector2).distance_to(d) < r:
					return true
	return false


## The share of a town's hearths lit for warmth in winter (hearths.json winter.share; casebook, Seasons: winter
## changes every number, wood burns faster), 0 in the other seasons.
func _winter_share() -> float:
	if not Engine.has_meta("awareness") or String(Engine.get_meta("awareness").realm.get_var(&"season", "", false)) != "winter":
		return 0.0
	return float((_d.get("winter", {}) as Dictionary).get("share", 0.0))


## The share of a town's hearths cooking now (hearths.json cooking: at_meals inside one of its meals [from, to] hours
## on the village clock, between at other hours).
func _cooking_share() -> float:
	var c: Dictionary = _d.get("cooking", {})
	var h := Works.hour()
	for m in c.get("meals", []):
		var a := float(m[0])
		var b := float(m[1])
		if (h >= a and h < b) if a <= b else (h >= a or h < b):
			return float(c.get("at_meals", 0.3))
	return float(c.get("between", 0.1))


## The one wind (weather_fx.gd's WeatherFx.wind, the shader global `wind`'s owner: x, z where it blows, w its strength)
## leans every chimney's smoke the same way, as it bends the grass and the wheat: one process material, set once.
func _drift() -> void:
	if _template == null:
		return
	var wind: Vector4 = WeatherFx.wind  # the owner's own value: reading the shader global back is editor-only (it logged every call)
	var k := float((_d.get("look", {}) as Dictionary).get("drift", 0.06))
	var lean := Vector3(wind.x, 0, wind.z).normalized() * k * (0.3 + clampf(wind.w, 0.0, 1.0) * 1.7) if Vector2(wind.x, wind.z).length() > 0.001 else Vector3.ZERO
	if lean.is_equal_approx(_lean):
		return
	_lean = lean
	(_template.process_material as ParticleProcessMaterial).gravity = lean + Vector3(0, 0.005, 0)
