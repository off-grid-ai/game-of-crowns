extends Node
## The realm's sound table (realm/data/sounds.json), the one every sound plays from: every action heard where it happens,
## close detail and far murmur (Anno 1800's town sound: the camera's zoom changes the mix). Over
## soundscape.gd's beds, music and stingers, this adds:
##   sources   what stands near the camera and makes a sound of its own, found as it stands (nothing
##             here decides it): the forge working, a mill turning, the square's hubbub by how many are
##             in it, the inn, a cart's wheels while it rolls, a house burning by its stage, a bonfire,
##             the levy's drum while a column marches out; and the living things' calls now and then
##             (a hound barking when it follows someone, cows, sheep, pigs, a horse's snort)
##   ambient   birds by season and hour (a cock at dawn, hens and sparrows by day, an owl at night)
##   events    more to soundscape's stingers (a decree's bell, a siege engine's creak and the stone's
##             impact), each a sound of the table
## Every sound is a row of the table: its takes (never the same twice running), a random pitch and gain,
## its bus and how far it carries. A loop is a positional player on its source, faded in and out by
## what the source is doing; a call is a one-shot there. Loops and calls are only kept within `hear` of
## the camera. Movement, timing and what anyone does are their owners'; this only listens.

const Data := preload("res://scripts/data.gd")
const Works := preload("res://scripts/works.gd")
const SOUNDING := &"sounding"  # every sound source, joined where it is made (_find)

var scape: Node  # soundscape.gd: its loader, its view (season, zoom) and the log
var _rows := {}  # sound name -> its row
var _streams := {}  # sound name -> AudioStream (a randomizer over its takes)
var _loops := {}  # source key -> {player, node, sound, gain}
var _calls := {}  # source key -> its next call, on _clock
var _clock := 0.0  # seconds tick() has run with a camera: the calls' clock
var _scan := 0.0
var _rng := RandomNumberGenerator.new()
var _last_pos := {}  # cart key -> where it stood last scan
var _amb := {}  # ambient row index -> seconds to its next
## Every sound played, [t, what heard it (source or event), sound, distance from the camera]: the
## probe's list (tools/sound_probe.gd) and --log-sounds.
var heard: Array = []
var keep_log := false
var now_s := 0.0  # seconds since start (the probe drives it)


func _ready() -> void:
	_rng.randomize()
	_rows = Data.value("sounds", "sounds", {})
	keep_log = OS.get_cmdline_user_args().has("--log-sounds")


## The stream for a sound of the table: its takes as one randomizer (never the same take twice running,
## a random pitch and gain each time), looped when the row says so. null when none of its files load.
func stream(name: String, looped := false) -> AudioStream:
	var key := name + ("#loop" if looped else "")
	if _streams.has(key):
		return _streams[key]
	var row: Dictionary = _rows.get(name, {})
	var loop := looped and bool(row.get("loop", false))
	var takes: Array = row.get("takes", [])
	var out: AudioStream = null
	if loop:
		out = scape._load(String(takes[0]), true) if not takes.is_empty() and scape else null
	else:
		var r := AudioStreamRandomizer.new()
		r.playback_mode = AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS
		var pitch: Array = row.get("pitch", [0.95, 1.05])
		r.random_pitch = maxf(float(pitch[1]) / maxf(float(pitch[0]), 0.01), 1.0)
		r.random_volume_offset_db = float(row.get("gain", 2.0))
		for f in takes:
			var s: AudioStream = scape._load(String(f)) if scape else null
			if s:
				r.add_stream(-1, s)
		out = r if r.streams_count > 0 else null
	_streams[key] = out
	return out


## A one-shot of a sound of the table at `at` (INF: everywhere), carrying as far as its row says.
func play(name: String, at := Vector3.INF, why := "", db_shift := 0.0) -> void:
	var row: Dictionary = _rows.get(name, {})
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var dist := -1.0 if at == Vector3.INF or cam == null else cam.global_position.distance_to(at)
	_note(why, name, dist)
	var s := stream(name)
	if s == null or not is_inside_tree():
		return
	var reach: Array = row.get("reach", [2.0, 20.0])
	var p: Node
	if at == Vector3.INF:
		var flat := AudioStreamPlayer.new()
		flat.stream = s
		flat.bus = String(row.get("bus", "SFX"))
		flat.volume_db = float(row.get("db", -8.0)) + db_shift
		p = flat
		add_child(flat)
		flat.play()
	else:
		var pos := AudioStreamPlayer3D.new()
		pos.stream = s
		pos.bus = String(row.get("bus", "SFX"))
		pos.volume_db = float(row.get("db", -8.0)) + db_shift
		pos.unit_size = float(reach[0])
		pos.max_distance = float(reach[1])
		pos.attenuation_filter_cutoff_hz = 7000.0
		pos.top_level = true
		add_child(pos)
		pos.global_position = at
		pos.play()
		p = pos
	p.connect("finished", p.queue_free)


