extends Node
## The realm's sound: ambience beds that follow the camera, stingers on events,
## music that follows the realm's mood, quiet UI sounds, and ducking under
## voices. Owns the audio buses (made at runtime; no bus layout file):
##   Master <- Music, Ambience, SFX, Voice, UI
## Music and Ambience also carry a compressor keyed by the Voice bus, so any
## line played on "Voice" pulls them down by itself; voice_started/ended adds a
## deeper, slower dip on top. Design and asset list: AUDIO.md.
##
## API (all safe to call every frame; missing files are skipped silently):
##   set_view(zoom_distance: float, near_town: Dictionary, season: String,
##            night: bool, weather := "clear")
##       Every frame (or a few times a second) from main.gd. zoom_distance is
##       rig.distance (0.35 close .. 260 whole realm). near_town is the town
##       under the camera, {} for none (town_sounds builds it); keys read (all optional; a building not named
##       is not heard): size:int, market/forge/church/tavern/coastal/river/north/siege:bool.
##       season: spring|summer|autumn|winter. weather: clear|rain|snow|storm.
##   set_interior(room: String)   great_hall|tavern|chapel|cottage, "" for out.
##   event(kind: String, at := Vector3.INF)
##       A stinger. Kinds: battle, battle_end, clash, horn, siege, feast,
##       death, crown (succession, coronation), marriage, alliance, dead
##       (the dead beyond the wall), famine, plague, rebellion (civil_war,
##       raid), sack (city_destroyed, razed), handover (city_transferred),
##       unit_killed, act (an act of the reign turns: bells). Unknown kinds do nothing. `at` places it in the world.
##   mood(kind: String)   calm|court|feast|tension|dead|battle. The realm's
##       standing mood; battle/feast/dead events lift it for a while on their own.
##   ui(kind: String)     sounds.json ui: click|open|close|page|seal|decree|parchment|quill|error|coins|coin|event|lapse.
##   footstep(surface: String, at: Vector3)   grass|wood|snow (the lord you control).
##   voice_started() / voice_ended()   around each spoken line.
##   voice_bus() -> String   "Voice": set the voice player's bus to this.
##   set_volume(bus: String, linear: float) / volume(bus) -> float

const Assets := preload("res://scripts/assets.gd")  # the one way to read (a ticket): the beds and the music
const Ticker := preload("res://scripts/ticker.gd")  # the one tick (P4): called at its relevance tier's rate, with the time since its last call
const ROOT := "res://assets/audio/"
const BUSES := {"Music": -6.0, "Ambience": -4.0, "SFX": -2.0, "Voice": 0.0, "UI": -8.0}
static var DUCK_MUSIC_DB: float = preload("res://scripts/data.gd").num("sounds", "scape.duck_music_db", -9.0)  # extra dip while someone speaks
static var DUCK_AMB_DB: float = preload("res://scripts/data.gd").num("sounds", "scape.duck_ambience_db", -5.0)
static var FADE: float = preload("res://scripts/data.gd").num("sounds", "scape.fade", 0.6)  # seconds for an ambience layer to move halfway to its target
# The weather is mood under the world, never over it (Manor Lords, Journey): its
# beds play on their own bus under Ambience, mixed well below footsteps and
# voices, and ducked by anything played on SFX or Voice (Godot's sidechain
# compressor), so a horn, a cheer or talk always cuts through.
const WEATHER_BEDS := ["rain", "storm", "rain_roof", "snow_wind"]
static var WEATHER_DB: float = preload("res://scripts/data.gd").num("sounds", "scape.weather_db", -18.0)  # the Weather bus, under Ambience
var weather_settle := 30.0  # seconds a change of weather takes to come in or go (main: a quarter season, as the sky)
var _weather := {"rain": 0.0, "storm": 0.0, "snow": 0.0}  # the weather's own strength, eased over weather_settle

# Ambience layers: file and loudness (dB) at full presence.
const BEDS := {
	"realm_wind": ["ambience/realm_wind.ogg", -4.0],
	"realm_sea": ["ambience/realm_sea.ogg", -6.0],
	"shore_gulls": ["ambience/shore_gulls.ogg", -10.0],
	"town_day": ["ambience/town_day.ogg", -6.0],
	"town_bustle": ["ambience/town_bustle.ogg", -9.0],
	"market": ["ambience/market.ogg", -8.0],
	"forge": ["ambience/forge.ogg", -9.0],
	"tavern": ["ambience/tavern.ogg", -8.0],
	"birds_day": ["ambience/birds_day.ogg", -6.0],
	"forest": ["ambience/forest.ogg", -9.0],
	"night": ["ambience/night.ogg", -5.0],
	"crows": ["ambience/crows.ogg", -12.0],
	"rain": ["ambience/rain.ogg", -3.0],
	"storm": ["ambience/storm.wav", -4.0],  # rain and thunder (DoKashiteru, CC-BY 3.0)
	"rain_roof": ["ambience/rain_roof.ogg", -4.0],
	"snow_wind": ["ambience/snow_wind.ogg", -5.0],
	"campfire": ["ambience/campfire.ogg", -6.0],
	"river": ["ambience/river.ogg", -10.0],
	"dead_north": ["ambience/dead_north.ogg", -6.0],
	"battle": ["sfx/battle_loop.ogg", -2.0],
	"battle_far": ["sfx/battle_far.ogg", -6.0],
	"feast": ["sfx/feast_cheers.ogg", -6.0],
	"drums": ["sfx/war_drums.ogg", -6.0],
}

# Music by mood. Calm plays with long silences between pieces; the rest back to back.
## Music by mood (sounds.json music: each mood's pieces and level): calm, court, feast, unrest, war, siege, battle,
## dead. Calm plays with long silences between pieces; the rest back to back, crossfaded on a change.
static func _music_of(m: String) -> Dictionary:
	return (preload("res://scripts/data.gd").value("sounds", "music", {}) as Dictionary).get(m, {})
const CALM_GAP := Vector2(25.0, 70.0)  # seconds of silence between calm pieces

