extends CanvasLayer
const Ticker := preload("res://scripts/ticker.gd")  # the one tick (P4): called at its relevance tier's rate, with the time since its last call
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
const PerfTools := preload("res://scripts/perf_tools.gd")  # the frame-cost probe
## Town names on the map, the way a good strategy map draws them: flat on the
## screen over each town (never cut by a hill or a roof), in the interface's
## own Geist type with a soft shadow, and decluttered: seats first, then the
## bigger towns, and a name that would collide with one already placed waits
## until there's room. Small towns' names only come in as you draw closer.
## A seat shows its house's sigil; a town held by a bannerman, his family's.

var towns: Node3D
var scenes: Node  # scenes.gd, whose captions town names give way to
var rig: Node3D
var houses := {}  # owner id -> house, kept current by main
var ui: CanvasLayer  # the interface, whose cards and bars town names give way to

const T := preload("res://scripts/theme.gd")
const GAP := 6.0  # pixels kept clear around every name

var _tags := {}  # city id -> {box: Control, name: Label, house: Label, sigil: TextureRect}
var _laid: Array = []  # what the names were last laid out by (_process_timed): unchanged, the layout stands
var _root: Control
## Incremental (Mac 2026-12-04: work only on what changed, only within the view; the frame report had every caption
## projected and every town walked each frame): a town's label is looked at again when its record changed (the
## store's record_changed), the houses changed, or a town was raised or fell; the names are laid out again only when
## the lens, the window, the interface, a caption or one of those moved; and a layout places only the towns under the
## frame (a grid of cells by where each town stands), never every town.
const CELL := 24.0  # world units a side of the grid's cells
const REACH := 420.0  # the farthest a name is ever read from (a seat's 400, and a cell's lead)
var _grid := {}  # Vector2i cell -> {town id: true}
var _cell_of := {}  # town id -> its cell
var _rank_of := {}  # town id -> how important (_rank): seats first, then by size
var _rank_dirty := {}  # town ids whose rank is read again at the next layout
var _gen := 0  # bumped whenever a label's words may have changed: a town's record, the houses, a town raised or fallen
var _members_n := -1  # how many towns stood at the last look (a change: tags made or let go)
var _members_dirty := true
var _hooked: Node = null
var _houses_sig := 0
var _shown := {}  # town id -> true: names standing after the last layout
var _thoughtful := false  # a name standing shows a town's talk, which turns over every cycle_sec
var layouts := 0  # layouts made (the probe counts them)
var laid_out := 0  # towns looked at by layouts
var refreshed := 0  # tags whose words were rewritten
var _in_was: Array = []  # the towns under the frame at the last layout (U11)
var _order: Array = []  # those, most important first

func _ready() -> void:
	layer = 0  # under the interface, over the world
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.theme = T.get_theme()
	add_child(_root)
	Ticker.add(self, _process_timed, Ticker.VIEW, _where)


## Every frame while the names show and the realm is drawn (ticker.gd); nothing under the painted map or a cover.
func _where() -> int:
	return Ticker.Relevance.NOW if visible and Ticker.Relevance.drawn() else Ticker.Relevance.HIDDEN


