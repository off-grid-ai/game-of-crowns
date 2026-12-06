extends Node3D
## Wires the realm together: bridge (Freeciv) -> terrain, towns, units, UI.
## Also owns the sky, sun and the day/night cycle.
##
## Screenshot mode, for checking the look without a person at the screen:
##   godot --path realm -- --shot=out.png [--wait=8] [--cam=x,z,distance,yaw] [--town]

static var DAY_SECONDS: float = preload("res://scripts/data.gd").num("weather", "day_seconds", 240.0)  # a day, dawn to dawn (TUNING.md)

var awareness: Node  # awareness.gd: the realm and town scopes, and the news bus
var bridge: Node
var terrain: Node3D
var towns: Node3D
var ruins: Node3D  # ruins.gd
var units: Node3D
var rig: Node3D
var ui: CanvasLayer
var villagers: Node3D
var title: CanvasLayer
var roads: Node3D
var countryside: Node3D
var land_use: Node3D  # the land the towns work, from Freeciv's worked map (land_use.gd)
var scenes: Node3D
var director: Node
var sun: DirectionalLight3D
var env: Environment

var _houses := {}  # player id -> house dict
var labels: CanvasLayer  # town names on the map
var intro: CanvasLayer  # the storybook at the start of a reign
var lore: CanvasLayer  # the book of the realm's houses and people
var sound: Node  # soundscape.gd
var _heard_at := 0.0
var control: Node3D  # walking as a character
var mic: Node  # speaking instead of typing
var interior: CanvasLayer  # inside a building
var _selected := -1
var _time_of_day := 0.36
const NewsActions := preload("res://scripts/news_actions.gd")  # the matters' "send your host" answer (defend)
const Awareness := preload("res://scripts/awareness.gd")  # the realm's rules as the bridge sends them (season length, bands)
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand
const Real := preload("res://scripts/realistic.gd")  # the world's models (warm: read ahead on worker threads)
const Data := preload("res://scripts/data.gd")  # the view's tunables (realm/data/*.json)
const ShotHarness := preload("res://scripts/shot_harness.gd")
var shots := ShotHarness.new(self)  # the test-and-film harness (shot_harness.gd): the flags and the shots
var _shot: Dictionary:  # the command-line flags, read here wherever a test shot differs from play
	get:
		return shots._shot
	set(v):
		shots._shot = v
const News := preload("res://scripts/news.gd")
const Juice := preload("res://scripts/juice.gd")  # juice's numbers (data/juice.json)
var news := News.new(self)  # the player's news (news.gd): the chip, the Watch offer, the edge arrow, Space
const Overview := preload("res://scripts/overview.gd")
var over := Overview.new(self)  # the realm's painted map, the far view (overview.gd)
const PerfTools := preload("res://scripts/perf_tools.gd")
var perf := PerfTools.new(self)  # the dev measuring aids (perf_tools.gd): perf.log, --budget, GOC_LOOK
const IntroStory := preload("res://scripts/intro_story.gd")
var story := IntroStory.new(self)  # the intro story (intro_story.gd): when it is due, and telling it
var _music_dark := false  # juice: the music turned dark by the realm's tension (with its lower mark to settle)
var order_at := [Vector3.INF, -1]  # juice: where the King's own order lands, and the frame its result was told there
var barks: Node = null  # every click answers (barks.gd)
const Walking := preload("res://scripts/walking.gd")
var walking := Walking.new(self)  # walking as a character (walking.gd): control, mic, interiors, the King
var _framed := false
var _court_turn := -1
var _court_at := 0  # msec of the last /court fetch (U12)
const COURT_POLL_MS := 3000  # while the court sits: its matters fetched this often at most (U12)
# "While you were away": the last chronicle entry you saw, per reign, kept
# between sessions; the first chronicle batch is held until the reign is known.
const SEEN_FILE := "user://seen.json"
const DIGEST_KINDS := ["death", "succession", "marriage", "rebellion", "betrayal", "city_transferred", "city_destroyed", "civil_war", "raid", "alliance", "battle", "reign_end", "crown"]
var _seen := {}
var _reign_id := ""
var _first_batch: Array = []
var _digest_done := false
var _world_turn := 0
## The season the land shows: the realm's own (the mirror's), the same one the
## date and the court speak of. Each change settles over a quarter of a season
## (SEASON_SETTLE), then holds, so the land turns without flickering.
func look_season() -> String:
	if _shot.has("season"):
		return String(_shot["season"])
	var mirror := String(awareness.realm.get_var(&"season", "", false)) if awareness else ""
	var now := mirror if mirror != "" else String(awareness.rec("date", {}).get("season", "summer"))
	# A film keeps the first season it sees for the whole run: a test reign's seasons turn in a minute, and
	# batch 7's fire launch flipped winter, spring and summer mid-shot, the snow gone at a stroke.
	if _film():
		if _film_season == "":
			_film_season = now
		return _film_season
	return now


## How long the land takes to settle into a new season: a quarter of the realm's season.
func season_settle() -> float:
	return maxf(2.0, Awareness.season_seconds / 4.0)


var _snowed := -1  # town count when the season was last laid on them
var _film_season := ""  # the season a film holds (look_season)
var _film_snap := false  # a film's new shot: its season laid at once, not settled over a quarter season


## A film framing a new shot (autoplay's framing steps): the land takes the realm's season as it is now and holds
## it through the shot, laid at once. Held for the whole run, as it was, the land kept the first season a launch
## saw: batch 8b painted-melee stood in deep snow under "Spring of 314 AC" (the test reign had turned during its
## 82 s wait).
func film_reseason() -> void:
	_film_season = ""
	_film_snap = true


## A film holding a season of its own (autoplay's field step): the land and its leaves take `season`, laid at once,
## and the fields' year with them (countryside.gd hold_season), so the field's season and the trees round it agree
## (g28 seasons: "field autumn" turned the crops alone, the woods and the towns' trees stayed summer green).
func film_hold(season: String, t: float) -> void:
	preload("res://scripts/countryside.gd").hold_season(season, t)
	_film_season = season
	_film_snap = true


