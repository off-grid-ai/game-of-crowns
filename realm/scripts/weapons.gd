extends RefCounted
## Arms in the hand: the realistic weapons (Sketchfab scans, CC-BY) held on a
## Mixamo character's bones with BoneAttachment3D, so they follow every move.
## Each model is measured as it loads and scaled to its real length, and turned
## so its grip sits in the fist: blade out past the thumb, edge along the
## knuckles. Anyone built on Godot's humanoid skeleton can be armed:
##   Weapons.arm(person, "axe")            # one-handed, right hand
##   Weapons.arm(person, "sword", true)    # sword and shield
##   Weapons.disarm(person)
## Kinds: sword, greatsword, axe, spear, dagger, bow (left hand), plus shield
## and quiver (worn). Sizes are metres, in the character's own space.

const DIR := "res://assets/props/weapons/"

# file: the model's folder. length: real length (m). tip: the model's own axis
# from butt to point. edge: the axis the edge or guard lies along. grip: where
# the fist closes, as a fraction of the length from the butt. keep: mesh names
# to show when the file holds more than the one item. core: mesh whose middle
# is the shaft's line (when the head sits off to one side).
const KINDS := {
	"sword": {"file": "sword", "length": 0.98, "tip": Vector3(0, 0, 1), "edge": Vector3(1, 0, 0), "grip": 0.09},
	"greatsword": {"file": "greatsword", "length": 1.6, "tip": Vector3(1, 0, 0), "edge": Vector3(0, 0, 1), "grip": 0.13},
	"axe": {"file": "axe", "length": 0.8, "tip": Vector3(0.971, 0.238, 0), "edge": Vector3(0.238, -0.971, 0), "grip": 0.14, "core": "Wood"},
	"spear": {"file": "spear", "length": 2.2, "tip": Vector3(0, 0.636, 0.772), "edge": Vector3(1, 0, 0), "grip": 0.42, "core": "Cylinder2"},
	"dagger": {"file": "dagger", "length": 0.34, "tip": Vector3(0.69, 0.07, -0.72), "edge": Vector3(0.72, 0, 0.69), "grip": 0.2, "keep": ["blade_Low", "handle_Low"]},
	"bow": {"file": "bows", "length": 1.8, "tip": Vector3(0, 1, 0), "edge": Vector3(1, 0, 0), "grip": 0.5, "keep": ["Object_41"]},
	"shield": {"file": "shield", "length": 0.78, "tip": Vector3(0, 1, 0), "edge": Vector3(0, 0, 1), "grip": 0.5},
	"quiver": {"file": "quiver", "length": 0.66, "tip": Vector3(0.270263, 0.946188, -0.178006), "edge": Vector3(0, 0, 1), "grip": 0.5, "keep": ["Object_4"]},
}
# What fills each hand for a kind, and whether a shield can go with it.
const TWO_HANDED := ["greatsword", "spear", "bow"]