## A house's words, spoken once when the King opens one of its towns, in its ruler's voice (sounds.json house_words;
## ui.house_visited; main.gd finds the ruler). Nothing for a house with no recording, or whose words the King rewrote
## in the Lore; the same house is not heard again within cooldown_s.
var _words_last := {}  # house name -> msec it last spoke
func house_words(house: Dictionary, ruler: Dictionary) -> void:
	var cfg: Dictionary = Data.value("sounds", "house_words", {})
	var name := String(house.get("name", ""))
	var rec: Dictionary = (cfg.get("houses", {}) as Dictionary).get(name, {})
	if rec.is_empty():
		print("WORDS %s: no recording" % name)
		return
	var said := String(house.get("words", ""))
	if said != "" and said != String(rec.get("words", "")):
		print("WORDS %s: the realm says '%s', the recording '%s'" % [name, said, rec.get("words", "")])
		return
	var now := Time.get_ticks_msec()
	if _words_last.has(name) and now - int(_words_last[name]) < int(float(cfg.get("cooldown_s", 120.0)) * 1000.0):
		return
	print("WORDS %s: '%s' as %s" % [name, said, voice_profile(ruler)])
	_words_last[name] = now
	var sound := _voice_row("voice/houses/%s/%s.ogg" % [rec["id"], voice_profile(ruler)])
	var go := play.bind(sound, Vector3.INF, "words:" + name, float(cfg.get("db", 0.0)))
	var delay := float(cfg.get("delay_s", 0.35))
	if delay > 0.0 and is_inside_tree():
		get_tree().create_timer(delay).timeout.connect(go)
	else:
		go.call()


## A big moment's call (sounds.json calls): its one fixed take, then the name where one is given and recorded ("House
## Sunspire", "Sunspire", "Kingsmere": its last word, as voice/names/<it>.ogg). Not called again within its cooldown.
var _called := {}  # moment -> msec it was last called
func announce(moment: String, name := "") -> void:
	var cfg: Dictionary = Data.value("sounds", "calls", {})
	var now := Time.get_ticks_msec()
	var wait := float((cfg.get("cooldown", {}) as Dictionary).get(moment, cfg.get("cooldown_s", 60.0)))
	if _called.has(moment) and now - int(_called[moment]) < int(wait * 1000.0):
		return
	var take: AudioStream = scape._load("voice/events/%s.ogg" % moment) if scape else null
	if take == null:
		return
	_called[moment] = now
	var db := float(cfg.get("db", 0.0))
	play(_voice_row("voice/events/%s.ogg" % moment), Vector3.INF, "call:" + moment, db)
	var said := name.strip_edges().get_slice(" ", name.strip_edges().get_slice_count(" ") - 1).to_lower() if name.strip_edges() != "" else ""
	if said == "" or scape._load("voice/names/%s.ogg" % said) == null or not is_inside_tree():
		return
	get_tree().create_timer(take.get_length() + float(cfg.get("name_gap_s", 0.15))).timeout.connect(
		play.bind(_voice_row("voice/names/%s.ogg" % said), Vector3.INF, "call:" + moment, db))


## The herald on the King's building (sounds.json works_calls): `stage` order when he orders it raised, built when it
## stands; `building` as the decree names it (temple) or as the realm does (Temple). One of the building's takes for
## that stage (assets/audio/voice/works/<id>/<stage>_<n>.ogg, record_calls.sh works), never the same twice running; the
## same building and stage not again within cooldown_s. Nothing for a building with no recording.
var _heralded := {}  # "<id>/<stage>" -> msec it was last said
func herald_work(building: String, stage: String) -> void:
	var cfg: Dictionary = Data.value("sounds", "works_calls", {})
	var id := ""
	var kinds: Dictionary = cfg.get("buildings", {})
	for k in kinds:
		if (kinds[k] as Array).has(building):
			id = String(k)
	if id == "" or not stage in ["order", "built"]:
		return
	var key := "%s/%s" % [id, stage]
	var now := Time.get_ticks_msec()
	if _heralded.has(key) and now - int(_heralded[key]) < int(float(cfg.get("cooldown_s", 20.0)) * 1000.0):
		return
	_heralded[key] = now
	var row := "works:" + key
	if not _rows.has(row):
		var takes: Array = []
		for i in range(1, int(cfg.get("takes", 3)) + 1):
			takes.append("voice/works/%s/%s_%d.ogg" % [id, stage, i])
		_rows[row] = {"takes": takes, "db": 0.0, "pitch": [1.0, 1.0], "gain": 0.0, "bus": "Voice"}
	var go := play.bind(row, Vector3.INF, "herald:" + key, float(cfg.get("db", 0.0)))
	var delay := float(cfg.get("delay_s", 0.4))
	if delay > 0.0 and is_inside_tree():
		get_tree().create_timer(delay).timeout.connect(go)
	else:
		go.call()


