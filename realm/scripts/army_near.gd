extends Node
## The battle's men near the lens drawn as the townsfolk are: whole skinned soldiers whose moves blend one into the
## next (motion.gd), not the baked vertex-animation figures (army_visual.gd), which snap from clip to clip and read
## cheap up close (Mac 2026-11-20: "the individual people animations are cheap"; Total War and Warcraft III keep the
## baked crowd for the distance only). The field's own minds still decide everything: each skinned man stands where
## his baked figure stands, faces its way and plays the clip it plays; the baked figures of a near regiment are hidden.
## data/army.json near: reach (world units from the lens to a regiment), most (skinned men at once), skip (kinds kept
## baked: riders, engines), yaw (turn between the baked figure's front and a person's).

const Data := preload("res://scripts/data.gd")
const People := preload("res://scripts/people.gd")
const Scenes := preload("res://scripts/scenes.gd")

var field: Node
var _rng := RandomNumberGenerator.new()
var _men := {}  # regiment id -> {"men": [Node3D], "clips": [String], "root": Node3D}
var _names := {}  # kit asset -> {startFrame: clip name}
var _deaths := {}  # clip names that are a fall (army.json meshes.<dir>.tracks.death)


func _init(owner: Node) -> void:
	field = owner
	name = "ArmyNear"
	_rng.seed = 900


func _process(_delta: float) -> void:
	if not Data.value("army", "near.on", true):
		return
	var main: Node = field.get("main")
	var cam := get_viewport().get_camera_3d()
	if main == null or cam == null or (field.get("sides") as Array).size() < 2:
		return
	var reach := Data.num("army", "near.reach", 14.0)
	var most := int(Data.num("army", "near.most", 240))
	var skip: Array = Data.value("army", "near.skip", ["horse", "engines"])
	var count := 0
	for k in _men:
		count += (_men[k]["men"] as Array).size()
	var seen := {}
	var rows: Array = field.call("_rows")
	for si in rows.size():
		for r in rows[si]:
			var id := int(r["id"]) * 2 + si
			var node: Node3D = r["node"]
			if not is_instance_valid(node):
				continue
			var near := node.global_position.distance_to(cam.global_position) < reach and not String(r.get("unit", "")) in skip
			if near and not _men.has(id) and count + int(r["figures"]) <= most:
				_raise(main, id, r)
				count += int(r["figures"])
			if _men.has(id):
				if near:
					seen[id] = true
					_follow(id, r)
				else:
					_drop(id, r)
	for id in _men.keys():
		if not seen.has(id) and _men.has(id):
			_drop(id, null)


## A regiment come near: a skinned soldier for each of its figures, in its worn colour with its arms.
func _raise(main: Node, id: int, r: Dictionary) -> void:
	var kit: Dictionary = r["kit"]
	var asset := String(kit["asset"])
	if not _names.has(asset):
		var by := {}
		for t in kit["tracks"]:
			by[int(t.startFrame)] = String(t.name)
		_names[asset] = by
	var death: Variant = (r["tracks"] as Dictionary).get("death", [])
	for d in (death if death is Array else [death]):
		_deaths[String(d)] = true
	var root := Node3D.new()
	add_child(root)
	var men: Array = []
	var clips: Array = []
	var glyph := String(r.get("glyph", "sword"))
	var weapon := "bow" if glyph == "bow" else "spear" if glyph == "spear" else "sword"
	var vat: VATMultiMeshInstance3D = r["vat"]
	for s in vat.multimesh.instance_count:
		var f: Node3D = main.scenes.people.make(_rng, "soldier", r["worn"], "adult")
		root.add_child(f)
		Scenes.arm(f, weapon, r["worn"])
		men.append(f)
		clips.append("")
	_men[id] = {"men": men, "clips": clips, "root": root}
	vat.visible = false


## Each skinned man where his baked figure stands, its way, its clip; a figure faded out (fallen and gone) hidden.
func _follow(id: int, r: Dictionary) -> void:
	var vat: VATMultiMeshInstance3D = r["vat"]
	vat.visible = false
	var e: Dictionary = _men[id]
	var men: Array = e["men"]
	var xf: Transform3D = (r["node"] as Node3D).global_transform
	var names: Dictionary = _names.get(String(r["kit"]["asset"]), {})
	var yaw_k := Data.num("army", "near.yaw", 0.0)
	for s in mini(men.size(), vat.multimesh.instance_count):
		var f: Node3D = men[s]
		var t: Transform3D = vat.multimesh.get_instance_transform(s)
		var c: Color = vat._custom_of(s)
		if c.a < 0.5 and not _deaths.has(String(e["clips"][s])):
			f.visible = false
			continue
		f.visible = true
		var g := xf * t
		f.global_position = g.origin
		var fwd := g.basis.z
		f.global_rotation = Vector3(0.0, atan2(fwd.x, fwd.z) + yaw_k, 0.0)
		var clip := String(names.get(int(c.g), ""))
		if clip != "" and clip != String(e["clips"][s]):
			e["clips"][s] = clip
			if _deaths.has(clip):
				People.die(f, clip)
			else:
				People.repeat(f, clip)


## A regiment gone far again (or off the field): its baked figures back, its skinned men gone.
func _drop(id: int, r: Variant) -> void:
	var e: Dictionary = _men[id]
	(e["root"] as Node3D).queue_free()
	_men.erase(id)
	if r is Dictionary and is_instance_valid(r["vat"]):
		(r["vat"] as Node3D).visible = true