## Tools in the hand, held the same way as arms (the one hand-held module,
## animation-pipeline.md section 4). path: the model; the rest as KINDS. Up
## is +Y in these glTFs: a handle's butt below its head, a pail's handle at its top.
const TOOLS := {
	"bowl": {"path": "res://assets/props/tools/wooden_bowl_01/wooden_bowl_01_1k.gltf", "length": 0.14, "tip": Vector3(1, 0, 0), "edge": Vector3(0, 1, 0), "grip": 0.5},  # a mazer, the commoner's cup
	"hammer": {"path": "res://assets/props/tools/wooden_hammer_01/wooden_hammer_01_1k.gltf", "length": 0.3, "tip": Vector3(0, 1, 0), "edge": Vector3(1, 0, 0), "grip": 0.15},
	"broom": {"path": "res://assets/props/tools/wooden_broom/wooden_broom_1k.gltf", "length": 1.4, "tip": Vector3(0, -1, 0), "edge": Vector3(1, 0, 0), "grip": 0.3},
	"pail": {"path": "res://assets/realistic/ph/wooden_bucket_01/wooden_bucket_01_1k.gltf", "length": 0.32, "tip": Vector3(0, -1, 0), "edge": Vector3(1, 0, 0), "grip": 0.02},
	"basket": {"path": "res://assets/realistic/ph/wicker_basket_01/wicker_basket_01_1k.gltf", "length": 0.34, "tip": Vector3(0, -1, 0), "edge": Vector3(1, 0, 0), "grip": 0.02},
	"mattock": {"path": "res://assets/props/Pickaxe_Bronze.gltf", "length": 0.85, "tip": Vector3(0, 1, 0), "edge": Vector3(1, 0, 0), "grip": 0.25},
	"torch": {"path": "res://assets/props/Torch_Metal.gltf", "length": 0.5, "tip": Vector3(0, 1, 0), "edge": Vector3(1, 0, 0), "grip": 0.3},
	"axe": KINDS["axe"],
	# Asked for, not yet on disk: a move that needs one is never picked until it lands (can_play).
	"lute": {"path": "res://assets/props/tools/lute/lute.gltf", "length": 0.8, "tip": Vector3(0, 1, 0), "edge": Vector3(1, 0, 0), "grip": 0.7},
	# The market pack's handcart (Sketchfab, CC-BY; its own small glTF, tools/gltf_subset.py: the pack is 127 textures), pushed as a barrow: it lies tilted in the pack,
	# handles to wheel along `tip`, axle along `edge`; held running forward from the fingers ("ahead").
	"barrow": {"path": "res://assets/realistic/medieval_market_asset_pack/handcart.gltf", "keep": ["Handcart_Handcart_Wood_0", "Handcart_Handcart_Metal_0"],
		"length": 1.5, "tip": Vector3(0.48, 0.24, 0.84), "edge": Vector3(0.87, 0, -0.49), "grip": 0.03, "hold": "ahead"},
}
## One row per move that needs something in hand: the tool, and the hand.
## The tool is in the hand exactly while the move plays (motion.gd asks).
## Moves with no row here hold nothing. A row whose tool has no model yet
## (the lute, the barrow) keeps its move off: no prop, no activity (can_play).
## Still without a row: a stone to throw, a rod (Throw_Object, Fishing_*);
## and no move yet for the broom (a sweep).
const CLIP_TOOLS := {
	"Drinking": ["bowl", "Right"], "Sitting_Drinking": ["bowl", "Right"],
	"Hammer_Swing": ["hammer", "Right"],
	"Watering": ["pail", "Right"],
	"Carrying": ["basket", "Left"], "Box_Walk": ["basket", "Left"], "Pick_Fruit": ["basket", "Left"],
	"Digging": ["mattock", "Right"], "Dig_And_Plant": ["mattock", "Right"],
	"Idle_Torch_Loop": ["torch", "Right"],
	"Lute_Playing": ["lute", "Left"],
	"Wheelbarrow": ["barrow", "Right"],
}
static var _on_disk := {}  # tool -> whether its model is there
## What a calling carries in its arms, where it isn't the move's own prop (people.json loads, {calling: {move:
## tool}}; the calling is the person's folk.role, villagers.gd): one Carrying move, but the water carrier's load is
## a pail of water and the porter's a basket (tools/carry_probe.gd).
static var LOADS: Dictionary = preload("res://scripts/data.gd").value("people", "loads", {})


## The file of a weapon's or a tool's model ("" when there is no such kind).
static func path_of(kind: String) -> String:
	var k: Dictionary = _spec(kind)
	if k.is_empty():
		return ""
	return String(k.get("path", DIR + String(k.get("file", "")) + "/scene.gltf"))


## The files `kinds` (KINDS and TOOLS names) are made from, as arm puts them in hand: a sword's or a spear's shield
## with it when `shield`, a bow's quiver (P12: a ticket names what its maker uses). One not on disk yet (the lute) is
## never held (can_play), so never asked.
static func uses(kinds: Array, shield := false) -> PackedStringArray:
	var out := PackedStringArray()
	for k in kinds:
		var more: Array = [String(k)]
		if String(k) == "bow":
			more.append("quiver")
		elif shield and not String(k) in TWO_HANDED:
			more.append("shield")
		for m in more:
			var p := path_of(String(m))
			if p != "" and not out.has(p) and ResourceLoader.exists(p):
				out.append(p)
	return out


