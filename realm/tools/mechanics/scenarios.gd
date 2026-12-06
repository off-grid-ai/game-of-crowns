extends SceneTree
## The game's mechanics as scenarios (docs/perf/GATE.md pre-step; REPORT M2, M7, M10): headless, no drawn Godot.
##   cd realm && godot --headless --path . -s tools/mechanics/scenarios.gd
## Prints one PASS / FAIL / SKIP line per check, then "mechanics: N failures". Exit 1 on any failure; an abort after
## the last line (code 134, the old quit crash) is a failure too (perf_gate.sh).
##
##   vocab     data/happenings.json loads, and every kind realm code posts (Happen.post/seen, the awareness bus's
##             emit, the bridge's minds witness, Danger.raise) is in it
##   danger    a fire posted makes Danger.should_flee answer near it and stay quiet far off (if danger.gd exists)
##   rout      the bridge's battle payload (battles.js fields: morale, heart, routing, routAt) read by the field
##             (army_field.gd heart_of) scales blows only; while battle.json field.rout.enabled is false (Mac's rule:
##             "no fleeing, fight to the death") no host breaks, whatever its heart or the bridge's routing. The kept
##             (off) rule still matches the bridge's one rout rule (hosts.js routs) were it ever enabled
##   happen    happen.gd forwards danger kinds to Danger (siege and storm among them, the bridge's hostile news through
##             it: one entry per event), keeps quiet ones off it, resolves aliases, reaches in units
##   clocks    the mechanics' files keep game time on WorldClock (Time.get_ticks_msec only in prints and probes)
##   quit      no cache (cache.gd) keeps a lambda: kept in a static to the engine's last teardown, one crashed every
##             quit with "double free or corruption" (2026-12-06, docs in cache.gd)

const Happen := preload("res://scripts/happen.gd")
const Data := preload("res://scripts/data.gd")
const WorldClock := preload("res://scripts/world_clock.gd")
const SceneKinds := preload("res://scripts/scene_kinds.gd")

var fails := 0


func check(scenario: String, what: String, ok: bool, detail := "") -> void:
	print("%s %s: %s%s" % ["PASS" if ok else "FAIL", scenario, what, (" (" + detail + ")") if detail != "" else ""])
	if not ok:
		fails += 1


func skip(scenario: String, why: String) -> void:
	print("SKIP %s: %s" % [scenario, why])


func _initialize() -> void:
	_vocab()
	_danger()
	_rout()
	_happen()
	_clocks()
	_teardown()
	print("mechanics: %d failures" % fails)
	quit(1 if fails > 0 else 0)


# --- vocab ---------------------------------------------------------------------------------------------------

func _vocab() -> void:
	var kinds := Happen.kinds()
	check("vocab", "data/happenings.json loads with kinds", not kinds.is_empty(), "%d kinds" % kinds.size())
	var bad := PackedStringArray()
	for k in kinds:
		var r: Variant = kinds[k]
		if not (r is Dictionary) or not (r as Dictionary).has("reach_m") or not ((r as Dictionary).get("moves") is Dictionary):
			bad.append(String(k))
	check("vocab", "every kind has reach_m and moves", bad.is_empty(), ", ".join(bad))
	var pats: Array[RegEx] = []
	for p in [
		"Happen\\.(?:post|seen)\\(\\s*\"([a-z_]+)\"",
		"(?:awareness|store\\(\\)|get_meta\\(\"awareness\"\\)|\\baw)\\.emit\\(\\s*\"([a-z_]+)\"",
		"minds_witness\\(\\{[^\\n]*\"kind\":\\s*\"([a-z_]+)\"",
		"seen\\.append\\(\\[\\s*\"([a-z_]+)\"",
		"Danger\\.raise\\(\\s*\"([a-z_]+)\"",
	]:
		var rx := RegEx.new()
		rx.compile(p)
		pats.append(rx)
	var used := {}  # kind -> first "file:line" posting it
	for f in _scripts("res://scripts"):
		var lines := FileAccess.get_file_as_string(f).split("\n")
		for i in lines.size():
			for rx in pats:
				for m in rx.search_all(lines[i]):
					var kind := Happen.canon(m.get_string(1))
					if not used.has(kind):
						used[kind] = "%s:%d" % [f.get_file(), i + 1]
	var missing := PackedStringArray()
	for kind in used:
		if not kinds.has(kind):
			missing.append("%s (%s)" % [kind, used[kind]])
	check("vocab", "every kind realm code posts is in the vocabulary", missing.is_empty() and not used.is_empty(),
		("missing: " + ", ".join(missing)) if not missing.is_empty() else "%d kinds posted: %s" % [used.size(), ", ".join(PackedStringArray(used.keys()))])
	var unstaged := PackedStringArray()
	for kind in SceneKinds.KINDS:
		if not kinds.has(Happen.canon(kind)):
			unstaged.append(kind)
	if not unstaged.is_empty():
		print("NOTE vocab: scene kinds (scene_kinds.gd) not in the vocabulary: %s" % ", ".join(unstaged))


