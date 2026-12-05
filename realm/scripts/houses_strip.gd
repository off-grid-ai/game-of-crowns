extends RefCounted
## The great houses at a glance (Crusader Kings III's realm list, Total War's faction strip; Mac 2026-11-16: "who is
## gaining power, who is with me, and who is against me, then I can click on them for the full view"). Top-left, one
## chip a house, strongest first: its sigil, its stance toward the King in a word (Sworn, Loyal, Content, Cold, Angry,
## At war) and an arrow when its power is rising or falling. The word carries the meaning, never the colour alone.
## A click opens the house (the same as its name in the table). Hidden while the full table is open.
## It keeps nothing of the realm's: it reads the mirror's players (bridge view.js: favour, wars, sworn, power,
## powerTrend) when the world is read. Owned by ui.gd; words and sizes: realm/data/ui.json houses_strip.

const T := preload("res://scripts/theme.gd")
const Data := preload("res://scripts/data.gd")
const UI := preload("res://scripts/ui.gd")
const Awareness := preload("res://scripts/awareness.gd")
const Heraldry = preload("res://scripts/heraldry.gd")

var ui: UI
var _panel: PanelContainer
var _row: HFlowContainer  # wraps onto a second line where the screen is too narrow for one (a portrait screen)
var _said := 0  # what the chips were last built from


func _init(owner: UI) -> void:
	ui = owner


func _build() -> void:
	_panel = ui.glass_panel()
	var _sb := T._box(T.SURFACE, T.HAIRLINE, 10, 4)
	_sb.content_margin_left = T.GAP_SECTION  # room inside the glass (Mac 2026-11-17: "solve spacing here")
	_sb.content_margin_right = T.GAP_SECTION
	_sb.content_margin_top = T.GAP_TIGHT + 2
	_sb.content_margin_bottom = T.GAP_TIGHT + 2
	_panel.add_theme_stylebox_override("panel", _sb)
	_panel.offset_left = 10
	_panel.offset_top = Data.num("ui", "plane.top", 12.0)
	_panel.visible = false
	_row = HFlowContainer.new()
	_row.add_theme_constant_override("h_separation", 2)
	_row.add_theme_constant_override("v_separation", 2)
	_panel.add_child(_row)
	ui.get_viewport().size_changed.connect(_show)
	if ui._houses_panel:
		ui._houses_panel.visibility_changed.connect(_show)


## The chips brought in line with the houses: rebuilt only when what they show changed.
func fill() -> void:
	if _panel == null:
		return
	var players: Array = []
	for p in Awareness.store().rec("players", []):
		var h: Dictionary = p.get("house", {})
		if p.get("favour") != null and not h.get("wild", false) and int(p.get("cities", 0)) > 0:
			players.append(p)
	players.sort_custom(func(a, b): return int(a.get("power", 0)) > int(b.get("power", 0)))
	# At war, the strip runs by camp (WAR.md step 5; CK3's war's two sides): with you, waiting, against you, each group
	# strongest first, under its heading, and each chip's word is its camp's.
	_camp = _camps()
	if not _camp.is_empty():
		var order := {"crown": 0, "wait": 1, "foe": 2}
		players.sort_custom(func(a, b):
			var ca: int = order[_camp.get(int(a["id"]), "wait")]
			var cb: int = order[_camp.get(int(b["id"]), "wait")]
			return ca < cb if ca != cb else int(a.get("power", 0)) > int(b.get("power", 0)))
	var sig := hash([players.map(func(p): return [p["id"], _stance(p), _arrow(p), p.get("power", 0)]), Awareness.bands, _camp])
	if sig != _said:
		_said = sig
		for c in _row.get_children():
			c.queue_free()
		var heads: Dictionary = Data.value("ui", "houses_strip.camps", {})
		var group := ""
		if _camp.is_empty():
			_head(String(Data.value("ui", "houses_strip.head", "By power")))
		for p in players:
			var c: String = _camp.get(int(p["id"]), "wait") if not _camp.is_empty() else ""
			if c != group:
				group = c
				_head(String(heads.get(c, c)))
			_row.add_child(_chip(p))
	_show()


var _camp := {}  # house id -> its camp in the crown's wars ("crown", "foe", "wait"); empty at peace


func _head(text: String) -> void:
	var head := T.label(text, T.TEXT_3)
	head.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_row.add_child(head)


## Every house's camp in the crown's wars, from the bridge's one reading (/world kingWars[].camps): a house against
## the crown in any war is a foe there; one with the crown in any is an ally; the rest wait.
func _camps() -> Dictionary:
	var out := {}
	var wars = Awareness.store().rec("kingWars")
	if not wars is Array:
		return out
	for w in wars:
		var k = w.get("camps") if w is Dictionary else null
		if not k is Dictionary:
			continue
		for id in k.get("crown", []):
			if out.get(int(id), "") != "foe":
				out[int(id)] = "crown"
		for id in k.get("foe", []):
			out[int(id)] = "foe"
		for id in k.get("waiting", []):
			if not out.has(int(id)):
				out[int(id)] = "wait"
	return out