## The tools the moves `clips` put in hand (CLIP_TOOLS, and any calling's load for them: LOADS), as hold_for does.
static func for_clips(clips: Array) -> PackedStringArray:
	var kinds: Array = []
	for c in clips:
		var row: Array = CLIP_TOOLS.get(String(c), [])
		if not row.is_empty():
			kinds.append(row[0])
			for calling in LOADS:
				var load: Variant = (LOADS[calling] as Dictionary).get(String(c), "") if LOADS[calling] is Dictionary else ""
				if load is String and TOOLS.has(load):
					kinds.append(load)
	return uses(kinds)


## Every tool any move puts in hand: a maker whose people have minds (npc_mind.gd picks their moves as they live)
## names them all, its fallback where the moves are not known ahead.
static func tools() -> PackedStringArray:
	return for_clips(CLIP_TOOLS.keys())


## Whether a move can be played as it should be: it needs nothing in hand, or
## what it needs is there. A move that can't is never picked (the minds'
## activities, the villagers' chores), and comes back once its model lands.
static func can_play(clip: String) -> bool:
	var row: Array = CLIP_TOOLS.get(clip, [])
	if row.is_empty():
		return true
	var tool: String = row[0]
	if not _on_disk.has(tool):
		var spec: Dictionary = TOOLS.get(tool, {})
		_on_disk[tool] = ResourceLoader.exists(String(spec.get("path", DIR + String(spec.get("file", "")) + "/scene.gltf")))
	return _on_disk[tool]

## kind -> [PackedScene, Transform3D fitting it to its grip, its tip], on the one cache (cache.gd): let go once nothing
## but this entry and SceneCache holds the scene and none has asked in 120 s (a miss instantiates it once to measure).
static var _cache: RefCounted = preload("res://scripts/cache.gd").make("weapon fits", 120.0, _fit_parts)


## What a weapon fit holds that the cache waits on: its scene, once (cache.gd held: a named function, never a lambda).
static func _fit_parts(e: Array) -> Array:
	return [[e[0], 1]]


## Puts `kind` in a person's hand (a bow in the left), and a shield on the left
## forearm when asked and the weapon leaves that hand free. Replaces whatever
## they held before. Returns the weapon node.
static func arm(person: Node3D, kind: String, shield := false) -> Node3D:
	disarm(person)
	var skel := _skeleton(person)
	if skel == null or not KINDS.has(kind):
		return null
	var left := kind == "bow"
	var held := _hold(skel, kind, ("Left" if left else "Right") + "Hand", _hand_frame(left))
	if shield and not kind in TWO_HANDED:
		# Strapped along the outside of the forearm, point down, face out.
		_hold(skel, "shield", "LeftLowerArm", Transform3D(_frame(Vector3(0, 0, 1), Vector3(-1, 0, 0)), Vector3(-0.07, 0.14, 0)), "Shield")
	if kind == "bow":
		_hold(skel, "quiver", "UpperChest", Transform3D(_frame(Vector3(0.3, 1, -0.1), Vector3(0, 0, -1)), Vector3(0.06, 0.02, -0.16)), "Quiver")
	person.set_meta("weapon", kind)
	return held


## Empty hands: takes away whatever `arm` put on them.
static func disarm(person: Node3D) -> void:
	var skel := _skeleton(person)
	if skel == null:
		return
	for c in skel.get_children():
		if c is BoneAttachment3D and c.has_meta("weapon") and c.get_meta("weapon") != "Tool":  # a tool is the move's, not the arms' (hold_for)
			skel.remove_child(c)
			c.queue_free()
	person.remove_meta("weapon")