func _scripts(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".gd"):
			out.append(dir.path_join(f))
	for sub in d.get_directories():
		out.append_array(_scripts(dir.path_join(sub)))
	return out


# --- danger --------------------------------------------------------------------------------------------------

func _danger() -> void:
	var D: Object = Happen.danger()
	if D == null:
		skip("danger", "realm/scripts/danger.gd not present (danger_stub_note.txt)")
		return
	if D.has_method("clear"):
		D.call("clear")
	var at := Vector3(100.0, 0.0, 100.0)
	Happen.post("fire", at, "", 1.0, "scenario:fire")
	var reach := Happen.reach("fire")
	var near: Variant = D.call("should_flee", at + Vector3(reach * 0.3, 0.0, 0.0), 0.5)
	var far: Variant = D.call("should_flee", at + Vector3(reach * 20.0 + 50.0, 0.0, 0.0), 0.5)
	check("danger", "a fire makes should_flee answer near it", _some(near), str(near))
	check("danger", "and stay quiet far off", not _some(far), str(far))
	var threats: Variant = D.call("threats_near", at)
	check("danger", "threats_near sees the fire", _some(threats), str(threats))
	if D.has_method("clear"):
		D.call("clear")


## Whether Danger's answer says "yes": a non-empty Array/Dictionary, true, or a point that is not INF/ZERO.
static func _some(v: Variant) -> bool:
	if v is Array:
		return not (v as Array).is_empty()
	if v is Dictionary:
		return not (v as Dictionary).is_empty()
	if v is bool:
		return v
	if v is Vector3:
		return v != Vector3.INF and v != Vector3.ZERO
	return v != null


# --- rout ----------------------------------------------------------------------------------------------------