func _ready() -> void:
	shots._parse_args()
	if _film():
		shots._capture_quality()
		# A render is not the game: say so on its window, so a still being drawn
		# without the interface is never mistaken for the game losing its panels.
		DisplayServer.window_set_title("Game of Crowns: rendering a still (not the game)")
	else:
		# Godot's debug build (the one we run) puts " (DEBUG)" after the name, and no
		# project setting turns it off: the window shows the game's name alone.
		DisplayServer.window_set_title(String(ProjectSettings.get_setting("application/config/name")))
	# Started from a shell, macOS opens the window behind whatever is in front:
	# bring it forward so the game is never hidden on launch. A test shot stays
	# behind, so it never jumps in front of what you're doing.
	if not _shot.has("path"):
		DisplayServer.window_move_to_foreground()
	# Full screen at the screen's own resolution from the first frame (project.godot window/size/mode; Mac 2026-11-20:
	# "render at the resolution of the screen always, like the big studios"): set at start-up, not after, so a desktop
	# with no window manager (the workstation) takes it too. Screenshot runs stay windowed so they don't take over.
	if _shot.has("path"):
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		# Screenshot runs keep out of the way: the window sits almost entirely off
		# the bottom-right of the screen, never takes focus, and still renders in full.
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
		# Its sliver stays above other windows: covered over, macOS stops
		# drawing it and a film run stalls waiting on the screen.
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, true)
		var screen := DisplayServer.screen_get_usable_rect()
		DisplayServer.window_set_position(screen.end - Vector2i(24, 24))
	_apply_icon()
	preload("res://scripts/keys.gd").apply()  # every key as an Input Map action, with your changes
	shots._hand()  # a test aid for playing by hand from outside (GOC_HAND=<dir>): off in play
	_load_ui_scale()
	# The startup order, its one place: the window and a cover first, drawn before anything heavy is made, then each
	# setup step with a frame between, so the OS never sees the main thread held at launch ("application not
	# responding", Mac 14 Nov) and perf.log's LOAD lines show what each step took (PerfTools.mark).
	set_process_input(false)
	var cover := _boot_cover()
	await _boot_step("window")
	await _boot_step("window drawn")
	_setup_environment()
	await _boot_step("environment")
	terrain = preload("res://scripts/terrain.gd").new()
	terrain.ground_changed.connect(_on_ground_changed)
	add_child(terrain)
	towns = preload("res://scripts/towns.gd").new()
	towns.terrain = terrain
	add_child(towns)
	Ground.towns = towns  # the one answer to where a body may stand
	Ground.terrain = terrain
	# The towns' models and the dressing's meshes are read when a town first asks (Real._begin, Dressing: on the loader
	# threads, never waited on): W15, 2026-12-05, reading them all ahead held ~0.8 GB of video memory at the title with
	# none of them on screen, and the town pan without the warm-ups had fewer slow frames (>50 ms 3.6% -> 0.4%).
	# GOC_WARM=1 (probe runs only) reads them ahead as before, for an A/B.
	if PerfTools.probing and OS.get_environment("GOC_WARM") == "1":
		Real.warm()
		preload("res://scripts/dressing.gd").warm()
	# The bodies, horses, beasts, props and troops are read when a maker asks for them (its own ticket, assets.gd):
	# reading them all at boot held ~1.4 GB of video memory at the title (W15, 2026-12-05). The people's one baked library
	# of moves is still read ahead (tools/anim_library_bake.gd).
	if PerfTools.probing and OS.get_environment("GOC_WARM") == "1":
		preload("res://scripts/scene_cache.gd").warm()
	preload("res://scripts/people.gd").warm()
	preload("res://scripts/shader_warm.gd").start(self)  ## every material drawn once behind the card (shader_warm.gd)
	await _boot_step("land and towns set up")
	ruins = preload("res://scripts/ruins.gd").new()  # what war leaves on the land
	ruins.terrain = terrain
	add_child(ruins)
	roads = preload("res://scripts/roads.gd").new()
	roads.terrain = terrain
	add_child(roads)
	add_child(preload("res://scripts/nav_world.gd").new())  # the realm's one navigation (nav_world.gd), started once the land is built
	land_use = preload("res://scripts/land_use.gd").new()
	land_use.name = "LandUse"
	land_use.main = self
	add_child(land_use)
	countryside = preload("res://scripts/countryside.gd").new()
	countryside.terrain = terrain
	countryside.roads = roads
	countryside.land_use = land_use
	add_child(countryside)
	scenes = preload("res://scripts/scenes.gd").new()
	scenes.terrain = terrain
	add_child(scenes)
	var traffic := preload("res://scripts/traffic.gd").new()  # who is on the roads, from the realm's state
	traffic.name = "Traffic"
	traffic.terrain = terrain
	traffic.scenes = scenes
	add_child(traffic)
	await _boot_step("roads, countryside, scenes")
	units = preload("res://scripts/units.gd").new()
	units.terrain = terrain
	add_child(units)
	await _boot_step("units set up")
	var anim_lod := preload("res://scripts/anim_lod.gd").new()
	anim_lod.name = "AnimLOD"
	add_child(anim_lod)
	var spacing := preload("res://scripts/spacing.gd").new()  # no two on one spot, nobody a statue (spacing.gd)
	spacing.name = "Spacing"
	add_child(spacing)
	rig = preload("res://scripts/camera_rig.gd").new()
	rig.terrain = terrain
	rig.towns = towns  # so the camera keeps above roofs
	add_child(rig)
	_keep_running(rig)
	rig.clicked.connect(_on_ground_clicked)
	preload("res://scripts/view_tier.gd").apply(self)  # how much of each place is alive, by the lens (one decider)
	villagers = preload("res://scripts/villagers.gd").new()
	villagers.terrain = terrain
	villagers.towns = towns
	villagers.land_use = land_use
	villagers.rig = rig
	add_child(villagers)
	await _boot_step("camera and villagers set up")
	if _shot.has("path"):
		# Test shots: is everyone where a body can be (checks.gd).
		var checks = preload("res://scripts/checks.gd").new()
		checks.terrain = terrain
		checks.towns = towns
		checks.systems = {"scenes": scenes, "units": units, "villagers": villagers}
		add_child(checks)
	ui = preload("res://scripts/ui.gd").new()
	add_child(ui)
	_keep_running(ui)
	await _boot_step("interface")
	# The houses' schemes, marked on the way between their seats (scheme_marks.gd).
	var schemes := preload("res://scripts/scheme_marks.gd").new()
	schemes.main = self
	add_child(schemes)
	# A person in the street, on hover: their trade and what's on their mind (folk_tip.gd).
	var tip := preload("res://scripts/folk_tip.gd").new()
	tip.main = self
	ui.add_child(tip)
	# A town or a host on hover, from further out: its name, whose, what is happening there (map_tip.gd).
	var map_tip := preload("res://scripts/map_tip.gd").new()
	map_tip.main = self
	map_tip.folk = tip
	ui.add_child(map_tip)
	ui.focus_house.connect(_focus_house)
	ui.home_view.connect(func(): _home_view())
	ui.camera_nudge.connect(rig.nudge)
	ui.ledger_opened.connect(func(): bridge.ledger(func(rows):
		var by_name := {}
		for pid in _houses:
			var h: Dictionary = _houses[pid]
			if not h.get("wild", false) and not h.get("crown", false):
				by_name[String(h.get("name", ""))] = h
		ui.show_ledger(rows if rows is Array else [], by_name)))
	ui.character_form.connect(func(hid):
		bridge.character_options(func(opts): ui.show_character_form(hid, String(_houses.get(hid, {}).get("name", "the house")), opts if opts is Dictionary else {})))
	ui.character_created.connect(func(spec):
		bridge.create_character(spec, func(code, d):
			ui.toast(("%s enters the service of the house." % spec["name"]) if code == 200 else String(d.get("error", "That failed.")))
			if code == 200:
				ui.house_opened.emit(int(spec["house"]))))
	intro = preload("res://scripts/intro.gd").new()
	# What the camera opens on standing (the land round it, the towns on screen and their life, the armies placed); the
	# rest of the realm streams in behind as it is played, loaded from the bake (Mac 2026-11-20: "most games just render
	# what's around them"). The card waited for every town, road and field in the realm: ~33 s after Continue.
	var stands := func(): return terrain.built and not terrain.chunks_loading() and towns != null and towns.settled() and units != null and units.placed and preload("res://scripts/scene_cache.gd").done()
	intro.ready_check = stands
	# The towns load whole from the bake, never built here (Mac 2026-11-20: "there should not be any towns rising"):
	# the card says the realm is loading, no count of towns.
	intro.forming = func() -> String: return "The realm is forming…"
	add_child(intro)
	_keep_running(intro)
	intro.finished.connect(_hold_world)  # a realm saved paused holds once it is shown
	lore = preload("res://scripts/lore.gd").new()
	ui.royal_edited.connect(func(spec):
		bridge.write_royal(spec, func(code, d):
			ui.toast(("%s is written." % spec["name"]) if code == 200 else String((d if d is Dictionary else {}).get("error", "That failed.")))
			if code == 200:
				lore.refresh()))
	lore.town_opened.connect(func(title):
		for c in awareness.rec("cities", []):
			if String(c.get("title", c.get("name", ""))) == title:
				_focus_city(int(c["id"]))
				return
		ui.toast("%s is no more." % title))
	add_child(lore)
	_keep_running(lore)
	story._intro_due = _shot.has("intro")
	labels = preload("res://scripts/map_labels.gd").new()
	labels.towns = towns
	labels.rig = rig
	labels.scenes = scenes
	labels.houses = _houses
	add_child(labels)
	_keep_running(labels)
	ui.person_opened.connect(_open_person)
	ui.lore_opened.connect(func(id): lore.toggle() if id < 0 else lore.open(id))
	walking._setup()  # walking as a character (walking.gd): the body, the mic, the interiors
	ui.story_opened.connect(_follow_story)
	scenes.staged.connect(_on_staged)
	scenes.arrived.connect(func(s): bridge.scene_arrived(s))
	ui.petition_voiced.connect(func(id, wav): bridge.hear(wav, func(d): ui.heard_ruling(id, d)))
	ui.character_edited.connect(func(spec):
		bridge.edit_character(spec, func(code, d):
			ui.toast(("%s is changed." % spec["name"]) if code == 200 else String(d.get("error", "That failed.")))
			if code == 200:
				_open_person(String(spec["id"]), _houses.get(int(spec["house"]), {}))))
	ui.house_opened.connect(func(owner): bridge.house(owner, func(d): ui.show_house(d if d is Dictionary else {})))
	ui.focus_city.connect(_focus_city)
	ui.look_city.connect(_look_city)
	# Where a town and a matter at court stand, for the cards and markers that stand by them.
	ui.town_point = func(c: Dictionary) -> Vector3:
		return terrain.world_pos(float(c["x"]), float(c["y"])) if c.has("x") and terrain.width > 0 else Vector3.INF
	ui.place_of = _place_of
	ui.town_of = func(id: int) -> Dictionary:
		for c in awareness.rec("cities", []):
			if int(c["id"]) == id:
				return c
		return {}
	ui.matter_opened.connect(func(at: Vector3): rig.frame_town(at, 4))
	director = preload("res://scripts/director.gd").new()
	director.rig = rig
	director.terrain = terrain
	director.towns = towns
	director.ui = ui
	add_child(director)
	_keep_running(director)
	# Battles and musters call their own camera beats while the director (or a test shot) holds the camera.
	scenes.framing.connect(func(p: Vector3, d: float, y: float):
		if director.active or _shot.has("battle") or _shot.has("muster") or _shot.has("siege"):
			# The camera stays with the scene it's showing: another one starting
			# elsewhere in the realm doesn't pull it away mid-fight. Beats of the
			# same scene (close by) still move it; a new place only once this
			# scene has had its time.
			var now := int(_game_ms)  # game time: a slow frame or a filmed run doesn't cut a scene short
			if _framed_until > now and Vector2(p.x - _framed_at.x, p.z - _framed_at.z).length() > 6.0:
				return
			if _framed_until <= now or Vector2(p.x - _framed_at.x, p.z - _framed_at.z).length() > 6.0:
				_framed_at = p
			_framed_until = now + 40000  # a scene's length, give or take; each beat keeps it
			# No camera inside a wood: the trees between the camera and the scene
			# are felled in a cone opening toward it, as battles already do.
			y = rig.clear_yaw(p, d, y)  # from a side where no tall building hides it
			var toward := Vector3(sin(y), 0, cos(y))
			for k in 6:
				terrain.clear_around(p + toward * (1.0 + k * 1.2) * maxf(1.0, d / 4.0), 1.2 + k * 0.35)
			rig.focus(p, d)
			rig.goal_yaw = y
			rig.goal_tilt = -12.0)  # lower than the rig's own pitch: Ali's low oblique view
	bridge = preload("res://scripts/bridge.gd").new()
	# The realm stays unloaded behind the title menu; it wakes when a chronicle
	# is continued or begun (renders without the menu load it at once).
	bridge.active = _shot.has("path") and not _shot.has("title")
	add_child(bridge)
	_keep_running(bridge)
	bridge.map_loaded.connect(_on_map)
	bridge.chronicle_added.connect(ui.add_chronicle)
	# The realm's sound: ambience from the camera, stingers from the chronicle.
	sound = preload("res://scripts/soundscape.gd").new()
	add_child(sound)
	_keep_running(sound)
	# What the townsfolk know (awareness.gd): the realm and town scopes their
	# minds read, and the one bus that carries news to them.
	awareness = preload("res://scripts/awareness.gd").new()
	awareness.name = "Awareness"
	awareness.terrain = terrain
	awareness.towns = towns
	awareness.villagers = villagers
	awareness.bridge = bridge  # the store takes /world itself; the view redraws when it has (synced)
	add_child(awareness)
	_keep_running(awareness)
	awareness.synced.connect(_on_synced)
	awareness.cleared.connect(_on_realm_changed)
	awareness.synced.connect(func(): _hold_world())  # the realm's own word on whether it is paused (ui.paused, from /world)
	over._overview_setup()  # its map redraws on the store's synced
	_keep_running(over.overview)
	# Town life's one director (town_scenes.gd): it casts every town scene's people from realm/data/town_scenes.json.
	var town_scenes := preload("res://scripts/town_scenes.gd").new(self)
	add_child(town_scenes)
	towns.life.director = town_scenes
	# The townsfolk's talk with each other, overheard up close (chatter.gd).
	var chatter := preload("res://scripts/chatter.gd").new()
	chatter.name = "Chatter"
	chatter.villagers = villagers
	chatter.towns = towns
	chatter.bridge = bridge
	chatter.sound = sound
	add_child(chatter)
	for bus in ["Master", "Music", "Ambience", "SFX", "UI"]:
		sound.set_volume(bus, float(Settings.get_value("vol_" + bus.to_lower())))
	bridge.chronicle_added.connect(_sound_events)
	interior.opened.connect(func(room): sound.set_interior(room))
	interior.closed.connect(func(): sound.set_interior(""))
	bridge.chronicle_added.connect(_on_chronicle)
	ui.pause_toggled.connect(func(p): bridge.set_paused(p); _hold_world(); ui.toast("The realm holds its breath." if p else "The realm stirs again."))
	# Esc in play: the pause menu, the realm held still behind it until the King goes back (unless he had paused it).
	ui.open_menu.connect(func():
		if (awareness.rec("reign", {}) as Dictionary).is_empty() or String(awareness.rec("reign", {}).get("status", "")) == "ended":
			title.open()
			return
		_menu_held = not ui.paused
		if _menu_held:
			bridge.set_paused(true)
		_hold_world()
		title.open_paused())
	ui.counsel_answered.connect(func(key, leave): bridge.counsel_answered(key, leave))
	ui.defend_at.connect(func(city): if NewsActions.one: NewsActions.one.defend(city))
	ui.host_sent.connect(func(host, order, city):
		var cmd: Node = get_node_or_null("HostCommand")
		if cmd:
			cmd.select(host)
			cmd.order(order, {"city": city}, func(code: int, said: String): if code != 200 and said != "": ui.toast(said)))
	ui.court_closed.connect(func(): director.soon())  # the doors shut: the camera goes to look
	ui.last_event.connect(news._to_news)
	ui.speed_stepped.connect(_step_speed)
	ui.next_host.connect(_next_host)
	ui.abdicate_asked.connect(func(cb): bridge.abdicate(cb))
	ui.rest_asked.connect(func(kind, cb): bridge.king_rest(kind, cb))
	ui.focus_asked.connect(func(focus, cb): bridge.king_focus(focus, cb))
	awareness.synced.connect(ui.royal.on_synced)  # the crown passing: court news of how the houses take the new King
	awareness.cleared.connect(ui.royal.reset)
	bridge.chronicle_added.connect(ui.royal.on_chronicle)  # a lord rising: the Hand's warning at court
	ui.word_news.connect(func(town, said):
		var at: Vector3 = ui.town_point.call(ui.town_of.call(town))
		if at != Vector3.INF:
			news.point_at(at, said, func(): pass))
	ui.event_back.connect(news._back_from_news)
	ui.house_followed.connect(_follow_house)  # a house's sigil clicked: go with its host
	# Every click answers (barks.gd, lines in data/barks.json): the house's lord, the host's captain, a townsman.
	barks = load("res://scripts/barks.gd").new(self)
	add_child(barks)
	_keep_running(barks)
	ui.house_followed.connect(barks.lord)
	ui.interlude_closed.connect(func(): bridge.close_interlude())  # the act told back: the realm goes on
	ui.reign_continued.connect(func(): bridge.continue_reign(func(_c, d): if d is Dictionary: ui.set_reign(d)))
	ui.town_closed.connect(func(): _selected = -1)
	ui.open_settings.connect(func(): title.open_settings())
	ui.decree.connect(_on_decree)
	ui.war_declared.connect(func(_foe): sound.event("horn"))  # the war horn, at the declaration (WAR.md step 7)
	ui.decree_at.connect(func(action, city, to, building, matter): _order(action, city, building, to, matter))
	ui.mood_decreed.connect(func(t): bridge.set_mood(t); ui.toast("The realm hears your will…"))
	ui.decree_revoked.connect(func(id): bridge.revoke_decree(id, ui.set_decrees))
	bridge.decrees_changed.connect(ui.set_decrees)
	bridge.decrees(ui.set_decrees)
	ui.petition_answered.connect(func(id, opt): bridge.answer_petition(id, opt); bridge.court(ui.set_court))
	# Is Off Grid AI giving people their own words? (Asked once; the court card
	# mentions it, once, when it isn't.)
	bridge.ai_status(func(d): ui.ai_words = d is Dictionary and bool(d.get("words", false)))
	# Asked again now and then: Off Grid AI opened mid-reign is noticed.
	var ai_check := Timer.new()
	ai_check.wait_time = 30.0
	ai_check.autostart = true
	add_child(ai_check)
	_keep_running(ai_check)
	ai_check.timeout.connect(func(): bridge.ai_status(func(d): ui.ai_words = d is Dictionary and bool(d.get("words", false))))
	ui.petition_spoken.connect(func(id, words, confirm):
		bridge.rule_in_words(id, words, confirm, func(_code, d):
			ui.ruled_in_words(id, d if d is Dictionary else {"error": "The court is silent."})
			if d is Dictionary and String(d.get("reaction", "")) != "":
				_say_aloud(String(d["reaction"]), {"name": d.get("name", ""), "gender": d.get("gender", "")})
			if confirm != "":
				bridge.court(ui.set_court)))
	ui.tithe_changed.connect(func(r): bridge.set_tithe(r))
	title = preload("res://scripts/title.gd").new()
	title.bridge = bridge
	title.store = awareness
	lore.fetch = bridge.lore
	lore.fetch_map = bridge.lore_map
	lore.fetch_written = bridge.lore_written
	lore.rename_name = bridge.rename
	lore.write_house = bridge.write_house
	# A person is a page of the Lore (lore.gd _person_page), written on in place with the one character form: the
	# starting cast (from the menu's Lore) through the book's rewrites and the player's names (the given name only),
	# the crown's family through /lore/royal, someone of the reign through /person.
	lore.ui = ui
	lore.trait_options = bridge.character_options
	lore.fetch_person = bridge.person
	lore.save_person = func(p: Dictionary, spec: Dictionary, cb: Callable):
		if p.get("royal", false):
			bridge.write_royal(spec, cb)
		elif p.get("written", false):
			var was := String(p.get("name", "")).get_slice(" ", 0)
			var now := String(spec.get("name", was)).get_slice(" ", 0)
			if now != was:
				bridge.rename(was, now, func(_c, _d): pass)
			var change := {"id": spec.get("id", ""), "backstory": spec.get("past", ""), "memories": spec.get("memories", []), "traits": spec.get("traits", [])}
			if spec.has("loyalty"):
				change["loyalty"] = spec["loyalty"]  # only when the player moved it
			bridge.write_person(change, cb)
		else:
			bridge.edit_character(spec, cb)
	add_child(title)
	_keep_running(title)
	title.began.connect(func():
		story._intro_due = true
		_hold_bridge())  # held from Begin until the loading card comes off (intro_story.gd holds)
	# The player's own portraits (likeness.gd, bridge likeness.js): laid over the dealt faces once a chronicle opens.
	var likeness: Node = preload("res://scripts/likeness.gd").new()
	add_child(likeness)
	_keep_running(likeness)
	title.closed.connect(func():
		bridge.names(func(_n): pass)  # the player's names, so a renamed house keeps its arms (heraldry.gd)
		likeness.load_all()
		get_tree().create_timer(8.0).timeout.connect(likeness.load_all))  # again once a new reign has formed
	# The menu stands alone: the game's interface hides behind it until a
	# chronicle is open (and again whenever the menu is brought back).
	title.visibility_changed.connect(func():
		# The menu (and Settings, a new chronicle) steps you out of walking first.
		if title.visible and control and control.active:
			control.stop()
		ui.visible = not title.visible and not _shot.has("clean")
		labels.visible = not title.visible and not _shot.has("clean")
		_hold_bridge())  # the menu up: the realm only peeked, never played (bridge.gd world_path)
	# Continuing or beginning a chronicle wakes the realm, and the intro plays
	# over it as it comes up (any key skips).
	# Choosing a chronicle starts the intro at once, as the loading screen,
	# and wakes the realm to build behind it.
	title.closed.connect(func():
		if _menu_held:
			_menu_held = false
			bridge.set_paused(false)
			ui.paused = false  # the realm the menu held goes on at once, not a poll later
		_hold_world()
		story._opened_in_intro = true
		if not bridge.active:
			bridge.wake()
			if awareness.rec("turn") == null:
				story._intro_due = true
			else:
				story._tell_the_story()
		_hold_bridge())  # the story still to come (the new realm not read yet): held through the gap to the card
	# From the menu, the introduction and the lore come back to the menu after.
	title.watch_intro.connect(func():
		story._back_to_menu = true
		# The realm stays asleep: its houses and seats come from the world report
		# the bridge sends every second anyway. Waking it here built the whole
		# realm (land, rivers, woods, towns) behind the story: the lag.
		if awareness.rec("turn") == null:
			story._intro_due = true
		else:
			story._tell_the_story())
	title.read_lore.connect(func(): lore.open(-2, true))  # from the menu: the world as written
	if _shot.has("path") and not _shot.has("title"):
		title.visible = false
	ui.visible = not title.visible and not _shot.has("clean")
	labels.visible = ui.visible
	_hold_bridge()
	if _shot.has("new"):
		title.show_new.call_deferred()
	if _shot.has("settings"):
		title.open_settings.call_deferred()
	if _shot.has("credits"):
		title.visible = true
		title.show_credits.call_deferred()
	if _shot.has("lore"):
		get_tree().create_timer(float(_shot.get("wait", 8.0)) - 4.0).timeout.connect(func():
			lore.open(int(_shot["lore"])))
	bridge.paid.connect(func(_cost): sound.ui("coins"))
	# The seal is heard at the click, not when the realm answers; a refusal still sounds its error (juice).
	# An order of his own (not a court ruling, which its card answers): its result lands at the town as the
	# latest news, edge arrow and Space to look and back (news.point_at; Frostpunk's consequence on the map).
	bridge.ordered.connect(func(city_id, matter):
		sound.ui("seal")
		order_at[0] = Vector3.INF
		if terrain != null and terrain.width > 0:  # a chronicle matter's order too (Mac 2026-11-17: "I dont see the immediate consequence")
			for c in awareness.rec("cities", []):
				if int(c.get("id", -1)) == city_id:
					order_at[0] = terrain.world_pos(float(c.get("x", 0)), float(c.get("y", 0)))
	)
	bridge.command_done.connect(func(ok, text):
		if not ok:
			sound.ui("error")
		elif order_at[0] != Vector3.INF and String(text) != "":
			news.point_at(order_at[0], String(text), func(): pass)
			order_at[1] = Engine.get_process_frames()  # told at the town: no toast as well
		order_at[0] = Vector3.INF)
	ui.petition_answered.connect(func(_id, _o): sound.ui("seal"))  # a ruling is sealed at the click too
	bridge.reckoned.connect(ui.reckoning.show)  # what the choice changed, row by row (reckoning.gd)
	ui.event_chosen.connect(func(i):
		sound.ui("seal")
		# Seen where it lands, as a ruling is: the answer becomes the latest news at the card's town (edge arrow, Space).
		var up: Dictionary = ui.events._up
		var at: Vector3 = terrain.world_pos(float(up["x"]), float(up["y"])) if up.get("x") != null and up.get("y") != null else Vector3.INF
		bridge.event_answer(i, func(ok, text):
			if not ok:
				sound.ui("error")
			elif at != Vector3.INF and String(text) != "":
				news.point_at(at, String(text), func(): pass)
			ui.events.result(ok, text)))
	ui.event_lapsed.connect(func(): sound.ui("lapse"))  # an event's cost landing: a bell, not to be missed
	ui.event_came.connect(func(): sound.ui("event"))
	# Every button answers the click, wherever it was made (Into the Breach's instant reply): one hook on the tree,
	# so no card, menu or panel can forget it. A seal or coins still sound over it from their own answers.
	get_tree().node_added.connect(_hook_click)
	for n in get_tree().root.find_children("*", "BaseButton", true, false):
		_hook_click(n)
	ui.heard.connect(sound.ui)  # the interface's own sounds (the treasury counting down, a lord answering)
	ui.announced.connect(func(m, n): sound.sounds_v2.announce(m, n))  # a big moment's call (sounds.json calls)
	ui.heralded.connect(func(b, st): sound.sounds_v2.herald_work(b, st))  # the herald on the King's building (sounds.json works_calls)
	ui.house_visited.connect(_house_speaks)  # a house says its words, in its ruler's voice, as the King opens its town
	bridge.command_done.connect(func(ok, text):
		if not ok and text == "no such petition":
			# The court moved on (answered, or gone with an old session): show who
			# is really waiting rather than an error.
			bridge.court(ui.set_court)
			ui.toast("That petitioner has already gone.")
			return
		# A ruling's result on the court card that shows it (one court flow), else a toast.
		if ui.court.result_here(ok, text):
			return
		if ok and order_at[1] == Engine.get_process_frames():
			return  # juice: an order's result is told at its town, one thing at a time
		ui.toast(text if ok else "The crown cannot: " + text))
	if _shot.has("path"):
		shots._arm_wait()
	if _shot.has("clean"):
		ui.visible = false
		labels.visible = false
	# Launch-video takes: scripted camera moves (cinematics.gd reads --clip itself).
	if Array(OS.get_cmdline_user_args()).any(func(a): return a.begins_with("--clip=")): add_child(load("res://scripts/cinematics.gd").new())
	# The towns' walls (walls.gd, their one owner): the kit curtain, stacked stones where the damage fact wears it.
	add_child(load("res://scripts/walls.gd").new(self))
	# Chimney smoke only where someone's home (hearths.gd; knobs in data/hearths.json).
	if not OS.get_cmdline_user_args().has("--hearths=off"):
		add_child(load("res://scripts/hearths.gd").new(self))
	if preload("res://scripts/roadside.gd").on(): add_child(load("res://scripts/roadside.gd").new(self))  # life along the roads (roadside.gd; --roadside=on, data/roadside.json)
	if preload("res://scripts/gold_mines.gd").on(): add_child(load("res://scripts/gold_mines.gd").new(self))  # a mine on every gold seam, worked or spent (gold_mines.gd; --gold-mines=off, data/gold_mines.json)
	# The muster (a test aid, --army-spike=<men>; army.gd, the army layer): regiments of VAT soldiers by Kingsmere.
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--army-spike="):
			add_child(load("res://scripts/army.gd").new(self, int(a.substr(13))))
		elif a.begins_with("--army-battle="):  # two hosts meet in the field (a test aid; army_field.gd)
			add_child(load("res://scripts/army_field.gd").new(self, a.substr(14)))
	# The opening's clock (a test aid, GOC_OPENING_CLOCK=<file>): the first ten minutes, timed.
	if OS.get_environment("GOC_OPENING_CLOCK") != "":
		add_child(load("res://tools/opening_clock.gd").new(self))
	# Item 3: a ruling is seen where it lands. Its result becomes the latest news at the
	# matter's town, with the edge arrow and Space to go and look (news.point_at; Warcraft's
	# jump-to-event, Frostpunk's consequence on the map). The camera is never taken.
	var ruled_at := [Vector3.INF]
	ui.petition_answered.connect(func(id, _o):
		var m: Dictionary = ui.court.matter(String(id))
		ruled_at[0] = ui.place_of.call(m) if not m.is_empty() else Vector3.INF)
	bridge.command_done.connect(func(ok, text):
		if ok and ruled_at[0] != Vector3.INF and String(text) != "":
			news.point_at(ruled_at[0], String(text), func(): pass)
		ruled_at[0] = Vector3.INF)
	# The motion probe (tools/motion_probe.gd): test runs only, headless on a private bridge.
	if Array(OS.get_cmdline_user_args()).any(func(a): return a.begins_with("--motion-probe=")): add_child(load("res://tools/motion_probe.gd").new())
	# How much of the screen the interface covers at rest (tools/ui_coverage.gd): test runs only.
	if Array(OS.get_cmdline_user_args()).any(func(a): return a.begins_with("--ui-coverage=")): add_child(load("res://tools/ui_coverage.gd").new())
	PerfTools.mark("set up")
	cover.queue_free()
	get_tree().process_frame.connect(_frame)  # every frame, paused or not (the view's own work; _process_timed)
	set_process_input(true)