## The tool a move needs, in hand while it plays and gone after (CLIP_TOOLS);
## a soldier's weapon hand keeps its weapon, and the tool goes in the other.
static func hold_for(person: Node3D, clip: String) -> void:
	var skel := _skeleton(person)
	if skel == null:
		return
	var row: Array = CLIP_TOOLS.get(clip, [])
	var load := String((LOADS.get(String((person.get_meta("folk", {}) as Dictionary).get("role", "")), {}) as Dictionary).get(clip, ""))
	if load != "" and TOOLS.has(load) and not row.is_empty():
		row = [load, row[1]]
	if String(person.get_meta("tool", "")) == (String(row[0]) if not row.is_empty() else ""):
		return
	for c in skel.get_children():
		if c is BoneAttachment3D and c.get_meta("weapon", "") == "Tool":
			skel.remove_child(c)
			c.queue_free()
	person.remove_meta("tool")
	if row.is_empty() or not can_play(clip):
		return
	var left: bool = row[1] == "Left"
	if held(person) != "" and not left:
		left = true  # the sword stays in the right hand
	var socket := _hand_frame(left)
	if String(TOOLS[row[0]].get("hold", "")) == "ahead":
		# Out along the fingers, not across the palm: a barrow's handles run forward from the hands.
		socket = Transform3D(_frame(Vector3(0, 1, 0), Vector3(-1 if left else 1, 0, 0)), Vector3(0, 0.075, 0.03))
	_hold(skel, row[0], ("Left" if left else "Right") + "Hand", socket, "Tool")
	person.set_meta("tool", String(row[0]))


## What a person holds ("" for nothing).
static func held(person: Node3D) -> String:
	return String(person.get_meta("weapon", ""))


## The world position of a held weapon's point, for where a blow lands.
static func tip(person: Node3D) -> Vector3:
	var skel := _skeleton(person)
	if skel:
		for c in skel.get_children():
			if c is BoneAttachment3D and c.get_meta("weapon", "") == "Weapon" and c.get_child_count() > 0:
				var w: Node3D = c.get_child(0)
				return w.global_transform * (w.get_meta("tip_at", Vector3.ZERO) as Vector3)
	return person.global_position


## The person's humanoid skeleton: where the outfits keep it, or wherever a
## body nests it (the noble lady's sits deeper; she held nothing before).
static func _skeleton(person: Node3D) -> Skeleton3D:
	var sk := person.get_node_or_null("Armature/GeneralSkeleton") as Skeleton3D
	return sk if sk else person.find_child("GeneralSkeleton", true, false) as Skeleton3D


## The fist in a hand bone's space: the grip runs across the palm toward the
## index finger (+X in the right hand, -X in the left), the knuckles lie along
## the fingers (+Y), and the palm faces +Z. The handle sits in the curl.
static func _hand_frame(left: bool) -> Transform3D:
	var across := Vector3(-1, 0, 0) if left else Vector3(1, 0, 0)
	return Transform3D(_frame(across, Vector3(0, 1, 0)), Vector3(0, 0.075, 0.03))


## A basis taking a model's (tip, edge) onto (to_tip, to_edge).
static func _frame(to_tip: Vector3, to_edge: Vector3) -> Basis:
	var t := to_tip.normalized()
	var e := (to_edge - t * to_edge.dot(t)).normalized()
	return Basis(t, e, t.cross(e))


