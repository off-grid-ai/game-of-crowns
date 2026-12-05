extends SceneTree
## Guard for P12 (docs/perf/ISSUES.md; RULES.md rule 11): every maker's ticket names the files it uses, never whole
## groups. A town growing behind the title raised its building sites on the town life's whole ticket (people, horse,
## beasts, all 111 props, arms, mill: ~166 models for three builders) and held 2.05 GB of video memory (budget 1.40).
## For each maker's path table (its static uses()):
##   1. every path is on disk (ResourceLoader.exists);
##   2. the files it asks, printed before (the old whole-group ticket, from SceneCache.groups()) and after;
##   3. cover: the maker's own making run many times over (people of its roles, ages and sexes, its beasts, horses,
##      soldiers, the bodies' measures) asks SceneCache.of for nothing that is not on its table (SceneCache.heard), so
##      no cold read can come back from a narrowed ticket.
##   godot --headless --path realm -s res://tools/ticket_cover_probe.gd            (PASS)

const SceneCache := preload("res://scripts/scene_cache.gd")
const People := preload("res://scripts/people.gd")
const Data := preload("res://scripts/data.gd")
const TownLife := preload("res://scripts/town_life.gd")
const Horse := preload("res://scripts/horse.gd")
const Animals := preload("res://scripts/animals.gd")
const WAIT_S := 300.0
const MAKES := 120  # people made per role and scenario: enough draws of age, sex, look and the twin rule to meet every body

var fail := 0
var _groups: Dictionary


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, WAIT_S + 120.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		fail += 1


## The old ticket: the whole groups a maker asked, and any paths it added.
func _before(names: Array, extra := PackedStringArray()) -> PackedStringArray:
	var out := PackedStringArray()
	for n in names:
		for p in _groups.get(String(n), PackedStringArray()):
			if not out.has(p):
				out.append(p)
	for p in extra:
		if p != "" and not out.has(p):
			out.append(p)
	return out