# Stingers: kind -> list of [takes, dB, delay s]; beds lifted: kind -> [bed, seconds].
# Takes split by "|" play as one AudioStreamRandomizer: never the same take twice
# running. The war horn sounds only for what's hostile (war, raids, rebellion,
# sacks, a lord's treachery: main.gd sends "horn"); a town handed over in peace
# gets a quiet fanfare.
const STINGS := {
	"battle": [["sfx/war_horn.ogg|sfx/war_horn_near.ogg", -2.0, 0.0], ["sfx/charge_yell.ogg", -4.0, 2.5]],
	"charge": [["sfx/charge_yell.ogg", -9.0, 0.0]],  # a regiment breaks into its run at the foe (army_field.gd _advance)
	"clash": [["sfx/sword_clash_1.wav|sfx/sword_clash_2.wav|sfx/sword_clash_3.wav", -6.0, 0.0]],
	"unit_killed": [["sfx/sword_clash_1.wav|sfx/sword_clash_2.wav|sfx/sword_clash_3.wav|sfx/hit_metal_0.wav|sfx/hit_metal_1.wav|sfx/hit_metal_2.wav|sfx/hit_plate_0.wav|sfx/hit_plate_1.wav|sfx/hit_plate_2.wav|sfx/hit_metal_3.ogg|sfx/hit_metal_4.ogg|sfx/hit_plate_3.ogg|sfx/hit_plate_4.ogg", -8.0, 0.0]],
	"horn": [["sfx/war_horn.ogg|sfx/war_horn_near.ogg", -3.0, 0.0]],
	"siege": [["sfx/war_horn.ogg|sfx/war_horn_near.ogg", -3.0, 0.0], ["sfx/catapult.ogg", -4.0, 4.0]],
	"feast": [["sfx/cheer.ogg", -6.0, 0.0]],
	"death": [["sfx/funeral_bell.ogg", -3.0, 0.0]],
	"crown": [["sfx/fanfare.ogg", -3.0, 0.0], ["sfx/cheer.ogg", -8.0, 3.0], ["ambience/church_bells.ogg", -8.0, 5.0]],
	"marriage": [["ambience/church_bells.ogg", -5.0, 0.0], ["sfx/cheer.ogg", -10.0, 4.0]],
	"act": [["ambience/church_bells.ogg", -6.0, 0.0]],
	"victory": [["sfx/fanfare.ogg", -3.0, 0.0], ["sfx/cheer.ogg", -6.0, 0.8]],  # a battle of the King's won (moment_banner.gd)
	"defeat": [["sfx/toll_bell.ogg", -4.0, 0.0], ["sfx/famine_drone.ogg", -10.0, 0.5]],  # and lost  # an act of the reign turns: the bells over Kingsmere
	"alliance": [["sfx/fanfare.ogg", -8.0, 0.0]],
	"dead": [["sfx/dead_horde.ogg", -2.0, 0.0], ["sfx/wolf_howl.ogg", -6.0, 6.0]],
	"famine": [["sfx/famine_drone.ogg", -6.0, 0.0], ["sfx/toll_bell.ogg", -8.0, 2.0]],
	"plague": [["sfx/toll_bell.ogg", -5.0, 0.0]],
	"rebellion": [["sfx/war_horn.ogg|sfx/war_horn_near.ogg", -4.0, 0.0]],
	"sack": [["sfx/war_horn.ogg|sfx/war_horn_near.ogg", -3.0, 0.0], ["sfx/toll_bell.ogg", -8.0, 3.0]],
	"handover": [["sfx/fanfare.ogg", -14.0, 0.0]],
	"vigil": [["sfx/war_drums.ogg", -12.0, 0.0]],  # a slow drum while the town gathers in silence (a hanging, never shown)
	"rider": [["sfx/gallop.ogg", -8.0, 0.0]],  # the King's rider sets out
	"muster": [["sfx/march.ogg", -6.0, 0.0], ["sfx/charge_yell.ogg", -14.0, 1.5]],  # men gather and march out
	"grain": [["sfx2/cart_wheels_1.ogg|sfx2/cart_wheels_2.ogg|sfx2/cart_wheels_3.ogg", -8.0, 0.0]],  # the King's grain wagons roll out
	"tribute": [["sfx/coins.wav|sfx/coins_1.ogg|sfx/coins_2.ogg", -8.0, 0.0], ["sfx/gallop.ogg", -12.0, 0.6]],  # the crown's purse, and the rider who carries it
	"ward": [["sfx/gallop.ogg", -10.0, 0.0]],  # the ward's party on the road
}
const ALIASES := {"succession": "crown", "coronation": "crown", "reign_end": "death", "civil_war": "rebellion",
	"raid": "rebellion", "city_destroyed": "sack", "razed": "sack", "city_transferred": "handover"}
const LIFT_BED := {"battle": ["battle", 40.0], "siege": ["drums", 45.0], "feast": ["feast", 50.0], "dead": ["dead_north", 90.0]}
const LIFT_MOOD := {"battle": ["battle", 60.0], "siege": ["battle", 60.0], "feast": ["feast", 90.0], "dead": ["dead", 120.0],
	"death": ["unrest", 40.0], "defeat": ["unrest", 60.0], "famine": ["unrest", 60.0], "rebellion": ["unrest", 60.0], "sack": ["unrest", 60.0]}
const MAX_STINGERS := 12

var _beds := {}  # name -> {player, level (0..1), target}
var _cache := {}  # path -> AudioStream or null
var _view := {"d": 120.0, "town": {}, "season": "summer", "night": false, "weather": "clear"}
var _interior := ""
var _lift_bed := {}  # bed -> seconds left
var _lift_mood := ["", 0.0]  # mood, seconds left
var _base_mood := "calm"
var _playing_mood := ""
var _music: Array[AudioStreamPlayer] = []
var _music_on := 0  # which of the two players is current
var _music_gap := 3.0  # silence left before the next piece
var _last_track := ""
var _speaking := 0
var _speak_time := 0.0
var _duck := 0.0  # 0..1
var _bells_in := 60.0
var _ui_last := {}
var _stingers := 0
var _lowpass: AudioEffectLowPassFilter
var _rng := RandomNumberGenerator.new()


