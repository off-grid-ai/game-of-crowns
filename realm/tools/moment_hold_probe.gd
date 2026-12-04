extends SceneTree
## Mac 2026-12-04: right after "Begin a New Chronicle", under "The realm is forming…", the game showed and called aloud
## a victory ("Glorious victory"); no battle of his had been fought. The realm had played behind the menu's forging card
## (its poll watched, so the bridge ran turns and the reign's first raid) and the view told what came of it.
## Checks: the world poll only peeks while the menu is up (bridge.gd world_path, held) and runs the realm once the King
## is in; a moment is told only then (moment_banner.gd heard), by every teller (main.gd _on_chronicle, battle_card.gd,
## and show itself); a new realm's first chronicle batch is its opening digest, not news (main.gd _on_realm_changed);
## the introduction watched from the menu holds the realm too (intro_story.gd); and the card's word is the word the herald says (ui.json moment.words against realm/tools/record_calls.sh).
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
	bridge.free()
	var main_src := _src("res://scripts/main.gd")
	check(main_src.contains("bridge.held = title.visible"), "main.gd ties the bridge's hold to the menu")
	# The introduction watched from the menu: the realm held under it, and the hold put back as the menu is when it ends.
	var story_src := _src("res://scripts/intro_story.gd")
	var tell := story_src.find("func _tell_the_story")
	var play := story_src.find("main.intro.play(", tell)
	var held_at := story_src.find("main.bridge.held = _back_to_menu", tell)
	check(held_at > tell and held_at < play, "the introduction watched from the menu only peeks (intro_story.gd holds the bridge before it plays)")
	check(story_src.contains("main.bridge.held = main.title.visible"), "the introduction's end puts the hold back as the menu is")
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