func _process_timed(_delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or towns == null or rig == null:
		return
	var st: Node = preload("res://scripts/awareness.gd").store()
	if st != _hooked:
		_hooked = st
		_members_dirty = true
		if st:
			st.record_changed.connect(_on_record)
			st.synced.connect(_on_synced)
	if _members_dirty or towns.towns.size() != _members_n:
		_members()
	var d: float = rig.distance
	var view := get_viewport().get_visible_rect()
	var placed: Array[Rect2] = []
	# The interface first: a name never sits under a bar, a card or the minimap.
	if ui == null and get_tree().current_scene:
		ui = get_tree().current_scene.get("ui") as CanvasLayer
	if ui and ui.has_method("covered"):
		placed.append_array(ui.covered())
	# A scene's caption (a siege, the King's rider) is what's happening now: a
	# town's name gives way to it rather than printing over it.
	if scenes:
		for c in scenes.get("_tags"):
			var cap := c as Label3D
			if cap == null or not cap.visible or cap.modulate.a <= 0.05 or cam.is_position_behind(cap.global_position):
				continue
			var at: Vector2 = cam.unproject_position(cap.global_position)
			var w: float = cap.text.length() * 9.0
			placed.append(Rect2(at - Vector2(w * 0.5, 22.0), Vector2(w, 44.0)))
	# Laid out again only when something it is laid out by changed: the lens, the window, the towns' words (_gen), the
	# interface or a caption, or the next of a shown town's thoughts (FPS audit 2026-11-15 item 5).
	var tick := int(Time.get_ticks_msec() / 1000.0 / float(_thought_cfg().get("cycle_sec", 6.0))) if _thoughtful else 0
	var key := [cam.global_transform, cam.fov, view, d, _gen, placed, tick]
	if key == _laid:
		return
	_laid = key
	_layout(cam, view, d, placed.duplicate())  # a copy: the layout adds each name it places, the key keeps what it was


## A town's record changed: its words and rank are read again at the next layout; one new or gone, the tags too.
func _on_record(kind: String, id: int, now: Dictionary, was: Dictionary) -> void:
	if kind != "cities":
		return
	_rank_dirty[id] = true
	_gen += 1
	if now.is_empty() or was.is_empty():
		_members_dirty = true


## The houses (their names, colours, sigils) are main's, kept from the players: looked at when the players changed.
func _on_synced() -> void:
	preload("res://scripts/perf_tools.gd").live("map_labels", self)  # the load inventory (perf_tools.gd, tools/load_builds_probe.gd)
	var dt: Variant = _hooked.get("dirty")
	if dt is Dictionary and not (dt as Dictionary).has("players"):
		return
	var sig := houses.hash()
	if sig != _houses_sig:
		_houses_sig = sig
		_gen += 1


## Tags for towns that appeared, gone with towns that fell; each new town into the grid by where it stands.
func _members() -> void:
	_members_dirty = false
	_members_n = towns.towns.size()
	_gen += 1
	for id in towns.towns:
		if _tags.has(id):
			continue
		var node = towns.towns[id].get("node")
		if not (node is Node3D) or not is_instance_valid(node):
			_members_n = -1  # looked at again next frame, once it stands
			continue
		_tags[id] = _make(id)
		var p: Vector3 = (node as Node3D).global_position
		var cell := Vector2i(floori(p.x / CELL), floori(p.z / CELL))
		_cell_of[id] = cell
		if not _grid.has(cell):
			_grid[cell] = {}
		_grid[cell][id] = true
		_rank_dirty[id] = true
	for id in _tags.keys():
		if not towns.towns.has(id):
			_tags[id]["box"].queue_free()
			_tags.erase(id)
			(_grid.get(_cell_of.get(id), {}) as Dictionary).erase(id)
			_cell_of.erase(id)
			_rank_of.erase(id)
			_shown.erase(id)


## The towns under the frame: the ground its corners cast onto (the sea's level, out to REACH), grown by a cell, and the
## grid's towns in those cells.
func _in_view(cam: Camera3D, view: Rect2) -> Array:
	var eye := cam.global_position
	var box := Rect2(Vector2(eye.x, eye.z), Vector2.ZERO)
	for s in [view.position, Vector2(view.end.x, view.position.y), view.end, Vector2(view.position.x, view.end.y), view.get_center()]:
		var o := cam.project_ray_origin(s)
		var n := cam.project_ray_normal(s)
		var hit := Vector2(o.x, o.z) + Vector2(n.x, n.z).normalized() * REACH
		if n.y < -0.0001:
			hit = Vector2(o.x, o.z) + Vector2(n.x, n.z) * (o.y / -n.y)
		box = box.expand(Vector2(eye.x, eye.z) + (hit - Vector2(eye.x, eye.z)).limit_length(REACH))
	box = box.grow(CELL)
	var out: Array = []
	var lo := Vector2i(floori(box.position.x / CELL), floori(box.position.y / CELL))
	var hi := Vector2i(floori(box.end.x / CELL), floori(box.end.y / CELL))
	if (hi.x - lo.x + 1) * (hi.y - lo.y + 1) > _grid.size():
		for cell in _grid:  # the frame covers more cells than hold towns: the towns' cells, each asked once
			if cell.x >= lo.x and cell.x <= hi.x and cell.y >= lo.y and cell.y <= hi.y:
				out.append_array((_grid[cell] as Dictionary).keys())
		return out
	for x in range(lo.x, hi.x + 1):
		for y in range(lo.y, hi.y + 1):
			var c: Variant = _grid.get(Vector2i(x, y))
			if c != null:
				out.append_array((c as Dictionary).keys())
	return out


func _layout(cam: Camera3D, view: Rect2, d: float, placed: Array[Rect2]) -> void:
	layouts += 1
	var ranked := not _rank_dirty.is_empty()
	for id in _rank_dirty:
		if towns.towns.has(id) and _tags.has(id):
			_rank_of[id] = _rank(id)
	_rank_dirty.clear()
	# Most important first: seats, then by size; sorted again only when the towns under the frame or a rank changed
	# (U11: sorted on every moving frame).
	var cells := _in_view(cam, view)
	if ranked or cells != _in_was:
		_in_was = cells
		_order = cells.duplicate()
		_order.sort_custom(func(a, b): return float(_rank_of.get(a, 0.0)) > float(_rank_of.get(b, 0.0)))
	var order := _order
	var tick := int(Time.get_ticks_msec() / 1000.0 / float(_thought_cfg().get("cycle_sec", 6.0)))
	var now := {}
	_thoughtful = false
	for id in order:
		laid_out += 1
		var tag: Dictionary = _tags[id]
		var box: Control = tag["box"]
		var data: Dictionary = towns.towns[id]["data"]
		# Its words (name, the King's doing, its talk) and their size worked out again only when they may have changed:
		# a town's record or the houses (_gen), the talk's turn, or the lens crossing where talk shows (U11: every name
		# re-formatted and measured on every moving frame).
		var near_talk := d < float(_thought_cfg().get("near", 30.0))
		var words := [_gen, tick, near_talk]
		var fresh: bool = tag.get("words") != words
		if fresh:
			tag["words"] = words
			tag["mine"] = _mine(data)
		var cap: bool = data.get("capital", false)
		# Seats read from across the realm; a small town only once you're near.
		# What the King started here (his works, his siege) reads from as far as a seat.
		var mine: String = tag["mine"]
		var far := 400.0 if cap or mine != "" else _far(int(data.get("size", 1)))
		var a := smoothstep(far, far * 0.8, d) * smoothstep(7.0, 10.0, d)
		var at: Vector3 = towns.towns[id]["node"].global_position + Vector3(0, 0.35, 0)
		if a <= 0.01 or cam.is_position_behind(at):
			box.visible = false
			continue
		if fresh or not tag.has("size"):
			_refresh(tag, data)
			# The map carries names only, never the engine's progress ("Choosing
			# envoys · 50%"): only what the King himself started shows under a name,
			# with how long it has left, so his open matters are always in sight.
			tag["doing"].text = mine
			tag["doing"].visible = mine != ""
			_think(tag, data, d)
			tag["size"] = box.get_combined_minimum_size()
		var p := cam.unproject_position(at)
		var size: Vector2 = tag["size"]
		var rect := Rect2(p - Vector2(size.x * 0.5, size.y), size)
		# A name shows whole or not at all: never a fragment cut by the screen's edge.
		if not view.grow(-4).encloses(rect) or placed.any(func(r): return r.grow(GAP).intersects(rect)):
			box.visible = false
			continue
		placed.append(rect)
		box.visible = true
		box.position = rect.position.round()
		box.size = size
		box.modulate.a = a
		now[id] = true
		_thoughtful = _thoughtful or (tag["thought"] as Label).visible
	# The names that stood and are out of the frame now go.
	for id in _shown:
		if not now.has(id) and _tags.has(id):
			_tags[id]["box"].visible = false
	_shown = now


## What the King started in this town, with the seasons it has left: his own
## works rising, or his host before the walls. Empty when nothing of his is here.
static func _mine(data: Dictionary) -> String:
	var n := int(data.get("siegeLeft", 0))
	if n > 0:
		return "The King's siege · %s" % _seasons(n)
	if data.get("royal", false):
		var what := String(data.get("building", "works")).to_lower()
		return "The King's %s · %s" % [what, _seasons(maxi(1, int(data.get("worksLeft", 1))))]
	return ""


static func _seasons(n: int) -> String:
	return "1 season" if n == 1 else "%d seasons" % n


func _rank(id: int) -> float:
	var data: Dictionary = towns.towns[id]["data"]
	return (1000.0 if data.get("capital", false) else 0.0) + (500.0 if _mine(data) != "" else 0.0) + float(data.get("size", 1))


func _make(_id: int) -> Dictionary:
	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.visible = false  # until a layout places it (only the towns under the frame are laid out)
	box.alignment = BoxContainer.ALIGNMENT_END
	box.add_theme_constant_override("separation", 0)
	_root.add_child(box)
	var sigil := TextureRect.new()
	sigil.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sigil.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	sigil.custom_minimum_size = Vector2(26, 26)
	sigil.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	sigil.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(sigil)
	var name := Label.new()
	name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_shadow(name)
	box.add_child(name)
	var house := Label.new()
	house.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	house.add_theme_font_override("font", T.mono)
	house.add_theme_font_size_override("font_size", T.SIZE_LABEL)
	house.add_theme_color_override("font_color", Color(0.95, 0.93, 0.88, 0.78))
	_shadow(house)
	box.add_child(house)
	# What the town is busy with: a building going up, recruits in training.
	var doing := Label.new()
	doing.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	doing.add_theme_font_size_override("font_size", T.SIZE_LABEL)
	doing.add_theme_color_override("font_color", T.ACCENT)
	_shadow(doing)
	box.add_child(doing)
	# What the town is saying (--thoughts; RCT's guest thoughts): a quiet line, near the town only.
	var thought := Label.new()
	thought.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	thought.add_theme_font_size_override("font_size", T.SIZE_LABEL)
	thought.add_theme_color_override("font_color", Color(0.95, 0.92, 0.85, 0.82))
	# A quiet line, never a banner across the realm (batch 8b: one rumour ran the screen's width under the name):
	# wrapped to data/thoughts.json width, at most `lines` lines, the rest an ellipsis.
	thought.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	thought.custom_minimum_size.x = float(_thought_cfg().get("width", 300.0))
	thought.max_lines_visible = int(_thought_cfg().get("lines", 2))
	thought.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_shadow(thought)
	thought.visible = false
	box.add_child(thought)
	return {"box": box, "name": name, "house": house, "sigil": sigil, "doing": doing, "thought": thought, "sig": ""}


## The town's talk under its name, near the town only, one of its loudest thoughts at a time
## (--thoughts; the words are the bridge's, /world cities[].thoughts; distances in data/thoughts.json).
var _thoughts_on := not OS.get_cmdline_user_args().has("--thoughts=off")  # on by default (the Kingsmere slice: the town reacts)
var _thinking := {}
func _thought_cfg() -> Dictionary:
	if _thinking.is_empty():
		var j := Data.read("thoughts")
		_thinking = j if not j.is_empty() else {"near": 30.0, "cycle_sec": 6.0}
	return _thinking


func _think(tag: Dictionary, data: Dictionary, d: float) -> void:
	var l: Label = tag["thought"]
	var said: Array = data.get("thoughts", []) if _thoughts_on else []
	if said.is_empty():
		l.visible = false
		return
	_thought_cfg()
	l.visible = d < float(_thinking.get("near", 30.0))
	var i := int(Time.get_ticks_msec() / 1000.0 / float(_thinking.get("cycle_sec", 6.0))) % said.size()
	l.text = "\u201c%s\u201d" % String(said[i])


## The realm at map zoom (data/map.json labels): more towns named as you draw back, a bigger town's
## name bigger (CK3, Total War).
func _far(size: int) -> float:
	const ML := preload("res://scripts/map_look.gd")
	return ML.num("labels.far_base", 34.0) + size * ML.num("labels.far_per_size", 4.0)


func _font_for(size: int) -> int:
	const ML := preload("res://scripts/map_look.gd")
	return mini(int(ML.num("labels.font_base", 12.0) + size * ML.num("labels.font_per_size", 0.6)), int(ML.num("labels.font_most", 18.0)))


## Only rewrite a tag when its town's name, owner or rank changed.
func _refresh(tag: Dictionary, data: Dictionary) -> void:
	var cap: bool = data.get("capital", false)
	var h: Dictionary = houses.get(int(data.get("owner", -1)), {})
	var fam: String = String(data["family"]) if data.get("family") is String else ""
	var sig := "%s|%s|%s|%s|%d" % [data.get("title", data.get("name", "")), h.get("name", ""), cap, fam, int(data.get("size", 1))]
	if tag["sig"] == sig:
		return
	tag["sig"] = sig
	refreshed += 1
	var name: Label = tag["name"]
	name.text = String(data.get("title", data.get("name", "")))
	name.add_theme_font_size_override("font_size", 16 if cap else _font_for(int(data.get("size", 1))))
	name.add_theme_font_override("font", T.sans)
	name.add_theme_color_override("font_color", Color(1, 0.98, 0.94) if cap else Color(0.97, 0.95, 0.9, 0.9))
	var house: Label = tag["house"]
	house.text = String(h.get("name", "")).to_upper() if cap else ""
	house.visible = cap
	var Heraldry := preload("res://scripts/heraldry.gd")
	var family: Dictionary = Heraldry.family(fam) if not cap else {}
	var sigil: TextureRect = tag["sigil"]
	sigil.texture = Heraldry.sigil(h) if cap and not h.is_empty() else Heraldry.sigil(family) if not family.is_empty() else null
	sigil.visible = sigil.texture != null
	# A family's arms in their own cream, a little smaller than a seat's.
	sigil.custom_minimum_size = Vector2(26, 26) if cap else Vector2(20, 20)
	sigil.modulate = Color.from_string(String(h.get("color", "#888")), Color.GRAY).lerp(Color.WHITE, 0.4) if cap else Color(1, 1, 1, 0.92)
	if not family.is_empty():
		house.text = fam.to_upper()
		house.visible = true


## A soft halo instead of a hard outline: legible on snow, sea or forest.
static func _shadow(l: Label) -> void:
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.62))
	l.add_theme_constant_override("shadow_offset_x", 0)
	l.add_theme_constant_override("shadow_offset_y", 1)
	l.add_theme_constant_override("shadow_outline_size", 5)