## One step of startup done: its LOAD line (PerfTools.mark), then a frame drawn before the next.
func _boot_step(step: String) -> void:
	PerfTools.mark(step)
	await PerfTools.next_frame(&"main:627")


## What the window shows while the realm's systems are set up, before the title: the dark of the loading screen and
## its words, so the first frame is drawn at once.
func _boot_cover() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = 128
	var bg := ColorRect.new()
	bg.color = Color(0.05, 0.045, 0.04)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.add_child(bg)
	var words := Label.new()
	words.text = "The realm is forming…"
	words.set_anchors_preset(Control.PRESET_CENTER)
	words.grow_horizontal = Control.GROW_DIRECTION_BOTH
	words.grow_vertical = Control.GROW_DIRECTION_BOTH
	words.add_theme_color_override("font_color", Color(0.85, 0.8, 0.7))
	layer.add_child(words)
	add_child(layer)
	return layer


## The Dock and window icon: crown and raven on dark stone, in the macOS
## rounded square (built by tools/make_icon.gd from the Aldmere logo).
func _apply_icon() -> void:
	var path := ProjectSettings.globalize_path("res://assets/icon.png")
	if FileAccess.file_exists(path):
		DisplayServer.set_icon(Image.load_from_file(path))


## The interface scales with the window, like a web page sized in vw and vh:
## laid out for a 1600 × 900 view, it grows and shrinks in step with the window
## (the smaller of its width and height ratios), never below MIN or above MAX.
## Cmd+ / Cmd- / Cmd0 adjust that on top, remembered between sessions.
const UI_SCALE_FILE := "user://ui_size.txt"  # your adjustment, 1.0 = in step with the window
const UI_BASE := Vector2(1600, 900)
static var UI_MIN: float = preload("res://scripts/data.gd").num("ui", "scale.min", 0.75)  # never smaller than this, however small the window
static var UI_MAX: float = preload("res://scripts/data.gd").num("ui", "scale.max", 2.2)  # never larger, however big the screen
static var UI_DEFAULT: float = preload("res://scripts/data.gd").num("ui", "scale.default", 0.7)  # the size a new player starts at (Mac 2026-11-16: "interface at 70% looks ok")
# A phone shows the same 1600 x 900 layout on a screen a quarter the size, so it starts far larger (Mac 2026-11-20:
# "everything is too small for mobile, it needs to be larger").
static var UI_MOBILE: float = preload("res://scripts/data.gd").num("ui", "scale.mobile", 1.4)
var ui_scale := UI_MOBILE if OS.has_feature("mobile") else UI_DEFAULT