## The realm's sound table (sound_v2.gd, realm/data/sounds.json): every one-shot the interface plays, the
## positional sources, calls, birds by season and hour and the events' sounds over these beds; the moves'
## sounds too (clips: each tool's strike measured on its clip).
var sounds_v2: Node  # sound_v2.gd
var _clip_sounds := CLIP_SOUNDS.duplicate()  # a move's sounds: the steps here, the tools' strikes from the table
var _post_sounds := {}  # post -> clip -> [sound ("" for none), at, chance]: the same move heard as that work (sounds.json posts)


func _ready() -> void:
	_rng.randomize()
	sounds_v2 = load("res://scripts/sound_v2.gd").new()
	sounds_v2.name = "SoundV2"
	sounds_v2.scape = self
	add_child(sounds_v2)
	for clip in (preload("res://scripts/data.gd").value("sounds", "clips", {}) as Dictionary):
		var row: Dictionary = preload("res://scripts/data.gd").value("sounds", "clips", {})[clip]
		_clip_sounds[clip] = [String(row["sound"]), row.get("at", [0.5]), float(row.get("chance", 1.0))]
	var posts: Dictionary = preload("res://scripts/data.gd").value("sounds", "posts", {})
	for post in posts:
		if String(post).begins_with("_"):
			continue
		var by_clip := {}
		for clip in posts[post]:
			var row: Dictionary = posts[post][clip]
			var at: Array = row.get("at", (_clip_sounds.get(clip, ["", [0.5]]) as Array)[1])
			by_clip[clip] = [String(row.get("sound", "")), at, float(row.get("chance", 1.0))]
		_post_sounds[post] = by_clip
	# Every clip anyone plays (people.gd): the work and the walking are heard in time with the move.
	preload("res://scripts/people.gd").listen(_on_clip)
	for bus in BUSES:
		_bus(bus, BUSES[bus])
	_bus("Weather", WEATHER_DB, "Ambience")
	for side in ["SFX", "Voice"]:
		var w := AudioEffectCompressor.new()
		w.sidechain = side
		w.threshold = -36.0
		w.ratio = 8.0
		w.attack_us = 10000.0
		w.release_ms = 600.0
		AudioServer.add_bus_effect(AudioServer.get_bus_index("Weather"), w)
	for bus in ["Music", "Ambience"]:
		var c := AudioEffectCompressor.new()
		c.sidechain = "Voice"
		c.threshold = -28.0
		c.ratio = 4.0
		c.attack_us = 20000.0
		c.release_ms = 450.0
		AudioServer.add_bus_effect(AudioServer.get_bus_index(bus), c)
	_lowpass = AudioEffectLowPassFilter.new()
	_lowpass.cutoff_hz = 20000.0
	AudioServer.add_bus_effect(AudioServer.get_bus_index("Ambience"), _lowpass)
	for i in 2:
		var p := AudioStreamPlayer.new()
		p.bus = "Music"
		p.volume_db = -80.0
		add_child(p)
		_music.append(p)
	_music[0].finished.connect(_on_track_done.bind(0))
	_start_recording()
	_music[1].finished.connect(_on_track_done.bind(1))


# --- API ---------------------------------------------------------------------

## What the town `id` sounds of: the store's facts on it (its size, a siege, how far north it lies) and the buildings
## towns.gd stood in it (`town`, its node: meta places, the square's market, tavern and sept; meta trades, the forge
## and the armoury, the alehouse). The sounds follow what stands, never the town's size (integration audit #6).
## {} for no town.
static func town_sounds(id: int, town: Node) -> Dictionary:
	var st: Node = preload("res://scripts/awareness.gd").store()
	if st == null or id < 0:
		return {}
	var c: Dictionary = st.city(id)
	if c.is_empty():
		return {}
	var places: Dictionary = town.get_meta("places", {}) if town else {}
	var trades: Array = (town.get_meta("trades", []) as Array).map(func(t): return String(t.get("component", ""))) if town else []
	return {"size": int(c.get("size", 1)), "market": places.has("market"), "tavern": places.has("tavern") or "alehouse" in trades,
		"church": places.has("sept"), "forge": "forge" in trades or "armoury" in trades,
		"siege": preload("res://scripts/awareness.gd").city_in(c, "siege"), "north": int(c.get("y", 999)) < 25}  # the bridge's one decision (view.js states)


func set_view(zoom_distance: float, near_town: Dictionary, season: String, night: bool, weather := "clear") -> void:
	_view = {"d": zoom_distance, "town": near_town, "season": season, "night": night, "weather": weather}


func set_interior(room: String) -> void:
	# The door, as he goes in or comes out: the one place the room changes.
	if room != _interior:
		var s: AudioStream = takes_of("sfx/door_open.wav|sfx/door_open_1.ogg" if room != "" else "sfx/door_close.wav|sfx/door_close_1.ogg|sfx/door_close_2.ogg|sfx/door_close_3.ogg")
		if s:
			_one_shot(s, "SFX", -8.0, Vector3.INF, _rng.randf_range(0.95, 1.05))
	_interior = room


## A scene the bridge staged (scenes.gd), heard where it happens: the kinds
## that have a sound of their own (data/sounds.json staged: a rider's gallop, a muster's march, a vigil's
## drum), and the King's own scenes as they land (staged_king: his feast cheered, his grain wagons rolling,
## his purse, a ward's party); a lord's scene keeps its own cue (news.gd), never both. War and the
## chronicle's news sound through event() as before.
const Data := preload("res://scripts/data.gd")
const STAGED := {"vigil": "vigil", "rider": "rider", "muster": "muster"}
func staged(kind: String, at := Vector3.INF, lord := false) -> void:
	var cue := String((Data.value("sounds", "staged", STAGED) as Dictionary).get(kind, ""))
	if cue == "" and not lord:
		cue = String((Data.value("sounds", "staged_king", {}) as Dictionary).get(kind, ""))
	if cue != "":
		event(cue, at)


