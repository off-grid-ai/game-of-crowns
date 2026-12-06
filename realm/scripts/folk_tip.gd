extends PanelContainer
## A person in the street, or a scar of war on the land, on hover (UI.md §3): a person's trade, small, by the
## cursor, and, once chatter carries it, what is on their mind in their own
## voice. Only close enough to see faces; never over the interface. Nothing to
## click: the King looks, he doesn't take people aside (the commoner's card was
## the god game's).

const T := preload("res://scripts/theme.gd")
# A calling (villagers.gd) as the street would name it.
const TRADES := {"farmer": "Farmer", "crafter": "Artisan", "tavern": "Tavern keeper", "pious": "Of the Faith",
	"market": "Market trader", "gentry": "Gentry", "idler": "Idler", "child": "Child"}
static var NEAR: float = preload("res://scripts/data.gd").num("ui", "folk_tip.near", 12.0)  # camera distance (camera_rig.gd) where faces can be seen (ui.json folk_tip.near)
const EVERY := 0.12  # seconds between looks under the cursor
const FIGURE := 0.21  # a person's height in game units (about 1.75 m)

var main: Node
var _trade: Label
var _mind: Label
var _wait := 0.0
var _scar: Label  # what war left on the ground under the cursor (the bridge's mark line)
static var MARKS_NEAR: float = preload("res://scripts/data.gd").num("ui", "folk_tip.marks_near", 60.0)  # camera distance under which the land's scars are read on hover (ui.json folk_tip.marks_near)
var _who: Node3D  # the person shown now
var _said := {}  # their trade and line, from chatter.mind_line (asked once per person)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	T.glass(self)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(v)
	_trade = T.label("")
	v.add_child(_trade)
	# Their own words go in the serif, as the street's captions do (UI.md §5).
	_mind = Label.new()
	_mind.add_theme_font_override("font", T.speech)
	_mind.add_theme_color_override("font_color", T.TEXT)
	_mind.autowrap_mode = TextServer.AUTOWRAP_WORD
	_mind.custom_minimum_size = Vector2(200, 0)
	_mind.visible = false
	v.add_child(_mind)
	_scar = Label.new()  # in the realm's words: Geist, not the mono of labels (UI.md §5)
	_scar.add_theme_font_size_override("font_size", T.SIZE_DESC + 1)
	_scar.add_theme_color_override("font_color", T.TEXT)
	_scar.visible = false
	v.add_child(_scar)
	visible = false


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("folk_tip", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


## Who stands under the cursor is worked out on a worker thread (Mac 2026-12-03: the main thread never calculates;
## folk_tip was 490 ms over 13815 frames in Kingsmere, every townsperson projected to the screen on the frame): the
## frame takes a snapshot (each visible person's feet, the lens, the cursor), a WorkerThreadPool task finds the one
## whose figure holds the cursor, and the next frame shows what it found.
var _task := -1  # the look under way on the pool, -1 for none
var _snap: Array = []  # the people the look under way was handed (its answer is an index into these)
var _found: Array = [-1]  # written by the task: the index of the nearest figure under the cursor, -1 for none


func _process_timed(delta: float) -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return  # still looking: the last answer stands
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		var i := int(_found[0])
		_show({"a": _snap[i]} if i >= 0 and i < _snap.size() else {})
		_snap = []
	_wait -= delta
	if _wait > 0.0:
		return
	_wait = EVERY
	if not _look_under_cursor():
		_show({})


func _show(who: Dictionary) -> void:
	if who.is_empty() or not is_instance_valid(who["a"].get("node")):
		_show_scar()
		return
	_scar.visible = false
	_trade.visible = true
	var a: Dictionary = who["a"]
	var node: Node3D = a.get("node")
	if node != _who:
		_who = node
		_said = _ask(node)
	var trade := String(_said.get("trade", ""))
	if trade == "":
		trade = String(TRADES.get(String(a.get("role", "")), "Townsfolk"))
	_trade.text = trade.to_upper()
	var mind := String(_said.get("line", ""))
	_mind.text = mind
	_mind.visible = mind != ""
	_place_by_cursor()


## A click on the person shown: they answer out loud (--barks; barks.gd), as Warcraft II's units do.
func _unhandled_input(event: InputEvent) -> void:
	if main == null or main.get("barks") == null or not (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT):
		return
	if _who == null or not is_instance_valid(_who) or not _trade.visible:
		return
	main.barks.folk(_who, String(_said.get("line", "")), {"name": String(_said.get("name", "")), "gender": String(_said.get("gender", ""))})


## No one under the cursor: a scar of war on the ground there (a battle's ground,
## a stormed or razed town's burnt ring), told in the bridge's own line.
func _show_scar() -> void:
	var line := _scar_under_cursor()
	if line == "":
		visible = false
		return
	_trade.visible = false
	_mind.visible = false
	_scar.text = line
	_scar.visible = true
	_place_by_cursor()


func _scar_under_cursor() -> String:
	if main == null or main.rig == null or main.terrain == null or main.rig.distance >= MARKS_NEAR:
		return ""
	if get_viewport().gui_get_hovered_control() != null:  # over the interface
		return ""
	var p: Vector3 = main.rig.ground_under_cached(preload("res://scripts/pointer.gd").at(get_viewport()))  # kept while the lens and cursor stay put (2026-12-03)
	if p == Vector3.INF:
		return ""
	var tile := Vector2(p.x, p.z) / float(main.terrain.TILE)
	for m in main.awareness.rec("marks", []):
		var reach := 0.7 if String(m.get("kind", "")) == "battle" else 1.6  # a town's burn rings it
		if tile.distance_to(Vector2(float(m.get("x", -99)) + 0.5, float(m.get("y", -99)) + 0.5)) <= reach and String(m.get("line", "")) != "":
			return String(m["line"])
	return ""


func _place_by_cursor() -> void:
	reset_size()
	var at := preload("res://scripts/pointer.gd").at(get_viewport()) + Vector2(16, 18)
	var room := get_viewport().get_visible_rect().size - size - Vector2(8, 8)
	position = Vector2(minf(at.x, room.x), minf(at.y, room.y))
	visible = true


## What the person does and has on their mind, from the townsfolk's talk
## (chatter.gd's mind_line); fresher words, when the minds give them, replace it.
func _ask(node: Node3D) -> Dictionary:
	var chatter: Node = main.get_node_or_null("Chatter") if main else null
	if node == null or chatter == null or not chatter.has_method("mind_line"):
		return {}
	return chatter.mind_line(node, func(d: Dictionary):
		if _who == node and d is Dictionary:
			_said = d)


## Who stands under the cursor, if the lens is near enough and nothing of the interface is in the way: the snapshot
## handed to a pool task (_figure_under); false when there is no one to look for.
func _look_under_cursor() -> bool:
	if main == null or main.rig == null or main.villagers == null or main.rig.distance >= NEAR:
		return false
	if get_viewport().gui_get_hovered_control() != null:  # over the interface
		return false
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var feet := PackedVector3Array()
	_snap = []
	for id in main.villagers.crowds:
		for a in main.villagers.crowds[id]:
			var n: Node3D = a.get("node")
			if n == null or not n.is_visible_in_tree():
				continue
			_snap.append(a)
			feet.append(n.global_position)
	if _snap.is_empty():
		return false
	var xf := cam.global_transform
	_found = [-1]
	_task = preload("res://scripts/perf_tools.gd").task("folk_tip", _figure_under.bind(feet, xf, xf.affine_inverse(), cam.get_camera_projection(), cam.near,
		get_viewport().get_visible_rect().size, preload("res://scripts/pointer.gd").at(get_viewport()), _found), false, "folk_tip under cursor")
	return true


## On a worker: the nearest person whose whole figure on screen, feet to head, holds the cursor (not a small ring at
## the waist: at street level a person stands hundreds of pixels tall; screen review v10: no tooltip with the cursor
## on people mid-street). The projection is Camera3D.unproject_position's and is_position_behind's own, done on the
## lens copied at the snapshot, so nothing of the scene is touched off the main thread.
static func _figure_under(feet: PackedVector3Array, xf: Transform3D, view: Transform3D, proj: Projection, near: float, screen: Vector2, at: Vector2, out: Array) -> void:
	var eye := xf.origin
	var look := -xf.basis.z.normalized()
	var best := -1
	var best_d := INF
	for i in feet.size():
		var foot := feet[i]
		var head := foot + Vector3(0, FIGURE, 0)
		if look.dot(foot - eye) < near or look.dot(head - eye) < near:
			continue
		var f := _unproject(foot, view, proj, screen)
		var h := _unproject(head, view, proj, screen)
		var half_w := maxf(10.0, (f.y - h.y) * 0.22)
		if at.y < h.y - 4.0 or at.y > f.y + 4.0 or absf(at.x - lerpf(h.x, f.x, 0.5)) > half_w:
			continue
		var d := eye.distance_to(foot)
		if d < best_d:
			best_d = d
			best = i
	out[0] = best


static func _unproject(p: Vector3, view: Transform3D, proj: Projection, screen: Vector2) -> Vector2:
	var v := view * p
	var c: Vector4 = proj * Vector4(v.x, v.y, v.z, 1.0)
	return Vector2((c.x / c.w * 0.5 + 0.5) * screen.x, (-c.y / c.w * 0.5 + 0.5) * screen.y)


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
