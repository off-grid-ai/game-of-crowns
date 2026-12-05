extends PanelContainer
## A word on hover over the map's things (Total War's and CK3's map tooltips, in the realm's words): the town or
## the host under the cursor, one line by it. A town: its name, whose it is (the King's own, or the house that holds
## it and how that house stands toward the crown), and what is happening there (a siege, hunger).
## A host: whose, how many companies, what it is doing. People and the land's scars are folk_tip.gd's: while that
## shows, this keeps quiet. Words and reaches: realm/data/map_tip.json. Nothing to click; it only reads.

const T := preload("res://scripts/theme.gd")
const Data := preload("res://scripts/data.gd")
const Awareness := preload("res://scripts/awareness.gd")

var main: Node
var folk: Control  # folk_tip.gd: a person or a scar under the cursor speaks first
var _line: Label
var _wait := 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	T.glass(self)
	_line = T.prose("", T.SIZE_DESC, T.TEXT)
	_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_line)
	visible = false


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("map_tip", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	_wait -= delta
	if _wait > 0.0:
		return
	_wait = Data.num("map_tip", "every", 0.15)
	var text := _under_cursor()
	if text == "":
		visible = false
		return
	_line.text = text
	reset_size()
	var at := preload("res://scripts/pointer.gd").at(get_viewport()) + Vector2(16, 18)
	var room := get_viewport().get_visible_rect().size - size - Vector2(8, 8)
	position = Vector2(minf(at.x, room.x), minf(at.y, room.y))
	visible = true


static func _w(key: String, vars := {}) -> String:
	var s := String((Data.value("map_tip", "words", {}) as Dictionary).get(key, key))
	for k in vars:
		s = s.replace("{%s}" % k, str(vars[k]))
	return s


func _under_cursor() -> String:
	if main == null or main.rig == null or main.terrain == null or main.towns == null:
		return ""
	if (folk and folk.visible) or get_viewport().gui_get_hovered_control() != null or not main.ui.visible:  # the Hand holds the screen (his list may come up under a still cursor)
		return ""
	# The ground under the cursor is the rig's, kept while the lens and the cursor stay put (Mac 2026-12-03: the main
	# thread never calculates; a still cursor marched up to 600 steps of the land every 0.15 s here and in folk_tip).
	var p: Vector3 = main.rig.ground_under_cached(preload("res://scripts/pointer.gd").at(get_viewport()))
	if p == Vector3.INF:
		return ""
	var host := _host_at(p)
	if host != "":
		return host
	var c: Dictionary = main.towns.nearest(p, Data.num("map_tip", "town_reach", 2.5))
	return _town(c) if not c.is_empty() else ""


func _players() -> Dictionary:
	var out := {}
	for pl in main.awareness.rec("players", []):
		out[int(pl.get("id", -1))] = pl
	return out


func _town(c: Dictionary) -> String:
	var pl: Dictionary = _players().get(int(c.get("owner", -1)), {})
	var house := pl.get("house", {}) as Dictionary
	var parts := PackedStringArray([String(c.get("title", c.get("name", "")))])
	if bool(house.get("crown", false)):
		parts.append(_w("seat") if bool(c.get("capital", false)) else _w("crown"))
	elif not house.is_empty():
		var held := _w("held", {"house": String(house.get("name", ""))})
		if pl.get("favour") != null and not bool(house.get("wild", false)):
			held += ", %s" % Awareness.word_of(pl).to_lower()  # how the house stands toward the crown
		parts.append(held)
	var st: Node = Awareness.store()
	var id := int(c.get("id", -1))
	if st and bool(st.town(id).get_var(&"besieged", false)):
		parts.append(_w("besieged"))
	if "hunger" in (c.get("states", []) as Array) if c.get("states") is Array else bool(c.get("famine", false)):  # the bridge's one decision (view.js states)
		parts.append(_w("hungry"))
	if bool(c.get("plague", false)):
		parts.append(_w("closed") if bool(c.get("closed", false)) else _w("sick"))
	elif st and st.rec("plague") is Dictionary:  # come through it, and safe from it a while (bridge contagion.js immune)
		for im in (st.rec("plague") as Dictionary).get("immune", []):
			if int(im.get("town", -2)) == id:
				parts.append(_w("immune"))
				break
	if st:  # the King's works here: the one his masons raise, else the newest that stands (bridge /world works)
		for w: Dictionary in st.rec("works", []):
			if int(w.get("city", -2)) == id:
				parts.append(_w("works_rising" if bool(w.get("rising", false)) else "works_done", {"work": String(w.get("building", "")).to_lower()}))
				break
		for r in st.raids():  # raiders making for it (bridge raids.js)
			if int(r.get("goal", -2)) == id:
				parts.append(_w("works_raided"))
				break
	return "  ·  ".join(parts)


func _host_at(p: Vector3) -> String:
	var cmd: Node = main.get_node_or_null("HostCommand")
	if cmd == null:
		return ""
	var reach := Data.num("map_tip", "host_reach", 1.6)
	for h in cmd.hosts():
		var at: Vector3 = cmd._ground(h)
		if Vector2(at.x, at.z).distance_to(Vector2(p.x, p.z)) > reach:
			continue
		var pl: Dictionary = _players().get(int(h.get("owner", -1)), {})
		var house := pl.get("house", {}) as Dictionary
		var who := _w("host_crown") if bool(house.get("crown", false)) or house.is_empty() else _w("host_other", {"house": String(house.get("name", ""))})
		var n := int(h.get("companies", 1))
		var order = h.get("order")
		var doing := String((order as Dictionary).get("kind", "ease")) if order is Dictionary else "ease"
		var parts := PackedStringArray([who, _w("one_company") if n == 1 else _w("companies", {"n": n}), _w(doing)])
		# What its lord risks if it is beaten (bridge /world fate; a lord rides with a great house's host).
		var fate = main.awareness.rec("fate", {})
		if doing in ["attack", "besiege"] and fate is Dictionary and not (fate as Dictionary).is_empty() and not house.is_empty():
			parts.append(_w("lord_risk", {"slain": roundi(float(fate.get("slain", 0.0)) * 100.0), "taken": roundi(float(fate.get("taken", 0.0)) * 100.0)}))
		return "  ·  ".join(parts)
	return ""
