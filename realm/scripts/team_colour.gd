extends Node
## Team colour (Mac's North Star, docs/art/target/02-realm.jpg; the Warcraft III way): every building wears
## its holder's colours. The one owner: the kit materials named in data/look.json team.materials are
## swapped for one shared shader (team_colour.gdshader: roof tiles and trims take the colour, walls and
## stone stay natural), and each town's batches get its holder's colour per instance, from the realm as
## the bridge reports it. A town that changes hands recolours over a season, as the land's colour spreads.
## Whoever builds a house-coloured thing hands it over once with TeamColour.take(node) (towns.gd as a town stands,
## grows, is read back or its life is set; castle_life's bailey houses; units.gd's ships): nothing watches the tree.
## The army's armour uses the same shader (team_colour.gdshader). On with look.json team.on.

const Ticker := preload("res://scripts/ticker.gd")  # the one tick (P4): called at its relevance tier's rate, with the time since its last call
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
const SHADER := preload("res://scripts/team_colour.gdshader")
const CameraRig := preload("res://scripts/camera_rig.gd")

var main: Node
var _team_of := {}  # a source material -> its team material, made once and shared
var _done := {}  # a mesh already given team materials (by instance id)
var _members := {}  # a town geometry's instance id -> [GeometryInstance3D, town id]
static var _one: Node  # the realm's one, for take()
var _shown := {}  # a geometry's instance id -> the colour it shows now
var _tick := 0.0
var _dirty := true  # something may differ from what is shown: a new piece, a /world
var _eases := {}  # member key -> true: a colour still easing to its holder's (only these walked meanwhile, M16)
var _hooked: Node = null  # the store whose synced marks a change of hands


static func cfg() -> Dictionary:
	var t = preload("res://scripts/look.gd").LOOK.get("team")
	return t if t is Dictionary else {}


static func on() -> bool:
	return bool(cfg().get("on", false))


static func apply(m: Node) -> void:
	if not on():
		return
	var t := new()
	t.name = "TeamColour"
	t.main = m
	m.add_child(t)


func _ready() -> void:
	_one = self
	_take_all(main)  # what was built before the colours were on


## `node` and everything under it in its holder's colours: its kit materials swapped for the team shader, and each
## piece standing in a town joined to that town's colour. Called by whoever builds it, once it is in place.
static func take(node: Node) -> void:
	if _one != null and is_instance_valid(_one) and node != null and is_instance_valid(node):
		_one._take_all(node)


## The town a take stands in is found once, by walking up from `node` (Mac 2026-12-04: work only on what changed; the
## frame report had towns.season and life.team_colour map every town's root again for each geometry taken). A take
## above the towns (the realm's first, at _ready) finds each piece's own.
func _take_all(node: Node) -> void:
	var town := _town_of(node)
	if node is GeometryInstance3D:
		_take(node, town)
	for g in node.find_children("*", "GeometryInstance3D", true, false):
		_take(g, town if town >= 0 else _town_of(g))


func _mesh_of(g: GeometryInstance3D) -> Mesh:
	if g is MeshInstance3D:
		return (g as MeshInstance3D).mesh
	if g is MultiMeshInstance3D and (g as MultiMeshInstance3D).multimesh:
		return (g as MultiMeshInstance3D).multimesh.mesh
	return null