func _rout() -> void:
	var Field: GDScript = load("res://scripts/army_field.gd")
	# The payload as bridge/battles.js fields sends it: [beaten, victors]; the field's sides are [victors, beaten].
	var s := {"x": 3, "y": 4, "owner": 2, "victor": 5, "men": [600, 900], "kinds": [["Pikemen"], ["Knights"]],
		"morale": [0.25, 0.9], "heart": [0.6, 1.4], "routing": [true, false], "routAt": {"morale": 0.3, "share": 0.5}}
	var h: Dictionary = Field.heart_of(s)
	check("rout", "payload morale read in field order [victors, beaten]", is_equal_approx(h["morale"][0], 0.9) and is_equal_approx(h["morale"][1], 0.25), str(h["morale"]))
	check("rout", "payload heart (blow multiplier) read", is_equal_approx(h["heart"][0], 1.4) and is_equal_approx(h["heart"][1], 0.6), str(h["heart"]))
	check("rout", "payload routing read", h["routing"] == [false, true], str(h["routing"]))
	check("rout", "payload thresholds (routAt) read", is_equal_approx(h["rout_below"], 0.3) and is_equal_approx(h["rout_share"], 0.5), "%s %s" % [h["rout_below"], h["rout_share"]])
	# Other shapes the bridge may use.
	var h2: Dictionary = Field.heart_of({"owner": 2, "victor": 5, "morale": {"beaten": 0.4, "victor": 0.8}, "routed": 3})
	check("rout", "dictionary morale and a routed count read", is_equal_approx(h2["morale"][1], 0.4) and is_equal_approx(h2["morale"][0], 0.8) and h2["routing"][1], str(h2))
	var h3: Dictionary = Field.heart_of({"owner": 2, "victor": 5, "sides": [{"house": 5, "morale": 0.7}, {"house": 2, "morale": 0.2, "routing": true}]})
	check("rout", "per-side cards read", is_equal_approx(h3["morale"][0], 0.7) and is_equal_approx(h3["morale"][1], 0.2) and h3["routing"] == [false, true], str(h3))
	var h4: Dictionary = Field.heart_of({"owner": 2, "victor": 5})
	check("rout", "no morale sent reads as not sent", is_nan(float(h4["morale"][0])) and is_nan(float(h4["rout_below"])), str(h4))
	# Fight to the death (Mac 2026-11-17, restated 2026-12-05): rout is off by data, and nothing in the field acts on
	# the bridge's routing: a host at no heart, flagged routing and most of it fallen, still never breaks.
	var enabled: bool = bool(Data.value("battle", "field.rout.enabled", true))
	check("rout", "battle.json field.rout.enabled is false (fight to the death)", not enabled and not Field.rout_enabled())
	if not enabled:
		var f: Node3D = Field.new(null, "0")
		f.set("_heart_now", PackedFloat32Array([0.01, 0.01]))
		f.set("_standing", PackedInt32Array([50, 50]))
		f.set("_start_men", PackedInt32Array([1000, 1000]))
		f.set("_routing", [true, true])
		f.call("_rout_check")
		f.call("_rout", 0)
		f.call("_rout", 1)
		var reg := {"node": null}
		f.call("_rout_in", reg)
		f.call("_flee", reg, 1.0)
		check("rout", "no field rout while disabled: no side breaks at heart 0.01, routing, 95% fallen", f.get("_routed") == [false, false], str(f.get("_routed")))
		check("rout", "no field rout while disabled: a regiment told to flee keeps its place (no cells.drop, no run)", not reg.has("flee_to") and not reg.has("cell_men"), str(reg.keys()))
		f.free()
	# The kept rule (off): with no decay the field's breaks is the bridge's routs (morale < routAt.morale, or routAt.share lost).
	var agree := true
	var where := ""
	for m in [0.0, 0.1, 0.29, 0.3, 0.31, 0.5, 0.8, 1.0]:
		for lost in [0.0, 0.2, 0.49, 0.5, 0.7, 1.0]:
			var bridge_routs: bool = m < 0.3 or lost >= 0.5
			var now: float = Field.morale_now(m, roundi(1000.0 * (1.0 - lost)), 1000, 0.0)
			var field_breaks: bool = Field.breaks(now, lost, false, 0.3, 0.5, 0.1)
			if bridge_routs != field_breaks:
				agree = false
				where = "morale %.2f lost %.2f: bridge %s, field %s" % [m, lost, bridge_routs, field_breaks]
	check("rout", "with no decay the field breaks exactly when the bridge's rule routs", agree, where)
	# The decay (the realm's one addition): a host at 0.45 holds unhurt and breaks as its fallen wear it under 0.3.
	var decay := float(Data.value("battle", "field.combat.morale.decay", 0.5))
	var whole: float = Field.morale_now(0.45, 1000, 1000, decay)
	var worn: float = Field.morale_now(0.45, 300, 1000, decay)
	check("rout", "a 0.45 host holds unhurt", not Field.breaks(whole, 0.0, false, 0.3, 0.5), "%.3f" % whole)
	check("rout", "its fallen wear it down (decay %.2f)" % decay, worn < whole and worn < 0.3, "%.3f" % worn)
	check("rout", "a host the bridge says routs breaks after a brief clash", Field.breaks(0.9, 0.15, true, 0.3, 0.5, 0.1) and not Field.breaks(0.9, 0.05, true, 0.3, 0.5, 0.1))
	var k: Dictionary = Data.value("battle", "field.combat.morale", {})
	check("rout", "equal hearts fight at the tuned pace (1.0)", is_equal_approx(Field.blow_heart(0.7, 0.7, k), 1.0))
	check("rout", "a starving host hits softer than a fed one", Field.blow_heart(0.3, 0.9, k) < 1.0 and Field.blow_heart(0.9, 0.3, k) > 1.0)
	# The kept (off) path: minds.regiment has a flee state the rout event leads to, its methods on the field.
	var mind: Dictionary = Data.value("army", "minds.regiment", {})
	var flee: Dictionary = (mind.get("states", {}) as Dictionary).get("flee", {})
	check("rout", "minds.regiment: rout leads to flee", String((mind.get("any", {}) as Dictionary).get("rout", "")) == "flee" and not flee.is_empty(), str(mind.get("any")))
	var names := PackedStringArray()
	for meth in Field.get_script_method_list():
		names.append(String(meth["name"]))
	var gone := PackedStringArray()
	for key in ["enter", "tick", "exit"]:
		if flee.has(key) and not names.has(String(flee[key])):
			gone.append(String(flee[key]))
	check("rout", "flee's methods exist on army_field.gd", gone.is_empty() and names.has("_rout"), ", ".join(gone))


# --- happen --------------------------------------------------------------------------------------------------