## A host given an order (host_command.gd): heard as it sets off (data/sounds.json orders: march -> the drum).
func ordered(order: String) -> void:
	var cue := String((Data.value("sounds", "orders", {}) as Dictionary).get(order, ""))
	if cue != "":
		event(cue)


func event(kind: String, at := Vector3.INF) -> void:
	kind = ALIASES.get(kind, kind)
	if kind == "battle_end":
		_lift_bed.erase("battle")
		if _lift_mood[0] == "battle":
			_lift_mood = ["", 0.0]
		return
	for s in STINGS.get(kind, []):
		_sting(s[0], s[1], s[2], at)
	sounds_v2.event(kind, at)
	if LIFT_BED.has(kind):
		_lift_bed[LIFT_BED[kind][0]] = LIFT_BED[kind][1]
	if LIFT_MOOD.has(kind):
		_lift_mood = [LIFT_MOOD[kind][0], LIFT_MOOD[kind][1]]


func mood(kind: String) -> void:
	if not _music_of(kind).is_empty():
		_base_mood = kind


## An interface sound, played at once from the table (sounds.json ui: kind -> sound): every click answered
## within a frame (Into the Breach's instant reply). The same kind fired twice within ui_gap is one sound.
func ui(kind: String) -> void:
	var name := String((Data.value("sounds", "ui", {}) as Dictionary).get(kind, ""))
	if name == "":
		return
	var now := Time.get_ticks_msec()
	if now - int(_ui_last.get(kind, 0)) < int(Data.num("sounds", "ui_gap", 0.08) * 1000.0):
		return
	_ui_last[kind] = now
	sounds_v2.play(name, Vector3.INF, "ui:" + kind)
	sounds_v2.event("ui_" + kind)  # a decree sealed rings the bell over the realm (sounds.json events)


## A crowd's steps are a texture, never a drumbeat (Mac: a thud near the feast's fire,
## where the town gathers): heard only near the lens, a handful a second at most,
## each falling away within a few paces.
static var STEP_REACH: float = preload("res://scripts/data.gd").num("sounds", "scape.step_reach", 3.0)  # game units from the camera (about 25 m)
static var STEPS_A_SECOND: int = int(preload("res://scripts/data.gd").num("sounds", "scape.steps_a_second", 6))
static var STEP_DB: float = preload("res://scripts/data.gd").num("sounds", "scape.step_db", -18.0)
var _step_times: Array = []  # when the last steps sounded (ms)


func footstep(surface: String, at: Vector3) -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam and cam.global_position.distance_to(at) > STEP_REACH:
		return
	var now := Time.get_ticks_msec()
	while not _step_times.is_empty() and now - int(_step_times[0]) > 1000:
		_step_times.pop_front()
	if _step_times.size() >= STEPS_A_SECOND:
		return
	_step_times.append(now)
	var takes := PackedStringArray()
	for i in 5:
		takes.append("sfx/step_%s_%d.%s" % [surface, i, "ogg" if surface == "stone" else "wav"])
	var s: AudioStream = takes_of("|".join(takes), 1.08)
	if s:
		_one_shot(s, "SFX", STEP_DB, at, 1.0, true)


func voice_started() -> void:
	_speaking += 1
	_speak_time = 0.0


func voice_ended() -> void:
	_speaking = maxi(0, _speaking - 1)


func voice_bus() -> String:
	return "Voice"


func set_volume(bus: String, linear: float) -> void:
	var i := AudioServer.get_bus_index(bus)
	if i >= 0:
		_chosen[bus] = linear_to_db(maxf(linear, 0.0001))
		AudioServer.set_bus_volume_db(i, _chosen[bus])
		_levels_moved = true  # a ducked bus takes its new level under the duck on the next tick


func volume(bus: String) -> float:
	var i := AudioServer.get_bus_index(bus)
	return db_to_linear(_level(bus)) if i >= 0 else 0.0


# --- Every frame -------------------------------------------------------------

## Every frame on the one tick (ticker.gd), whatever is seen: fades, ducks and the music keep the wall's time. The
## ticker times it for the probe under its name.
func _enter_tree() -> void:
	Ticker.add(self, _tick)


func _tick(delta: float) -> void:
	if not _taps.is_empty():
		_log_levels(delta)
	_process_timed(delta)


## The main thread only applies (Mac 2026-12-03; soundscape was 1227 ms over 13815 frames in Kingsmere, GOC_PERF_PROBE):
## the beds' mix (a 25-bed target table built afresh and every player's volume set) runs at MIX_HZ, not every frame
## (Godot ramps a player's volume across each mix block, so a 10 Hz step of a 0.6 s fade is not heard); the near-
## people scan for the moves' sounds is walked a slice a frame; the probe's label is only formatted while probing.
const MIX_EVERY := 0.1  # seconds between mixes of the beds
var _mix_in := 0.0
var _mix_dt := 0.0
func _process_timed(delta: float) -> void:
	_tick_lifts(delta)
	_mix_dt += delta
	_mix_in -= delta
	if _mix_in <= 0.0:
		_mix_in = MIX_EVERY
		_mix_beds(_mix_dt)
		_mix_dt = 0.0
	_tick_bells(delta)
	_tick_music(delta)
	_tick_duck(delta)
	if not preload("res://scripts/perf_tools.gd").probing:
		_tick_clips(delta)
		return
	var pt := Time.get_ticks_usec()
	_tick_clips(delta)
	preload("res://scripts/perf_tools.gd").add("clip_sounds %d/%d" % [_near_clips.size(), _clips.size()], Time.get_ticks_usec() - pt)


func _tick_lifts(delta: float) -> void:
	for b in _lift_bed.keys():
		_lift_bed[b] -= delta
		if _lift_bed[b] <= 0.0:
			_lift_bed.erase(b)
	if _lift_mood[1] > 0.0:
		_lift_mood[1] -= delta
		if _lift_mood[1] <= 0.0:
			_lift_mood = ["", 0.0]