## A row of the table for one spoken take on the Voice bus, made the first time it is heard (play() does the rest).
func _voice_row(path: String) -> String:
	if not _rows.has(path):
		_rows[path] = {"takes": [path], "db": 0.0, "pitch": [1.0, 1.0], "gain": 0.0, "bus": "Voice"}
	return path

## The voice a ruler speaks in: a man or a woman, young, grown or old (sounds.json house_words.profiles). The one place
## this is chosen; a ruler not known speaks as `unknown`.
static func voice_profile(ruler: Dictionary) -> String:
	var bands: Dictionary = Data.value("sounds", "house_words", {}).get("profiles", {})
	if ruler.is_empty() or not ruler.has("age"):
		return String(bands.get("unknown", "man"))
	var woman := bool(ruler.get("woman", false)) or String(ruler.get("gender", "")) == "female"
	var age := int(ruler["age"])
	var band := "young_" if age < int(bands.get("young_below", 25)) else ("old_" if age >= int(bands.get("old_from", 55)) else "")
	return band + ("woman" if woman else "man")

func _note(why: String, name: String, dist: float) -> void:
	if keep_log:
		heard.append([now_s, why, name, dist])
		if OS.get_cmdline_user_args().has("--log-sounds"):
			print("SOUND2 t=%.1f %s -> %s dist=%s" % [now_s, why, name, "flat" if dist < 0.0 else "%.1f" % dist])


