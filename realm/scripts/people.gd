extends RefCounted
## Builds varied, animated people from Quaternius's Fantasy Outfits, retargeted
## to Godot's humanoid skeleton and driven by Mixamo moves: outfit, hairstyle,
## beard, hair colour, cloth tint and build all vary, so no two look alike.

const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads (never the pool)
const SceneCache := preload("res://scripts/scene_cache.gd")  # every body, hair and mask read ahead and held (never load() here)
const Assets := preload("res://scripts/assets.gd")  # the one pipeline: a ticket for the files a maker uses
const Units := preload("res://scripts/world_units.gd")  # the world's one scale (Units.M)
const MeshCpu := preload("res://scripts/mesh_cpu.gd")
const S := Units.M  # same scale as the towns: a 1.8 m person is ~0.22 units
## Drawn larger than life, as 01-town draws its people against the houses (people.json readable; look-gap.md:
## ours were 1.5-1.7x too small to read): every person, beast, horse and cart, with their stride, pace and room.
static var READ: float = preload("res://scripts/data.gd").num("people", "readable", 1.0)
## The moves that carry a body across the ground, legs in step. A person who
## is moving plays one of these, whatever was asked (anim_lod.gd sees to it):
## "Carrying" and "Wheelbarrow" are standing moves, the legs barely swing.
const WALKS := ["Walk", "Running", "Sprint", "Sneak", "SS_Walk", "GS_Walk", "Axe_Walk", "Injured_Walk"]
const WALK_PACE := 0.17  # world units a second at a "Walk" played at speed 1
const RUN_PACE := 0.45  # and at "Running"
const MOVING_PACE := WALK_PACE * 0.5  # steadier than this across the ground is walking; slower is standing (a turning dance ring, a shuffle)
## How townsfolk stand about: each keeps one of these as their own "Idle",
## so a crowd never stands in one pose.
const IDLES := ["Idle", "Breathing_Idle", "Standing_Idle", "Standing_Idle_2", "Weight_Shift", "Looking_Around"]
## And how they talk, played for every "Idle_Talking".
const TALKS := ["Idle_Talking", "Talking", "Talking_2", "Happy_Gesture"]
## Who fights (dressed and tinted as soldiers; presence.gd's soldierly bearing), and of
## them who stands ready with a sword (an archer stands with his bow): one list each.
const SOLDIERLY := ["soldier", "archer", "knight"]
const SWORDED := ["soldier", "knight"]
## How much finer than the rest of the realm a body keeps its mesh (people.json detail_bias, GeometryInstance3D.lod_bias):
## the 2026-11-15 fps round let Godot simplify any mesh whose lost detail was under 16 px (project mesh_lod threshold
## 4 -> 16), and at the nearest zoom a townsman is about 25 px tall, so the Meshy cast drew as a few dozen triangles
## (Mac 2026-11-20: "they used to be high quality"). Kept whole, they cost a few hundred thousand triangles a crowd.
static var DETAIL_BIAS: float = preload("res://scripts/data.gd").num("people", "detail_bias", 64.0)
static var SEEN_TO: float = preload("res://scripts/data.gd").num("people", "seen_to", 22.0)  # world units: beyond this a person isn't drawn or animated (a few pixels tall)

const OUTFITS := {
	"peasant": [["Male_Peasant", "m"], ["Female_Peasant", "f"]],
	"soldier": [["Male_Ranger", "m"]],  # a man of the watch in hood and leather; no women in the watch (Female_Ranger is out: plain medieval, Mac 2026-11-10)
}
const HAIR := {"m": ["Hair_SimpleParted", "Hair_Buzzed", "Hair_Long", ""], "f": ["Hair_Long", "Hair_Buns", "Hair_BuzzedFemale"]}
const HAIR_COLOURS := [Color(0.18, 0.12, 0.08), Color(0.35, 0.22, 0.12), Color(0.08, 0.07, 0.06), Color(0.55, 0.4, 0.22), Color(0.5, 0.25, 0.12), Color(0.55, 0.53, 0.5)]
const MALE_NAMES := ["Aldric", "Bran", "Cedric", "Dunstan", "Edric", "Godwin", "Harold", "Jory", "Osric", "Rowan", "Tobin", "Wat", "Hugh", "Garth", "Alaric", "Ewan"]
const FEMALE_NAMES := ["Agnes", "Bryony", "Cecily", "Edith", "Elsbeth", "Gwen", "Hilda", "Isolde", "Joan", "Maud", "Rosalind", "Wynne", "Alys", "Mira", "Tamsin", "Ysolde"]
const BYNAMES := ["the Smith", "Miller", "of the Ford", "Thatcher", "the Tall", "Cooper", "Fletcher", "Brewer", "Greenhill", "Ashby", "the Younger", "Tanner", "Carter", "Weaver", "Hayward", "Shepherd"]
const SKIN := [Color(1.0, 0.86, 0.74), Color(0.95, 0.78, 0.64), Color(0.82, 0.62, 0.48), Color(0.62, 0.45, 0.33), Color(0.45, 0.32, 0.24), Color(1.0, 0.9, 0.8)]

## Mixamo characters, each in assets/people/mixamo/<name>/<name>.fbx and
## retargeted at import to the same humanoid skeleton as the moves. Each says
## who it is ("m"/"f"), which stations it can stand for, and which of its
## meshes are clothing that takes a house's colour. "crowd" bodies are light
## enough to fill a square; the rest stand alone (the court, the close-up).
const BODIES := {
	# Erika, Arissa and Eve are out: modern black leather and fitted suits read as a joke in a medieval town (Mac, 2026-11-10).
	# Akai (face paint, buckled leather, goggles), Ganfaul (half a demon's face, a horned arm) and Uriel (wings) are out too:
	# fantasy, not a medieval town. Archers wear a soldier's outfit; soldiers and nobles keep the armoured bodies above.
	# Dreyar (glowing red gems, spiked anime hair), Brute (bare-chested, tribal tattoos) and the Fuse woman (a short
	# tunic over bare legs, which reads as a short dress once dyed dark) are out with them (Mac's feast shots, 20:20).
	# Women in the street wear the peasant's dress (OUTFITS); gentlewomen the noble lady's gown.
	"knight": {"sex": "m", "roles": ["noble", "knight"], "cloth": ["Lower_Armor"], "crowd": true},  # mail and a surcoat: knights and lords, never the common soldier
	"paladin": {"sex": "m", "roles": ["knight"], "cloth": [], "crowd": false},  # ornate plate and great pauldrons: a knight at court, never a face in the street
	"paladin_prop": {"sex": "m", "roles": ["noble", "knight"], "cloth": [], "crowd": false},
	# The cast (realm/data/cast.json, Meshy) plays the watch, the townsfolk, the peasants, the clergy and the gentlewomen;
	# these Mixamo bodies stay for the roles it has no one for: knights, and lords in mail.
}
## Never cast, whatever a list elsewhere says (asset-audit.md's never-use
## list, plain medieval: Mac, 2026-11-10): modern dress, fantasy armour and
## faces, bare chests. Bodies and outfits alike; the one place it's kept.
## Paladin and paladin_prop (dark fantasy plate) and heraklios (a gas-mask
## look) failed the judge's body sheet (v11): soldiers and knights wear the
## knight's mail and surcoat, or the Ranger's hood and leather.
const NEVER := ["erika", "erika_bow", "arissa", "eve", "akai", "ganfaul", "uriel", "dreyar", "brute", "fuse_woman_1", "Female_Ranger",
	"paladin", "paladin_prop", "heraklios"]
## How many people made just before are "beside" the next: the scenes, knots
## and rows that set people down make them one after another, so the last few
## made are the ones they'll stand next to.
const NEIGHBOURS := 4

## How often a crowd figure is a Mixamo character rather than a Quaternius
## outfit, by station. The plain Fuse townsfolk, Svend and the jerkined
## peasant stand in for peasants and townsfolk; most clergy wear the friar's habit; most archers wear a soldier's outfit;
## nobles are all Mixamo. (A Mixamo body is the cheaper of the two: 1-4 draws
## against an outfit's ~9.)
const MIXAMO_SHARE := {"peasant": 0.5, "townsfolk": 0.6, "soldier": 0.0, "archer": 0.0, "noble": 1.0, "knight": 1.0, "clergy": 1.0}
## Each station reads at a glance (the judge's role sheets, review v12): the
## clergy always in the friar's habit, knights in mail and surcoat against the
## plain soldier's hood and leather, peasants in undyed homespun against the
## townsfolk's dyed cloth.
const HOMESPUN := [Color(0.62, 0.55, 0.45), Color(0.55, 0.5, 0.42), Color(0.5, 0.47, 0.42), Color(0.68, 0.62, 0.52), Color(0.45, 0.4, 0.33)]
const DYED := [Color(0.45, 0.5, 0.7), Color(0.66, 0.36, 0.3), Color(0.5, 0.6, 0.4), Color(0.75, 0.62, 0.35), Color(0.86, 0.82, 0.72), Color(0.5, 0.42, 0.55)]


## Stations whose one body is their dress (the friar's habit, the knight's
## surcoat, the lord's or lady's): kept even beside another in it, never swapped
## for an outfit that would make them read as someone else.
const STATION_DRESS := ["clergy", "knight", "noble"]


## The cloth a station wears: homespun for peasants, dyed for the rest (realm/data/people.json
## cloth.homespun, cloth.dyed; these lists if the data has none).
static func cloth_of(role: String) -> Array:
	var key := "homespun" if role == "peasant" else "dyed"
	var d: Array = Data.value("people", "cloth." + key, [])
	return d.map(func(c): return Color(float(c[0]), float(c[1]), float(c[2]))) if not d.is_empty() else (HOMESPUN if role == "peasant" else DYED)


## The town being dressed (town_life and villagers say, before they make its people): its rank and
## its holder's colour. A crowd in a richer town wears more dyed cloth, and some wear the house's.
static var _town_rank := "town"
static var _town_house := Color(0, 0, 0, 0)
static var _town_mourning := false
static func dress_for(rank: String, house: Color, mourning := false) -> void:
	_town_rank = rank
	_town_house = house
	_town_mourning = mourning


## One person's cloth (batch 8 look2: the crowd in dark, colourless clothes; town-b's is warm and
## varied, the holder's colour here and there): the holder's colour by the rank's share, a dyed cloth
## for a peasant by the rank's dyed share, else the station's own (people.json cloth.rank).
static func cloth_pick(role: String, rng: RandomNumberGenerator) -> Color:
	if _town_mourning:
		var dark: Array = Data.value("people", "cloth.mourning", [])
		if not dark.is_empty():
			var d: Array = dark[rng.randi() % dark.size()]
			return Color(float(d[0]), float(d[1]), float(d[2]))  # a town in grief, all in dark wool
	var r: Dictionary = (Data.value("people", "cloth.rank", {}) as Dictionary).get(_town_rank, {})
	if _town_house.a > 0.0 and rng.randf() < float(r.get("house", 0.0)):
		return _town_house.lerp(Color.WHITE, float(Data.num("people", "cloth.house_soften", 0.1)))
	var pal := cloth_of(role)
	if role == "peasant" and rng.randf() < float(r.get("dyed", 0.0)):
		pal = cloth_of("townsfolk")
	return pal[rng.randi() % pal.size()]