func _load_ui_scale() -> void:
	if FileAccess.file_exists(UI_SCALE_FILE):
		ui_scale = clampf(float(FileAccess.get_file_as_string(UI_SCALE_FILE)), 0.6, 1.8)
	_apply_ui_scale()
	get_tree().root.size_changed.connect(_apply_ui_scale)


func _apply_ui_scale() -> void:
	var win := Vector2(DisplayServer.window_get_size())
	var fit := minf(win.x / UI_BASE.x, win.y / UI_BASE.y)
	get_tree().root.content_scale_factor = clampf(fit * ui_scale, UI_MIN, UI_MAX)


func _set_ui_scale(v: float) -> void:
	ui_scale = clampf(snappedf(v, 0.05), 0.6, 1.8)
	_apply_ui_scale()
	var f := FileAccess.open(UI_SCALE_FILE, FileAccess.WRITE)
	if f:
		f.store_string(str(ui_scale))
	if ui:
		ui.toast("Interface size %d%%" % int(ui_scale * 100))


var _menu_held := false  # the pause menu holds the realm (the King hadn't paused it himself)


## Pause, the Godot way (Mac 2026-11-16: "the town etc should not move when we say pause"): the whole scene tree stops
## (SceneTree.paused), so townsfolk, carts, hosts, scenes, flames' particles and every AnimationPlayer hold still with the
## realm's turns on the bridge. Paused when the King paused it (ui.paused, the realm's own word from /world) or the
## Esc menu holds it. Never while the loading screen is up: the realm is still being raised (a chronicle saved paused
## left its towns at "0 of 35" behind the card for good; every RTS loads its map before the pause can hold it).
## The realm held (bridge.gd held: the world poll only peeks) while the King isn't in it: the menu, Begin to the loading
## card's end, the story from the menu (intro_story.gd holds).
func _hold_bridge() -> void:
	bridge.held = story.holds(title.visible)


func _hold_world() -> void:
	get_tree().paused = (ui.paused or _menu_held) and not preload("res://scripts/view_tier.gd").loading


## What goes on while the realm is paused, as in every RTS: the interface and menus, the camera (pan, zoom, turn), the
## clicks that select and answer, the bridge's polling (so the pause can be lifted) and the interface's sounds and
## voices. Everything else in the world inherits the pause.
func _keep_running(n: Node) -> void:
	if n:
		n.process_mode = Node.PROCESS_MODE_ALWAYS
		n.set_meta(&"runs", Node.PROCESS_MODE_ALWAYS)  # world_cover.gd puts it back after a cover


func _hook_click(n: Node) -> void:
	if n is BaseButton and not (n as BaseButton).pressed.is_connected(_clicked):
		(n as BaseButton).pressed.connect(_clicked)


func _clicked() -> void:
	sound.ui("click")


## + and -, as in Anno and Age of Empires: the seasons pass faster or slower, a step at a time
## (juice.json speed: the steps in seconds a season lasts, slowest first, and each step's word).
func _step_speed(dir: int) -> void:
	var steps: Array = Data.value("juice", "speed", {}).get("steps", [80, 40, 20])
	var words: Array = Data.value("juice", "speed", {}).get("words", [])
	if steps.is_empty():
		return
	var now := Awareness.season_seconds if Awareness.season_seconds > 0 else float(steps[steps.size() / 2])
	var at := 0
	for i in steps.size():
		if absf(float(steps[i]) - now) < absf(float(steps[at]) - now):
			at = i
	var to := clampi(at + dir, 0, steps.size() - 1)
	if to != at:
		bridge.set_speed(int(steps[to]))
	Awareness.season_seconds = float(steps[to])  # the next /world says so too; the next press steps on from here
	if to < words.size():
		ui.toast(String(words[to]))
	sound.ui("click")


## Comma, as in Age of Empires' next idle soldier: the next of the King's hosts is selected and looked at.
var _host_turn := -1


func _next_host() -> void:
	var cmd := get_node_or_null("HostCommand")
	if cmd == null:
		return
	var list: Array = cmd.hosts()
	if list.is_empty():
		ui.toast(String(Data.value("juice", "no_host", "")))
		return
	_host_turn = (_host_turn + 1) % list.size()
	var h: Dictionary = list[_host_turn]
	cmd.select(int(h.get("id", -1)))
	rig.focus(cmd._ground(h))
	sound.ui("click")


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and (event.meta_pressed or event.ctrl_pressed):
		match event.keycode:
			KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
				_set_ui_scale(ui_scale + 0.1)
				get_viewport().set_input_as_handled()
			KEY_MINUS, KEY_KP_SUBTRACT:
				_set_ui_scale(ui_scale - 0.1)
				get_viewport().set_input_as_handled()
			KEY_0:
				_set_ui_scale(UI_DEFAULT)
				get_viewport().set_input_as_handled()
			KEY_F:
				if event.meta_pressed and event.ctrl_pressed:
					var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
					DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MAXIMIZED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
					get_viewport().set_input_as_handled()


## Graphics, as the player chose in Settings. Smooth (the default) drops the
## passes that each cost a little and together halve the frame rate in a town:
## global illumination, ambient occlusion, bounce light, volumetric haze, depth
## of field (look.gd reads graphics_smooth), and shadows beyond the near ground.
## Beautiful keeps them all. Finest is Beautiful drawn as a still is (finest_view: every pixel, MSAA edges, every mesh
## at full detail, the sharpest shadows), the default on a machine with a graphics card of its own (Settings
## graphics_default; Mac 2026-11-19 on the RTX: "I want killer graphics, 4K"). Stills and film takes are always Finest.
var graphics_smooth := true
var air_by_look := false  # look.gd (the v3 look) sets the depth fog by distance itself (look.json haze)
var _rich := {}  # the Beautiful values, kept to put back