## What each bed should be at from the view: 0 silent .. 1 full.
func _targets(dt: float) -> Dictionary:
	var d: float = _view["d"]
	var town: Dictionary = _view["town"]
	var season: String = _view["season"]
	var night: bool = _view["night"]
	var weather: String = _view["weather"]
	var day := 0.0 if night else 1.0
	var far := smoothstep(60.0, 200.0, d)  # the whole realm
	var near := 0.0 if town.is_empty() else 1.0 - smoothstep(14.0, 60.0, d)  # in a town
	var close := 0.0 if town.is_empty() else 1.0 - smoothstep(4.0, 22.0, d)  # in its streets
	var country := (1.0 - far) * (1.0 - near)  # between towns, low over the land
	var size := clampf(float(town.get("size", 3)) / 8.0, 0.25, 1.0)
	var green: float = {"spring": 1.0, "summer": 1.0, "autumn": 0.5, "winter": 0.0}.get(season, 1.0)
	var winter := 1.0 if season == "winter" else 0.0
	# The weather's own strength, coming in and going over weather_settle (as the sky does).
	var kw := 1.0 - exp(-dt * 3.0 / maxf(weather_settle, 1.0))
	_weather["rain"] = lerpf(_weather["rain"], 1.0 if weather in ["rain", "storm"] else 0.0, kw)
	_weather["storm"] = lerpf(_weather["storm"], 1.0 if weather == "storm" else 0.0, kw)
	_weather["snow"] = lerpf(_weather["snow"], 1.0 if weather == "snow" else 0.0, kw)
	var wet: float = _weather["rain"]
	var snowing: float = _weather["snow"]
	# Fuller at the street, quiet and distant from the realm view.
	var street := 1.0 - smoothstep(2.0, 40.0, d)
	var hear_weather := lerpf(0.2, 1.0, street)
	var siege := 1.0 if town.get("siege", false) else 0.0
	var t := {}
	t["realm_wind"] = maxf(far * (1.0 - 0.6 * winter), 0.25 * country)
	t["realm_sea"] = far * 0.7 + near * (1.0 if town.get("coastal", false) else 0.0) * 0.6
	t["shore_gulls"] = near * day * (1.0 if town.get("coastal", false) else 0.0)
	t["town_day"] = near * day * (1.0 - 0.5 * winter) * (1.0 - siege)
	# Rain thins the crowd a little; it never empties the street of its sound.
	t["town_bustle"] = near * day * size * (1.0 - 0.25 * wet) * (1.0 - siege)
	t["market"] = close * day * (1.0 if town.get("market", false) else 0.0) * (1.0 - 0.35 * wet) * (1.0 - siege)
	t["forge"] = close * day * (1.0 if town.get("forge", false) else 0.0)
	t["tavern"] = close * (1.0 if town.get("tavern", false) else 0.0) * (0.9 if night else 0.3)
	t["birds_day"] = (country + near * 0.4) * day * green * (1.0 - wet)
	t["forest"] = country * 0.6 * day * green
	t["night"] = (country + near) * (1.0 - far) * (1.0 - day) * green * (1.0 - wet)
	t["crows"] = (country + near * 0.5) * (1.0 - green) * day * 0.7 + siege * 0.5
	t["rain"] = wet * hear_weather
	t["storm"] = float(_weather["storm"]) * hear_weather
	# Snowfall is hushed: a breath of wind while it falls, a little more over the
	# whole winter realm; only a storm brings real wind.
	t["snow_wind"] = maxf(winter * 0.12 * far, snowing * 0.15 * hear_weather)
	t["river"] = near * (1.0 if town.get("river", false) else 0.0) * 0.8
	t["dead_north"] = (1.0 if town.get("north", false) and _base_mood == "dead" else 0.0) * maxf(near, far)
	t["battle"] = 0.0
	t["battle_far"] = 0.0
	t["feast"] = 0.0
	t["drums"] = siege * near
	if _interior != "":
		# Indoors: the room's own bed, the weather heard through the roof, the town muffled.
		for k in t:
			t[k] *= 0.35
		t["rain_roof"] = wet
		t["campfire"] = 0.0 if _interior == "chapel" else 1.0
		t["tavern"] = 1.0 if _interior == "tavern" else t["tavern"]
	# Events lift their beds; a battle is louder close than seen from far off.
	for b in _lift_bed:
		var left: float = minf(1.0, _lift_bed[b] / 6.0)  # fades over its last six seconds
		if b == "battle":
			t["battle"] = maxf(t.get("battle", 0.0), left * (1.0 - smoothstep(10.0, 80.0, d)))
			t["battle_far"] = maxf(t.get("battle_far", 0.0), left * smoothstep(10.0, 80.0, d) * 0.8)
		else:
			t[b] = maxf(t.get(b, 0.0), left)
	return t


func _mix_beds(delta: float) -> void:
	var t := _targets(delta)
	var k := 1.0 - pow(0.5, delta / FADE)
	_lowpass.cutoff_hz = lerpf(_lowpass.cutoff_hz, 1100.0 if _interior != "" else 20000.0, k)
	for name in BEDS:
		var want: float = clampf(t.get(name, 0.0), 0.0, 1.0)
		var bed: Dictionary = _beds.get(name, {})
		if bed.is_empty():
			if want < 0.01:
				continue
			if not _read(BEDS[name][0]):
				continue  # read on the loader threads first: the bed comes in from silence once it is in
			var s: AudioStream = _load(BEDS[name][0], true)
			if s == null:
				continue
			var p := AudioStreamPlayer.new()
			p.bus = "Weather" if name in WEATHER_BEDS else "Ambience"
			p.stream = s
			p.volume_db = -80.0
			add_child(p)
			# Start somewhere in the loop so two visits don't sound the same.
			p.play(_rng.randf() * maxf(0.0, s.get_length() - 1.0))
			bed = {"player": p, "level": 0.0}
			_beds[name] = bed
		bed["level"] = lerpf(bed["level"], want, k)
		var p: AudioStreamPlayer = bed["player"]
		if bed["level"] < 0.005 and want < 0.01:
			p.queue_free()
			_beds.erase(name)
			continue
		p.volume_db = BEDS[name][1] + linear_to_db(maxf(bed["level"], 0.0001))