## A cast member's cloth by who they are (cast.json member palette; people.json cloth.palettes; the supervisor's
## dress code, 12 Nov; 01-town counted: two of its three children in the house's red): a child in the house's colour
## or plain undyed linen (people.json cloth.palettes.child: "house" draws the town's colour), a merchant or a gentlewoman in the rich dyes (deep
## green, blue, burgundy), anyone else the town's cloth (cloth_pick: the house's colour only now and then).
static func cloth_for(body: String, role: String, rng: RandomNumberGenerator) -> Color:
	if role in SOLDIERLY and _town_house.a > 0.0 and not _town_mourning:
		return _town_house  # the watch and the castle's men: always the house's livery
	var pal_name := String((Data.value("cast", "members", {}) as Dictionary).get(body, {}).get("palette", ""))
	var pals: Dictionary = Data.value("people", "cloth.palettes", {})
	if pal_name != "" and pals.has(pal_name) and not _town_mourning:
		var pal: Array = pals[pal_name]
		if not pal.is_empty():
			var c = pal[rng.randi() % pal.size()]
			if c is String and c == "house":  # the town's house colour (01-town: two of its three children in red)
				return _town_house if _town_house.a > 0.0 else cloth_pick(role, rng)
			return Color(float(c[0]), float(c[1]), float(c[2]))
	return cloth_pick(role, rng)

const HEAD_ONLY := preload("res://scripts/head_only.gdshader")

const ANIMS := "res://assets/anims/mixamo/"
const HERO_ANIMS := "res://assets/hero/anims/"
## The Universal Animation Library (Quaternius, CC0), retargeted at import
## (assets/retarget/ual_map.tres): sitting, a torch idle, a formal walk, crouch,
## jog. Guns, spells, swimming and root-motion copies stay out: no place here.
const UAL := "res://assets/anims/AnimationLibrary_Godot_Standard.gltf"
const UAL_SKIP := ["A_TPose", "Pistol", "Spell", "Swim", "_RM", "Roll"]
const Motion := preload("res://scripts/motion.gd")
const Gait := preload("res://scripts/gait.gd")
const Data := preload("res://scripts/data.gd")
# Ways a soldier stands ready (all on the shared skeleton), one per man.
const GUARDS := ["Sword_Idle", "Sword_Idle", "SS_Idle_2", "SS_Block_Idle"]

static var _heights := {}  # Mixamo body -> scale that stands it as tall as an outfit (measured once for the realm)
var _ok := {}  # Mixamo body -> whether it loads with the shared skeleton
var _recent: Array[String] = []  # the looks of the last NEIGHBOURS people made: body, or outfit and cloth


## The one library every person plays (assets/anims/library.res), baked by tools/anim_library_bake.gd from the Mixamo
## moves, the UAL set and the close-up's gestures (in place, planted, the turns unturned): loading the 184 FBX here
## held the app before its first frame ("application not responding", Mac's P0). warm() starts it on Godot's
## background loader as the realm boots; library() hands it over, waiting only if it is not done (under the
## loading screen, as the towns' people are made).
const LIBRARY := "res://assets/anims/library.res"
static var _library: AnimationLibrary


static func warm() -> void:
	if _library == null and Loader.status(LIBRARY) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
		Loader.request(LIBRARY)


static func library() -> AnimationLibrary:
	if _library == null:
		warm()
		_library = Loader.take(LIBRARY)
		TURNED = _library.get_meta("turned", {})  # the turn clips' measured turns, kept by the bake (_unturn)
	return _library


## The turn-in-place clips (people.json steer.turn_clips: Mixamo's Left Turn and Right Turn) with their hips' own
## yaw taken out: the feet step round on the spot while the person's node is turned (npc_mind Turn.toward), so the
## body never turns twice over and snaps back at the clip's end. Their measured turn is kept in TURNED (degrees).
static var TURNED := {}
static func _unturn(lib: AnimationLibrary) -> void:
	for clip in Data.value("people", "steer.turn_clips", []):
		if not lib.has_animation(String(clip)):
			continue
		var a: Animation = lib.get_animation(String(clip))
		for t in a.get_track_count():
			if a.track_get_type(t) != Animation.TYPE_ROTATION_3D or not String(a.track_get_path(t)).ends_with(":Hips"):
				continue
			var n := a.track_get_key_count(t)
			if n < 2:
				continue
			var q0: Quaternion = a.track_get_key_value(t, 0)
			var f0 := q0 * Vector3(0, 0, 1)
			var y0 := atan2(f0.x, f0.z)
			var last := 0.0
			for k in n:
				var q: Quaternion = a.track_get_key_value(t, k)
				var f := q * Vector3(0, 0, 1)
				var dy := angle_difference(y0, atan2(f.x, f.z))
				a.track_set_key_value(t, k, Quaternion(Vector3.UP, -dy) * q)
				last = dy
			TURNED[String(clip)] = rad_to_deg(last)