## soundscape's event kinds and the sounds of the table they add (sounds.json events: [sound, delay s]).
func event(kind: String, at := Vector3.INF) -> void:
	for e in (Data.value("sounds", "events", {}) as Dictionary).get(kind, []):
		if float(e[1]) > 0.0 and is_inside_tree():
			get_tree().create_timer(float(e[1])).timeout.connect(play.bind(String(e[0]), at, "event:" + kind))
		else:
			play(String(e[0]), at, "event:" + kind)


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("sound_v2", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	now_s += delta
	tick(delta)


## The sources and the ambient: a look round every `every` seconds, calls and loops kept up.
func tick(delta: float) -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return
	# Each source's next call is a time on this clock, not a count-down walked every frame (Mac 2026-12-03: the main
	# thread only applies; sound_v2 was 133 ms over ~14k frames in Kingsmere, every herd's clock ticked per frame).
	_clock += delta
	_scan -= delta
	if _scan > 0.0:
		return
	_scan = Data.num("sounds", "every", 0.5)
	var hear := Data.num("sounds", "hear", 16.0)
	var eye := cam.global_position
	var want := {}  # source key -> [node to sit on, sound, gain 0..1]
	var calls: Array = []  # [key, node, sound rule]
	_find(eye, hear, want, calls)
	# Loops: in when wanted, faded to their gain; out when not.
	for key in _loops.keys():
		if not want.has(key) or not is_instance_valid(_loops[key]["node"]):
			var pl: Variant = _loops[key]["player"]  # untyped: freed with its source already, as often as not
			if is_instance_valid(pl):
				(pl as Node).queue_free()
			_loops.erase(key)
	for key in want:
		var w: Array = want[key]
		if not _loops.has(key):
			var s := stream(String(w[1]), true)
			if s == null:
				continue
			var row: Dictionary = _rows.get(String(w[1]), {})
			var reach: Array = row.get("reach", [2.0, 20.0])
			var pl := AudioStreamPlayer3D.new()
			pl.stream = s
			pl.bus = String(row.get("bus", "Ambience"))
			pl.unit_size = float(reach[0])
			pl.max_distance = float(reach[1])
			pl.volume_db = -60.0
			(w[0] as Node).add_child(pl)
			if w.size() > 3:
				pl.position = w[3]
			pl.play(_rng.randf() * maxf(s.get_length() - 0.1, 0.0))
			_loops[key] = {"player": pl, "node": w[0], "sound": w[1]}
			_note("loop:" + String(key).get_slice("#", 0), String(w[1]), eye.distance_to((pl as Node3D).global_position))
		if not is_instance_valid(_loops[key]["player"]):
			_loops.erase(key)
			continue
		var p: AudioStreamPlayer3D = _loops[key]["player"]
		var base := float((_rows.get(String(w[1]), {}) as Dictionary).get("db", -8.0))
		var to := base + linear_to_db(maxf(float(w[2]), 0.001))
		p.volume_db = lerpf(p.volume_db, to, 0.5)
	# Calls: each source on its own clock.
	for c in calls:
		var key: String = c[0]
		var rule: Dictionary = c[2]
		if not _calls.has(key):
			var span0: Array = rule.get("every", [8.0, 20.0])
			_calls[key] = _clock + _rng.randf_range(0.0, float(span0[1]))  # a herd never calls as one
		if float(_calls[key]) > _clock:
			continue
		var span: Array = rule.get("every", [8.0, 20.0])
		_calls[key] = _clock + _rng.randf_range(float(span[0]), float(span[1]))
		play(String(rule["sound"]), (c[1] as Node3D).global_position + Vector3(0, 0.1, 0), "call:" + key.get_slice("#", 0))
	_ambient(eye)


## The sound sources near the camera (sounds.json sources): towns' working buildings and squares, the inn, carts,
## fires, bonfires, a levy marching out, and the living things that call. Each source joins SOUNDING when it is made
## (works.gd Tick, scenes.gd cart, fire.gd, the bell and mourning dress, town_scenes.gd levy, town_life.gd bonfire,
## animals.gd, horse.gd); this reads that group, never the whole scene (it walked 45,000 nodes every half second:
## 8 ms a frame at Kingsmere, Mac's 9 fps game, 2026-11-16).
func _find(eye: Vector3, hear: float, want: Dictionary, calls: Array) -> void:
	var S: Dictionary = Data.value("sounds", "sources", {})
	var near := func(n: Node3D) -> bool: return n.is_inside_tree() and n.global_position.distance_to(eye) < hear
	var hour := Works.hour()
	# Everyone in earshot, gathered only when a market in earshot counts its crowd (2026-12-03: every person in the
	# realm was walked twice a second whether or not a market was near; most looks have none).
	var folk: Array = []
	var folk_read := false
	for n: Node in get_tree().get_nodes_in_group(SOUNDING):
		var n3 := n as Node3D
		var nm := String(n.name)
		if n is Works.Tick:
			var tk: Works.Tick = n
			if tk.glow and is_instance_valid(tk.glow) and near.call(tk.glow) and S.has("forge"):
				var working := Works.within(hour, "work")
				want["forge#%d" % tk.glow.get_instance_id()] = [tk.glow, String(S["forge"]["sound"]), (1.0 if working else 0.0) * (1.3 if tk.hot else 1.0)]
			for m in tk.mills:
				var mn: Node3D = m["node"]
				if is_instance_valid(mn) and near.call(mn):
					var kind := "watermill" if String(mn.name) == "wheel" else "windmill"
					if S.has(kind):
						want["%s#%d" % [kind, mn.get_instance_id()]] = [mn, String(S[kind]["sound"]), clampf(float(m["speed"]) / maxf(float(m["rpm"]), 0.1), 0.0, 1.0)]
			var root := tk.root
			if is_instance_valid(root) and near.call(root) and S.has("market"):
				var r := float(root.get_meta("square_r", 1.0))
				if not folk_read:
					folk_read = true
					for p in get_tree().get_nodes_in_group(&"people"):
						if p is Node3D and (p as Node3D).global_position.distance_to(eye) < hear + 6.0:
							folk.append(p)
				var count := 0
				for p: Node3D in folk:
					if Vector2(p.global_position.x - root.global_position.x, p.global_position.z - root.global_position.z).length() < r:
						count += 1
				var full := float(S["market"].get("full", 30))
				var day := 1.0 if Works.within(hour, "work") else 0.15
				want["market#%d" % root.get_instance_id()] = [root, String(S["market"]["sound"]), clampf(count / full, 0.0, 1.0) * day]
				var places: Dictionary = root.get_meta("places", {})
				if places.has("tavern") and S.has("inn"):
					var night := not Works.within(hour, "work")
					want["inn#%d" % root.get_instance_id()] = [root, String(S["inn"]["sound"]), 0.9 if night else 0.35, places["tavern"]]
		elif nm == "Cart" and n3 and near.call(n3) and S.has("cart"):
			var key := "cart#%d" % n.get_instance_id()
			var was: Vector3 = _last_pos.get(key, n3.global_position)
			_last_pos[key] = n3.global_position
			if was.distance_to(n3.global_position) > 0.01:
				want[key] = [n3, String(S["cart"]["sound"]), 1.0]
		elif nm == "Burning" and n3 and n.get_child_count() > 0 and S.has("fire"):
			var at := n.get_child(0) as Node3D
			if at and near.call(at):
				var stage := String(n.get_meta("stage", "burn"))
				var F: Dictionary = S["fire"]
				var gain := float((F.get("stage", {}) as Dictionary).get(stage, 1.0))
				var big := stage in ["burn", "collapse"]
				want["fire#%d" % n.get_instance_id()] = [at, String(F["sound"] if big else F.get("small", F["sound"])), gain]
		elif nm == "Tolling" and n3 and near.call(n3):
			var every: Array = n.get_meta("toll", [9.0, 12.0])
			calls.append(["toll#%d" % n.get_instance_id(), n3, {"sound": String(n.get_meta("sound", (S.get("toll", {}) as Dictionary).get("sound", "toll"))), "every": every}])  # a town in grief: the bell, slow; a wedding's or a birth's its own (town_dress/bell.gd)
		elif nm == "Leaving" and S.has("levy"):
			var walking: Array = n.get_meta("walking", [])  # [[man], ...] marching out now (town_scenes.gd _march)
			if not walking.is_empty() and is_instance_valid(walking[0][0]) and near.call(walking[0][0]):
				want["levy#%d" % n.get_instance_id()] = [walking[0][0], String(S["levy"]["sound"]), 1.0]
		elif n3 and n.has_meta("bonfires") and S.has("bonfire"):
			for f in n.get_meta("bonfires"):
				var c := n3.to_global(Vector3((f[0] as Vector2).x, 0, (f[0] as Vector2).y))
				if c.distance_to(eye) < hear:
					want["bonfire#%d" % n.get_instance_id()] = [n3, String(S["bonfire"]["sound"]), 1.0, Vector3((f[0] as Vector2).x, 0.05, (f[0] as Vector2).y)]
		if n3 and n.has_meta("beast") and near.call(n3):
			var kind := String(n.get_meta("beast"))
			var rule: Dictionary = (S.get("calls", {}) as Dictionary).get(kind, {})
			if not rule.is_empty():
				# A hound barks when it's after someone, otherwise now and then.
				calls.append(["%s#%d" % [kind, n.get_instance_id()], n3, rule])
		elif n3 and n.get_script() == preload("res://scripts/horse.gd") and near.call(n3):
			var rule: Dictionary = (S.get("calls", {}) as Dictionary).get("horse", {})
			if not rule.is_empty():
				calls.append(["horse#%d" % n.get_instance_id(), n3, rule])


## Birds and night things by season and hour, near the camera (sounds.json ambient: sound, seasons,
## hours [from, to), every [fewest, most] seconds, and only near a town or out over the land).
func _ambient(eye: Vector3) -> void:
	var rows: Array = Data.value("sounds", "ambient", [])
	var season := String(scape._view.get("season", "summer")) if scape else "summer"
	var zoom := float(scape._view.get("d", 10.0)) if scape else 10.0
	if zoom > Data.num("sounds", "ambient_within", 30.0):
		return  # from the whole realm's height: the beds' murmur only
	var h := Works.hour()
	for i in rows.size():
		var r: Dictionary = rows[i]
		if not season in r.get("seasons", ["spring", "summer", "autumn", "winter"]):
			continue
		var span: Array = r.get("hours", [0.0, 24.0])
		var a := float(span[0])
		var b := float(span[1])
		if not ((h >= a and h < b) if a <= b else (h >= a or h < b)):
			continue
		_amb[i] = float(_amb.get(i, _rng.randf_range(0.0, float(r.get("every", [10.0, 30.0])[1])))) - Data.num("sounds", "every", 0.5)
		if float(_amb[i]) > 0.0:
			continue
		var ev: Array = r.get("every", [10.0, 30.0])
		_amb[i] = _rng.randf_range(float(ev[0]), float(ev[1]))
		var off := Vector3(_rng.randf_range(-1.0, 1.0), 0, _rng.randf_range(-1.0, 1.0)).normalized() * _rng.randf_range(2.0, 6.0)
		play(String(r["sound"]), Vector3(eye.x, 0.0, eye.z) + off, "ambient:" + String(r["sound"]))