static var HELD: float = preload("res://scripts/data.gd").num("people", "held", 1.0)
static var HELD_SEEN_TO: float = preload("res://scripts/data.gd").num("people", "held_seen_to", 9.0)  # world units
static func _hold(skel: Skeleton3D, kind: String, bone: String, socket: Transform3D, role := "Weapon") -> Node3D:
	if skel.find_bone(bone) < 0:
		return null
	var fit := _fitted(kind)
	var model: Node3D = (fit[0] as PackedScene).instantiate()
	_keep(model, _spec(kind).get("keep", []))
	# Drawn larger in the hand than life, as the people are (people.json held, over readable): a sword or a
	# hammer reads at the town view (quality-deep-dive.md #9); grown from the grip, so it stays in the fist.
	model.transform = socket * Transform3D(Basis().scaled(Vector3.ONE * HELD), Vector3.ZERO) * (fit[1] as Transform3D)
	model.set_meta("tip_at", fit[2])
	# What a person holds is drawn only as near as a hand's tool reads (people.json held_seen_to), and casts no shadow:
	# under its bone it missed the person's own draw range (people.gd SEEN_TO), so a 14,000-triangle bowl drew town-wide.
	# A weapon as far as its bearer is drawn (a war reads by its blades); a tool nearer.
	var reach: float = HELD_SEEN_TO if TOOLS.has(kind) else preload("res://scripts/people.gd").SEEN_TO
	var drawn: Array = model.find_children("*", "GeometryInstance3D", true, false)
	if model is GeometryInstance3D:
		drawn.append(model)
	for g in drawn:
		(g as GeometryInstance3D).visibility_range_end = reach
		(g as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var at := BoneAttachment3D.new()
	at.name = role
	at.bone_name = bone
	at.set_meta("weapon", role)
	skel.add_child(at)
	at.add_child(model)
	return model


## The model loaded once per kind, with the transform that scales it to its
## real length and puts its grip at the origin, tip along +X, edge along +Y.
## A weapon's or a tool's row.
static func _spec(kind: String) -> Dictionary:
	return KINDS[kind] if KINDS.has(kind) else TOOLS.get(kind, {})


static func _fitted(kind: String) -> Array:
	var had: Variant = _cache.get_or(kind)
	if had is Array:
		return had
	var k: Dictionary = _spec(kind)
	var scene: PackedScene = preload("res://scripts/scene_cache.gd").of(String(k.get("path", DIR + String(k.get("file", "")) + "/scene.gltf")))
	var probe: Node3D = scene.instantiate()
	var tip_dir: Vector3 = (k["tip"] as Vector3).normalized()
	var edge_dir: Vector3 = k["edge"]
	var lo := INF
	var hi := -INF
	var core := AABB()
	var core_found := false
	var all := AABB()
	var first := true
	for mi in probe.find_children("*", "MeshInstance3D", true, false):
		if not _kept(mi, k.get("keep", [])):
			continue
		var xf := _to_root(mi, probe)
		var box: AABB = xf * (mi as MeshInstance3D).get_aabb()
		for i in 8:
			var d := box.get_endpoint(i).dot(tip_dir)
			lo = minf(lo, d)
			hi = maxf(hi, d)
		all = box if first else all.merge(box)
		first = false
		if k.has("core") and _kept(mi, [k["core"]]):
			core = box if not core_found else core.merge(box)
			core_found = true
	probe.free()
	var mid: Vector3 = (core if core_found else all).get_center()
	var off := mid - tip_dir * mid.dot(tip_dir)  # the shaft's line, off the tip axis
	var grip: Vector3 = off + tip_dir * lerpf(lo, hi, float(k["grip"]))
	var s: float = float(k["length"]) / maxf(hi - lo, 0.0001)
	# Model space -> (tip, edge) frame, scaled, grip at the origin.
	var to_frame := _frame(tip_dir, edge_dir).inverse()
	var fit := Transform3D(to_frame.scaled(Vector3.ONE * s), Vector3.ZERO)
	fit.origin = -(fit.basis * grip)
	var point: Vector3 = off + tip_dir * hi
	var entry := [scene, fit, point]
	_cache.put(kind, entry)
	return entry


static func _to_root(n: Node, root: Node) -> Transform3D:
	var xf: Transform3D = (n as Node3D).transform
	var up := n.get_parent()
	while up != root and up is Node3D:
		xf = (up as Node3D).transform * xf
		up = up.get_parent()
	return xf


static func _kept(mi: Node, keep: Array) -> bool:
	if keep.is_empty():
		return true
	for k in keep:
		if String(mi.name).contains(k) or String(mi.get_parent().name).contains(k):
			return true
	return false


static func _keep(model: Node, keep: Array) -> void:
	if keep.is_empty():
		return
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		if not _kept(mi, keep):
			mi.free()