## Church bells now and then over a town by day (and for crowns, deaths, weddings).
func _tick_bells(delta: float) -> void:
	_bells_in -= delta
	if _bells_in > 0.0:
		return
	_bells_in = _rng.randf_range(120.0, 300.0)
	var town: Dictionary = _view["town"]
	if town.is_empty() or _view["night"] or _interior != "" or not town.get("church", false):
		return
	var near := 1.0 - smoothstep(10.0, 60.0, float(_view["d"]))
	if near > 0.1:
		_sting("ambience/church_bells.ogg", -10.0 + linear_to_db(near), 0.0, Vector3.INF)


# --- Moves, heard ----------------------------------------------------------------

## The sounds a move makes, at fractions of its cycle: a walk's two footfalls,
## a hammer's blow, an axe's bite. Keyed by the clip as it plays (people.gd's
## hook), never a timer of its own guessing; only for people near the camera.
const CLIP_SOUNDS := {
	"Walk": ["step", [0.0, 0.5]], "Walking": ["step", [0.0, 0.5]], "Carry_Walk": ["step", [0.0, 0.5]],
	"Injured_Walk": ["step", [0.0, 0.5]], "SS_Walk": ["step", [0.0, 0.5]], "GS_Walk": ["step", [0.0, 0.5]],
	"Axe_Walk": ["step", [0.0, 0.5]], "Running": ["step", [0.0, 0.5]], "Carrying": ["step", [0.0, 0.5]],
}
static var HEARD_WITHIN: float = preload("res://scripts/data.gd").num("sounds", "scape.heard_within", 14.0)  # game units from the camera: further, a move makes no sound
var _clips := {}  # person -> [clip, period, start (s), looping, hits fired, cycle]
var _near_clips: Array = []  # the people with a sounding move near the camera, renewed twice a second
var _near_in := 0.0
const SCAN_SLICE := 256  # sounding people looked at a frame by the near scan
var _scan_keys: Array = []  # the people the scan under way walks
var _scan_at := 0  # how far it has walked
var _scan_near: Array = []  # the near ones it has found so far


## The sound of a move as this person makes it: their work's own (sounds.json posts: the same push is the bellows at the
## forge, the dye stirred at the vats, the saw on a building site; npc_mind.gd puts the post on the body), else the
## move's own (clips). [sound, at, chance], or [] for none.
func _sound_of(person: Node3D, clip: String) -> Array:
	var by_post: Dictionary = _post_sounds.get(String(person.get_meta(&"post", "")), {})
	if by_post.has(clip):
		return by_post[clip] if String(by_post[clip][0]) != "" else []
	return _clip_sounds.get(clip, [])


func _on_clip(person: Node3D, clip: String, period: float, looping: bool) -> void:
	var sound := _sound_of(person, clip)
	if not sound.is_empty() and period > 0.05:
		_clips[person] = [clip, period, Time.get_ticks_msec() / 1000.0, looping, 0, 0, sound]
	else:
		_clips.erase(person)  # a new move ends the old one's sounds


## The moves' sounds, timed from when each move began: far people cost nothing
## per frame. Only those near the camera (renewed twice a second) are walked.
func _tick_clips(delta: float) -> void:
	if _clips.is_empty() or not is_inside_tree():
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	_near_in -= delta
	if _near_in <= 0.0 and _scan_at >= _scan_keys.size():
		_near_in = 0.5
		_scan_keys = _clips.keys()
		_scan_at = 0
		_scan_near = []
	# The scan is walked SCAN_SLICE people a frame (2026-12-03: every sounding person in one frame twice a second was
	# the soundscape's spike); the near list is swapped in whole once the walk is done.
	if _scan_at < _scan_keys.size():
		var eye := cam.global_position
		var end := mini(_scan_at + SCAN_SLICE, _scan_keys.size())
		for j in range(_scan_at, end):
			var person: Variant = _scan_keys[j]
			if not is_instance_valid(person):
				_clips.erase(person)
			elif not (person as Node3D).is_inside_tree():
				continue  # out of the scene for now (a body set aside): nothing to hear, its move kept
			elif eye.distance_to((person as Node3D).global_position) <= HEARD_WITHIN:
				_scan_near.append(person)
		_scan_at = end
		if _scan_at >= _scan_keys.size():
			_near_clips = _scan_near
			_scan_keys = []
			_scan_at = 0
	var now := Time.get_ticks_msec() / 1000.0
	for person in _near_clips:
		if not is_instance_valid(person) or not _clips.has(person):
			continue
		var c: Array = _clips[person]
		var sound: Array = c[6]
		var t: float = now - float(c[2])
		var cycle := int(t / float(c[1]))
		if not c[3] and cycle > 0:
			_clips.erase(person)  # a move played once is over
			continue
		if cycle != int(c[5]):
			c[5] = cycle
			c[4] = 0
		var f: float = (t - cycle * float(c[1])) / float(c[1])
		var hits: Array = sound[1]
		while int(c[4]) < hits.size() and f >= float(hits[c[4]]):
			c[4] = int(c[4]) + 1
			var at: Vector3 = (person as Node3D).global_position
			if sound[0] == "step":
				footstep(("stone" if _interior in ["chapel", "great_hall"] else "wood") if _interior != "" else ("snow" if _view["season"] == "winter" else "grass"), at)
			elif sound.size() < 3 or _rng.randf() < float(sound[2]):  # chance: a strike heard only now and then (a laugh, a haggle)
				sounds_v2.play(String(sound[0]), at, "clip:" + String(c[0]))


# --- Music -------------------------------------------------------------------

func _current_mood() -> String:
	return _lift_mood[0] if _lift_mood[0] != "" else _base_mood


