extends RefCounted
## The intro story: when it is due (_intro_due, read as each world report comes
## in), and telling it (_tell_the_story): the houses and their seats handed to
## the storybook (intro.gd), with the menu, interface and map names stepped
## aside and the costly systems held still while it plays. Owned by main.gd,
## whose menu and world report set and read these.

const Main := preload("res://scripts/main.gd")
const Settings := preload("res://scripts/settings.gd")

var main: Main  # the realm that owns the story: its bridge, menu, interface and storybook
var _intro_due := false
var _opened_in_intro := false  # a chronicle was opened while the intro played: no menu after it
var _back_to_menu := false  # the intro was asked for from the menu: the menu comes back after it
var _telling := false  # the story is due or playing (main.gd _on_synced, until intro.gd finished): the realm held


## Whether the realm is held (bridge.gd held: its poll only peeks): while the menu is up, from Begin (the story due)
## until the loading card comes off (the story told), and while the story plays from the menu. Only then is the King
## in his realm (Mac 2026-12-04: a season passed between Begin and the card's end; the walls rose under the card).
func holds(title_visible: bool) -> bool:
	return title_visible or _intro_due or _telling


func _init(owner: Main) -> void:
	main = owner


## The realm's story as it stands: each house with its seat, told over stills,
## then a flight over the seats themselves.
func _tell_the_story() -> void:
	_telling = true
	var houses: Array = []
	var seats := {}
	for p in main.awareness.rec("players", []):
		houses.append(p["house"])
	for c in main.awareness.rec("cities", []):
		if c.get("capital", false):
			for p in main.awareness.rec("players", []):
				if int(p["id"]) == int(c["owner"]):
					seats[String(p["house"].get("name", ""))] = [String(c.get("title", c["name"])), Vector2(float(c["x"]), float(c["y"]))]
	Settings.set_value("seen_intro", true)
	# The intro has the screen to itself: the menu, the interface and the map's
	# names step aside while it plays (it may fly over the live realm), and come
	# back as they were when it ends.
	var was := [main.title.visible]
	_opened_in_intro = false
	main.title.visible = false
	main.ui.visible = false
	main.labels.visible = false
	# What the intro hides needn't run under it: the people, soldiers and their
	# animation, chatter, the camera's director and the map's names stop while it
	# covers the screen (they cost 50-150 ms a frame and made the story stutter
	# at 12-30 fps); the land, towns, fields and the bridge go on building.
	var held := []
	for n in [main.villagers, main.units, main.scenes, main.labels, main.director, main.get_node_or_null("AnimLOD"), main.get_node_or_null("Chatter")]:
		if n and n.process_mode != Node.PROCESS_MODE_DISABLED:
			held.append([n, n.process_mode])
			n.process_mode = Node.PROCESS_MODE_DISABLED
	main.intro.finished.connect(func():
		# One a frame: all six woken in the same frame met every body and mind added under the intro at once
		# (anim_lod 97-169 ms, render 243 ms on the frame the card lifted; audit 2026-12-05).
		for h in held:
			if is_instance_valid(h[0]):
				h[0].process_mode = h[1]
				await preload("res://scripts/perf_tools.gd").next_frame(&"intro.resume")
	, CONNECT_ONE_SHOT)
	main.intro.finished.connect(func():
		# The menu comes back only if no chronicle was opened meanwhile; the
		# interface follows the one rule (shown whenever the menu isn't), not
		# what was on screen when the intro began (a new realm began from the
		# menu, which left the interface hidden after the intro).
		main.title.visible = (was[0] or _back_to_menu) and not _opened_in_intro
		_back_to_menu = false
		main.ui.visible = not main.title.visible and not main._shot.has("clean")
		main.labels.visible = main.ui.visible
		_telling = false
		main._hold_bridge()  # the card off: the King's poll runs the realm; the menu back: still only peeking
		# The King is in his realm now; the first court may sit (Reigns' first card).
		if main.ui.visible:
			# The crowning: the castle, the royal standard rising, the bells, his name (crowning.gd);
			# once a reign, on the King's first landing (the bridge owns it: meta.firstCourt), not every load.
			main.bridge.opening("realm", func(first: bool):
				var Crowning := preload("res://scripts/crowning.gd")
				if first and Crowning.on():
					var c = Crowning.new(main)
					main.add_child(c)
					c.play()), CONNECT_ONE_SHOT)
	main.intro.watching = _back_to_menu
	# Under the story the King isn't in his realm: the poll only peeks (bridge.gd world_path), as under the menu, so the
	# realm plays nothing behind it, from the menu or as the loading card.
	main._hold_bridge()
	main.intro.play(houses, seats)
