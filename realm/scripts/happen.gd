extends RefCounted
## The realm's one event stream (docs/review/duplication/REPORT.md M2): "something happened here; tell everyone who
## should know", one call. Every realm-side happening (a man struck, a house catching, a battle's steel, a rout, a
## sack, a riot seen in the street) is posted here and nowhere else:
##
##   Happen.post(kind, at, house, power, source)   the bodies' stimulus (awareness.gd's bus: minds within reach
##                                                 perceive it) and, for a danger kind, Danger.raise so bodies near
##                                                 it react (danger.gd, loaded at runtime: absent, it is skipped)
##   Happen.seen(kind, at, witness)                the same, plus the bridge's minds witness (bridge.gd
##                                                 minds_witness: the townsfolk who saw it remember it)
##
## The kinds are the shared vocabulary realm/data/happenings.json (one table for bridge and realm: reach_m, spreads,
## moves {fear, anger, grief, joy, ...}, remember; its aliases map old names onto kinds, and a kind marked ignore is
## not posted). A kind it lacks is still posted (never dropped) and warned once in probe runs;
## tools/mechanics/scenarios.gd fails when realm code posts a kind the vocabulary lacks. A kind is a danger when its
## row says danger (true or false), else when it moves fear by DANGER_FEAR or more.
## Timestamps are the world's clock (world_clock.gd: stops while paused, runs at the game's speed), never the wall's.

const Data := preload("res://scripts/data.gd")
const WorldClock := preload("res://scripts/world_clock.gd")

const FILE := "happenings"  # realm/data/happenings.json
const UNIT_M := 8.0  # metres in a game unit (terrain.gd: "a game unit is about 8 m"); happenings.json unit_m overrides
const DANGER_FEAR := 0.45  # a kind that moves fear this much or more makes bodies near it run (Danger.raise)
const DANGER_PATH := "res://scripts/danger.gd"

## The last happening posted and how many have gone to Danger (read by tools/mechanics/scenarios.gd; a count and a
## name, not a log: nothing grows).
static var last_kind := ""
static var last_at := Vector3.INF
static var last_ms := -1  # WorldClock.msec() when it was posted
static var to_danger := 0
static var _warned := PackedStringArray()  # kinds not in the vocabulary, warned once (probe runs)


## Every kind of the vocabulary: kind -> {reach_m, spreads, moves, remember}.
static func kinds() -> Dictionary:
	var k: Variant = Data.value(FILE, "kinds", {})
	return k if k is Dictionary else {}


static func has(kind: String) -> bool:
	return kinds().has(kind)


## A kind's row ({} when the vocabulary lacks it).
static func row(kind: String) -> Dictionary:
	var r: Variant = kinds().get(kind)
	return r if r is Dictionary else {}


## The vocabulary's name for a kind: an old stream's name mapped by its aliases, else the kind itself.
static func canon(kind: String) -> String:
	var a: Variant = Data.value(FILE, "aliases", {})
	return String((a as Dictionary).get(kind, kind)) if a is Dictionary else kind


## How far a kind is seen, in game units (its reach_m over unit_m); a kind the vocabulary lacks: its default row's.
static func reach(kind: String) -> float:
	var r := row(kind)
	if not r.has("reach_m"):
		var d: Variant = Data.value(FILE, "default", {})
		r = d if d is Dictionary else {}
	return float(r.get("reach_m", 3.0 * UNIT_M)) / maxf(float(Data.value(FILE, "unit_m", UNIT_M)), 0.001)


## How much a kind stirs one feeling (fear, anger, grief, joy), 0..1.
static func moves(kind: String, feeling: String) -> float:
	var m: Variant = row(kind).get("moves")
	return float((m as Dictionary).get(feeling, 0.0)) if m is Dictionary else 0.0


## Whether bodies near a kind run from it (its row's danger, else fear >= DANGER_FEAR).
static func is_danger(kind: String) -> bool:
	var r := row(kind)
	if r.has("danger"):
		return bool(r["danger"])
	return moves(kind, "fear") >= DANGER_FEAR


## A happening at `at` (world): every mind within its reach perceives it (awareness.gd emit); a danger kind goes on to
## Danger.raise(kind, at, reach, power, source). house: whose doing, if anyone's; power 0..1 (below 0: the kind's own);
## source: who posted it: Danger renews one threat per kind and source, so a poster that repeats itself (a battle's
## alarm) names itself; none: the kind at the spot (kind@x,z, half-unit cells), so the same thing told twice is one.
static func post(kind: String, at: Vector3, house := "", power := -1.0, source := "") -> void:
	kind = canon(kind)
	if bool(row(kind).get("ignore", false)):
		return
	if not has(kind) and not _warned.has(kind):
		_warned.append(kind)
		if OS.get_cmdline_user_args().has("--probe"):
			push_warning("happen: kind '%s' is not in data/happenings.json" % kind)
	last_kind = kind
	last_at = at
	last_ms = WorldClock.msec()
	if Engine.has_meta("awareness"):
		var aw: Object = Engine.get_meta("awareness")
		if is_instance_valid(aw):
			aw.call("emit", kind, at, house, power)
	if is_danger(kind):
		if source == "":
			source = "%s@%d,%d" % [kind, roundi(at.x * 2.0), roundi(at.z * 2.0)]
		_raise(kind, at, reach(kind), power if power >= 0.0 else 1.0, source)


## A happening townsfolk saw: posted (post) and told to the bridge's minds (bridge.gd minds_witness) in one call.
## witness: {city, text, who, at (the hour)}; its kind is this kind.
static func seen(kind: String, at: Vector3, witness: Dictionary, house := "") -> void:
	kind = canon(kind)
	post(kind, at, house)
	var aw: Object = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	var bridge: Variant = aw.get("bridge") if aw != null and is_instance_valid(aw) else null
	if bridge is Object and is_instance_valid(bridge) and (bridge as Object).has_method("minds_witness"):
		var body := witness.duplicate()
		body["kind"] = kind
		(bridge as Object).call("minds_witness", body)


## Danger.raise, if the realm has a Danger (an autoload named Danger, else danger.gd's static raise); nothing if not.
## Loaded at runtime so this file parses whether danger.gd exists or not.
static func _raise(kind: String, at: Vector3, reach_: float, power: float, source: String) -> void:
	var d: Object = danger()
	if d == null or not d.has_method("raise"):
		return
	d.call("raise", kind, at, reach_, power, source)
	to_danger += 1


## The realm's Danger (autoload node, else the danger.gd script for its static functions), or null.
static func danger() -> Object:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null:
		var n := tree.root.get_node_or_null(^"Danger")
		if n != null:
			return n
	if ResourceLoader.exists(DANGER_PATH):
		return load("res://scripts/danger.gd")
	return null