## A kit material named in team.materials, as the shared team shader (its texture, colour, normal kept).
func _team_mat(src: BaseMaterial3D, amount: float, mask: Texture2D = null) -> ShaderMaterial:
	if _team_of.has(src):
		return _team_of[src]
	var m := ShaderMaterial.new()
	m.shader = SHADER
	if mask:
		m.set_shader_parameter("team_mask", mask)
		m.set_shader_parameter("has_mask", true)
		m.set_shader_parameter("mask_ordinary", float((cfg().get("mask", {}) as Dictionary).get("ordinary", 0.45)))
	m.resource_name = src.resource_name
	m.set_shader_parameter("albedo", src.albedo_color)
	m.set_shader_parameter("has_albedo_tex", src.albedo_texture != null)
	if src.albedo_texture:
		m.set_shader_parameter("albedo_tex", src.albedo_texture)
	m.set_shader_parameter("has_normal", src.normal_enabled and src.normal_texture != null)
	if src.normal_texture:
		m.set_shader_parameter("normal_tex", src.normal_texture)
	m.set_shader_parameter("roughness", src.roughness)
	m.set_shader_parameter("uv_scale", Vector2(src.uv1_scale.x, src.uv1_scale.y))
	m.set_shader_parameter("team_amount", amount)
	# The roofs' mix and the colour's tone (data/look.json team.roofs, team.paint; art target 01-town).
	var roofs: Dictionary = cfg().get("roofs", {})
	m.set_shader_parameter("is_roof", (roofs.get("materials", ["MI_RoundTiles"]) as Array).any(func(k): return String(src.resource_name).begins_with(String(k))))
	# A tiered kit house names its roof's covering (house_tiers.gd: MI_RoundTiles_thatch...): that, not the seed.
	var cover := String(src.resource_name).get_slice("_", 2) if String(src.resource_name).begins_with("MI_RoundTiles_") else ""
	m.set_shader_parameter("roof_kind", {"thatch": 1, "tile": 2, "slate": 3, "house": 4, "shingle": 5}.get(cover, 0))
	m.set_shader_parameter("roof_cottage", _v4(roofs.get("cottage"), Vector4(0.55, 0.25, 0.1, 0.1)))
	m.set_shader_parameter("roof_town", _v4(roofs.get("town"), Vector4(0.15, 0.4, 0.2, 0.25)))
	m.set_shader_parameter("thatch", Data.colour(roofs.get("thatch"), Color(0.8, 0.64, 0.34)))
	m.set_shader_parameter("house_roof_share", float(roofs.get("house_share", 1.0)))
	m.set_shader_parameter("dark_tile", Data.colour(roofs.get("dark_tile"), Color(0.5, 0.42, 0.4)))
	m.set_shader_parameter("thatch_old", Data.colour(roofs.get("thatch_old"), Color(0.5, 0.42, 0.31)))
	var straw: Dictionary = roofs.get("straw", {})
	m.set_shader_parameter("thatch_fibre", float(straw.get("fibre", 0.14)))
	m.set_shader_parameter("thatch_clump", float(straw.get("clump", 0.16)))
	m.set_shader_parameter("thatch_eave_dark", float(straw.get("eave_dark", 0.62)))
	m.set_shader_parameter("thatch_eave_band", float(straw.get("eave_band", 0.16)))
	m.set_shader_parameter("thatch_storey", float(straw.get("storey", 0.36)))
	var paint: Dictionary = cfg().get("paint", {})
	m.set_shader_parameter("ordinary_share", float(paint.get("ordinary_share", 0.5)))
	m.set_shader_parameter("paint_sat", float(paint.get("saturation", 0.8)))
	m.set_shader_parameter("paint_warm", Data.colour(paint.get("warm"), Color(1.0, 0.93, 0.84)))
	m.set_shader_parameter("fade_gone", CameraRig.fade_knob("near_fade.buildings.gone", 1.2))  # clarity: only what touches the lens
	m.set_shader_parameter("fade_solid", CameraRig.fade_knob("near_fade.buildings.solid", 2.6))
	_team_of[src] = m
	return m


func _take(g: GeometryInstance3D, town: int) -> void:
	var mesh := _mesh_of(g)
	if mesh == null:
		return
	var want: Dictionary = cfg().get("materials", {})
	var any := false
	if not _done.has(mesh.get_instance_id()):
		_done[mesh.get_instance_id()] = false
		for i in mesh.get_surface_count():
			var src := mesh.surface_get_material(i)
			if src is ShaderMaterial and (src as ShaderMaterial).shader == SHADER:
				_done[mesh.get_instance_id()] = true
				continue
			if not src is BaseMaterial3D:
				continue
			var mask := _meshy_mask(mesh)
			if mask:
				mesh.surface_set_material(i, _team_mat(src, float((cfg().get("mask", {}) as Dictionary).get("amount", 0.85)), mask))
				_done[mesh.get_instance_id()] = true
				continue
			for key in want:
				if String(src.resource_name).begins_with(String(key)):
					mesh.surface_set_material(i, _team_mat(src, float(want[key])))
					_done[mesh.get_instance_id()] = true
					break
	any = _done[mesh.get_instance_id()]
	if not any:
		return
	# What it is: a cottage (0) or a townhouse or inn (1) carries a smaller share of the colour and a roof of
	# its own; the castle, the hall and anything else (2, the shader's default) the full colour.
	var rank := _rank_of(g)
	if rank < 2:
		preload("res://scripts/town_store.gd").shader_param(g, &"team_rank", float(rank))  # kept for a town's copy (town_store.gd)
	# Which town it stands in (`town`, _take_all): the town whose node holds it (towns.gd keeps each town's root).
	if town >= 0:
		_members[g.get_instance_id()] = [g, town]
		_dirty = true


static var _masks := {}  # Meshy piece name -> its team mask, or null where it has none or a blank one


## A Meshy building's team mask (tools/meshy_import.py: realm/assets/meshy/<piece>/mask.png, white where the house
## colour goes), found by the piece its mesh is tagged with (realistic.gd) or the glb it came from; null for a kit mesh, or a piece whose mask rule marks nothing
## (data/meshy.json mask: no hues and sat_min over 1, the square set's: its roofs keep their own red).
static func _meshy_mask(mesh: Mesh) -> Texture2D:
	var piece := String(mesh.get_meta("meshy_piece", ""))  # realistic.gd tags a Meshy model's meshes
	if piece == "":
		var at := mesh.resource_path.find("/assets/meshy/")
		if at < 0:
			return null
		piece = mesh.resource_path.substr(at + 14).get_slice("/", 0)
	if _masks.has(piece):
		return _masks[piece]
	var pieces: Dictionary = Data.value("meshy", "pieces", {})
	var rule: Dictionary = (Data.value("meshy", "defaults", {}) as Dictionary).get("mask", {}).duplicate()
	rule.merge((pieces.get(piece, {}) as Dictionary).get("mask", {}) if (pieces.get(piece, {}) as Dictionary).get("mask") is Dictionary else {}, true)
	var blank := (rule.get("hues", []) as Array).is_empty() and float(rule.get("sat_min", 0.35)) > 1.0
	var file := "res://assets/meshy/%s/mask.png" % piece
	var tex: Texture2D = null if blank or not ResourceLoader.exists(file) else load(file)
	_masks[piece] = tex
	return tex