## Every move stands on its feet (Unity Mecanim's "root height based upon feet"):
## the Mixamo legs, retargeted onto our skeletons, reach about 0.13 m lower than
## the hips' keys allow for, so a whole crowd stood ankle-deep in the ground
## (tools/feet_check.gd measures it). Each clip is posed on the reference
## outfit's skeleton, and its hips raised by how far the lowest foot of its
## standing frames falls below where the feet are at rest (soles on y = 0).
## Frames down low don't count (sat or lying: hips under `seated` of their rest
## height; on a knee: a knee under `kneeling` of its rest height); a clip that
## never stands keeps its keys. Crouches and lunges count: their soles are down. Tunables:
## realm/data/people.json feet.*; --feet=off for the old keys.
const LEGS := ["Hips", "LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "LeftToes", "RightUpperLeg", "RightLowerLeg", "RightFoot", "RightToes"]
static func _plant(lib: AnimationLibrary) -> void:
	if not FEET_ON:
		return
	var ref: Node3D = (SceneCache.of(String(Data.value("people", "feet.reference", "res://assets/people/Male_Peasant.gltf"))) as PackedScene).instantiate()
	var sk: Skeleton3D = ref.find_child("GeneralSkeleton", true, false)
	var hips := sk.find_bone("Hips")
	var ms := maxf(sk.motion_scale, 0.001)
	var seats: Array = Data.value("people", "feet.seats", ["Driving", "Riding"])
	for name in lib.get_animation_list():
		if seats.any(func(k): return String(name).begins_with(String(k))):
			continue  # on a cart's box or a saddle: the seat holds them, not their feet (sat on a bench or the ground, the feet still find the ground)
		var a := lib.get_animation(name)
		var pt := a.find_track(NodePath("%GeneralSkeleton:Hips"), Animation.TYPE_POSITION_3D)
		if pt < 0 or a.track_get_key_count(pt) == 0:
			continue
		var lift := maxf(_sole_drop(sk, a), 0.0)
		if lift < 0.005 * ms:
			continue
		for k in a.track_get_key_count(pt):
			a.track_set_key_value(pt, k, (a.track_get_key_value(pt, k) as Vector3) + Vector3(0, lift / ms, 0))
	ref.free()

static var FEET_ON: bool = bool(Data.value("people", "feet.on", true)) and not OS.get_cmdline_user_args().has("--feet=off")


## How far (skeleton units) the lowest foot of a clip's standing frames falls
## below the feet at rest on this skeleton; negative when it stays above. Posed
## by hand down the leg chain (a skeleton outside the tree doesn't pose itself):
## a bone's place is its parent's times its own pose, the clip's where it has a
## key, its rest where not. Capped at feet.mostLift (metres on a 0.95 m hip).
static func _sole_drop(sk: Skeleton3D, a: Animation, down_only := false) -> float:
	var samples := int(Data.num("people", "feet.samples", 12))
	var seated := Data.num("people", "feet.seated", 0.45)
	var kneeling := Data.num("people", "feet.kneeling", 0.4)
	var hips := sk.find_bone("Hips")
	var bones := LEGS.map(func(n): return sk.find_bone(n))
	var feet := ["LeftFoot", "LeftToes", "RightFoot", "RightToes"].map(func(n): return sk.find_bone(n)).filter(func(i): return i >= 0)
	var knees := ["LeftLowerLeg", "RightLowerLeg"].map(func(n): return sk.find_bone(n)).filter(func(i): return i >= 0)
	var ms := maxf(sk.motion_scale, 0.001)
	var where := func(bone: int, pose: Dictionary) -> Transform3D:
		var xf := Transform3D.IDENTITY
		var b := bone
		while b >= 0:
			xf = (pose[b] if pose.has(b) else sk.get_bone_rest(b)) * xf
			b = sk.get_bone_parent(b)
		return xf
	var low := func(pose: Dictionary) -> float:
		var y := INF
		for i in feet:
			y = minf(y, (where.call(i, pose) as Transform3D).origin.y)
		return y
	var rest: float = low.call({})
	var hips_rest: float = (where.call(hips, {}) as Transform3D).origin.y
	var knee_rest: float = (where.call(knees[0], {}) as Transform3D).origin.y if not knees.is_empty() else 0.0
	var path := "%GeneralSkeleton:"
	var pt := a.find_track(NodePath(path + "Hips"), Animation.TYPE_POSITION_3D)
	var rt := LEGS.map(func(n): return a.find_track(NodePath(path + n), Animation.TYPE_ROTATION_3D))
	var lo := INF
	var touch := INF  # down low: the lowest of the knees and the laid-down feet, less what lies between bone and ground
	var knee_r := Data.num("people", "feet.kneeRadius", 0.06) * hips_rest / 0.95
	var instep := Data.num("people", "feet.instep", 0.05) * hips_rest / 0.95
	var seat_r := Data.num("people", "feet.seat", 0.12) * hips_rest / 0.95
	for k in samples + 1:
		var t := a.length * k / samples
		var pose := {}
		for j in bones.size():
			if bones[j] < 0:
				continue
			var r: Transform3D = sk.get_bone_rest(bones[j])
			var q: Quaternion = a.rotation_track_interpolate(rt[j], t) if rt[j] >= 0 else r.basis.get_rotation_quaternion()
			var o: Vector3 = a.position_track_interpolate(pt, t) * ms if bones[j] == hips and pt >= 0 else r.origin
			pose[bones[j]] = Transform3D(Basis(q), o)
		var down: bool = (where.call(hips, pose) as Transform3D).origin.y < hips_rest * seated
		for kn in knees:
			down = down or (where.call(kn, pose) as Transform3D).origin.y < knee_rest * kneeling
		if down:
			for kn in knees:
				touch = minf(touch, (where.call(kn, pose) as Transform3D).origin.y - knee_r)
			touch = minf(touch, low.call(pose) - instep)
			touch = minf(touch, (where.call(hips, pose) as Transform3D).origin.y - seat_r)  # sat back on the heels
			continue  # sat, lying or on a knee: the seat or the knee is on the ground, not the soles
		lo = minf(lo, low.call(pose))
	if lo == INF or down_only:
		# (down_only: only the frames down low are asked about, whatever else the move does.)
		# A move that never stands (kneeling, praying, planting): raised by how far its knee or its
		# laid-down foot goes under the ground, never lowered; sat or lying moves keep their keys.
		return clampf(-touch, 0.0, Data.num("people", "feet.mostLift", 0.25) * hips_rest / 0.95) if touch != INF else 0.0
	var most := Data.num("people", "feet.mostLift", 0.25) * hips_rest / 0.95
	return clampf(rest - lo, -most, most)


## A body's own legs, after the clips are planted on the reference's: its
## stride and stance measured on its skeleton (feet.bodyClips), and the whole
## body raised by what its feet still fall short (Medieval Man's shorter shins
## stood 5-8 cm deep), once per body.
static var _body_lift := {}
func _stand_up(body: String, skeleton: Skeleton3D) -> void:
	if not FEET_ON:
		return
	if not _body_lift.has(body):
		_body_lift[body] = _lift_of(skeleton)
	skeleton.position += skeleton.transform.basis * Vector3(0, float(_body_lift[body]), 0)


## How far a body's feet fall short in its standing moves (feet.bodyClips): _stand_up's measure, on any thread.
static func _lift_of(skeleton: Skeleton3D) -> float:
	var sum := 0.0
	var n := 0
	for c in Data.value("people", "feet.bodyClips", ["Idle", "Walk"]):
		if library().has_animation(String(c)):
			sum += _sole_drop(skeleton, library().get_animation(String(c)))
			n += 1
	return maxf(sum / maxi(n, 1), 0.0)


## A body's own stride (Unity Mecanim's humanoid scale, measured rather than assumed): for each way of going
## (Motion WALKS and RUNS), how fast a planted foot travels back under the hips over the clip, in this skeleton's
## own units a second at speed 1 (Mixamo moves are In Place), once per body. motion.gd sizes it by the skeleton in
## the world, so a child's short legs step quicker than a man's over the same ground and nobody's feet slide
## (tools/child_stride_probe.gd: the old single table, measured on one kit body, left every cast body skating).
static var _strides := {}
func strides_of(body: String, skeleton: Skeleton3D) -> Dictionary:
	if not _strides.has(body):
		_strides[body] = _strides_on(skeleton)
	return _strides[body]


## Each way of going's stride on a skeleton (strides_of's measure), on any thread.
static func _strides_on(skeleton: Skeleton3D) -> Dictionary:
	var d := {}
	for c in Motion.WALKS + Motion.RUNS:
		if library().has_animation(String(c)):
			d[c] = _stride(skeleton, library().get_animation(String(c)))
	return d


## The median speed of a planted foot (within 2 cm of its lowest, on a 0.95 m
## hip) across the ground over one pass of a clip, skeleton units a second.
## Posed by hand down the leg chain, as _sole_drop.
static func _stride(sk: Skeleton3D, a: Animation) -> float:
	var hips := sk.find_bone("Hips")
	var bones := LEGS.map(func(n): return sk.find_bone(n))
	var feet := [sk.find_bone("LeftFoot"), sk.find_bone("RightFoot")]
	var ms := maxf(sk.motion_scale, 0.001)
	var where := func(bone: int, pose: Dictionary) -> Vector3:
		var xf := Transform3D.IDENTITY
		var b := bone
		while b >= 0:
			xf = (pose[b] if pose.has(b) else sk.get_bone_rest(b)) * xf
			b = sk.get_bone_parent(b)
		return xf.origin
	var path := "%GeneralSkeleton:"
	var pt := a.find_track(NodePath(path + "Hips"), Animation.TYPE_POSITION_3D)
	var rt := LEGS.map(func(n): return a.find_track(NodePath(path + n), Animation.TYPE_ROTATION_3D))
	var dt := 1.0 / 60.0
	var at := [[], []]
	for i in maxi(2, int(a.length / dt)) + 1:
		var t := minf(i * dt, a.length)
		var pose := {}
		for j in bones.size():
			if bones[j] < 0:
				continue
			var r: Transform3D = sk.get_bone_rest(bones[j])
			var q: Quaternion = a.rotation_track_interpolate(rt[j], t) if rt[j] >= 0 else r.basis.get_rotation_quaternion()
			var o: Vector3 = a.position_track_interpolate(pt, t) * ms if bones[j] == hips and pt >= 0 else r.origin
			pose[bones[j]] = Transform3D(Basis(q), o)
		for k in 2:
			if feet[k] >= 0:
				at[k].append(where.call(feet[k], pose))
	var band := 0.02 * (where.call(hips, {}) as Vector3).y / 0.95
	var speeds := []
	for k in 2:
		var lo := INF
		for v in at[k]:
			lo = minf(lo, (v as Vector3).y)
		for i in range(1, at[k].size()):
			var v: Vector3 = at[k][i]
			var u: Vector3 = at[k][i - 1]
			if v.y < lo + band and u.y < lo + band:
				speeds.append(Vector2(v.x - u.x, v.z - u.z).length() / dt)
	speeds.sort()
	return float(speeds[speeds.size() / 2]) if not speeds.is_empty() else 0.0


## A body's own knees and seat, in the moves played down low (Motion.LOW and
## feet.lowAlso): the clips are planted on the reference's legs, and a body with
## longer shins or a deeper seat still sank on a knee (tools/feet_check.gd:
## fuse_civilian_1 16 cm, the noble lady 14, the monk 13). Each low move is
## measured on the body's own skeleton, once per body, and what its knee, laid
## foot or seat still goes under the ground is kept on the person (meta
## "low_lift": move -> how far to raise the skeleton); motion.gd eases the body
## up by it while that move plays and back down after. feet.lowExtra adds to a
## body by hand (metres). Root height by the body's own contact points, as
## Unity's humanoid "root transform position (Y): feet" does per avatar.
static var _low_lift := {}
func _kneel_up(person: Node3D, body: String, skeleton: Skeleton3D) -> void:
	if not FEET_ON or not bool(Data.value("people", "feet.low", true)):
		return
	if not _low_lift.has(body):
		_low_lift[body] = _lows_of(body, skeleton, float(_body_lift.get(body, 0.0)))
	var mine := {}
	for c in _low_lift[body]:
		mine[c] = skeleton.transform.basis * Vector3(0, float(_low_lift[body][c]), 0)
	if not mine.is_empty():
		person.set_meta("low_lift", mine)


## A body's low moves' lifts (_kneel_up's measure, its standing lift already known), on any thread.
static func _lows_of(body: String, skeleton: Skeleton3D, lift: float) -> Dictionary:
	var lifts := {}
	var hips := skeleton.find_bone("Hips")
	var per_m: float = skeleton.get_bone_global_rest(hips).origin.y / 0.95 if hips >= 0 else 1.0  # skeleton units in a metre (a 0.95 m hip)
	# feet.lowExtra: metres more for a body in every low move, or by move ({clip: metres}: the cast's young ranger
	# sat 10 cm into a bench and kneels true).
	var given: Variant = (Data.value("people", "feet.lowExtra", {}) as Dictionary).get(body, 0.0)
	var extra := float(given) * per_m if not given is Dictionary else 0.0
	var by_clip: Dictionary = given if given is Dictionary else {}
	var clips: Array = Motion.LOW + (Data.value("people", "feet.lowAlso", []) as Array)
	for c in clips:
		if not library().has_animation(String(c)):
			continue
		var up := _sole_drop(skeleton, library().get_animation(String(c)), true) - lift + extra + float(by_clip.get(String(c), 0.0)) * per_m
		if up > 0.01 * per_m:
			lifts[String(c)] = up
	# Standing moves whose feet these legs plant deeper than the reference's
	# (feet.bodyMoves: a crouch's heel-up foot sank 10-12 cm on fuse_civilian_1 and
	# Medieval Man): measured on this skeleton's standing frames, raised by the rest.
	for c in Data.value("people", "feet.bodyMoves", []):
		if not library().has_animation(String(c)) or lifts.has(String(c)):
			continue
		var up := _sole_drop(skeleton, library().get_animation(String(c))) - lift
		if up > 0.01 * per_m:
			lifts[String(c)] = up
	return lifts


## Townsfolk are moved by the game, not the clip: keep the hips' sway and bob
## but take out any drift across the ground, and drop non-bone tracks.
## Bones a clip may carry that no body here is skinned to (people.json clip_drop_bones: chain tips and helpers a
## re-exported clip brought, the pike's jabs): their tracks never resolve, and each failed lookup rebuilt the
## mixer's caches and printed every frame (FPS P0: about 9,000 lines in the fps2 run).
static var DROP_BONES: Array = Data.value("people", "clip_drop_bones", [])


static func _in_place(a: Animation) -> Animation:
	for t in range(a.get_track_count() - 1, -1, -1):
		if not String(a.track_get_path(t)).contains(":") or String(a.track_get_path(t)).get_slice(":", 1) in DROP_BONES:
			a.remove_track(t)
			continue
		if a.track_get_type(t) != Animation.TYPE_POSITION_3D or not String(a.track_get_path(t)).ends_with(":Hips"):
			continue
		var n := a.track_get_key_count(t)
		if n < 2:
			continue
		var first: Vector3 = a.track_get_key_value(t, 0)
		var drift: Vector3 = a.track_get_key_value(t, n - 1) - first
		var span := maxf(a.track_get_key_time(t, n - 1), 0.001)
		for k in n:
			var v: Vector3 = a.track_get_key_value(t, k)
			var along := drift * (a.track_get_key_time(t, k) / span)
			a.track_set_key_value(t, k, Vector3(v.x - along.x, v.y, v.z - along.z))
	return a


func _scene(path: String) -> PackedScene:
	return SceneCache.of(path) as PackedScene


## role: "peasant", "townsfolk", "soldier", "archer", "noble", "knight" or "clergy".
## Returns a Node3D with an AnimationPlayer named "Anim".
## Body: "child", "young", "adult", "elder"; build: "thin", "average", "stout".
## sex: "male" or "female" to choose, "" for either.
## look: a stable key (a named person's id) that always gives the same body.
func make(rng: RandomNumberGenerator, role := "peasant", tint := Color.WHITE, age := "", build := "", sex := "", look := "") -> Node3D:
	var was := _dice(rng)
	return _stamp(_make(rng, role, tint, age, build, sex, look), "make", [role, tint, age, build, sex, look], was)


func _make(rng: RandomNumberGenerator, role: String, tint: Color, age: String, build: String, sex: String, look: String) -> Node3D:
	if not MIXAMO_SHARE.has(role):
		role = "peasant"
	if age == "":
		age = ["child", "young", "young", "adult", "adult", "adult", "adult", "elder"][rng.randi() % 8] if role in ["peasant", "townsfolk"] else ["young", "adult"][rng.randi() % 2]
	if build == "":
		build = ["thin", "average", "average", "stout"][rng.randi() % 4]
	var roll := rng.randf()
	# With the cast on, its children and old folk play their age (cast.json age); never the twin of the one
	# beside them when there's another.
	var aged: Array = []
	if age in ["child", "elder"] and look == "":
		var aged_sex := sex if sex != "" else ("male" if rng.randf() < 0.5 else "female")  # rolled first: the cast on hand never decides it
		aged = cast_of_age(role, age, aged_sex)
	if not aged.is_empty():
		var fresh_aged := aged.filter(func(b): return not ("body:" + String(b)) in _recent)
		if not fresh_aged.is_empty():
			aged = fresh_aged
		var one: String = aged[rng.randi() % aged.size()]
		_seen("body:" + one)
		return make_body(rng, one, tint, age, build, role)
	# Children and elders are outfits only: every Mixamo character is in their
	# prime, so a lady of 74 would stand there looking 25. Built from parts,
	# an elder gets grey hair and a slightly shorter frame.
	var share: float = 1.0 if not cast_of_age(role, "").is_empty() else MIXAMO_SHARE[role]  # the cast plays its roles always
	if (age not in ["child", "elder"] or (role in STATION_DRESS and age != "child")) and (roll < share or look != ""):  # an old friar is still robed, an old knight in his surcoat
		# A named person is known by their body, so only a crowd needs one that shows its colour.
		# A crowd's sex is rolled first, so the mix of bodies on hand doesn't decide it.
		var want := sex if sex != "" or look != "" else ("male" if rng.randf() < 0.5 or role in ["clergy"] + SOLDIERLY else "female")  # friars and knights (no nun's habit or woman's mail yet)
		var pool := _bodies(role, want, tint != Color.WHITE and look == "", look == "")
		if look == "":
			# Never the twin of whoever they'll stand beside: another body when there is one.
			var fresh := pool.filter(func(b): return not ("body:" + String(b)) in _recent)
			if not fresh.is_empty():
				pool = fresh
			elif not role in STATION_DRESS and not role in SOLDIERLY and not _recent.is_empty() and pool.size() == 1 and ("body:" + String(pool[0])) == _recent[-1]:  # (the watch is one livery: twins are a uniform)
				pool = []  # the only body there is would stand beside itself: they wear an outfit this once
		if not pool.is_empty():
			var body: String = pool[(abs(hash(look)) if look != "" else rng.randi()) % pool.size()]
			if look == "":
				_seen("body:" + body)
			return make_body(rng, body, tint, age, build, role)
	# A lady in a crowd, or too young or old for the gowned body, wears the dress in her house's colour.
	var outfit_role := "soldier" if role in SOLDIERLY or (role == "noble" and sex.left(1) != "f") else "peasant"
	var outfits: Array = OUTFITS[outfit_role].filter(func(o): return (sex == "" or o[1] == sex.left(1)) and not o[0] in NEVER)
	if outfits.is_empty():
		outfits = OUTFITS[outfit_role].filter(func(o): return not o[0] in NEVER)
	var pick: Array = outfits[rng.randi() % outfits.size()]
	var person: Node3D = _scene("res://assets/people/%s.gltf" % pick[0]).instantiate()
	var skeleton: Skeleton3D = person.get_node("Armature/GeneralSkeleton")
	var palette := cloth_of(role)
	var cloth: Color = tint if tint != Color.WHITE else cloth_pick(role, rng)
	if tint == Color.WHITE:
		# The same outfit in the same cloth beside them would be a twin: another cloth.
		for tries in palette.size():
			if not ("%s:%s" % [pick[0], cloth.to_html()]) in _recent:
				break
			cloth = palette[(palette.find(cloth) + 1) % palette.size()]
	_seen("%s:%s" % [pick[0], cloth.to_html()])
	var livery := tint != Color.WHITE and outfit_role == "soldier"
	for child in skeleton.get_children():
		if child is MeshInstance3D:
			_tint(child, cloth, livery)
	# The outfits are clothing only; the base character supplies head, hands and face.
	var styles: Array = HAIR[pick[1]]
	var hair_colour: Color = HAIR_COLOURS[rng.randi() % HAIR_COLOURS.size()]
	if age == "elder":
		hair_colour = Color(0.62, 0.6, 0.57).lerp(Color(0.85, 0.84, 0.8), rng.randf())
	# The base character supplies the head; its eyebrows take the hair's colour.
	_attach(skeleton, "", hair_colour, "res://assets/people/base/Superhero_%s_FullBody.gltf" % ("Male" if pick[1] == "m" else "Female"), SKIN[rng.randi() % SKIN.size()])
	var style: String = styles[rng.randi() % styles.size()]
	if style != "":
		_attach(skeleton, style, hair_colour)
	if pick[1] == "m" and age != "child" and rng.randf() < (0.7 if age == "elder" else 0.4):
		_attach(skeleton, "Hair_Beard", hair_colour)
	return _finish(person, skeleton, rng, role, age, build, "male" if pick[1] == "m" else "female")


func _seen(look: String) -> void:
	_recent.append(look)
	if _recent.size() > NEIGHBOURS:
		_recent.pop_front()


## The station a named person (a bridge /person record) is dressed for: by
## their court role if they have one, else by rank.
static func station(person: Dictionary) -> String:
	var role := str(person.get("role")) if person.get("role") else ""
	if role in ["knight", "hedge_knight"]:
		return "knight"
	if role == "sellsword":
		return "soldier"
	if role in ["priest", "scholar"]:
		return "clergy"
	if role == "outlaw":
		return "archer"
	if role == "merchant":
		return "townsfolk"
	if role != "" or str(person.get("rank", "")) in ["lord", "spouse", "heir", "bannerman"]:
		return "noble"
	return "townsfolk"


## The Mixamo characters that can stand for a station: of the asked sex if
## any are, able to wear a house's colour if one is asked, and light enough
## for a crowd unless they stand alone.
func _bodies(role: String, sex: String, coloured: bool, crowd: bool) -> Array:
	# The cast (realm/data/cast.json): a role the cast covers is played by the cast alone.
	var cast := cast_of_age(role, "", sex)
	if not cast.is_empty():
		return cast
	# Never the other sex: with no body of theirs, they wear an outfit instead. Whether a body is usable is asked last,
	# of the bodies that could stand for them only (it reads the body's file: uses() names those, P12).
	return BODIES.keys().filter(func(b): return not b in NEVER and role in BODIES[b]["roles"] and (not crowd or BODIES[b]["crowd"]) and (not coloured or not BODIES[b]["cloth"].is_empty()) and (sex == "" or BODIES[b]["sex"] == sex.left(1)) and _usable(b))


## The cast: Meshy characters brought in by tools/cast_import.py (realm/assets/people/mixamo/cast_*), each a body
## like the Mixamo ones, listed with its roles in realm/data/cast.json: they play every role they cover.
static func cast_members() -> Array:
	return (Data.value("cast", "members", {}) as Dictionary).keys()


## A body's row: the Mixamo bodies' (BODIES) or a cast member's (cast.json members).
static func body_info(body: String) -> Dictionary:
	if BODIES.has(body):
		return BODIES[body]
	var m: Dictionary = (Data.value("cast", "members", {}) as Dictionary).get(body, {})
	var row := {"sex": String(m.get("sex", "m")), "roles": m.get("roles", []), "cloth": [], "crowd": true, "cast": true, "mask": String(m.get("mask", "")),
		"age": String(m.get("age", "")), "posts": m.get("posts", [])}
	return row


## The cast members of an age (cast.json age: "child" or "elder"; "" for the grown) who play a role, of a sex if
## one is asked: the cast's children play in the square and its old folk sit on the benches.
func cast_of_age(role: String, age: String, sex := "") -> Array:
	var want := age if age in ["child", "elder"] else ""
	return cast_members().filter(func(b): return role in body_info(b)["roles"] and String(body_info(b)["age"]) == want and (sex == "" or body_info(b)["sex"] == sex.left(1)) and _usable(b))  # usable asked last: it reads the body's file


## The cast member who works a post (cast.json posts: the smith at the forge, the miller at the mill, the crier at
## the square's heart), or "" when the cast has none for it (then whoever the role draws works it).
func cast_for_post(post: String) -> String:
	if post == "":
		return ""
	# Never the twin of whoever stands beside them: with one stallholder in the cast, one stall has him.
	for b in cast_members():
		if post in body_info(b)["posts"] and _usable(b) and not ("body:" + String(b)) in _recent:
			_seen("body:" + String(b))
			return b
	return ""


## Every body there is to dress the crowd in: the Mixamo bodies and the cast.
static func all_bodies() -> Array:
	return BODIES.keys() + cast_members()


## A body whose file is on disk and imported with the shared skeleton: one
## that isn't (not fetched yet, or its retarget lost) is never cast, so the
## station falls back to an outfit rather than to nobody.
func _usable(body: String) -> bool:
	if not _ok.has(body):
		# Read off the held scene's own node list, never an instance of it (each cast member made and freed on the
		# first crowd's frame: town_scenes.body 202 ms, 2026-12-04).
		_ok[body] = has_skeleton(_scene(_path(body)))
	return _ok[body]


## Whether a body's scene holds the shared skeleton (a node named GeneralSkeleton), from its packed node list.
static func has_skeleton(scene: PackedScene) -> bool:
	if scene == null:
		return false
	var st := scene.get_state()
	for i in st.get_node_count():
		if st.get_node_name(i) == &"GeneralSkeleton":
			return true
	return false


## The files people of `roles` may be made from (make, make_body, again; P12, ISSUES.md: a ticket names what its maker
## uses, never the whole people group): every body make could cast for the role, any age (the cast's members who play
## it, then the Mixamo bodies), with their dye masks; every outfit it could fall back to, with its base body, hair and
## beard; and the peasant outfit of each body's sex that its height is measured against (_height_of). A role may name
## one sex ("noble:f": make's `sex` argument as its caller passes it); a role make doesn't know is a peasant, as make
## reads it. `posts`: the cast's posts its people may work (cast_for_post), each poster's body and mask.
static func uses(roles: Array, posts: Array = []) -> PackedStringArray:
	var out := PackedStringArray()
	var add := func(p: String) -> void:
		if p != "" and not out.has(p):
			out.append(p)
	var body_files := func(b: String) -> void:
		var info := body_info(b)
		add.call(_path(b))
		add.call(String(info.get("mask", "")))
		add.call("res://assets/people/%s_Peasant.gltf" % ("Male" if String(info["sex"]) == "m" else "Female"))
	for r in roles:
		var role := String(r).get_slice(":", 0)
		var only := String(r).get_slice(":", 1).left(1) if String(r).contains(":") else ""
		if not MIXAMO_SHARE.has(role):
			role = "peasant"
		# Bodies: whoever cast_of_age and _bodies could give, of any age (their _usable reads each one's file).
		for b in cast_members() + BODIES.keys():
			if String(b) in NEVER or not role in body_info(String(b))["roles"]:
				continue
			if only != "" and String(body_info(String(b))["sex"]) != only:
				continue
			body_files.call(String(b))
		# Outfits: the one _make falls back to for this role and sex (its own fallback to any of the role's if none).
		var outfit_role := "soldier" if role in SOLDIERLY or (role == "noble" and only != "f") else "peasant"
		var outfits: Array = OUTFITS[outfit_role].filter(func(o): return (only == "" or o[1] == only) and not o[0] in NEVER)
		if outfits.is_empty():
			outfits = OUTFITS[outfit_role].filter(func(o): return not o[0] in NEVER)
		for o in outfits:
			add.call("res://assets/people/%s.gltf" % o[0])
			add.call("res://assets/people/base/Superhero_%s_FullBody.gltf" % ("Male" if o[1] == "m" else "Female"))
			for st in HAIR[o[1]]:
				if String(st) != "":
					add.call("res://assets/people/hair/%s.gltf" % st)
			if o[1] == "m":
				add.call("res://assets/people/hair/Hair_Beard.gltf")
	for post in posts:
		for b in cast_members():
			if String(post) in body_info(String(b))["posts"] and not String(b) in NEVER:
				body_files.call(String(b))
	return out


## Every cast post (cast.json posts): a maker whose people may work any of them (the town's Life) names them all.
static func all_posts() -> Array:
	var out: Array = []
	for b in cast_members():
		for p in body_info(String(b))["posts"]:
			if not out.has(String(p)):
				out.append(String(p))
	return out


## The files the bodies' measures read (warm_measures, _measure): every body and the peasant outfits it is measured
## against (_height_of). Asked only when the kept measures are stale.
static func measure_uses() -> PackedStringArray:
	var out := PackedStringArray(["res://assets/people/Male_Peasant.gltf", "res://assets/people/Female_Peasant.gltf"])
	for b in _all_bodies():
		if not out.has(_path(String(b))):
			out.append(_path(String(b)))
	return out


static func _path(body: String) -> String:
	var path := "res://assets/people/mixamo/%s/%s.fbx" % [body, body]
	return path if ResourceLoader.exists(path) else path.get_basename() + ".gltf"  # a Mixamo rig that came by way of Sketchfab


## One Mixamo character by name, laid out like the outfits (Armature/
## GeneralSkeleton, an "Anim" player on the shared moves) and stood as tall
## as one, whatever units it came in.
func make_body(rng: RandomNumberGenerator, body: String, tint := Color.WHITE, age := "adult", build := "average", role := "") -> Node3D:
	var was := _dice(rng)
	return _stamp(_make_body(rng, body, tint, age, build, role), "make_body", [body, tint, age, build, role], was)


## The dice and the town's dress as a body is begun: [seed, state, the looks just made, rank, house, mourning].
func _dice(rng: RandomNumberGenerator) -> Array:
	return [rng.seed, rng.state, _recent.duplicate(), _town_rank, _town_house, _town_mourning]


## The record a body was made by (`made`, people_store.gd: the realm's snapshot keeps it, not the body), so it is made
## again the same on load (again): its maker and arguments, the dice and the town's dress as they stood (`was`), and the
## metas it was made with (the snapshot keeps only those set after). What it holds now is its insides (`_made_in`):
## remade with it, never packed; what is added later (a bier on a shoulder) is packed on it.
func _stamp(p: Node3D, maker: String, args: Array, was: Array) -> Node3D:
	if p == null:
		return p
	var metas := PackedStringArray()
	for m in p.get_meta_list():
		if m != &"made":  # make() stamps a body make_body already stamped: listed, its record went with the metas a save strips (people_store.gd), and the body was packed an empty stub
			metas.append(String(m))
	p.set_meta("made", {"by": "res://scripts/people.gd", "fn": maker, "args": args, "seed": was[0], "state": was[1],
		"recent": was[2], "dress": [was[3], was[4], was[5]], "metas": metas})
	for c in p.get_children():
		c.set_meta("_made_in", true)
	return p


## A body made again from its record (_stamp), the same look, by town_life's own maker (`tl`, its _people: the looks it
## has made lately are its own) or a new one.
static func again(rec: Dictionary, tl: Object) -> Node3D:
	var maker: Object = tl.get("_people") if tl != null else null
	if maker == null:
		maker = (load("res://scripts/people.gd") as GDScript).new()
	return maker.made_again(rec)


func made_again(rec: Dictionary) -> Node3D:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(rec.get("seed", 0))
	rng.state = int(rec.get("state", 0))
	_recent.assign(rec.get("recent", []))
	var d: Array = rec.get("dress", ["town", Color(0, 0, 0, 0), false])
	dress_for(String(d[0]), d[1], bool(d[2]))
	var a: Array = rec.get("args", [])
	if String(rec.get("fn", "")) == "make_body":
		return make_body(rng, String(a[0]), a[1], String(a[2]), String(a[3]), String(a[4]))
	return make(rng, String(a[0]), a[1], String(a[2]), String(a[3]), String(a[4]), String(a[5]))


## A body's file made a person's rig: its own AnimationPlayer dropped, its skeleton under our Armature (a Sketchfab
## wrapping lifted out as it stands). [the skeleton, whether it came wrapped]. Any thread, off the tree.
static func _rig(person: Node3D) -> Array:
	for n in person.get_children():
		if n is AnimationPlayer:
			n.free()
	var skeleton: Skeleton3D = person.get_node_or_null("GeneralSkeleton")
	var nested := skeleton == null
	if nested:
		skeleton = person.find_child("GeneralSkeleton", true, false)
	var armature := Node3D.new()
	armature.name = "Armature"
	person.add_child(armature)
	armature.owner = person
	var meshes := skeleton.get_children()
	for n in [skeleton] + meshes:
		n.owner = null
	if nested:
		# Sketchfab wraps the rig in its own nodes, turned and scaled to stand
		# up: it is lifted out as it stands, and the wrapping dropped.
		var xf := _local_xf(person, skeleton)
		skeleton.reparent(armature, false)
		skeleton.transform = xf
		for n in person.get_children():
			if n != armature:
				n.free()  # the empty wrapping
	else:
		skeleton.reparent(armature, false)
	# The cast's files carry a node named Armature of their own, so ours came in auto-named (@Node3D@N): paths to the
	# skeleton broke in every copy of a town's people and the failed copies corrupted memory (2026-12-03 crash;
	# tools/cast_copy_probe.gd). The wrapping is gone now: ours takes the name.
	armature.name = "Armature"
	return [skeleton, nested]


## A body's own measures, once for the realm (Mac 2026-12-04: "the main thread only applies finished results"): how far
## its feet fall short standing (_stand_up), its low moves' lifts (_kneel_up), its strides (strides_of) and the scale
## that stands it as tall as an outfit (_height), sampled from the moves on its own skeleton. Worked out for every body
## on Jobs at boot (warm_measures), so the first townsman of a body costs the frame what any other does (it was 8-30 ms
## of sampling on the main thread, ~140 ms headless for the run's first). On a worker: reads only, returns the lot.
static func _measure(body: String) -> Dictionary:
	var scene := SceneCache.of(_path(body)) as PackedScene
	if scene == null:
		return {}
	var person := scene.instantiate() as Node3D
	var skeleton: Skeleton3D = _rig(person)[0]
	var out := {"body": body}
	if FEET_ON:
		var lift := _lift_of(skeleton)
		out["lift"] = lift
		skeleton.position += skeleton.transform.basis * Vector3(0, lift, 0)  # as _stand_up stands it, before its height is read
		if bool(Data.value("people", "feet.low", true)):
			out["lows"] = _lows_of(body, skeleton, lift)
	out["strides"] = _strides_on(skeleton)
	out["height"] = _height_of(skeleton, String(body_info(body)["sex"]))
	person.free()
	return out


## Every body make_body is handed (BODIES and the cast, as scene_cache.gd reads them), but those never used.
static func _all_bodies() -> Array:
	var out: Array = []
	for b in (BODIES as Dictionary).keys() + (Data.value("cast", "members", {}) as Dictionary).keys():
		if not String(b) in NEVER and not out.has(String(b)):
			out.append(String(b))
	return out


static var _measures := 0  # 0 not asked, 1 on Jobs, 2 in
static var _measure_assets: RefCounted = null  # the bodies' ticket while they are measured (warm_measures)
const Bake := preload("res://scripts/bake.gd")
const MEASURES := "people/measures"  # every body's measures (res://baked/people/measures.txt), kept by bake.gd
## Every body measured once its file and the moves are read (scene_cache.gd, library); called at boot (anim_lod.gd).
## The measures are the bodies' own constants: kept in MEASURES under a key of the bodies' files, the moves and
## people.json, so a boot with them kept reads no body at all (W15, 2026-12-05: reading every body ahead for its
## measures held ~1.4 GB of video memory at the title). A changed body measures all again on Jobs and keeps them.
## The makers wait on measures_settled() as on their own tickets.
static func warm_measures() -> void:
	if _measures != 0:
		return
	_measures = 1
	var key := _measures_key()
	var kept: Variant = Bake.read(MEASURES, key)
	if OS.get_environment("GOC_WARM_WHO") == "1":
		print("MEASURES-KEY ", key, " kept=", "yes" if kept is Array else "none")
	if kept is Array:
		_take_measures(kept)
		return
	var tree := Engine.get_main_loop() as SceneTree
	# The bodies on a ticket of their own (assets.gd), held until every body is measured (_take_measures lets it go):
	# the measuring workers peek them from the store (SceneCache.of), never read one.
	var assets: RefCounted = Assets.want(measure_uses())  # the bodies and the outfits they are measured against, no more (P12)
	_measure_assets = assets
	warm()
	if not assets.done():
		await assets.ready
	while Loader.status(LIBRARY) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await tree.process_frame
	library()
	var jobs: Node = tree.root.get_node_or_null(^"Jobs") if tree else null
	if jobs == null:
		_measures = 2  # no Jobs (a tool script): each maker measures its body as it comes
		_measure_assets = null
		return
	jobs.group(_all_bodies(), _measure, func(all: Array) -> void:
		_take_measures(all)
		Bake.write(MEASURES, key, all), "people_measures")  # skipped in a shipped game: measured again next boot


static func _take_measures(all: Array) -> void:
	for m: Variant in all:
		if not (m is Dictionary) or (m as Dictionary).is_empty():
			continue
		var b := String(m["body"])
		if m.has("lift"):
			_body_lift[b] = float(m["lift"])
		if m.has("lows"):
			_low_lift[b] = m["lows"]
		_strides[b] = m["strides"]
		_heights[b] = float(m["height"])
	_measures = 2
	_measure_assets = null


## What the measures depend on: every body's file, the moves, people.json and cast.json, and the feet switch.
static func _measures_key() -> String:
	var inputs: Array = [FEET_ON, LIBRARY, "people.json", "cast.json"]
	for b in _all_bodies():
		inputs.append_array([String(b), _path(String(b))])
	return Bake.key(inputs)


## Waits until every body is measured (warm_measures); at once when they never were asked.
static func measures_settled() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	while _measures == 1 and tree != null:
		await tree.process_frame


static func measured() -> bool:
	return _measures != 1


func _make_body(rng: RandomNumberGenerator, body: String, tint: Color, age: String, build: String, role: String) -> Node3D:
	var info: Dictionary = body_info(body)
	var person: Node3D = _scene(_path(body)).instantiate()
	var rigged := _rig(person)
	var skeleton: Skeleton3D = rigged[0]
	var nested: bool = rigged[1]
	_stand_up(body, skeleton)
	_kneel_up(person, body, skeleton)
	# The moves find the skeleton by its unique name, which needs its owner back.
	skeleton.owner = person
	skeleton.unique_name_in_owner = true
	for mi in skeleton.get_children():
		if mi is MeshInstance3D:
			mi.owner = person
			_solid(mi, nested)
			if tint != Color.WHITE and String(mi.name) in info["cloth"]:
				_tint(mi, tint, role in SOLDIERLY)
			elif String(mi.name) in info.get("dyed", []):
				_tint(mi, cloth_pick(role if role != "" else String(info["roles"][0]), rng))
			elif String(info.get("mask", "")) != "":
				# A cast member's cloth by its mask (cast_import.py): the house's colour or a dye of the town's on
				# the masked cloth only, its skin, leather and steel kept as painted.
				_mask_dye(mi, String(info["mask"]), tint if tint != Color.WHITE else cloth_for(body, role if role != "" else String(info["roles"][0]), rng), (role if role != "" else String(info["roles"][0])) in SOLDIERLY)
	if role == "":
		role = info["roles"][0]
	if bool(info.get("cast", false)):
		var colour := tint if tint != Color.WHITE else _town_house
		if role == "soldier" and colour.a > 0.0:
			_tabard(skeleton, colour, bool((Data.value("cast", "members", {}) as Dictionary).get(body, {}).get("panel", false)))
		if String((Data.value("cast", "members", {}) as Dictionary).get(body, {}).get("palette", "")) == "rich":
			_gold_belt(skeleton)
	person.set_meta("body", body)
	return _finish(person, skeleton, rng, role, age, build, "male" if info["sex"] == "m" else "female", _height(body, skeleton, info["sex"]))


## A cast body's front at `bone`'s height (skeleton space): [the bone's rest, the chest's front z, its half width],
## read off the body's own vertices (Meshy bodies are bound at rest), or [] when the bone isn't there.
## The same body always gives the same answer, so it is worked out once per body (its meshes, where they sit, the bone
## and the band) and kept (_fronts): a soldier's tabard no longer walks every vertex of his body for each man made.
static var _fronts := {}
static func _front_at(skeleton: Skeleton3D, bone_name: String, band: float, across := 0.22) -> Array:
	var bone := skeleton.find_bone(bone_name)
	if bone < 0:
		return []
	var key: Array = [bone_name, band, across]
	for mi in skeleton.get_children():
		if mi is MeshInstance3D and (mi as MeshInstance3D).mesh != null:
			key.append([(mi as MeshInstance3D).mesh.get_instance_id(), (mi as MeshInstance3D).transform])
	if not _fronts.has(key):
		_fronts[key] = _front_walk(skeleton, bone, band, across)
	return _fronts[key]


## _front_at's answer, read off the body's vertices.
static func _front_walk(skeleton: Skeleton3D, bone: int, band: float, across: float) -> Array:
	var rest := skeleton.get_bone_global_rest(bone)
	var y := rest.origin.y
	var front := -INF
	var half := 0.0
	for mi in skeleton.get_children():
		if not (mi is MeshInstance3D) or (mi as MeshInstance3D).mesh == null:
			continue
		var mesh: Mesh = (mi as MeshInstance3D).mesh
		var xf: Transform3D = (mi as MeshInstance3D).transform
		for sfc in mesh.get_surface_count():
			var verts: PackedVector3Array = MeshCpu.arrays(mesh, sfc)[Mesh.ARRAY_VERTEX]
			for v in verts:
				var w := xf * v
				if absf(w.y - y) < band and absf(w.x - rest.origin.x) < across:  # (across: inside the arms)
					front = maxf(front, w.z)
					half = maxf(half, absf(w.x - rest.origin.x))
	if front == -INF:
		return []
	return [rest, front, half]


## A quad on `skeleton`'s bone `bone_name`, at skeleton-space `xf` as the body stands at rest: it follows the bone.
static func _on_bone(skeleton: Skeleton3D, bone_name: String, node: Node3D, xf: Transform3D) -> void:
	var at := BoneAttachment3D.new()
	at.name = "Dress_" + node.name
	at.bone_name = bone_name
	skeleton.add_child(at)
	at.add_child(node)
	node.transform = skeleton.get_bone_global_rest(skeleton.find_bone(bone_name)).affine_inverse() * xf


## The watch's livery (the supervisor's dress code: a tunic in the house's colour with the white panel and the arms
## on the chest; people.json dress.tabard): a cream panel down the chest, the house's sigil on it in the house's
## colour. The house is the realm's house of that colour (awareness's realm scope), its sigil heraldry.gd's.
static var _panel_mats := {}
## `painted`: the body wears the cream panel already (cast.json member panel: the watchman's tunic): only the arms go on.
static func _tabard(skeleton: Skeleton3D, colour: Color, painted := false) -> void:
	var K: Dictionary = Data.value("people", "dress.tabard", {})
	if not bool(K.get("on", true)):
		return
	var chest := "UpperChest" if skeleton.find_bone("UpperChest") >= 0 else "Chest"
	var f := _front_at(skeleton, chest, float(K.get("band", 0.08)))
	if f.is_empty():
		return
	var rest: Transform3D = f[0]
	var w := float(f[2]) * 2.0 * float(K.get("width", 0.75))
	var h := w * float(K.get("tall", 1.5))
	var key := colour.to_html()
	if not _panel_mats.has(key):
		var cream := StandardMaterial3D.new()
		var c: Array = K.get("panel", [0.95, 0.92, 0.84])
		cream.albedo_color = Color(float(c[0]), float(c[1]), float(c[2]))
		cream.cull_mode = BaseMaterial3D.CULL_DISABLED
		var arms: StandardMaterial3D = null
		var tex := _sigil_of(colour)
		if tex:
			arms = StandardMaterial3D.new()
			arms.albedo_texture = tex
			arms.albedo_color = colour
			arms.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			arms.cull_mode = BaseMaterial3D.CULL_DISABLED
		_panel_mats[key] = [cream, arms]
	var mats: Array = _panel_mats[key]
	var at := Vector3(rest.origin.x, rest.origin.y - h * float(K.get("drop", 0.2)), float(f[1]) + float(K.get("out", 0.012)))
	if not painted:
		var panel := MeshInstance3D.new()
		panel.name = "Tabard"
		var q := QuadMesh.new()
		q.size = Vector2(w, h)
		panel.mesh = q
		panel.material_override = mats[0]
		_on_bone(skeleton, chest, panel, Transform3D(Basis.IDENTITY, at))
	if mats[1]:
		var sig := MeshInstance3D.new()
		sig.name = "Arms"
		var sq := QuadMesh.new()
		sq.size = Vector2(w, w) * float(K.get("arms", 0.8))
		sig.mesh = sq
		sig.material_override = mats[1]
		_on_bone(skeleton, chest, sig, Transform3D(Basis.IDENTITY, at + Vector3(0, h * 0.12, 0.004)))


## The house of the realm whose colour this is (awareness's realm scope: houses), its sigil; null when none.
static func _sigil_of(colour: Color) -> Texture2D:
	if not Engine.has_meta("awareness"):
		return null
	var H := preload("res://scripts/heraldry.gd")
	var best: Texture2D = null
	var best_d := 0.08
	for p in Engine.get_meta("awareness").realm.get_var(&"houses", [], false):
		var house: Dictionary = (p as Dictionary).get("house", {})
		var c := H.colour(house)
		var d := absf(c.r - colour.r) + absf(c.g - colour.g) + absf(c.b - colour.b)
		if d < best_d and H.sigil(house):
			best_d = d
			best = H.sigil(house)
	return best


## A merchant's or a gentlewoman's gold: a belt of gold at the waist (people.json dress.gold).
static var _gold_mat: StandardMaterial3D
static func _gold_belt(skeleton: Skeleton3D) -> void:
	var K: Dictionary = Data.value("people", "dress.gold", {})
	if not bool(K.get("on", true)):
		return
	var f := _front_at(skeleton, "Hips", float(K.get("band", 0.06)), float(K.get("across", 0.3)))
	if f.is_empty():
		return
	var rest: Transform3D = f[0]
	if _gold_mat == null:
		_gold_mat = StandardMaterial3D.new()
		var g: Array = K.get("colour", [0.95, 0.74, 0.25])
		_gold_mat.albedo_color = Color(float(g[0]), float(g[1]), float(g[2]))
		_gold_mat.metallic = 0.8
		_gold_mat.roughness = 0.35
	var deep := maxf(float(f[1]) - rest.origin.z, 0.05)
	var r := deep * float(K.get("fit", 1.04))
	var belt := MeshInstance3D.new()
	belt.name = "Gold"
	var t := TorusMesh.new()
	t.inner_radius = r
	t.outer_radius = r + float(K.get("thick", 0.035))
	belt.mesh = t
	belt.material_override = _gold_mat
	# An ellipse round the waist: as wide as the body is across, as deep as it is to its front.
	_on_bone(skeleton, "Hips", belt, Transform3D(Basis.from_scale(Vector3(maxf(float(f[2]), 0.05) / deep, 1, 1)), Vector3(rest.origin.x, rest.origin.y + float(K.get("up", 0.08)), rest.origin.z)))


## Homespun colours for clothes that come undyed.
## Undyed linen, ochre, madder, woad, walnut, moss, slate and rust: what a town's dyer has.
static var _solid_of := {}  # a body's material -> the copy it is drawn with


## A body is lit by the sun, never by itself, and drawn solid: Mixamo's
## exports switch emission on with the colour map as its glow (trims that
## shone green), and bodies by way of Sketchfab mark every surface see-through
## (hair that sorted away to nothing). Hair keeps its strands, cut out by alpha.
static func _solid(mi: MeshInstance3D, sketchfab := false) -> void:
	for s in mi.mesh.get_surface_count():
		var m := mi.get_active_material(s) as BaseMaterial3D
		if m == null or (not m.emission_enabled and (not sketchfab or m.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED)):
			continue
		if not _solid_of.has(m):
			var c: BaseMaterial3D = m.duplicate()
			c.emission_enabled = false
			if sketchfab and c.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
				var strands := String(m.resource_name).to_lower()
				if strands.contains("hair") or strands.contains("beard") or strands.contains("moustache") or strands.contains("lash"):
					c.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
					c.alpha_scissor_threshold = 0.4
				else:
					c.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
			_solid_of[m] = c
		mi.set_surface_override_material(s, _solid_of[m])


## Where a node stands relative to an ancestor, from the transforms between them.
static func _local_xf(top: Node, n: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var p: Node = n
	while p != null and p != top:
		if p is Node3D:
			xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


## The scale that puts a Mixamo character's head where an outfit's is.
func _height(body: String, skeleton: Skeleton3D, sex: String) -> float:
	if not _heights.has(body):
		_heights[body] = _height_of(skeleton, sex)
	return _heights[body]


## The scale that stands a skeleton as tall as the outfit of its sex (_height's measure), on any thread.
static func _height_of(skeleton: Skeleton3D, sex: String) -> float:
	var ref: Node3D = (SceneCache.of("res://assets/people/%s_Peasant.gltf" % ("Male" if sex == "m" else "Female")) as PackedScene).instantiate()
	var want := _head_y(ref.get_node("Armature/GeneralSkeleton"))
	ref.free()
	return want / maxf(_head_y(skeleton), 0.001)


static func _head_y(skeleton: Skeleton3D) -> float:
	var head := skeleton.find_bone("Head")
	return (skeleton.transform * skeleton.get_bone_global_rest(head)).origin.y if head >= 0 else 1.0


func _finish(person: Node3D, skeleton: Skeleton3D, rng: RandomNumberGenerator, role: String, age: String, build: String, gender: String, k := 1.0) -> Node3D:
	# Anyone at the lens fades out, dithered, as the trees do (realistic.fade_near):
	# a street-level camera standing beside someone never shows a wall of cloth.
	# The materials are shared, so each is set once for everyone wearing it.
	for mi in person.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		if m.mesh == null:
			continue
		for i in m.mesh.get_surface_count():
			var mat := m.get_active_material(i) as BaseMaterial3D
			if mat and mat.distance_fade_mode != BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER:
				Realistic.fade_near(mat, NEAR_GONE, NEAR_SOLID)
	var mo: AnimationTree = null
	if not _insides:
		person.add_to_group("people")  # everyone who stands on the ground, for the ground check
		load("res://scripts/mover.gd").stands(person)  # in the town walkers' way where they stand (mover.gd)
		# Every move goes through the person's gait (gait.gd); his state machine (motion.gd) draws it.
		var stance := "Sword_Idle" if role in SWORDED else ("Bow_Idle" if role == "archer" else "Idle")
		mo = _picture(person, null, stance)
		mo.strides = strides_of(String(person.get_meta("body", "")), skeleton)  # this body's own stride (tools/child_stride_probe.gd)
	# Past arm's length of the camera a person is a speck: they fade out and stop
	# costing draws, so a crowd only costs what's near.
	for mi in skeleton.get_children():
		if mi is GeometryInstance3D:
			mi.visibility_range_end = SEEN_TO
			mi.visibility_range_end_margin = 3.0
			mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
			mi.lod_bias = DETAIL_BIAS  # every triangle kept (people.json detail_bias)
	_shape(skeleton, build, "" if person.has_meta("body") and body_info(String(person.get_meta("body"))).get("cast", false) else age)  # a cast child is drawn a child already
	var height: float = rng.randf_range(0.96, 1.04) * float((Data.value("people", "build.ages", {}) as Dictionary).get(age, 1.0))  # a child's height and the rest by age (people.json build.ages; tools/proportion_probe.gd)
	# people.json build (Mac 2026-11-12: "the NPCs look like they are on steroids"): a woman a little shorter than a
	# man, and a Meshy cast body slimmed across the shoulders and chest (its upper arms stood 26% of its height apart,
	# a man's about 20%): the skeleton narrowed in x and z, the person's own scale left even for everything that reads it.
	var B: Dictionary = Data.value("people", "build", {})
	if gender == "female":
		height *= float(B.get("female", 1.0))
	var cast_body := person.has_meta("body") and bool(body_info(String(person.get_meta("body"))).get("cast", false))
	var slim := float(B.get("slim_cast", 1.0)) if cast_body else float(B.get("slim_kit", 1.0))
	if slim != 1.0:
		skeleton.scale = Vector3(skeleton.scale.x * slim, skeleton.scale.y, skeleton.scale.z * slim)
	person.scale = Vector3.ONE * height * k * S * READ
	person.set_meta("age", age)
	if role in ["peasant", "townsfolk", "clergy", "noble"]:
		person.set_meta("idle", IDLES[randi() % IDLES.size()])
		person.set_meta("talk", TALKS[randi() % TALKS.size()])
	if role in SWORDED:
		# Each soldier has his own way of standing ready, so a company at ease
		# isn't one pose copied down the ranks.
		person.set_meta("guard", GUARDS[randi() % GUARDS.size()])
		if mo:
			mo.set_ready(String(person.get_meta("guard")))
	# Who this person is, not just how they look: the character layer reads this.
	var names: Array = MALE_NAMES if gender == "male" else FEMALE_NAMES
	person.set_meta("identity", {
		"name": "%s %s" % [names[rng.randi() % names.size()], BYNAMES[rng.randi() % BYNAMES.size()]],
		"gender": gender, "age": age,
		"years": {"child": rng.randi_range(6, 13), "young": rng.randi_range(15, 22), "adult": rng.randi_range(23, 50), "elder": rng.randi_range(55, 78)}[age],
		"build": build, "role": role,
	})
	if not _insides:
		preload("res://scripts/presence.gd").fit(person)  # a glance for whoever comes near (presence.gd)
		preload("res://scripts/on_screen.gd").attach(person)  # off screen it does nothing (on_screen.gd)
	return person


## His moves' player and their picture (motion.gd) on a person, drawing `g` (his own gait, when he is made whole again)
## or a new gait in `stance`; handed to anim_lod.gd to be moved by distance.
static func _picture(person: Node3D, g: Gait, stance: String) -> AnimationTree:
	var anim := AnimationPlayer.new()
	anim.name = "Anim"
	person.add_child(anim)
	anim.add_animation_library("", library())
	anim.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	var mo: AnimationTree = Motion.new()
	person.add_child(mo)
	mo.setup(anim, stance, g)
	person.set_meta(&"gait", mo.gait)  # how he moves, kept with him: his picture (Motion) only draws it
	preload("res://scripts/anim_lod.gd").add(mo)  # moved by distance, not every frame regardless
	return mo


## While a body's insides are made again for a townsman who is only his record (whole): no player, picture, glance or
## place among the people is given to the made copy; the townsman has his own.
static var _insides := false


## A townsman past the ring made only his record (anim_lod.gd, once the GPU crowd draws him; Mac 2026-12-04: "crowds
## on the GPU, nothing built on the main thread"): his skeleton, meshes, player, picture and glance freed; he keeps his
## node, his metas, his gait (gait.gd: how he moves goes on as data), where his skeleton stood in him (meta rig) and his
## cloth's dye (meta dye), for the crowd to draw him by. False when he can't be (held whole, no record, no skeleton).
static func hollow(person: Node3D) -> bool:
	var mo := motion(person)
	var g := gait(person)
	if mo == null or g == null or not person.has_meta("made") or person.has_meta("whole"):
		return false
	var sk := person.find_child("GeneralSkeleton", true, false) as Node3D
	if sk == null:
		return false
	var rig := _local_xf(person, sk)
	person.set_meta(&"rig", rig)
	for mi in sk.get_children():
		if mi is GeometryInstance3D and mi.has_meta(&"dye"):
			person.set_meta(&"dye", mi.get_meta(&"dye"))
			break
	g.rig_k = rig.basis.z.length()
	g.view = null
	g._held_for = ""  # what he holds is held again when he is whole (weapons.gd hold_for)
	person.remove_meta("tool")
	person.remove_meta("glance")
	if person.has_meta("weapon"):
		person.set_meta(&"shield", sk.get_node_or_null("Shield") != null)  # armed again as he was when he is whole

	for c in person.get_children():
		if c.has_meta("_made_in") and c.name != &"OnScreen" or c == mo or c.name in [&"Anim", &"GlanceAt"]:
			person.remove_child(c)
			c.free()
	return true


## A townsman who is only his record (hollow) made whole as he comes inside the ring: his body made again from his
## record (the same look, people_store.gd's dice), its insides put in him, and his picture drawing his own gait from
## where it stands. False when he can't be.
static func whole(person: Node3D) -> bool:
	var rec: Dictionary = person.get_meta("made", {})
	var g := gait(person)
	if rec.is_empty() or g == null or motion(person) != null:
		return false
	var dress := [_town_rank, _town_house, _town_mourning]  # the record's dress is its own: the town's is put back
	_insides = true
	var made: Node3D = (load("res://scripts/people.gd") as GDScript).new().made_again(rec)
	_insides = false
	dress_for(String(dress[0]), dress[1], bool(dress[2]))
	if made == null:
		return false
	var owned := made.find_children("*", "", true, true)  # what the body's file and its maker owned (the skeleton, its meshes)
	for n in owned:
		n.owner = null  # owned again by him once they are in him
	for c in made.get_children():
		made.remove_child(c)
		person.add_child(c)
	for n in owned:
		n.owner = person  # the moves find the skeleton by its unique name in its owner
	made.free()
	_picture(person, g, String(g.legs["stand"]))
	g.rig_k = 0.0
	person.remove_meta(&"rig")
	preload("res://scripts/presence.gd").fit(person)
	if person.has_meta("weapon"):
		preload("res://scripts/weapons.gd").arm(person, String(person.get_meta("weapon")), bool(person.get_meta(&"shield", false)))
	g.sync_held()
	return true


## Body shape by bone scale: the same models read as stout or thin, child or elder.
## The trunk is never widened (animation-pipeline.md, section 3): the moves
## were made on a slim body, and a stout man's swinging hand went through his
## own belly. Build shows in who they are (outfit, body), not in scaled bones.
func _shape(skeleton: Skeleton3D, _build: String, age: String) -> void:
	if age == "child":
		var head := skeleton.find_bone("Head")
		if head >= 0:
			skeleton.set_bone_pose_scale(head, Vector3.ONE * 1.1)


## Within this of the lens a person is gone, beyond the next fully there: about 0.7 m and 1.5 m.
static var NEAR_GONE: float = preload("res://scripts/data.gd").num("people", "near_fade.gone", 0.08)
static var NEAR_SOLID: float = preload("res://scripts/data.gd").num("people", "near_fade.solid", 0.18)
const Realistic := preload("res://scripts/realistic.gd")
static var _tinted := {}  # [material, colour, livery] -> the shared tinted copy


func _tint(mi: MeshInstance3D, colour: Color, livery := false) -> void:
	for s in mi.mesh.get_surface_count():
		var m: Material = mi.get_active_material(s)
		if m is StandardMaterial3D:
			# One copy per material and colour, shared by everyone wearing it: the
			# crowd still draws in batches, however many dyes it wears.
			var key := [m, colour, livery]
			if _tinted.has(key):
				mi.set_surface_override_material(s, _tinted[key])
				continue
			var copy: StandardMaterial3D = m.duplicate()
			copy.albedo_color = m.albedo_color * colour
			# A house's livery reads in its own colour: the cloth's weave kept,
			# its dyed colour taken out first (a grey house on green cloth
			# would otherwise still look green).
			if livery and copy.albedo_texture:
				copy.albedo_texture = _undyed(copy.albedo_texture)
				copy.albedo_color = colour * 1.15
			elif copy.albedo_texture and bool(Data.value("people", "cloth.true", true)):
				# Everyone else's cloth in its true dye too: the weave kept and lifted to a set brightness,
				# its own colour taken out first, then dyed. Multiplied onto the coloured cloth, a dye
				# came out dark and muddy (batch 8 look2).
				copy.albedo_texture = _undyed(copy.albedo_texture, Data.num("people", "cloth.weave", 0.78))
				copy.albedo_color = colour
			_tinted[key] = copy
			mi.set_surface_override_material(s, copy)


## [source texture's instance id, lift] -> its undyed copy, on the one cache (cache.gd): let go at once when its source
## is freed, else once no cloth wears it and none has asked in 120 s.
static var _undyed_of: RefCounted = preload("res://scripts/cache.gd").make("undyed cloth", 120.0, Callable(), Callable(),
	preload("res://scripts/cache.gd").gone_first_id)
## One cloth-dye material per (body material, mask), shared by everyone wearing that body; the dye itself is per man.
static var _masked := {}
const CLOTH_DYE := preload("res://scripts/cloth_dye.gdshader")


## A mask's texture, by its path, found and loaded once (null: none there): each body made asked the disk again
## (ResourceLoader.exists reads the .import file; Godot's profiler in play, 2026-11-19: 2-4 ms a frame while towns streamed).
static var _masks := {}
static func _mask(mask_path: String) -> Texture2D:
	if not _masks.has(mask_path):
		var mask: Texture2D = null
		if ResourceLoader.exists(mask_path):
			mask = SceneCache.of(mask_path) as Texture2D
		elif FileAccess.file_exists(mask_path):
			mask = ImageTexture.create_from_image(Image.load_from_file(mask_path))
		_masks[mask_path] = mask
	return _masks[mask_path]


## Dyes a body's cloth through a mask (white: the cloth that takes the dye), on the GPU (cloth_dye.gdshader).
## 2026-12-03, Mac: "everything that can go to the GPU goes there; nothing heavy on the main thread; the look must
## not drop". This cost 19 ms a frame in play: a StandardMaterial3D, a 4x4 Image and an ImageTexture per colour, so
## every dye was its own material and the crowd drew unbatched. Now the material is one per (body material, mask),
## and a man's dye is one per-instance value.
## people.json cloth.cast_dye (round 3: the crowd read grey-brown, 01-town's in bright cloth): "mix" lays the dye over
## the cloth at `strength`, keeping that much less of the painted weave, so a red reads red; "mul" (the switch back)
## multiplies it into the painted cloth, darkening it. `lift` brightens the whole figure, skin and all (Meshy's albedo
## is painted dark for its own light). A livery (a soldier's house colour) is laid on at livery_strength: round 4's
## guards, red at 0.72 over pale leather, read pink.
func _mask_dye(mi: MeshInstance3D, mask_path: String, colour: Color, livery := false) -> void:
	var mask := _mask(mask_path)
	if mask == null:
		return
	var D: Dictionary = Data.value("people", "cloth.cast_dye", {})
	var mix := String(D.get("mode", "mul")) == "mix"
	for s in mi.mesh.get_surface_count():
		var m := mi.get_active_material(s) as StandardMaterial3D
		if m == null:
			continue
		var key := [m, mask_path]
		if not _masked.has(key):
			_masked[key] = _cloth_dye(m, mask, mix, float(D.get("lift", 1.0)))
		mi.set_surface_override_material(s, _masked[key])
	# The dye's alpha is how much of it is laid on (mix); a "mul" dye goes on whole, as the old detail layer did.
	var dye: Color = Color(colour, float(D.get("livery_strength" if livery else "strength", 0.7))) if mix else colour
	mi.set_instance_shader_parameter("dye", dye)
	mi.set_meta("dye", dye)  # read back from here (vat_crowd.gd): asking the instance for it waits on the render thread


## The shared dye material for one body material and mask: the source StandardMaterial3D's maps and numbers copied
## into cloth_dye.gdshader's uniforms, so the body is lit as before. The near fade (Realistic.fade_near, which
## _finish sets on BaseMaterial3Ds only) is in the shader, at the same distances.
static func _cloth_dye(m: StandardMaterial3D, mask: Texture2D, mix: bool, lift: float) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = CLOTH_DYE
	var c := m.albedo_color
	sm.set_shader_parameter("albedo", Color(c.r * lift, c.g * lift, c.b * lift, c.a))
	sm.set_shader_parameter("texture_albedo", m.albedo_texture)
	sm.set_shader_parameter("texture_mask", mask)
	sm.set_shader_parameter("dye_mul", not mix)
	if m.normal_enabled and m.normal_texture:
		sm.set_shader_parameter("texture_normal", m.normal_texture)
		sm.set_shader_parameter("normal_scale", m.normal_scale)
	else:
		sm.set_shader_parameter("normal_scale", 0.0)
	var channel := [Vector4(1, 0, 0, 0), Vector4(0, 1, 0, 0), Vector4(0, 0, 1, 0), Vector4(0, 0, 0, 1), Vector4(0.333333, 0.333333, 0.333333, 0)]
	if m.roughness_texture:
		sm.set_shader_parameter("texture_roughness", m.roughness_texture)
	sm.set_shader_parameter("roughness_channel", channel[m.roughness_texture_channel])
	sm.set_shader_parameter("roughness", m.roughness)
	if m.metallic_texture:
		sm.set_shader_parameter("texture_metallic", m.metallic_texture)
	sm.set_shader_parameter("metallic_channel", channel[m.metallic_texture_channel])
	sm.set_shader_parameter("metallic", m.metallic)
	sm.set_shader_parameter("specular", m.metallic_specular)
	sm.set_shader_parameter("uv1_scale", m.uv1_scale)
	sm.set_shader_parameter("uv1_offset", m.uv1_offset)
	if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		sm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
	sm.set_shader_parameter("fade_gone", NEAR_GONE)
	sm.set_shader_parameter("fade_solid", NEAR_SOLID)
	return sm


## A cloth texture with its colour taken out, kept for every soldier that wears it.
## `lift` (0 to keep it as it is): the weave's mean brightness raised or lowered to this, so a dark
## cloth takes a dye as brightly as a pale one.
static func _undyed(tex: Texture2D, lift := 0.0) -> Texture2D:
	var key := [tex.get_instance_id(), lift]
	var had: Variant = _undyed_of.get_or(key)
	if had is Texture2D:
		return had
	var img := tex.get_image()
	if img == null:
		return tex
	img = img.duplicate()
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_L8)
	img.convert(Image.FORMAT_RGBA8)
	if lift > 0.0:
		# The mean read off a small copy; the lift itself by the engine (Image.adjust_bcs), not per pixel here.
		var small: Image = img.duplicate()
		small.resize(64, 64, Image.INTERPOLATE_BILINEAR)
		var data: PackedByteArray = small.get_data()
		var sum := 0
		for i in range(0, data.size(), 4):
			sum += data[i]
		var mean := float(sum) / maxf(data.size() / 4.0, 1.0) / 255.0
		img.adjust_bcs(clampf(lift / maxf(mean, 0.05), 0.5, 3.0), 1.0, 1.0)
	img.generate_mipmaps()
	var made := ImageTexture.create_from_image(img)
	_undyed_of.put(key, made)
	return made


## Hair and beards are skinned to the head bone; re-home their meshes on our skeleton.
func _attach(skeleton: Skeleton3D, style: String, colour: Color, path := "", skin_tone := Color.WHITE) -> void:
	var src: Node = _scene(path if path != "" else "res://assets/people/hair/%s.gltf" % style).instantiate()
	var stack := [src]
	while stack.size() > 0:
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			var mi := MeshInstance3D.new()
			mi.mesh = n.mesh
			mi.skin = n.skin
			skeleton.add_child(mi)
			mi.skeleton = NodePath("..")
			for s in mi.mesh.get_surface_count():
				var m: Material = n.get_active_material(s)
				if path != "" and String(n.name).to_lower().begins_with("superhero") and m is StandardMaterial3D:
					# Only the head and neck of the base body show; the outfit is the body.
					var head := ShaderMaterial.new()
					head.shader = HEAD_ONLY
					head.set_shader_parameter("albedo_tex", m.albedo_texture)
					head.set_shader_parameter("tint", skin_tone)
					head.set_shader_parameter("head_bone", _bind(mi.skin, "Head"))
					head.set_shader_parameter("neck_bone", _bind(mi.skin, "Neck"))
					mi.set_surface_override_material(s, head)
				elif m is StandardMaterial3D:
					var copy: StandardMaterial3D = m.duplicate()
					if path == "" or String(n.name).to_lower().begins_with("eyebrow"):
						copy.albedo_color = colour
					mi.set_surface_override_material(s, copy)
		stack.append_array(n.get_children())
	src.free()


func _bind(skin: Skin, bone: String) -> int:
	for i in skin.get_bind_count():
		if String(skin.get_bind_name(i)) == bone:
			return i
	return -1


## A person's state machine's picture (motion.gd), or null for a body without one (past the ring: People.gait).
static func motion(person: Node) -> AnimationTree:
	return person.get_node_or_null("Motion") as AnimationTree if person else null


## How a person moves (gait.gd: the one decider, near or far), or null for a body without one.
static func gait(person: Node) -> Gait:
	return person.get_meta(&"gait") as Gait if person and person.has_meta(&"gait") else null


## A person the game needs whole wherever he stands (a man the player speaks with, follows or picks): never drawn by
## the far crowd (vat_crowd.gd, 2026-12-03), his own skeleton and moves at any distance. Off again when that is over.
static func keep_whole(person: Node, on := true) -> void:
	if person == null:
		return
	if on:
		person.set_meta("whole", true)
		if motion(person) == null and gait(person) != null:
			whole(person as Node3D)  # only his record past the ring: his body now, not on the tier's next look
	else:
		person.remove_meta("whole")


## The move a person is making now.
static func clip(person: Node) -> String:
	var mo := gait(person)
	if mo:
		return mo.current()
	var ap: AnimationPlayer = person.get_node_or_null("Anim") if person else null
	return String(ap.current_animation) if ap else ""


## Plays a move once and holds its last frame (a guard raised, a fall). Returns
## the move's length at normal pace.
static func once(person: Node3D, anim_name: String, speed := 1.0, hold := true) -> float:
	var mo := gait(person)
	if mo == null:
		return 0.5
	if mo.dead():
		print("CHECK dead man asked to play %s" % anim_name)
		return 0.0
	# The clip's own length, as the player gave it: callers time by length / speed.
	var rate := speed * float(person.get_meta("tempo", 1.0))
	var took: float = mo.play(anim_name, rate, hold, 0.0) * rate
	_tell_crowd(person, anim_name, rate, true)
	return took


## The far crowd's ear (vat_crowd.gd sets it, 2026-12-03): told the move asked of a person, so a man drawn on the GPU
## has his state machine looked at only when his move changes, never every frame. (person, move, rate, always)
static var crowd_hook := Callable()


static func _tell_crowd(person: Node3D, anim_name: String, rate: float, always := false) -> void:
	if crowd_hook.is_valid():
		crowd_hook.call(person, anim_name, rate, always)


## Whoever wants to know when a clip starts (soundscape.gd: footsteps, hammer
## and axe falls timed to the move): one hook for every clip anyone plays.
static var _listeners: Array[Callable] = []

static func listen(on_clip: Callable) -> void:
	_listeners.append(on_clip)


## Every listener let go at quit (jobs.gd _exit_tree): a lambda left here until GDScript's teardown outlived its
## script (mind_probe's quit abort).
static func release_listeners() -> void:
	_listeners.clear()


## Tells the listeners: who, which clip, its period in seconds as played, and
## whether it loops (a walk, a drill repeated) or plays once.
static func _started(person: Node3D, anim_name: String, rate: float, looping: bool) -> void:
	if _listeners.is_empty():
		return
	# A loop asked for again (a walker's gait is asked every frame) is still the
	# same loop: told once, when it starts. A one-off is told every time.
	if looping and person.get_meta("heard", "") == anim_name:
		return
	person.set_meta("heard", anim_name if looping else "")
	var ap: AnimationPlayer = person.get_node_or_null("Anim")
	var period := ap.get_animation(anim_name).length / maxf(rate, 0.01) if ap and ap.has_animation(anim_name) else 0.0
	for c in _listeners:
		if c.is_valid():
			c.call(person, anim_name, period, looping)


## A one-off move practised over and over (a drill): loops instead of returning to rest.
static func repeat(person: Node3D, anim_name: String, speed := 1.0) -> void:
	var mo := gait(person)
	if mo and not mo.dead():
		if not person.has_meta("tempo"):
			person.set_meta("tempo", randf_range(0.85, 1.15))
		mo.play(anim_name, speed * float(person.get_meta("tempo")), false, -1.0, true)
		mo.sync_held()
		_tell_crowd(person, anim_name, speed * float(person.get_meta("tempo")))
		_started(person, anim_name, speed * float(person.get_meta("tempo")), true)


## A person dies: the machine goes to Dead, which nothing leaves.
static func die(person: Node3D, anim_name: String, speed := 1.0) -> void:
	var mo := gait(person)
	if mo:
		mo.die(anim_name, speed)
		_tell_crowd(person, anim_name, speed, true)


## A set of moves of its own (a rider's seat), played as "<name>/<move>".
static func add_moves(person: Node3D, lib_name: String, lib: AnimationLibrary) -> void:
	var ap: AnimationPlayer = person.get_node_or_null("Anim")
	if ap and not ap.has_animation_library(lib_name):
		ap.add_animation_library(lib_name, lib)
	var mo := gait(person)
	if mo:
		mo.add_moves(lib_name, lib)


## For a close-up stage that drives the player itself (a portrait, the hero
## view): the state machine steps aside.
static func release(person: Node3D) -> void:
	if motion(person) == null and gait(person) != null:
		whole(person)  # only his record past the ring: the stage needs his body
	var mo := motion(person)
	if mo:
		preload("res://scripts/anim_lod.gd").posed(mo)  # the stage poses him from here: his skeleton shown
		mo.active = false
		mo.queue_free()
		mo.name = "MotionReleased"
	person.remove_meta(&"gait")  # nothing decides his moves now: the stage does
	var ap: AnimationPlayer = person.get_node_or_null("Anim")
	if ap:
		ap.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_IDLE


static func play(person: Node3D, anim_name: String, speed := 1.0, phase := -1.0) -> void:
	# The dead stay down: their machine is in Dead, which nothing leaves. Asking
	# is flagged in the log (CHECK lines), so a film run shows the caller.
	var mo := gait(person)
	if mo and mo.dead():
		print("CHECK dead man asked to play %s" % anim_name)
		return
	if person.get_meta("age", "") == "elder":
		speed *= 0.75
	if person.has_meta("work_pace"):
		speed *= float((person.get_meta("work_pace") as Dictionary).get(anim_name, 1.0))  # a smith hammering faster for the war (town_life _moods)
	if mo and mo.errand_load != "" and anim_name in IDLES:
		anim_name = mo.errand_load  # v3: someone carrying a load stands holding it (held up mid-errand), arms and all
	elif anim_name == "Idle":
		anim_name = String(person.get_meta("idle", "Idle"))
	elif anim_name == "Sword_Idle":
		anim_name = String(person.get_meta("guard", "Sword_Idle"))
	elif anim_name == "Idle_Talking":
		anim_name = String(person.get_meta("talk", "Idle_Talking"))
	if mo == null or not mo.has_animation(anim_name):
		return
	# Each at their own tempo, a little quicker or slower than the next.
	if not person.has_meta("tempo"):
		person.set_meta("tempo", randf_range(0.85, 1.15))
	mo.play(anim_name, speed * float(person.get_meta("tempo")), false, phase)
	mo.sync_held()  # the move's tool in hand from its first frame
	_tell_crowd(person, anim_name, speed * float(person.get_meta("tempo")))
	_started(person, anim_name, speed * float(person.get_meta("tempo")), not preload("res://scripts/motion.gd").is_once(anim_name))