## Drawn at film quality (shot_harness._capture_quality, Beautiful): a still or a film take,
## but not a measuring run (--perf), which is drawn as the game is played.
func _film() -> bool:
	return (_shot.has("path") or _shot.has("hq")) and not _shot.has("perf")


## Whether the realm is drawn Smooth: the player's choice in Settings (a measuring run's --perf), never a still or a
## film take. The ground's and the water's shaders read it as they are built (land3d.gd, terrain.gd _drape_sea), so a
## change in Settings reaches them at the next start; everything else here follows it at once.
func smooth_chosen() -> bool:
	var chosen := String(_shot["perf"]) if String(_shot.get("perf", "")) != "" else String(Settings.get_value("graphics"))
	return chosen != "beautiful" and chosen != "finest" and not _film()


## The finest drawing: the 3D at the window's every pixel (no upscaler), MSAA for the edges, every mesh at full
## detail, the sharpest soft shadows. Stills and film takes (shot_harness._capture_quality) and Finest in play.
func finest_view() -> void:
	var vp := get_viewport()
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	# Supersampled: the 3D drawn at up to ui.json finest_scale times the window a side and shrunk to it, never wider than
	# finest_max_px. Small, thin, moving things (the townsfolk, their tools) came out rough under MSAA alone; TAA smears
	# them (2026-11-16), drawing larger and shrinking doesn't (Kingsmere A/B, 2026-11-20: ss2 the cleanest of base, TAA,
	# FXAA, MSAA 8x). A 4K window draws at its own size.
	var win := float(maxi(DisplayServer.window_get_size().x, 1))
	vp.scaling_3d_scale = clampf(minf(Data.num("ui", "finest_scale", 2.0), Data.num("ui", "finest_max_px", 3840.0) / win), 1.0, 2.0)
	if _shot.has("scale"):  # --scale= for a measuring run's A/B (the quality check of the supersampling itself)
		vp.scaling_3d_scale = float(_shot["scale"])
	vp.msaa_3d = Viewport.MSAA_DISABLED  # no MSAA anywhere (Mac 2026-12-05: "drop the MSAA"): the supersampling smooths the edges
	vp.use_taa = false  # TAA smeared the soldiers: their motion is in the shader, so it has no motion vectors (MSAA does the edges)
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	vp.mesh_lod_threshold = 1.0  # every mesh at full detail (play simplifies at 4 px)
	# (no shadow atlas set here: no shadows are drawn, apply_graphics keeps it at 256)
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)