func _happen() -> void:
	var unit_m := float(Data.value("happenings", "unit_m", Happen.UNIT_M))
	var battle: Dictionary = Happen.row("battle")
	check("happen", "reach in game units (reach_m over unit_m)", is_equal_approx(Happen.reach("battle"), float(battle.get("reach_m", 0.0)) / unit_m), "%.2f" % Happen.reach("battle"))
	check("happen", "fire, battle, rout are danger kinds", Happen.is_danger("fire") and Happen.is_danger("battle") and Happen.is_danger("rout"))
	check("happen", "feast and built are not", not Happen.is_danger("feast") and not Happen.is_danger("built"))
	check("happen", "siege and storm are danger kinds (folk run from them)", Happen.is_danger("siege") and Happen.is_danger("storm") and Happen.reach("siege") > 0.0 and Happen.reach("storm") > 0.0, "%.1f %.1f" % [Happen.reach("siege"), Happen.reach("storm")])
	var aw_src := FileAccess.get_file_as_string("res://scripts/awareness.gd")
	var news_at := aw_src.find("func _reduce_news")
	var news_body := aw_src.substr(news_at, aw_src.find("\nfunc ", news_at + 10) - news_at) if news_at >= 0 else ""
	check("happen", "hostile news from the bridge goes through Happen.post (awareness.gd _reduce_news)", news_body.contains("Happen.post(kind, at, house"), "")
	var aliases: Variant = Data.value("happenings", "aliases", {})
	if aliases is Dictionary and not (aliases as Dictionary).is_empty():
		var a: String = (aliases as Dictionary).keys()[0]
		check("happen", "aliases resolve (%s)" % a, Happen.canon(a) == String(aliases[a]), Happen.canon(a))
	var D: Object = Happen.danger()
	if D != null and D.has_method("clear"):
		D.call("clear")
	var before := Happen.to_danger
	Happen.post("feast", Vector3(10, 0, 10))
	check("happen", "a quiet kind is posted but not raised as danger", Happen.last_kind == "feast" and Happen.to_danger == before)
	check("happen", "posts are stamped on the world clock", Happen.last_ms == WorldClock.msec())
	Happen.post("battle", Vector3(40, 0, 40), "", -1.0, "scenario:battle")
	if D == null:
		skip("happen", "danger.gd not present: forwarding not observable beyond the count")
		check("happen", "no Danger, nothing counted as forwarded", Happen.to_danger == before)
	else:
		check("happen", "a danger kind is forwarded to Danger.raise", Happen.to_danger == before + 1)
		var t: Variant = D.call("threats_near", Vector3(40, 0, 40))
		check("happen", "Danger holds the battle where it was posted", _some(t) and str(t).contains("battle"), str(t))
		Happen.post("rout", Vector3(-40, 0, -40), "", 0.8, "scenario:rout")
		check("happen", "a rout is forwarded too", Happen.to_danger == before + 2 and _some(D.call("should_flee", Vector3(-40, 0, -40), 0.5)))
		# A town's siege told twice (the bridge's news and the camp's alarm share "siege:<city>"): one Danger entry.
		Happen.post("siege", Vector3(80, 0, -80), "", -1.0, "siege:7")
		Happen.post("siege", Vector3(80, 0, -80), "", -1.0, "siege:7")
		var sieges: Array = (D.call("threats_near", Vector3(80, 0, -80)) as Array).filter(func(t): return String(t["kind"]) == "siege")
		check("happen", "a siege raises Danger once per event", sieges.size() == 1 and _some(D.call("should_flee", Vector3(80, 0, -80), 0.5)), str(sieges))
		if D.has_method("clear"):
			D.call("clear")


# --- clocks --------------------------------------------------------------------------------------------------

func _clocks() -> void:
	var rx := RegEx.new()
	rx.compile("Time\\.get_ticks_msec\\(\\)")
	var bad := PackedStringArray()
	for f in ["res://scripts/happen.gd", "res://scripts/army_field.gd", "res://scripts/army_mind.gd"]:
		var lines := FileAccess.get_file_as_string(f).split("\n")
		for i in lines.size():
			var code := lines[i].split("#", true, 1)[0]
			if rx.search(code) != null and not code.contains("print("):
				bad.append("%s:%d" % [f.get_file(), i + 1])
	check("clocks", "game timers in the mechanics' files read WorldClock (wall clock only in prints)", bad.is_empty(), ", ".join(bad))


# --- quit ----------------------------------------------------------------------------------------------------

func _teardown() -> void:
	var Cache: GDScript = load("res://scripts/cache.gd")
	var makers := 0
	for f in _scripts("res://scripts"):  # every script that makes a cache, loaded: its static initialiser makes them
		var src := FileAccess.get_file_as_string(f)
		if src.contains("Cache.make(") or src.contains("cache.gd\").make("):
			load(f)
			makers += 1
	var lambdas := PackedStringArray()
	var caches: Array = Cache.call("_every")
	for c: RefCounted in caches:
		for p in ["_held", "_dropped", "_stale"]:
			if Cache.call("is_lambda", c.get(p)):
				lambdas.append("%s %s" % [c.get("name"), p.trim_prefix("_")])
	check("quit", "no cache keeps a lambda past its script (held, dropped, stale are named functions)", lambdas.is_empty() and not caches.is_empty(),
		("lambdas: " + ", ".join(lambdas)) if not lambdas.is_empty() else "%d caches from %d scripts" % [caches.size(), makers])
