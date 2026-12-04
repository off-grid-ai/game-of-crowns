extends SceneTree
## Mac 2026-12-04: right after "Begin a New Chronicle", under "The realm is forming…", the game showed and called aloud
## a victory ("Glorious victory"); no battle of his had been fought. The realm had played behind the menu's forging card
## (its poll watched, so the bridge ran turns and the reign's first raid) and the view told what came of it.
## Checks: the world poll only peeks while the menu is up (bridge.gd world_path, held) and runs the realm once the King
## is in; a moment is told only then (moment_banner.gd heard), by every teller (main.gd _on_chronicle, battle_card.gd,
## and show itself); a new realm's first chronicle batch is its opening digest, not news (main.gd _on_realm_changed);
## the realm held from Begin until the loading card comes off and while the introduction plays from the menu
## (intro_story.gd holds, every step of Begin to the card's end walked: 0 polls run it); and the card's word is the word the herald says (ui.json moment.words against realm/tools/record_calls.sh).
## The bridge's half: bridge/tools/held_load_probe.mjs. Prints CHECK lines; exits 1 on a fail.
##   godot --headless --path realm -s res://tools/moment_hold_probe.gd

var fail := 0


func check(ok: bool, what: String) -> void:
	print("CHECK %s: %s" % [what, "pass" if ok else "FAIL"])
	if not ok:
		fail += 1


func _src(path: String) -> String:
	return FileAccess.get_file_as_string(path)


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	# The poll: a peek while the menu is up, the King's own poll once he is in.
	var bridge: Node = load("res://scripts/bridge.gd").new()
	var has_path := bridge.has_method("world_path") and "held" in bridge
	check(has_path, "bridge.gd has world_path and held (the menu's poll runs the realm otherwise)")
	if has_path:
		check(String(bridge.world_path()).contains("peek=1"), "a fresh view (the menu up) only peeks")
		bridge.held = false
		check(String(bridge.world_path()) == "/world", "the King in his realm: the poll runs it")
		bridge.held = true
		check(String(bridge.world_path()).contains("peek=1"), "the menu back (a new chronicle's forging card): only peeks")
	# Begin to the loading card's end (Mac 2026-12-04, the load gate: a season passed under the card, walls rose, two
	# towns grew): the menu's state step by step as main.gd and intro_story.gd move it, one poll a step, the loading
	# card's own peek (ViewTier.loading) left out so the hold alone must cover every step. 0 polls may run the realm.
	var Story: Script = load("res://scripts/intro_story.gd")
	var has_holds := has_path and Story.get_script_method_list().any(func(m): return String(m["name"]) == "holds")
	check(has_holds, "intro_story.gd has holds (the hold is let go when the menu hides, before the card is up)")
	if has_holds:
		var story = Story.new(null)
		var steps := [
			["the menu", true, func(): pass],
			["Begin: the forging card", true, func(): story._intro_due = true],
			["the realm arrives: the menu closes, the new realm not read yet", false, func(): pass],
			["the first read: the story deferred a frame", false, func(): story._intro_due = false; story._telling = true],
			["the story starts (the menu hidden under it)", false, func(): story._telling = true],
			["the loading card up", false, func(): pass],
			["the realm settling under the card", false, func(): pass],
		]
		var ran := PackedStringArray()
		for st in steps:
			(st[2] as Callable).call()
			bridge.held = story.holds(bool(st[1]))
			if not String(bridge.world_path()).contains("peek=1"):
				ran.append(String(st[0]))
		check(ran.is_empty(), "Begin to the card's end: 0 polls run the realm (ran at: %s)" % ", ".join(ran))
		story._telling = false  # the card off (intro.gd finished)
		bridge.held = story.holds(false)
		check(bridge.world_path() == "/world", "the card off: the King's poll runs the realm")
		story._back_to_menu = true  # the story watched from the menu
		story._telling = true
		bridge.held = story.holds(false)
		check(String(bridge.world_path()).contains("peek=1"), "the story watched from the menu: only peeks")
	bridge.free()
	var main_src := _src("res://scripts/main.gd")
	check(main_src.contains("bridge.held = story.holds(title.visible)") and main_src.count("_hold_bridge()") >= 4, "main.gd holds the bridge by intro_story.gd holds, at the menu, Begin, the close and the start")
	check(main_src.contains("story._telling = true"), "main.gd holds the realm through the frame before the story starts")
	var story_src := _src("res://scripts/intro_story.gd")
	var tell := story_src.find("func _tell_the_story")
	var play := story_src.find("main.intro.play(", tell)
	var held_at := story_src.find("main._hold_bridge()", story_src.find("main.intro.watching", tell))
	check(story_src.find("_telling = true", tell) > tell and held_at > tell and held_at < play, "the story holds the realm from its start (from the menu or as the loading card)")
	check(story_src.contains("_telling = false\n\t\tmain._hold_bridge()"), "the card's end lets the realm go (or keeps it held for the menu)")
	# A moment: never under the menu (or the loading card).
	var mb: Script = load("res://scripts/moment_banner.gd")
	var has_heard := mb.get_script_method_list().any(func(m): return String(m["name"]) == "heard")
	check(has_heard, "moment_banner.gd has heard (moments told under the loading card otherwise)")
	if has_heard:
		var fake := GDScript.new()
		fake.source_code = "extends Node\nvar title: CanvasLayer\n"
		fake.reload()
		var main: Node = fake.new()
		main.title = CanvasLayer.new()
		var ui := Node.new()
		var banner = mb.new(ui)
		main.title.visible = true
		check(not banner.heard(main), "the menu up (the forging card): no moment")
		main.title.visible = false
		check(banner.heard(main), "the King in his realm: moments told")
		check(_src("res://scripts/moment_banner.gd").contains("view_tier.gd\").loading"), "the loading card: no moment")
		main.title.free()
		main.free()
		ui.free()
	check(main_src.contains("ui.moment.heard(self)"), "main.gd _on_chronicle asks heard before a moment")
	check(_src("res://scripts/battle_card.gd").contains("moment.heard(main)"), "battle_card.gd tells no battle fought before play")
	var rc := main_src.find("func _on_realm_changed")
	var body := main_src.substr(rc, main_src.find("\nfunc ", rc + 5) - rc) if rc >= 0 else ""
	check(body.contains("_digest_done = false") and body.contains("_first_batch = []"), "a new realm's first chronicle batch is its digest, not news")
	# The card's word is the herald's (sound_v2 announce plays voice/events/<grade>.ogg).
	var words: Dictionary = preload("res://scripts/data.gd").value("ui", "moment.words", {})
	var said := {}
	for line in _src("res://tools/record_calls.sh").split("\n"):
		var p := line.split("|")
		if p.size() == 2 and words.has(p[0]):
			said[p[0]] = p[1]
	var norm := func(s: String) -> String: return s.to_lower().replace("!", "").replace(".", "").strip_edges()
	for grade in words:
		check(said.has(grade) and norm.call(String(said[grade])) == norm.call(String(words[grade])), "the %s card says what the herald calls (%s / %s)" % [grade, words[grade], said.get(grade, "none")])
	print("MOMENT HOLD %s" % ("PASS" if fail == 0 else "FAIL (%d)" % fail))
	quit(1 if fail else 0)