func _unique(ps: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for p in ps:
		if p != "" and not out.has(p):
			out.append(p)
	return out


func _run() -> void:
	_groups = SceneCache.groups()
	var rd: Dictionary = Data.read("roadside")
	var gd: Dictionary = Data.read("gold_mines")
	var holds := func(rows: Array) -> PackedStringArray:
		var out := PackedStringArray()
		for r in rows:
			if r is Dictionary and String((r as Dictionary).get("hold", "")) != "":
				out.append(preload("res://scripts/realistic.gd").path_of(String(r["hold"])))
		return out
	var road_holds := PackedStringArray()
	for kind in (rd.get("kinds", {}) as Dictionary).values():
		road_holds.append_array(holds.call((kind as Dictionary).get("life", []) if kind is Dictionary else []))
	var K: Dictionary = Data.read("castle_folk")
	var butt: Array = (K.get("archers", {}) as Dictionary).get("butt", [])
	var Army: GDScript = load("res://scripts/army.gd")
	var units: Dictionary = Data.value("army", "units", {})
	var one_unit: Array = [{"unit": String(units.keys()[0]) if not units.is_empty() else "", "id": 0}]
	var every_unit: Array = units.keys().map(func(u): return {"unit": String(u), "id": 0})
	var LIFE := ["people", "horse", "beasts", "props", "arms", "mill"]
	# maker -> [before, after]
	var makers := {
		"building site (towns.gd raise_site)": [_before(LIFE), TownLife.site_uses()],
		"town life (town_life.gd, town_scenes.gd)": [_before(LIFE), TownLife.life_uses()],
		"army: a host of one unit kind": [_before(["army", "horse", "people", "props", "arms"]), Army.uses(one_unit)],
		"army: every unit kind": [_before(["army", "horse", "people", "props", "arms"]), Army.uses(every_unit)],
		"villagers": [_before(["people", "arms"]), load("res://scripts/villagers.gd").uses()],
		"field_work": [_before(["people", "beasts", "arms"]), load("res://scripts/field_work.gd").uses()],
		"castle_life": [_before(["people", "arms", "horse"]), load("res://scripts/castle_life.gd").uses()],
		"castle_folk": [_before(["people", "horse", "props", "arms"], PackedStringArray([load("res://scripts/castle_folk.gd")._prop_path(String(butt[0])) if butt.size() >= 2 else ""])), load("res://scripts/castle_folk.gd").uses()],
		"gold_mines": [_before(["people"], holds.call(gd.get("jobs", []))), load("res://scripts/gold_mines.gd").uses(gd)],
		"roadside": [_before(["people", "horse", "beasts", "props", "arms"], road_holds), load("res://scripts/roadside.gd").uses(rd)],
		"people measures (stale only)": [_before(["people"]), People.measure_uses()],
	}
	print("TICKETS  files asked  before -> after  (maker)")
	for m in makers:
		var before: PackedStringArray = makers[m][0]
		var after: PackedStringArray = _unique(makers[m][1])
		makers[m][1] = after
		print("TICKET %4d -> %4d  %s" % [before.size(), after.size(), m])
		var missing := Array(after).filter(func(p): return not ResourceLoader.exists(String(p)))
		_check(missing.is_empty(), "%s: every path it names is on disk%s" % [m, (" (missing: " + ", ".join(PackedStringArray(missing.slice(0, 6))) + ")") if not missing.is_empty() else ""])
	var site: PackedStringArray = makers["building site (towns.gd raise_site)"][1]
	for g in ["horse", "beasts", "mill"]:
		var hit := Array(site).filter(func(p): return (_groups.get(g, PackedStringArray()) as PackedStringArray).has(p))
		_check(hit.is_empty(), "the building site asks nothing of the %s group" % g)
	_check(Array(site).all(func(p): return not String(p).begins_with("res://assets/props/")), "the building site asks no props")

	# Cover: every file each maker reads is on its table. Every model is read first (as play's loading card would),
	# so the makes are quick; what they ask of SceneCache.of is heard, whether held or not.
	var t0 := Time.get_ticks_msec()
	SceneCache.warm()
	while not SceneCache.done() and Time.get_ticks_msec() - t0 < WAIT_S * 1000.0:
		await process_frame
	_check(SceneCache.done(), "every model read for the cover runs (%d ms)" % (Time.get_ticks_msec() - t0))
	var people: Object = People.new()
	var ages := ["", "child", "young", "adult", "elder"]
	var sexes := ["", "male", "female"]
	# A maker's people as it makes them: [role, age, sex] rows ("*" any of ages or sexes), made MAKES times each.
	var cover := func(name: String, table: PackedStringArray, rows: Array, more := Callable()) -> void:
		SceneCache.heard.clear()
		SceneCache.hearing = true
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(name)
		for row in rows:
			for i in MAKES:
				var age: String = ages[i % ages.size()] if String(row[1]) == "*" else String(row[1])
				var sex: String = sexes[(i / ages.size()) % sexes.size()] if String(row[2]) == "*" else String(row[2])
				var tint: Color = Color.WHITE if i % 2 == 0 else Color(0.6, 0.1, 0.1)
				var p: Node3D = people.make(rng, String(row[0]), tint, age, "", sex)
				if p:
					p.free()
		if more.is_valid():
			more.call(rng)
		SceneCache.hearing = false
		var off := Array(SceneCache.heard).filter(func(p): return not table.has(String(p)))
		_check(off.is_empty(), "%s: everything its making reads is on its ticket (%d files read%s)" % [name, SceneCache.heard.size(), ("; off it: " + ", ".join(PackedStringArray(off.slice(0, 8)))) if not off.is_empty() else ""])
	var beasts := func(kinds: Array) -> Callable:
		return func(rng: RandomNumberGenerator) -> void:
			for k in kinds:
				for w in [false, true]:
					var b: Node3D = Animals.make(String(k), rng, w)
					if b:
						b.free()
	cover.call("building site", site, [["peasant", "*", ""]])
	var life_rows: Array = []
	for r in TownLife.LIFE_ROLES:
		life_rows.append([r, "*", "*"])
	life_rows.append(["child", "child", "*"])
	var life_kinds: Array = []
	for row in Data.value("works", "yard.kinds", []):
		life_kinds.append(String(row[0]))
	life_kinds.append_array(["dog", "chicken"])
	cover.call("town life", makers["town life (town_life.gd, town_scenes.gd)"][1], life_rows, func(rng: RandomNumberGenerator) -> void:
		for post in People.all_posts():
			var b: String = people.cast_for_post(post)
			if b != "":
				people.make_body(rng, b, Color.WHITE, "adult", "average", "townsfolk").free()
		var h: Node3D = Horse.new(1)
		h.free()
		var cart: Node3D = TownLife.horse_cart(people, rng)
		if cart:
			cart.free()
		beasts.call(life_kinds).call(rng))
	cover.call("villagers", makers["villagers"][1], [["peasant", "*", ""], ["townsfolk", "*", ""], ["clergy", "*", ""], ["noble", "*", "female"]])
	var fw: Dictionary = Data.value("fieldwork", "jobs", {})
	var fw_rows: Array = [["peasant", "*", ""]]
	var fw_kinds: Array = [String(Data.value("fieldwork", "flock.beast", "sheep"))]
	for job in fw:
		for r in (fw[job] as Dictionary).get("roles", ["peasant"]):
			fw_rows.append([String(r), "*", String((fw[job] as Dictionary).get("sex", ""))])
		if String(job) == "plough" or (fw[job] as Dictionary).has("team"):
			fw_kinds.append(String((fw[job] as Dictionary).get("team", "cow")))
	cover.call("field_work", makers["field_work"][1], fw_rows, beasts.call(fw_kinds))
	cover.call("castle_life", makers["castle_life"][1], [["soldier", "adult", ""], ["peasant", "adult", ""]])
	cover.call("castle_folk", makers["castle_folk"][1], [["soldier", "adult", ""], ["townsfolk", "adult", "male"], ["peasant", "young", "male"],
		["peasant", "adult", "male"], ["peasant", "adult", "female"], [String((K.get("fire_groom", {}) as Dictionary).get("kind", "peasant")), "adult", "male"]], func(rng: RandomNumberGenerator) -> void:
		var h: Node3D = Horse.new(1)
		h.free()
		var cart: Node3D = TownLife.horse_cart(people, rng)
		if cart:
			cart.free()
		for n in load("res://scripts/castle_folk.gd").BAILEY_PROPS:
			var p: Node3D = load("res://scripts/castle_folk.gd")._prop(String(n), 1.0)
			if p:
				p.free())
	cover.call("gold_mines", makers["gold_mines"][1], [["peasant", "", ""]])
	var rd_rows: Array = [["peasant", "", ""]]
	var rd_kinds: Array = []
	for kind in (rd.get("kinds", {}) as Dictionary).values():
		for spec in (kind as Dictionary).get("life", []) if kind is Dictionary else []:
			var who := String((spec as Dictionary).get("who", "folk"))
			if who == "animal":
				rd_kinds.append(String(spec.get("animal", "sheep")))
			elif who != "horse":
				rd_rows.append([String(spec.get("role", "peasant")), "", ""])
	rd_kinds.append_array(((rd.get("traffic", {}) as Dictionary).get("herd", {}) as Dictionary).get("beasts", ["cow"]))
	cover.call("roadside", makers["roadside"][1], rd_rows, func(rng: RandomNumberGenerator) -> void:
		var h: Node3D = Horse.new(1)
		h.free()
		beasts.call(rd_kinds).call(rng))
	cover.call("army", makers["army: every unit kind"][1], [["soldier", "adult", ""], ["peasant", "adult", ""]], func(rng: RandomNumberGenerator) -> void:
		var h: Node3D = Horse.new(1)
		h.mount(people.make(rng, "soldier", Color.BLUE, "adult"))
		h.free()
		for u in units:
			var row: Dictionary = Army._unit(String(u))
			load("res://scripts/army_visual.gd").soldier(String(row["asset"]), row, true))
	cover.call("people measures", makers["people measures (stale only)"][1], [], func(_rng: RandomNumberGenerator) -> void:
		for b in People._all_bodies():
			People._measure(String(b)))
	print("TICKET COVER PROBE: %s" % ("PASS" if fail == 0 else "FAIL (%d)" % fail))
	quit(1 if fail else 0)