func apply_graphics() -> void:
	if env == null or sun == null:
		return
	if _rich.is_empty():
		_rich = {"sdfgi": env.sdfgi_enabled, "ssao": env.ssao_enabled, "ssil": env.ssil_enabled, "vol": env.volumetric_fog_enabled, "glow": env.glow_enabled, "shadow": sun.directional_shadow_max_distance}
	graphics_smooth = smooth_chosen()
	preload("res://scripts/anim_lod.gd").use_graphics(graphics_smooth)  # the townsfolk drawn whole outside Smooth
	preload("res://scripts/batch.gd").use_graphics(graphics_smooth, get_tree())  # the towns drawn whole outside Smooth
	# Off in every mode (see _setup_environment): no lighting effect's buffers, no shadow pass.
	env.sdfgi_enabled = false
	env.ssao_enabled = false
	env.ssil_enabled = false
	env.volumetric_fog_enabled = false
	env.glow_enabled = false
	# Both draw the 3D at the project's scale and the upscaler sharpens it. Half
	# size was tried for Smooth and smeared people and ground; the effects it
	# drops buy nearly all its frame rate. (Stills and films draw at full size in
	# _capture_quality (shot_harness.gd), which sets its own.)
	var finest := String(_shot["perf"]) == "finest" if String(_shot.get("perf", "")) != "" else String(Settings.get_value("graphics")) == "finest"
	if finest and not _film():
		finest_view()
	elif not _film():
		# Back from Finest: the project's own drawing (its upscaler, FXAA, meshes simplified at its pixels, its shadows).
		var vp := get_viewport()
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.screen_space_aa = ProjectSettings.get_setting("rendering/anti_aliasing/quality/screen_space_aa", 1)
		vp.mesh_lod_threshold = ProjectSettings.get_setting("rendering/mesh_lod/lod_change/threshold_pixels", 16.0)
		RenderingServer.directional_shadow_atlas_set_size(ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size", 4096), true)
		# MetalFX is Apple's: anywhere else Godot's own FSR brings the smaller drawing up to the window.
		vp.scaling_3d_mode = ProjectSettings.get_setting("rendering/scaling_3d/mode", 0) if OS.get_name() == "macOS" else Viewport.SCALING_3D_MODE_FSR
		# Smooth draws the world at half the window's pixels and MetalFX spatial brings it to full size (temporal smeared the soldiers: their shader-driven motion has no motion vectors; Mac 2026-11-16 "it needs to be clean"), FXAA smooths the edges; the interface stays sharp
		# (Mac 2026-11-15, the fps round: "half retina pixels is fine by me"; ui.json smooth_scale). Beautiful keeps the
		# project's scale.
		var full: float = ProjectSettings.get_setting("rendering/scaling_3d/scale", 0.67)
		var scale := Data.num("ui", "smooth_scale", 0.47) if graphics_smooth else full
		get_viewport().scaling_3d_scale = float(_shot.get("scale", scale))  # --scale= for a measuring run's A/B
		if _shot.has("bilinear"):
			get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	sun.directional_shadow_max_distance = minf(_rich["shadow"], 40.0) if graphics_smooth else _rich["shadow"]
	# Smooth draws no sun shadows (Mac 2026-11-15, the fps round: "at this fidelity do we really need them?"): each
	# shadow band drew every caster again, a second scene a frame (cyclevis: 5.9M -> 4.0M triangles without them).
	sun.shadow_enabled = false
	RenderingServer.directional_shadow_atlas_set_size(256, true)  # no shadows drawn: the atlas kept to its smallest
	if terrain and terrain.land3d and terrain.land3d.land:
		terrain.land3d.land.set("cast_shadows", 0)  # Smooth: the ground casts no shadow (its every split redrew the land)
	# The woods: their leafy middle detail runs out sooner, and painted cards take over.
	if terrain and terrain.forest and terrain.forest.has_method("set_reach"):
		terrain.forest.set_reach(14.0 if graphics_smooth else -1.0)
	preload("res://scripts/forest.gd").orm_set(not graphics_smooth)


## Sky3D (TokisanGames) owns the sky, sun, moon, clouds and day/night cycle;
## we layer our colour grade on its environment.
var sky3d: Node
var weather_fx: Node3D  # weather_fx.gd: the sky, the rain and snowfall, the wet ground
var _night_fill: DirectionalLight3D


func _setup_environment() -> void:
	sky3d = load("res://addons/sky_3d/src/Sky3D.gd").new()
	add_child(sky3d)
	sky3d.minutes_per_day = DAY_SECONDS / 60.0
	sky3d.current_time = _time_of_day * 24.0
	env = sky3d.environment
	preload("res://scripts/heraldry.gd").set_wind(float(sky3d.wind_speed))  # banners stream with the clouds
	# The sky changes all the time (clouds, the sun): its lighting is rebuilt a
	# little each frame rather than all of it every frame.
	if env.sky:
		env.sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	# No screen-space or volume lighting effects and no shadows (Mac 2026-12-05: "I dont care about any of this", "can we remove all of it?"):
	# SDFGI, SSAO, SSIL, volumetric fog, glow and the sun's shadows are off in every graphics mode, so their buffers are never made.
	env.ssao_enabled = false
	env.ssao_radius = 1.2
	env.ssao_intensity = 1.6
	env.glow_enabled = false
	env.glow_intensity = 0.5
	env.glow_bloom = 0.08
	# AgX keeps highlights natural but greys the colour out: it is given back
	# here (roofs keep their detail, the greens and golds read), and the haze is
	# warm daylight rather than grey.
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.25
	env.adjustment_contrast = 1.07
	# Distance haze in the sky's own colour, and mist pooling in the valleys,
	# so the land recedes into the air instead of ending in a hard edge.
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_light_color = Color(0.86, 0.8, 0.68)
	env.fog_density = 0.0012
	env.fog_aerial_perspective = 0.5
	env.fog_sky_affect = 0.0
	env.fog_height = 1.2
	env.fog_height_density = 0.03
	# Sunlight bounces off the ground into the shadows (Godot's SDFGI).
	env.sdfgi_enabled = false
	env.sdfgi_use_occlusion = true
	env.sdfgi_cascades = 4
	env.sdfgi_min_cell_size = 0.1
	env.sdfgi_energy = 0.9
	# Readable nights: cool moonlight and a blue ambient instead of near-black.
	sky3d.night_ambient_boost = true
	sky3d.night_sky_contribution = 0.25
	sky3d.sky.moon_light_energy = 0.7
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_color = Color(0.45, 0.55, 0.8)
	env.ambient_light_energy = 0.9
	_night_fill = DirectionalLight3D.new()
	_night_fill.rotation_degrees = Vector3(-55, -140, 0)
	_night_fill.light_color = Color(0.55, 0.65, 0.95)
	_night_fill.light_energy = 0.0
	add_child(_night_fill)
	# v1 is always day (nights come back with lit windows and torches); a test
	# shot can still ask for an hour with --time.
	if not _shot.has("night_ok"):
		set_always_day.call_deferred(true)
	sun = sky3d.sun
	sun.shadow_enabled = false
	if sky3d.moon:
		sky3d.moon.shadow_enabled = false  # always day: a moon's shadow pass is a scene drawn for nothing
	sun.directional_shadow_max_distance = 220.0
	sun.directional_shadow_blend_splits = true
	# Two shadow bands, not four: every band draws all its casters again, and
	# the view never reaches far enough to need the outer two.
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	perf._try_look(OS.get_environment("GOC_LOOK"))
	# The grade and atmosphere (look.gd, the look pass), once the scene is up.
	if ResourceLoader.exists("res://scripts/look.gd"):
		load("res://scripts/look.gd").apply.call_deferred(self)
	load("res://scripts/team_colour.gd").apply.call_deferred(self)  # every building in its holder's colours (data/look.json team)
	load("res://scripts/decisions_world.gd").apply.call_deferred(self)  # the King's decisions seen on the map (data/decisions.json)
	_view_group.call_deferred()
	load("res://scripts/host_command.gd").apply.call_deferred(self)  # the King's hosts selected and ordered (data/host_command.json)
	load("res://scripts/news_actions.gd").apply.call_deferred(self)  # what the King can do about each piece of news (data/news_actions.json)
	load("res://scripts/map_marks.gd").apply.call_deferred(self)  # the realm's marks as the camera draws back to the map (data/map.json, --map=v2)
	load("res://scripts/fire.gd").apply.call_deferred(self)  # fire v2: shaped flames, smoke and burnt houses (data/fire.json)
	(func(): for n in ["HostCommand", "NewsActions", "MapMarks", "Look"]: _keep_running(get_node_or_null(n))).call_deferred()  # made by the applies above
	load("res://scripts/castle_life.gd").apply.call_deferred(self)  # the kit castle lived in: tower banners, guards, gate torches (data/castle.json)
	# Then the player's graphics choice, over the top of it.
	get_tree().create_timer(0.5).timeout.connect(apply_graphics)


## A fixed bright day (on), or the day and night cycle (off).
func set_always_day(on: bool) -> void:
	sky3d.game_time_enabled = not on
	if on:
		sky3d.current_time = 10.0


var _mood_scan_at := -100000  # msec of the last siege/war scan for the music (U13)
var _mood_siege := false
var _mood_war := false


## A few times a second: what the camera is near, for the ambience and music.
func _listen() -> void:
	if not PerfTools.probing:
		_listen_timed()
		return
	var t0 := Time.get_ticks_usec()
	_listen_timed()
	PerfTools.add("main.listen", Time.get_ticks_usec() - t0)  # its share (GOC_PERF_PROBE)


func _listen_timed() -> void:
	if sound == null or terrain.width == 0:
		return
	var near := {}
	var c: Dictionary = towns.nearest(rig.target, 8.0)
	if not c.is_empty():
		var id := int(c.get("id", -1))
		near = sound.town_sounds(id, (towns.towns.get(id, {}) as Dictionary).get("node"))  # the store's town and what stands in it
	var season := look_season()
	sound.set_view(rig.distance, near, season, sky3d != null and sky3d.is_night(), String(awareness.realm.get_var(&"weather", "clear", false)) if awareness else "clear")
	var th: Dictionary = awareness.rec("threat", {})
	var dark := String(th.get("usurper", "none")) != "none"
	# Juice (juice.json; Kingdom Two Crowns): the music follows the realm's tension, turning dark above one mark and
	# settling below a lower one (no flicker between the two).
	var rg = awareness.rec("reign")
	var t = rg.get("tension") if rg is Dictionary else null
	if t != null:
		_music_dark = float(t) >= Juice.knob("music_tension_above", 0.55) or (_music_dark and float(t) > Juice.knob("music_calm_below", 0.35))
		dark = dark or _music_dark
	# The ladder (Kingdom Two Crowns; sounds.json music): the dead near, a royal town under siege, the crown at war with a
	# great house, unrest, else calm. A battle or a feast lifts it for a while on its own (soundscape LIFT_MOOD).
	# The realm-wide scans (every town, every player) run at most once a second: a siege or a war is not a
	# 4-a-second thing, and the music crossfades over seconds anyway (U13).
	var now := Time.get_ticks_msec()
	if now - _mood_scan_at >= 1000:
		_mood_scan_at = now
		var crown_id := int(awareness.rec("crownId", -1))
		_mood_siege = false
		for town in awareness.rec("cities", []):
			if int(town.get("owner", -2)) == crown_id and bool(town.get("besieged", false)):
				_mood_siege = true
				break
		_mood_war = false
		for p in awareness.rec("players", []):
			if int(p.get("id", -2)) == crown_id and not (p.get("wars", []) as Array).is_empty():
				_mood_war = true
				break
	sound.mood("dead" if int(th.get("north", 0)) > 0 and rig.distance > 60.0 else ("siege" if _mood_siege else ("war" if _mood_war else ("unrest" if dark else "calm"))))


## The chronicle, heard: each kind of event its own stinger.
func _sound_events(entries: Array) -> void:
	const KINDS := {"death": "death", "succession": "crown", "crown": "crown", "marriage": "marriage", "alliance": "alliance",
		"rebellion": "rebellion", "civil_war": "rebellion", "raid": "rebellion", "city_destroyed": "sack", "city_transferred": "",  # a town changing hands sounds with its scene (_on_staged), which knows a conquest from a handover
		"battle": "battle", "unit_killed": "unit_killed"}
	for e in entries.slice(-3):
		var kind := String(e.get("kind", ""))
		if kind == "city_shrank":
			kind = String(e.get("reason", ""))
		sound.event(String(KINDS.get(kind, kind)))


## The ground was levelled under `area` (a town built or grew): everyone
## standing there goes back on it, whoever placed them and whether they're
## walking or still. The one place this is done, so nobody is ever left at
## the old height, sunk into raised ground or hovering over a cut.
func _on_ground_changed(area: Rect2) -> void:
	area = area.grow(0.05)
	for p in get_tree().get_nodes_in_group("people"):
		if not _stands_on_ground(p):
			continue
		var g: Vector3 = p.global_position
		if area.has_point(Vector2(g.x, g.z)):
			p.global_position.y = terrain.height_at(g.x, g.z)


## A person made by people.gd who stands on the ground: not set up high on
## purpose (a "lift", or "aloft") and not riding (horse.gd marks them "mounted").
func _stands_on_ground(p: Node) -> bool:
	return p is Node3D and p.is_inside_tree() and not (p.has_meta("lift") or p.has_meta("aloft") or p.has_meta("mounted"))


## The view's frame: the camera's sound, labels, shadows and haze, the news arrows and the map follow the lens while the
## realm is paused too (SceneTree.process_frame runs paused or not); the realm's own clocks below stand still then.
func _frame() -> void:
	var delta := get_process_delta_time()
	if not PerfTools.probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	PerfTools.add("main", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(_delta: float) -> void:
	if ui and rig and terrain:
		news._edge_tick(_delta)
	var still := get_tree().paused
	if not still:
		_game_ms += _delta * 1000.0
	# The game took the camera down to the land (a town framed, a battle): the map steps aside.
	if over._over_open and rig.goal_distance < rig.OVERVIEW * 0.9:
		over._overview_close()
	perf._log_perf(_delta)
	perf._cycle_step(_delta)
	perf._test_hides()
	_heard_at -= _delta
	if _heard_at <= 0.0:
		_heard_at = 0.25
		_listen()
	if villagers and sky3d and not still:
		villagers.night = sky3d.is_night()
		# The village keeps its own clock: the sky's, or in always-day light a
		# working day from dawn to dusk on loop (a day is DAY_SECONDS long).
		if sky3d.game_time_enabled:
			villagers.hour = sky3d.current_time
		else:
			villagers.hour = 5.5 + fposmod(villagers.hour - 5.5 + _delta * 24.0 / DAY_SECONDS, 16.0)
		# Moonlight bright enough to read the town by.
		_night_fill.light_energy = lerpf(_night_fill.light_energy, 0.55 if sky3d.is_night() else 0.0, 0.05)
	_update_labels()


## Where the flat atlas comes in over the 3D land, by camera distance (realm/data/camera.json map; docs/TUNING.md).
static var ATLAS_FROM: float = preload("res://scripts/camera_rig.gd").knob("map.atlas_from", 54.0)
static var ATLAS_TO: float = preload("res://scripts/camera_rig.gd").knob("map.atlas_to", 60.0)
static var ATLAS_MOST: float = preload("res://scripts/camera_rig.gd").knob("map.atlas_most", 0.3)


func _update_labels() -> void:
	var d: float = rig.distance
	terrain.politics.set_realm_mix(smoothstep(60.0, 110.0, d))
	# Shadows reach only as far as they can be seen: every cascade draws its
	# casters again, so a realm-wide reach was most of the frame.
	if sun:
		# In steps, not every frame: the camera's easing nudges the distance all
		# the time, and every change re-fits the shadow map, which made roofs
		# shimmer even with the camera still.
		# Smooth (as played): a shorter reach, and the land itself casts none (the fps cycle, 2026-11-15: shadows were
		# ~8 ms of a ~22 ms draw and ~4.7M triangles, the ground drawn again into each split).
		var reach := snappedf(clampf(d * 1.6, 16.0, 30.0), 5.0) if graphics_smooth else snappedf(clampf(d * 2.2, 20.0, 90.0), 10.0)
		if absf(reach - sun.directional_shadow_max_distance) >= (5.0 if graphics_smooth else 10.0):
			sun.directional_shadow_max_distance = reach
	# The flat atlas only at the true map (CK3, Warcraft III): the painted 3D land holds
	# through every playing height, and the atlas comes in just before the overview
	# (camera_rig.OVERVIEW) takes over, so the hand-off has no jump (camera.json map).
	terrain.set_atlas_mix(ATLAS_MOST * smoothstep(ATLAS_FROM, ATLAS_TO, d))
	# Haze reads as air close up; looking down on the whole realm it would grey it out.
	if not air_by_look:
		env.fog_density = lerpf(0.0012, 0.00015, smoothstep(45.0, 110.0, d))


func _on_realm_changed() -> void:
	for id in towns.towns.keys():
		towns.towns[id]["node"].queue_free()
	towns.towns.clear()
	units.sync({})  # the store's records are clear: no companies
	roads.sync()  # the store's records are clear: no roads
	ui.clear_chronicle()
	_first_batch = []  # the new realm's first chronicle batch is its opening (the digest), not news to be told
	_digest_done = false
	_selected = -1
	_framed = false
	_sync_dirty = {"*": true}  # a new realm: every view reads it afresh
	_land_painted = false


func _on_map(map: Dictionary) -> void:
	await terrain.refresh_terrain(map)
	var c := Vector3(terrain.width * terrain.TILE / 2.0, 0, terrain.height * terrain.TILE / 2.0)
	rig.snap(c, terrain.width * terrain.TILE * 1.05)
	if _shot.is_empty():
		over._overview_open(true)  # the whole realm, painted, until the reign frames a town


var roads_laid := false  # the roads and the countryside laid once (the loading card waits for it)
var _laying := false  # roads and countryside are being laid out, a frame at a time
## The world read, staged (Mac 2026-12-03: "the main thread never calculates; it only applies finished results"; 144 fps).
## Measured that day: every /world (1 s) re-ran every view in one go, 300-760 ms hitches in the ui.set_world stage,
## resume.main 869 ms over 8 resumes. Now the bridge's worker parses and diffs the world (awareness.prepare), each view
## runs only when a key it reads changed (awareness.dirty, gathered here across syncs), and the steps run one after
## another under ViewTier's frame budget (spend_ok), so no frame holds two dear steps. "*": everything (a new realm).
var _sync_dirty := {"*": true}
var _sync_running := false
var _sync_again := false
var _land_painted := false  # the borders and scars once drawn on a land that was ready for them
func _on_synced() -> void:
	# The story needs only the houses and seats, not the land: it can begin
	# before the map has come.
	if story._intro_due:
		story._intro_due = false
		story._telling = true  # held through the frame before it starts (intro_story.gd holds)
		story._tell_the_story.call_deferred()
	_sync_dirty.merge(awareness.dirty)
	if terrain.width == 0:
		return
	_sync_again = true
	if _sync_running:
		return  # the pass under way takes these changes up when it ends
	_sync_running = true
	while _sync_again:
		_sync_again = false
		var d := _sync_dirty
		_sync_dirty = {}
		await _sync_pass(d)
	_sync_running = false


## Whether any of `keys` changed in the syncs this pass covers.
static func _changed(d: Dictionary, keys: Array) -> bool:
	if d.has("*"):
		return true
	for k in keys:
		if d.has(k):
			return true
	return false


## The next step in this frame while ViewTier's budget lasts, else in the next.
func _sync_step() -> void:
	if not preload("res://scripts/view_tier.gd").spend_ok(&"main.sync"):
		await PerfTools.next_frame(&"main:sync")


func _sync_pass(d: Dictionary) -> void:
	var t_head := Time.get_ticks_usec()  # main.sync_head: the pass's own work before the land is asked
	if _shot.get("director", false) and not director.active:  # the director processes only while active (director.gd, U14)
		director.start()
	_reign_id = String((awareness.rec("reign", {}) as Dictionary).get("id", ""))
	_world_turn = int(awareness.rec("turn", 0))
	_try_digest()
	if _changed(d, ["players"]) or _houses.is_empty():  # the houses are the players' own: rebuilt only when those changed (U12)
		_houses.clear()
		_houses.merge(awareness.houses_by_id())  # in place: the views hold this one
	PerfTools.add("main.sync_head", Time.get_ticks_usec() - t_head)
	if not terrain.built:
		_sync_dirty.merge(d)  # the land is still forming; the next report raises the towns on it, with these changes
		return
	preload("res://scripts/world_store.gd").check_bake()  # the world is restored from the bake from here: said at once if stale
	preload("res://scripts/nav_world.gd").start(terrain, roads)  # once: laid from the bake's pack (or baked, no pack)
	if _changed(d, ["cities", "roads", "players"]):
		Engine.set_meta("stage", "towns.sync")
		PerfTools.timed("towns.sync", func(): towns.sync(_houses))
		await _sync_step()
	if _changed(d, ["worked", "tilled", "cities"]):
		Engine.set_meta("stage", "land_use.sync")
		PerfTools.timed("land_use.sync", func(): land_use.sync())  # the land each town works, as Freeciv has it this season
		await _sync_step()
	# The companies on the map as soon as the towns stand: the first reading's road and countryside laying below waits
	# over frames, and companies synced after it had no figure, or figures no company, all that while (reign replay).
	if _changed(d, ["units", "players", "hosts", "raids", "cities"]):
		Engine.set_meta("stage", "units.sync")
		PerfTools.timed("units.sync", func(): units.sync(_houses))
		await _sync_step()
	# The land's borders, scars and ruins, from the mirror (awareness.gd), not from /world. Drawn on every reading till
	# the land was ready for them once (they wait for the 3D land, and say nothing when it isn't).
	var land_ready: bool = terrain.land3d != null and terrain.land3d.get("land") != null and terrain.get("_land_mat") != null
	var paint := not _land_painted
	_land_painted = _land_painted or land_ready
	var realm_bb: Blackboard = awareness.realm
	if paint or _changed(d, ["owners", "players", "intrigue", "vassals", "cities.place", "kingWars"]):
		Engine.set_meta("stage", "borders")
		PerfTools.timed("borders", func(): terrain.politics.set_realm(realm_bb.get_var(&"owners", []), realm_bb.get_var(&"houses", []), realm_bb.get_var(&"intrigue", [], false), realm_bb.get_var(&"vassals", [], false), awareness.rec("cities", []), awareness.rec("kingWars") if awareness.rec("kingWars") is Array else []))
		await _sync_step()
	if paint or _changed(d, ["marks", "turn"]):
		Engine.set_meta("stage", "scars")
		PerfTools.timed("scars", func(): terrain.politics.set_marks(realm_bb.get_var(&"marks", []), int(realm_bb.get_var(&"turn", 0))))
		PerfTools.timed("ruins", func(): ruins.show_marks(realm_bb.get_var(&"marks", []), int(realm_bb.get_var(&"turn", 0))))
		await _sync_step()
	# The weather, shown (weather_fx.gd): the bridge rolls it, the mirror carries it.
	if weather_fx == null and sky3d:
		weather_fx = preload("res://scripts/weather_fx.gd").new()
		weather_fx.sky3d = sky3d
		weather_fx.land3d = terrain.land3d
		add_child(weather_fx)
	if weather_fx and awareness:
		weather_fx.show_weather(String(awareness.realm.get_var(&"weather", "clear", false)), season_settle())
	if sound:
		sound.weather_settle = season_settle()  # the weather's sound comes and goes with its sky
	var season := look_season()
	if season != terrain.season or towns.towns.size() != _snowed:
		_snowed = towns.towns.size()
		Engine.set_meta("stage", "season")
		PerfTools.timed("season", func(): terrain.set_season(season, towns.towns.values().map(func(t): return t["node"]), 0.1 if _film_snap else season_settle()))  # named (G19, H4)
		await _sync_step()
	_film_snap = false
	# Roads and the countryside each in a frame of their own, so laying them out never holds the window for seconds at
	# once; and only when the roads or the towns' places changed (each has its own signature too).
	if not roads_laid or _changed(d, ["roads", "cities.place"]):
		_laying = true
		var tt := Time.get_ticks_msec()
		Engine.set_meta("stage", "roads.sync")
		PerfTools.timed("roads.sync", func(): roads.sync())
		await PerfTools.next_frame(&"main:roads")
		Engine.set_meta("stage", "kings_road")
		PerfTools.timed("kings_road", func(): roads.kings_road())
		await PerfTools.next_frame(&"main:kings_road")
		# The lanes through the woods are the roads' own (roads.gd _cut_lanes: kept by cell, cut once no road is mid-paint).
		Engine.set_meta("stage", "countryside")
		PerfTools.timed("countryside", func(): countryside.build(awareness.rec("cities", [])))
		PerfTools.mark("roads")
		roads_laid = true
		if Time.get_ticks_msec() - tt > 500:
			print_verbose("BUILD roads+countryside %d ms" % (Time.get_ticks_msec() - tt))
		await PerfTools.next_frame(&"main:countryside")  # the countryside's own frame; the scenes and the panels in the next
		_laying = false
	if _changed(d, ["scenes", "cities", "players"]):
		Engine.set_meta("stage", "scenes.sync")
		PerfTools.timed("scenes.sync", func(): scenes.sync(_houses))
		await _sync_step()
	# The panels: whatever changed, they read most of the world (ui.gd set_world); nothing changed, nothing redrawn.
	if not d.is_empty():
		Engine.set_meta("stage", "ui.set_world")
		PerfTools.timed("ui.set_world", func(): ui.set_world(_houses))
		await _sync_step()
		if ui.minimap.terrain == null:
			ui.minimap.terrain = terrain
			ui.minimap.rig = rig
		Engine.set_meta("stage", "minimap")
		PerfTools.timed("minimap", func(): ui.minimap.refresh(_houses))
		await _sync_step()
	var t_tail := Time.get_ticks_usec()  # main.sync_tail: the court and the open town's panel
	# Each season, when the sitting itself changes, and every few seconds while the court sits (the realm holds its
	# turn then, so a sitting that opened after this season's fetch still comes in), not on every reading (U12).
	var court_now := Time.get_ticks_msec()
	if int(awareness.rec("turn", 0)) != _court_turn or _changed(d, ["sitting"]) or (awareness.rec("sitting") != null and court_now - _court_at >= COURT_POLL_MS):
		_court_turn = int(awareness.rec("turn", 0))
		_court_at = court_now
		bridge.court(ui.set_court)
	if _selected >= 0 and _changed(d, ["cities", "players"]):
		_show_selected()  # the town panel reads only its town, house and player: redrawn when those changed (U12)
	PerfTools.add("main.sync_tail", Time.get_ticks_usec() - t_tail)
	if not _framed:
		_framed = true
		apply_graphics.call_deferred()  # the woods are planted by now: they take the graphics choice too
		if not _shot.has("path"):
			_home_view()
		shots._frame_for_shot()
		# The realm opens with the houses and the chronicle in view; a test shot
		# stays clear of them unless it asks (--panels).
		ui.side_panels(_shot.get("panels", false))  # closed: the world first, the ledger and chronicle a click away
		# A played realm opens on the chronicle: what is happening and what to do next (Mac 2026-11-17: "chronicles
		# should be open on start ... so it gives the person direction"); ui.json chronicle.open_at_start.
		if not _shot.has("path") and bool((Data.value("ui", "chronicle", {}) as Dictionary).get("open_at_start", true)):
			ui._chron_btn.button_pressed = true
			ui._chron_panel.visible = true
		if _shot.get("panels", false):
			ui._court_hidden = false


## Once the reign and the first chronicle batch are both in: if you've been
## here before, show the big events since you last looked.
func _try_digest() -> void:
	if _digest_done or _reign_id == "" or _first_batch.is_empty():
		return
	_digest_done = true
	# Test renders keep the away digest closed unless they ask for it (--digest=N).
	if _shot.has("path") and not _shot.has("digest"):
		return
	var f := FileAccess.open(SEEN_FILE, FileAccess.READ)
	if f:
		var data = JSON.parse_string(f.get_as_text())
		if data is Dictionary:
			_seen = data
	var last := int(_seen.get(_reign_id, -1))
	if _shot.has("digest"):
		last = int(_first_batch[-1].get("seq", 0)) - int(_shot["digest"])
	if last >= 0:
		var big := _first_batch.filter(func(e): return int(e.get("seq", 0)) > last and String(e.get("kind", "")) in DIGEST_KINDS)
		if not big.is_empty():
			var since := int(_first_batch.filter(func(e): return int(e.get("seq", 0)) > last)[0].get("turn", _world_turn))
			ui.show_digest(big, maxi(0, _world_turn - since))
	_mark_seen(_first_batch)


func _mark_seen(entries: Array) -> void:
	if _reign_id == "" or entries.is_empty() or _shot.has("path"):
		return
	_seen[_reign_id] = int(entries[-1].get("seq", 0))
	var f := FileAccess.open(SEEN_FILE, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(_seen))


## The view you start with (and return to with Z): Kingsmere and its country,
## close enough to see the town and its people, far enough to see the roads
## running out to the realm.
func _home_view() -> void:
	for c in awareness.rec("cities", []):
		if String(c.get("title", "")) == "Kingsmere" or (c.get("capital", false) and _houses.get(int(c["owner"]), {}).get("crown", false)):
			# Once the town stands: the composed town view (camera_rig.town_view; art target 01-town).
			var root: Node3D = towns.towns.get(int(c["id"]), {}).get("node") if towns else null
			if is_instance_valid(root) and root.is_inside_tree():
				var v: Array = rig.town_view(root)
				rig.go_to(v[0], float(v[2]))
				rig.goal_yaw = float(v[1])
				rig.goal_tilt = float(v[3])
			else:
				rig.frame_town(terrain.world_pos(float(c["x"]), float(c["y"])), int(c.get("size", 4)))
			return


func _on_chronicle(entries: Array) -> void:
	if not _digest_done and _first_batch.is_empty():
		_first_batch = entries
		_try_digest()
	elif _digest_done and not entries.is_empty():
		_mark_seen(entries)
		# The King's swings, as moments (the bridge's moment on a line: moments.js; moment_banner.gd): the latest one,
		# only once he is in his realm (moment_banner.gd heard): never under the menu or the loading card.
		for i in (range(entries.size() - 1, -1, -1) if ui.moment.heard(self) else []):
			var mo = entries[i].get("moment")
			if mo is Dictionary:
				var town: Dictionary = awareness.city(int(entries[i].get("city", -1))) if entries[i].get("city") != null else {}
				var at: Vector3 = terrain.world_pos(float(town["x"]), float(town["y"])) if town.has("x") else Vector3.INF
				ui.moment.show(String(mo.get("word", "")), String(mo.get("line", "")), bool(mo.get("loss", false)), at)
				break
		# A story turns: offer to go and see the people it happens to.
		for e in entries:
			if e.get("thread") and String(e.get("stage", "")) in ["crisis", "resolution", "rising"]:
				news._offer(String(e["thread"]), _follow_story.bind(e), true)


## The scenes' staged signal: the news decides what the King hears and sees (news.gd).
func _on_staged(s: Dictionary, follow: Node3D) -> void:
	news._on_staged(s, follow)


## The realm's view (world_cover.gd VIEW): what stops moving and thinking while a still screen covers the window.
func _view_group() -> void:
	for n in [terrain, towns, roads, countryside, scenes, units, villagers, labels, get_node_or_null("Traffic"), get_node_or_null("AnimLOD"), get_node_or_null("Spacing"), get_node_or_null("Decisions")]:
		if n:
			n.add_to_group(preload("res://scripts/world_cover.gd").VIEW)


## A test shot saved and the game closed (shot_harness.gd); chatter.gd calls it too.
func _take_shot() -> void:
	shots._take_shot()


## A story's people: the commoner in it if they're walking their town (the
## camera stays with them), else the town it happens in; the chronicle opens at
## the story's line with what the King can do about it (chronicle_panel.gd focus).
func _follow_story(e: Dictionary) -> void:
	if e.is_empty():
		return
	var title := String(e.get("thread", "The chronicle"))
	var cast: Array = e.get("cast", [])
	for id in cast:
		var parts := String(id).split(":")
		if parts.size() == 3 and parts[0] == "folk":
			var crowd: Array = villagers.crowds.get(int(parts[1]), [])
			var i := int(parts[2])
			if i < crowd.size() and is_instance_valid(crowd[i]["node"]):
				var n: Node3D = crowd[i]["node"]
				director.watch_at(n.global_position, 2.2, "", n)
				ui.chronicle.focus(e)
				return
	var city := int(e.get("city", -1)) if e.get("city") != null else -1
	for c in awareness.rec("cities", []):
		if int(c["id"]) == city:
			towns.ensure(city)
			var at: Vector3 = terrain.world_pos(float(c["x"]), float(c["y"]))
			director.watch_at(at, 7.0, "")
			ui.chronicle.focus(e)
			return
	ui.toast("%s: far from any road the camera can take." % title)


func _on_ground_clicked(p: Vector3) -> void:
	if ui and ui.take_world_click():
		return  # the click away from an open town card closes it, and does nothing else (town_panel.gd)
	var hosts := get_node_or_null("HostCommand")
	if hosts and hosts.take_click(p):
		return  # a host's standard, or where a host was ordered (host_command.gd)
	# (A villager is looked at on hover, folk_tip.gd; a click on the ground picks a town.)
	var c: Dictionary = towns.nearest(p)
	_selected = int(c["id"]) if not c.is_empty() else -1
	_show_selected()
	if not c.is_empty():
		rig.frame_town(terrain.world_pos(float(c["x"]), float(c["y"])), int(c.get("size", 4)))


func _show_selected() -> void:
	for c in awareness.rec("cities", []):
		if int(c["id"]) == _selected:
			var player := {}
			for p in awareness.rec("players", []):
				if int(p["id"]) == int(c["owner"]):
					player = p
			ui.show_town(c, _houses.get(int(c["owner"]), {}), player)
			return
	_selected = -1
	ui.show_town({}, {}, {})


## A house's sigil clicked (Mac's playtest: the wolf went to a lakeshore, not
## Wolfholt): the first click goes to its seat and frames the castle; clicked
## again while there, it goes with the house's host in the field.
var _house_seen := -1  # the house whose seat the last sigil click framed
func _follow_house(pid: int) -> void:
	var name := "The house"
	for p in awareness.rec("players", []):
		if int(p["id"]) == pid:
			name = String((p.get("house", {}) as Dictionary).get("name", name))
	var seat := -1
	for c in awareness.rec("cities", []):
		if int(c["owner"]) == pid and (c.get("capital", false) or seat < 0):
			seat = int(c["id"])
	# The first click frames the castle and opens nothing over it (Anno 1800's notification
	# jump: the camera goes to the thing; its panel waits for a click on it).
	if seat >= 0 and _house_seen != pid:
		_house_seen = pid
		director.stop()  # a host followed before must not pull the view back off the seat
		for c in awareness.rec("cities", []):
			if int(c["id"]) == seat:
				rig.frame_town(terrain.world_pos(float(c["x"]), float(c["y"])), int(c.get("size", 4)))
		_frame_castle(seat)
		return
	_house_seen = -1
	var host: Node3D = units.army_of(pid)
	if host:
		director.watch_at(host.global_position, rig.knob("go_to.host", 12.0), "%s's host" % name, host)  # from above the canopy, not through it
		return
	for c in awareness.rec("cities", []):
		if int(c["owner"]) == pid and c.get("capital", false):
			_focus_city(int(c["id"]))
			return
	for c in awareness.rec("cities", []):
		if int(c["owner"]) == pid:
			_focus_city(int(c["id"]))
			return


## A house's words as the King opens its town, in its ruler's voice: the Crown's is the King himself (/world royals.king,
## bridge royals.js), a great house's its lord (the bridge's court, /house lord). sound_v2.gd chooses the voice.
func _house_speaks(owner: int, house: Dictionary) -> void:
	if bool(house.get("crown", false)):
		var royals = awareness.rec("royals", {})
		var king = royals.get("king", {}) if royals is Dictionary else {}
		sound.sounds_v2.house_words(house, king if king is Dictionary else {})
		return
	bridge.house(owner, func(d): sound.sounds_v2.house_words(house, d.get("lord", {}) if d is Dictionary and d.get("lord") is Dictionary else {}), true)

## A seat's castle in the middle of the view, seen from its town's side (its gate
## faces the square), at the low oblique angle, turned so no tall building hides it.
func _frame_castle(city_id: int) -> void:
	var t = towns.towns.get(city_id)
	var castle: Node3D = (t["node"] as Node3D).get_node_or_null("Castle") if t is Dictionary and is_instance_valid(t.get("node")) else null
	if castle == null:
		return  # a seat with no castle built yet: the town's own framing stands
	rig.go_to(castle.global_position + Vector3.UP * 0.8, rig.knob("go_to.castle", 11.0))  # the keep centred: the one framing rule (camera_rig.go_to)


func _focus_city(city_id: int) -> void:
	for c in awareness.rec("cities", []):
		if int(c["id"]) == city_id:
			_selected = city_id
			_show_selected()
			rig.frame_town(terrain.world_pos(float(c["x"]), float(c["y"])), int(c.get("size", 4)))
			return
	ui.toast("That town is no more.")


## The camera to a town, its card left shut (news and the chronicle go to a place; picking the town is the King's click).
## The camera goes to a town on the King's click (Go there, an answer, a name): the town is made whole first, its
## buildings raised and its people staged, then the camera glides there (Mac 2026-11-16: "when it pans it should make
## sure the stuff is rendered"; open worlds load the destination before they arrive). A word at once that it's on its
## way; at most camera.json arrive.wait seconds before it goes regardless.
var _look_run := 0
func _look_city(city_id: int) -> void:
	for c in awareness.rec("cities", []):
		if int(c["id"]) == city_id:
			var at: Vector3 = terrain.world_pos(float(c["x"]), float(c["y"]))
			_look_run += 1
			var run := _look_run
			var wait := float(Data.num("camera", "arrive.wait", 2.5))
			preload("res://scripts/view_tier.gd").prefetch(at, wait + 3.0)
			if not _town_ready(city_id):
				ui.toast("To %s…" % String(c.get("title", c.get("name", "the town"))))
			var until := Time.get_ticks_msec() + int(wait * 1000.0)
			towns.ensure(city_id)
			while not _town_ready(city_id) and Time.get_ticks_msec() < until:
				await get_tree().process_frame
			if run == _look_run:
				rig.frame_town(at, int(c.get("size", 4)))
			return


## Whether a town stands whole: raised, and its life (its people, stalls and scenes) staged (towns.gd Life's sig).
func _town_ready(city_id: int) -> bool:
	var t: Dictionary = towns.towns.get(city_id, {})
	var node = t.get("node")
	if not (node is Node3D) or not is_instance_valid(node) or towns._queue.has(city_id):
		return false
	var life: Node = (node as Node3D).get_node_or_null("Life")
	return life != null and life.has_meta("sig")


func _focus_house(owner: int) -> void:
	for c in awareness.rec("cities", []):
		if int(c["owner"]) == owner and c.get("capital", false):
			_selected = int(c["id"])
			_show_selected()
			rig.frame_town(terrain.world_pos(float(c["x"]), float(c["y"])), int(c.get("size", 4)))
			return


func _on_decree(action: String, building: String, to: int) -> void:
	if _selected < 0 and action != "levy" and action != "banners":
		ui.toast("First choose a town: click one on the map.")
		return
	_order(action, _selected, building, to)


## Every order the King gives goes out here; a war first sits the war council (war_council.gd), and goes only if he
## declares.
func _order(action: String, city: int, building := "", to := -1, matter := "") -> void:
	if action == "war":
		ui.war_council.ask(city, func(): bridge.decree(action, city, building, to, matter))
		return
	bridge.decree(action, city, building, to, matter)


## The character view on one person; the house record is swapped for the
## world's own (with its sigil) when there is one.
const Settings := preload("res://scripts/settings.gd")


var _framed_at := Vector3.ZERO  # where the scene the camera is showing is
var _framed_until := 0  # game msec: until then, other scenes don't take the camera
var _game_ms := 0.0  # milliseconds of game time since the view began
var _voice: AudioStreamPlayer



## A line spoken aloud in the speaker's own voice; a new line cuts off the last.
## done runs when they've finished (or at once, if there's no voice to be had).
func _say_aloud(text: String, who: Dictionary, done := Callable()) -> void:
	if not Settings.get_value("voices"):
		if done.is_valid():
			done.call()
		return
	bridge.voice(text, who, func(stream):
		if stream == null:
			if done.is_valid():
				done.call()
			return
		if _voice == null:
			_voice = AudioStreamPlayer.new()
			_voice.bus = sound.voice_bus() if sound else "Master"
			_voice.finished.connect(func(): if sound: sound.voice_ended())
			add_child(_voice)
			_keep_running(_voice)
		if sound:
			sound.voice_started()
		_voice.stream = stream
		_voice.volume_db = linear_to_db(maxf(0.01, float(Settings.get_value("voice_volume"))))
		for c in _voice.finished.get_connections():
			_voice.finished.disconnect(c["callable"])
		if done.is_valid():
			_voice.finished.connect(done, CONNECT_ONE_SHOT)
		_voice.play())


## Steps into someone (walking.gd); the film harness and cinematics.gd call it here.
func _take_control(p: Dictionary, h: Dictionary) -> void:
	walking._take_control(p, h)


## Someone opened from anywhere (the court, the map, a house's card): their page of the Lore.
func _open_person(id: String, house: Dictionary, _from := "the realm") -> void:
	lore.open_person(id, _houses.get(int(house.get("id", -1)), house) if house.has("id") else house)


## Where a matter at court belongs in the world: the bridge's own place for it
## (item.place, one owner), or nowhere: then its card stands where the court's
## always does. Vector3.INF before the land is laid.
func _place_of(item: Dictionary) -> Vector3:
	var pl = item.get("place")
	if terrain == null or terrain.width == 0 or not (pl is Dictionary and pl.has("x") and pl.has("y")):
		return Vector3.INF
	return terrain.world_pos(float(pl["x"]), float(pl["y"]))