func _tick_music(delta: float) -> void:
	var want := _current_mood()
	if not _track_wait.is_empty():
		if _track_wait[0] != want:
			_track_wait = []  # the mood moved on while its piece was read
		elif _read("music/%s.ogg" % _track_wait[1]):
			_start_track(want, float(_track_wait[2]))
			return
	var cur := _music[_music_on]
	if want != _playing_mood:
		# A new mood cuts in now (a quick fade for battle, a slow one otherwise).
		_playing_mood = want
		_start_track(want, 2.0 if want == "battle" else 5.0)
		return
	if not cur.playing:
		_music_gap -= delta
		if _music_gap <= 0.0:
			_start_track(want, 3.0)
	# Calm music sits lower at night.
	if want == "calm" and cur.playing and not _fading:
		cur.volume_db = lerpf(cur.volume_db, float(_music_of("calm").get("db", -4.0)) - (3.0 if _view["night"] else 0.0), 1.0 - pow(0.5, delta / 2.0))


var _fading := false
var _track_wait: Array = []  # [mood, piece, fade]: the piece picked, read on the loader threads before it starts (_read)


func _start_track(m: String, fade: float) -> void:
	var names: Array = _music_of(m).get("tracks", [])
	var pool := names.filter(func(n): return n != _last_track and ResourceLoader.exists(ROOT + "music/%s.ogg" % n))
	if pool.is_empty():
		pool = names.filter(func(n): return ResourceLoader.exists(ROOT + "music/%s.ogg" % n))
	var old := _music[_music_on]
	if pool.is_empty():
		_fade_player(old, -80.0, fade, true)
		return
	var pick: String = pool[_rng.randi() % pool.size()]
	if not _track_wait.is_empty() and _track_wait[0] == m and pool.has(_track_wait[1]):
		pick = _track_wait[1]  # the piece already picked for this mood, now read
	if not _read("music/%s.ogg" % pick):
		_track_wait = [m, pick, fade]  # started by _tick_music once it is in
		return
	_track_wait = []
	var s: AudioStream = _load("music/%s.ogg" % pick)
	if s == null:
		return
	_last_track = pick
	_music_on = 1 - _music_on
	var p := _music[_music_on]
	p.stream = s
	p.volume_db = -40.0
	p.play()
	_fade_player(p, float(_music_of(m).get("db", -4.0)), fade, false)
	if old.playing:
		_fade_player(old, -80.0, fade, true)


func _fade_player(p: AudioStreamPlayer, to_db: float, secs: float, stop_after: bool) -> void:
	_fading = true
	var tw := create_tween()
	tw.tween_property(p, "volume_db", to_db, secs).set_trans(Tween.TRANS_SINE)
	tw.finished.connect(func():
		_fading = false
		if stop_after:
			p.stop())


func _on_track_done(which: int) -> void:
	if which != _music_on:
		return
	var m := _current_mood()
	_music_gap = _rng.randf_range(CALM_GAP.x, CALM_GAP.y) if m in ["calm", "court"] else 1.5


# --- Ducking -----------------------------------------------------------------

func _tick_duck(delta: float) -> void:
	if _speaking > 0:
		_speak_time += delta
		if _speak_time > 45.0:  # a line that never said it ended
			_speaking = 0
	var want := 1.0 if _speaking > 0 else 0.0
	# Fast down (0.15 s), slow back up (0.9 s), so speech never fights the bed.
	_duck = lerpf(_duck, want, 1.0 - pow(0.5, delta / (0.15 if want > _duck else 0.9)))
	# The duck rides on the player's own level (set_volume), written only when it moves (2026-12-03: it wrote the
	# default level every frame, so the Music setting in the menu never held).
	if absf(_duck - _duck_set) > 0.001 or _levels_moved:
		_duck_set = _duck
		_levels_moved = false
		AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Music"), _level("Music") + DUCK_MUSIC_DB * _duck)
		AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Ambience"), _level("Ambience") + DUCK_AMB_DB * _duck)


var _chosen := {}  # bus -> the player's level in dB (set_volume); a bus not set keeps its BUSES level
var _duck_set := -1.0  # the duck last written to the buses
var _levels_moved := false


func _level(bus: String) -> float:
	return float(_chosen.get(bus, BUSES.get(bus, 0.0)))


# --- Helpers -----------------------------------------------------------------

func _bus(name: String, db: float, send := "Master") -> void:
	var i := AudioServer.get_bus_index(name)
	if i < 0:
		i = AudioServer.bus_count
		AudioServer.add_bus(i)
		AudioServer.set_bus_name(i, name)
		AudioServer.set_bus_send(i, send)
	AudioServer.set_bus_volume_db(i, db)


## A long sound (a bed, a piece of music: seconds to minutes of audio) asked of the pipeline (an Assets ticket,
## assets.gd) and read on Jobs' loader threads; true once _load can take it without reading on the main thread.
## Asked tick by tick by the bed's mix and the music, which wait for it (2026-12-05 battle gate: soundscape 120 ms in
## the 3.5 s towns.read frame, a bed or a piece read in load() as it came in).
func _read(rel: String) -> bool:
	var path := ROOT + rel
	if _cache.has(rel) or _cache.has(rel + "#loop") or not ResourceLoader.exists(path):
		return true
	var t: RefCounted = _reading.get(path)
	if t == null:
		t = Assets.want(PackedStringArray([path]))
		_reading[path] = t
	return t.done()


var _reading := {}  # path -> its ticket while a long sound is read (_read); let go once _load has kept it