static var _ranks := {}  # kit model name -> 0 cottage, 1 townhouse or inn


func _rank_of(g: Node) -> int:
	if not g.has_meta("kind"):
		return 2
	if _ranks.is_empty():
		var Real := preload("res://scripts/realistic.gd")
		var by: Dictionary = cfg().get("ranks", {"house_poor": 0, "house_rich": 1, "tavern": 1})
		for comp in by:
			for n in Real.variants(String(comp)):
				_ranks[String(n)] = int(by[comp])
	return int(_ranks.get(String(g.get_meta("kind")), 2))


static func _v4(a, fallback: Vector4) -> Vector4:
	return Vector4(float(a[0]), float(a[1]), float(a[2]), float(a[3])) if a is Array and a.size() >= 4 else fallback




## The town whose root holds `n` (towns.gd marks each root with its city, meta "city"), or -1: a walk up its parents.
var town_lookups := 0  # parents looked at (the probe counts them)
func _town_of(n: Node) -> int:
	var ts: Dictionary = main.towns.towns if main.get("towns") else {}
	var p := n
	while p:
		town_lookups += 1
		if p.has_meta("city"):
			var id := int(p.get_meta("city"))
			if (ts.get(id, {}) as Dictionary).get("node") == p:
				return id
		p = p.get_parent()
	return -1


## Every half second on the one tick (ticker.gd), whatever is seen: each town's holder colour, eased toward it over a
## season. The ticker's delta is the real time since the last call; it is kept while the mirror isn't made yet.
func _enter_tree() -> void:
	Ticker.add(self, _process_timed, [0.5, 0.5, 0.5, 0.5])


func _process_timed(delta: float) -> void:
	_tick += delta
	if main.awareness == null:
		return  # the realm's mirror isn't made yet (main.gd makes it after the view): nothing to colour by
	var dt := _tick
	_tick = 0.0
	# Walked only while something may differ (Mac 2026-12-03: the main thread only applies; team_colour was 97 ms over
	# ~14k frames in Kingsmere, every roof of every town looked at twice a second with every colour settled): a new
	# piece, a /world (the store's synced: a town changing hands), or a colour still easing.
	if main.awareness != _hooked:
		_hooked = main.awareness
		_hooked.synced.connect(func(): _dirty = true)
		_dirty = true
	if not _dirty and _eases.is_empty():
		return
	# A sync or a new piece: every roof looked at; else only the ones still easing (M16: every roof was walked twice a
	# second for as long as one town's colour eased, a season).
	var keys: Array = _members.keys() if _dirty else _eases.keys()
	var eases := {}
	var colour_of := {}  # owner -> its house colour, once a walk
	var owner_of := {}
	for c in main.awareness.rec("cities", []):
		owner_of[int(c.get("id", -1))] = int(c.get("owner", -1))
	var secs: float = preload("res://scripts/awareness.gd").season_seconds
	var season := maxf(5.0, secs if secs > 0.0 else 40.0)
	var step := clampf(dt / season, 0.0, 1.0)
	for key in keys:
		var m: Array = _members.get(key, [null])
		if not is_instance_valid(m[0]):
			_members.erase(key)
			_shown.erase(key)
			continue
		var g: GeometryInstance3D = m[0]
		var owner: int = owner_of.get(int(m[1]), -1)
		if not colour_of.has(owner):
			var house: Dictionary = main._houses.get(owner, {})
			colour_of[owner] = Color(1, 1, 1, 0) if house.is_empty() or house.get("wild", false) else house_colour(house)
		var target: Color = colour_of[owner]
		var now: Color = _shown.get(key, target)  # a new town takes its colour at once; a change of hands eases
		var next := now.lerp(target, step) if now != target and _shown.has(key) else target
		if not _shown.has(key) or next != now:
			preload("res://scripts/town_store.gd").shader_param(g, &"team_color", next)
			_shown[key] = next
		if next != target:
			eases[key] = true
	_eases = eases
	_dirty = false


## A house's team colour, as everything of its holder wears it (its towns' roofs here; its ships' sails, units.gd).
static func house_colour(house: Dictionary) -> Color:
	var c: Color = preload("res://scripts/heraldry.gd").colour(house, Color.GRAY, "#888")
	var sat := float(cfg().get("saturation", 1.15))
	var l := c.get_luminance()
	return Color(clampf(l + (c.r - l) * sat, 0, 1), clampf(l + (c.g - l) * sat, 0, 1), clampf(l + (c.b - l) * sat, 0, 1), 1.0)
