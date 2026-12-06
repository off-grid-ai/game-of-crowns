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
const ViewTier := preload("res://scripts/view_tier.gd")  # the lens and the one frame budget

var field: Node
var _rng := RandomNumberGenerator.new()
var _men := {}  # regiment id -> {"men": [Node3D], "clips": [String], "root": Node3D}
var _names := {}  # kit asset -> {startFrame: clip name}
var _pool := {}  # "colour|arms" -> [skinned men put by, out of the tree]
var _deaths := {}  # clip names that are a fall (army.json meshes.<dir>.tracks.death)


func _init(owner: Node) -> void:
	field = owner
	name = "ArmyNear"
	_rng.seed = 900


## Its share of the frame named (GOC_PERF_PROBE; G19, H5: node _process time no probe named sat in nodes_ms).
func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_untimed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_untimed(delta)
	preload("res://scripts/perf_tools.gd").add("army_near", Time.get_ticks_usec() - t0)


func _process_untimed(_delta: float) -> void:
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
		count += int(_men[k]["want"])
	var seen := {}
	var rows: Array = field.call("_rows")
	for si in rows.size():
		for r in rows[si]:
			var id := int(r["id"]) * 2 + si
			var node: Node3D = r["node"]
			if not is_instance_valid(node) or String(r.get("unit", "")) in skip:
				continue
			# Near and in the lens (audit 2026-12-05, battle #1: by distance alone a regiment behind the lens was skinned
			# too), with room either side so a regiment at the edge is not made and dropped frame after frame: it comes
			# in at reach and in view, and goes past reach x near.keep or well out of view.
			var span := float(r.get("span", 1.0))
			var d := node.global_position.distance_to(cam.global_position)
			var held := _men.has(id)
			var near := d < reach and ViewTier.on_screen(node.global_position, span) if not held \
				else d < reach * Data.num("army", "near.keep", 1.3) and ViewTier.on_screen(node.global_position, span * 2.0 + 1.0)
			if near and not held and count + int(r["figures"]) <= most:
				_raise(id, r)
				count += int(r["figures"])
				held = true
			if held:
				if near:
					seen[id] = true
					if _grow(main, id, r):
						_follow(id, r)
				else:
					_drop(id, r)
	for id in _men.keys():
		if not seen.has(id) and _men.has(id):
			_drop(id, null)


## A regiment come near: its skinned men to be made (_grow), its baked figures kept until every one stands.
func _raise(id: int, r: Dictionary) -> void:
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
	var glyph := String(r.get("glyph", "sword"))
	var weapon := "bow" if glyph == "bow" else "spear" if glyph == "spear" else "sword"
	var vat: VATMultiMeshInstance3D = r["vat"]
	_men[id] = {"men": [], "clips": [], "root": root, "want": vat.multimesh.instance_count, "kind": "%s|%s" % [(r["worn"] as Color).to_html(), weapon], "weapon": weapon}


## Its skinned men made a few a frame on the one frame budget (audit 2026-12-05, battle #1: up to 240 made in one
## frame), each from the pool of men put by when a regiment went far (same colour, same arms) before a new one is
## made. True once all stand: then the baked figures are hidden and the skinned ones drawn in their place.
func _grow(main: Node, id: int, r: Dictionary) -> bool:
	var e: Dictionary = _men[id]
	var men: Array = e["men"]
	var want := int(e["want"])
	if men.size() >= want:
		return true
	var pool: Array = _pool.get(e["kind"], [])
	while men.size() < want:
		if not men.is_empty() and not ViewTier.spend_ok(&"army_near"):
			return false
		var f: Node3D = pool.pop_back() if not pool.is_empty() else null
		if f == null:
			f = main.scenes.people.make(_rng, "soldier", r["worn"], "adult")
			Scenes.arm(f, String(e["weapon"]), r["worn"])
		f.visible = false
		(e["root"] as Node3D).add_child(f)
		men.append(f)
		(e["clips"] as Array).append("")
	return true


## Each skinned man where his baked figure stands, its way, its clip; a figure faded out (fallen and gone) hidden.
## Read from the host's own arrays (men_at, men_yaw: army.gd, field_host.gd _follow), never back from the
## RenderingServer: the read-back stalled on the GPU every frame and under MetalFX could give the wrong half of the
## buffer (vat_multi_mesh_instance_3d.gd).
func _follow(id: int, r: Dictionary) -> void:
	var vat: VATMultiMeshInstance3D = r["vat"]
	vat.visible = false
	var e: Dictionary = _men[id]
	var men: Array = e["men"]
	var xf: Transform3D = (r["node"] as Node3D).global_transform
	var names: Dictionary = _names.get(String(r["kit"]["asset"]), {})
	var yaw_k := Data.num("army", "near.yaw", 0.0)
	var at: PackedVector3Array = r.get("men_at", PackedVector3Array())
	var yaw: PackedFloat32Array = r.get("men_yaw", PackedFloat32Array())
	var own := at.size() >= men.size() and yaw.size() >= men.size()
	for s in mini(men.size(), vat.multimesh.instance_count):
		var f: Node3D = men[s]
		var c: Color = vat._custom_of(s)
		if c.a < 0.5 and not _deaths.has(String(e["clips"][s])):
			f.visible = false
			continue
		f.visible = true
		var fwd: Vector3
		if own:
			f.global_position = xf * at[s]
			fwd = xf.basis * Vector3(sin(yaw[s]), 0.0, cos(yaw[s]))
		else:
			var g := xf * vat.multimesh.get_instance_transform(s)
			f.global_position = g.origin
			fwd = g.basis.z
		f.global_rotation = Vector3(0.0, atan2(fwd.x, fwd.z) + yaw_k, 0.0)
		var clip := String(names.get(int(c.g), ""))
		if clip != "" and clip != String(e["clips"][s]):
			e["clips"][s] = clip
			if _deaths.has(clip):
				People.die(f, clip)
			else:
				People.repeat(f, clip)


## A regiment gone far again (or off the field): its baked figures back, its skinned men put by out of the tree (no
## process, no draw) for the next regiment of their colour and arms; a fallen man, or past near.most put by, freed.
func _drop(id: int, r: Variant) -> void:
	var e: Dictionary = _men[id]
	var pool: Array = _pool.get(e["kind"], [])
	_pool[e["kind"]] = pool
	var room := int(Data.num("army", "near.most", 240))
	var held := 0
	for k in _pool:
		held += (_pool[k] as Array).size()
	var clips: Array = e["clips"]
	for i in (e["men"] as Array).size():
		var f: Node3D = e["men"][i]
		if not is_instance_valid(f):
			continue
		if held < room and not _deaths.has(String(clips[i])):
			f.get_parent().remove_child(f)
			pool.append(f)
			held += 1
	(e["root"] as Node3D).queue_free()
	_men.erase(id)
	if r is Dictionary and is_instance_valid(r["vat"]):
		(r["vat"] as Node3D).visible = true


## Every regiment's baked figures back and every skinned man gone (the battle over: army_field.gd _aftermath).
func clear() -> void:
	for id in _men.keys():
		_drop(id, null)
	_free_pool()
	set_process(false)


func _free_pool() -> void:
	for k in _pool:
		for f in _pool[k]:
			if is_instance_valid(f):
				(f as Node).free()
	_pool = {}


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_free_pool()