func _load(rel: String, loop := false) -> AudioStream:
	var key := rel + ("#loop" if loop else "")
	if _cache.has(key):
		return _cache[key]
	var s: AudioStream = null
	var t: RefCounted = _reading.get(ROOT + rel)
	if t != null and t.done():
		s = t.of(ROOT + rel) as AudioStream  # read ahead by _read: the pipeline's copy, as load() would give
		_reading.erase(ROOT + rel)
	elif ResourceLoader.exists(ROOT + rel):
		s = load(ROOT + rel)
	elif rel.ends_with(".ogg") and FileAccess.file_exists(ROOT + rel):
		s = AudioStreamOggVorbis.load_from_file(ROOT + rel)  # a sound not imported yet (sounds.json's new ones): read as it is
		if s and loop:
			s = s.duplicate()  # the bed loops; the same file as a one-shot does not
			if s is AudioStreamOggVorbis:
				s.loop = true
			elif s is AudioStreamWAV:
				s.loop_mode = AudioStreamWAV.LOOP_FORWARD
				s.loop_end = int(s.get_length() * s.mix_rate)
	_cache[key] = s
	return s


## The takes of one sound ("a|b|c") as Godot's AudioStreamRandomizer: each
## play picks a take, never the one before, at a slightly different pitch.
## One randomizer per set, kept, so it remembers what it played last.
func takes_of(files: String, pitch := 1.03) -> AudioStream:
	var key := "takes:" + files
	if _cache.has(key):
		return _cache[key]
	var r := AudioStreamRandomizer.new()
	r.playback_mode = AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS
	r.random_pitch = pitch
	for f in files.split("|"):
		var s: AudioStream = _load(f)
		if s:
			r.add_stream(-1, s)
	var out: AudioStream = r if r.streams_count > 1 else (r.get_stream(0) if r.streams_count == 1 else null)
	if out and _log_sounds:
		out.set_meta("takes", files.get_slice("|", 0))
	_cache[key] = out
	return out


## A stinger: `files` may hold takes split by "|" (see takes_of).
func _sting(files: String, db: float, delay: float, at: Vector3) -> void:
	var s: AudioStream = takes_of(files)
	if s == null:
		return
	var pitch := 1.0 if s is AudioStreamRandomizer else _rng.randf_range(0.97, 1.03)  # a single take still varies
	if delay > 0.0:
		get_tree().create_timer(delay).timeout.connect(_one_shot.bind(s, "SFX", db, at, pitch))
	else:
		_one_shot(s, "SFX", db, at, pitch)


## near: a small sound (a step), heard full only close by and gone within a few paces.
func _one_shot(s: AudioStream, bus: String, db: float, at: Vector3, pitch: float, near := false) -> void:
	if _stingers >= MAX_STINGERS:
		return
	if _log_sounds:
		var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
		print("SOUND t=%.2f %s bus=%s db=%.0f dist=%s" % [Time.get_ticks_msec() / 1000.0, String(s.get_meta("takes", s.resource_path)), bus, db,
			"flat" if at == Vector3.INF or cam == null else "%.1f" % cam.global_position.distance_to(at)])
	_stingers += 1
	var p: Node
	if at == Vector3.INF or not is_inside_tree() or get_viewport().get_camera_3d() == null:
		var flat := AudioStreamPlayer.new()
		flat.stream = s
		flat.bus = bus
		flat.volume_db = db
		flat.pitch_scale = pitch
		p = flat
		add_child(flat)
		flat.play()
		flat.finished.connect(_done.bind(flat))
	else:
		# Placed in the world, heard from the camera: scaled to the zoom, so a battle
		# seen from the whole realm is soft but still there.
		var pos := AudioStreamPlayer3D.new()
		pos.stream = s
		pos.bus = bus
		pos.volume_db = db
		pos.pitch_scale = pitch
		pos.unit_size = 0.5 if near else maxf(6.0, float(_view["d"]) * 0.8)
		pos.max_distance = STEP_REACH + 1.0 if near else maxf(60.0, float(_view["d"]) * 5.0)
		pos.attenuation_filter_cutoff_hz = 9000.0
		pos.top_level = true
		add_child(pos)
		pos.global_position = at
		pos.play()
		pos.finished.connect(_done.bind(pos))
		p = pos


func _done(p: Node) -> void:
	_stingers = maxi(0, _stingers - 1)
	p.queue_free()


# --- Test recording (films only) ---------------------------------------------

## --record-audio=<abs path.wav> (films and sound proofs only; no machine
## loopback needed): Godot's own AudioEffectRecord on Master and on the buses
## worth comparing, saved when the game quits as <path>.wav, <path>-weather.wav,
## <path>-sfx.wav, <path>-voice.wav, <path>-ambience.wav. Each bus's peak is
## also printed once a second ("AUDIO t=… Master=… Weather=…", dB).
const TAPS := ["Master", "Weather", "SFX", "Voice", "Ambience"]
var _taps := {}  # bus -> its AudioEffectRecord
## --log-sounds (probes only): every one-shot printed with its distance from the lens ("SOUND t=…").
var _log_sounds := OS.get_cmdline_user_args().has("--log-sounds")
var _record_to := ""
var _level_t := 0.0


func _start_recording() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--record-audio="):
			_record_to = a.substr(15)
	if _record_to == "":
		return
	for bus in TAPS:
		var i := AudioServer.get_bus_index(bus)
		if i < 0:
			continue
		var r := AudioEffectRecord.new()
		AudioServer.add_bus_effect(i, r)
		r.set_recording_active(true)
		_taps[bus] = r


func _log_levels(delta: float) -> void:
	_level_t += delta
	if _level_t < 1.0:
		return
	_level_t = 0.0
	var parts := PackedStringArray()
	for bus in _taps:
		var i := AudioServer.get_bus_index(bus)
		parts.append("%s=%.1f" % [bus, maxf(AudioServer.get_bus_peak_volume_left_db(i, 0), AudioServer.get_bus_peak_volume_right_db(i, 0))])
	print("AUDIO t=%d %s" % [Time.get_ticks_msec() / 1000, " ".join(parts)])


func _exit_tree() -> void:
	for bus in _taps:
		var r: AudioEffectRecord = _taps[bus]
		var clip := r.get_recording()
		r.set_recording_active(false)
		if clip:
			var path := _record_to if bus == "Master" else _record_to.get_basename() + "-" + String(bus).to_lower() + ".wav"
			clip.save_to_wav(path)
			print("AUDIO saved ", path)