func _show() -> void:
	if _panel == null:
		return
	_panel.visible = _row.get_child_count() > 1 and not ui.cinema_on and not (ui._houses_panel and ui._houses_panel.visible)
	# One line where it fits, else as wide as the screen and wrapping (Mac 2026-12-03, portrait monitors: the strip ran
	# off the right edge). The flow's width is set; the glass fits round it.
	var whole := 0.0
	for c in _row.get_children():
		whole += (c as Control).get_combined_minimum_size().x + 2.0
	# Left of the news column (chronicle_panel.gd: top-right at the same height, chronicle.width wide, 10 in from the
	# edge), never under it (Mac 2026-12-03: "see the overlap", the strip ran under the news cards in portrait).
	var news := UI.ui_num("chronicle.width", 360.0) + 10.0 + T.GAP_SECTION
	var room := ui.get_viewport().get_visible_rect().size.x - _panel.offset_left - news - T.GAP_SECTION * 2.0
	_row.custom_minimum_size.x = clampf(whole, 0.0, maxf(room, 0.0))
	_panel.size = Vector2.ZERO


## Where the house stands with the King, in a word: at war with him, sworn to him, or its mood (the bridge's bands).
func _stance(p: Dictionary) -> String:
	var w: Dictionary = Data.value("ui", "houses_strip.words", {})
	if not _camp.is_empty():
		return String(w.get({"crown": "ally", "foe": "foe"}.get(_camp.get(int(p["id"]), "wait"), "waits"), "Waits"))
	if (p.get("wars", []) as Array).has("the Crown"):
		return String(w.get("war", "At war"))
	if p.get("sworn") != null or String(p.get("band", "")) == "sworn":
		return String(w.get("sworn", "Sworn"))
	return Awareness.word_of(p)  # the bridge's word (/world players[].word)


## Its power over the last year: up, down, or holding (houses_strip.rise: the percent that counts as a move).
func _arrow(p: Dictionary) -> String:
	var t := int(p.get("powerTrend", 0))
	var rise := int(Data.num("ui", "houses_strip.rise", 10.0))
	return " ▲" if t >= rise else (" ▼" if t <= -rise else "")


## A house's chip: its sigil, name and stance, then its power (bridge power.js) with an arrow if it is moving
## (Mac 2026-11-16: "how do I know which one is more powerful?"); the strip says it runs by power, strongest first.
func _chip(p: Dictionary) -> Button:
	var h: Dictionary = p["house"]
	var name := String(h.get("name", p.get("name", ""))).trim_prefix("House ")
	var stance := _stance(p)
	var b := Button.new()
	b.flat = true
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.icon = Heraldry.sigil(h)
	b.add_theme_constant_override("icon_max_width", int(Data.num("ui", "houses_strip.sigil", 20.0)))
	b.add_theme_font_size_override("font_size", int(Data.num("ui", "houses_strip.size", 14.0)))
	b.text = "%s · %s   %d%s" % [name, stance, int(p.get("power", 0)), _arrow(p)]  # its power as a number, the arrow beside it (Mac: the bar read as an underline)
	# Against the King reads red and loud, with him bright, the rest muted: the word says it first.
	var against := stance in [String(Data.value("ui", "houses_strip.words.war", "At war")), String(Data.value("ui", "houses_strip.words.foe", "Foe")), ui.mood(0)]
	b.add_theme_color_override("font_color", T.DANGER if against else (T.TEXT if stance in [String(Data.value("ui", "houses_strip.words.sworn", "Sworn")), String(Data.value("ui", "houses_strip.words.ally", "Ally")), "Loyal"] else T.TEXT_2))
	var t := int(p.get("powerTrend", 0))
	var tips: Dictionary = Data.value("ui", "houses_strip.tips", {})
	b.tooltip_text = String(tips.get("line", "House {name}: {stance}, favour {favour} of 100\nPower {power} of 100 (men, land, people, crowns and grain, against the strongest house), {trend} over the year\nClick for the house")).format({
		"name": name, "stance": stance, "favour": int(p["favour"]), "power": int(p.get("power", 0)),
		"trend": ("up %d%%" % t) if t > 0 else (("down %d%%" % -t) if t < 0 else "holding")})
	var owner := int(p["id"])
	b.pressed.connect(func():
		ui.focus_house.emit(owner)
		ui.house_opened.emit(owner))
	return b
