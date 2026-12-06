extends RefCounted
## The houses' banners: painted cloths in assets/heraldry, one per house
## (banner-goldcrest.png, banner-crown.png …), the lesser families sworn to
## them (banner-ashby.png …) and the houses born of civil war. A house without
## one flies a plain cloth in its colour.


## A lesser family's arms as a house, for `cloth`/`sigil`/`standard`
## ("Ashby" -> the Ashby banner), or {} if none has been drawn.
static func family(surname: String) -> Dictionary:
	if surname == "" or not ResourceLoader.exists("res://assets/heraldry/banner-%s.png" % surname.to_lower()):
		return {}
	return {"name": "House " + surname}

## The banner cloths (cloth), the worn paintings (worn) and the hung arms (hung), each on the one cache (cache.gd):
## let go once nothing in the world wears one and none has asked in 120 s (made again from the painting in a moment).
const Cache := preload("res://scripts/cache.gd")
static var _cache: RefCounted = Cache.make("banner cloths", 120.0)


## A house's painted arms (its banner in assets/heraldry), or null if it has none drawn: what its standard, its
## regiments' banners and its men's shields wear.
static func arms(house: Dictionary) -> Texture2D:
	return worn(slug(house) if not house.is_empty() else "")


## A painted banner (banner-<key>.png) as the world hangs it: muted and darkened like every house colour
## (look.json team.banners), made once a banner. null if none is drawn. The Lore and the cards show the painting itself.
static var _worn: RefCounted = Cache.make("worn banners", 120.0)
static func worn(key: String) -> Texture2D:
	var had: Variant = _worn.get_or(key)
	if had is Texture2D:
		return had
	var path := "res://assets/heraldry/banner-%s.png" % key
	if key == "" or not ResourceLoader.exists(path):
		return null
	var im := worn_image(key)
	if im == null:
		return load(path) as Texture2D
	var t := ImageTexture.create_from_image(im)
	_worn.put(key, t)
	return t


## worn()'s picture as an image, made afresh (a battle side's troops wear their houses' arms from one texture array:
## army_visual.gd Batch): null where none is drawn or it can't be read.
static func worn_image(key: String) -> Image:
	var path := "res://assets/heraldry/banner-%s.png" % key
	if key == "" or not ResourceLoader.exists(path):
		return null
	var tex := load(path) as Texture2D
	var im := tex.get_image() if tex else null
	if im == null:
		return null
	if im.is_compressed():
		im.decompress()
	var k := _wear()
	im.adjust_bcs(float(k.get("value", 0.85)), 1.0, float(k.get("saturation", 0.55)))
	im.generate_mipmaps()
	return im


## How the world wears a painted banner (look.json team.banners: saturation, value).
static func _wear() -> Dictionary:
	return (preload("res://scripts/data.gd").value("look", "team", {}) as Dictionary).get("banners", {})


## A house's arms hung flat (the castle's hangs, a town's arms panels, its walls' arms): the painting through
## worn_arms.gdshader, muted as worn() is, linking the painting so a kept town never carries a copy of it; else a
## plain cloth in `colour`. One material a house.
const WORN := preload("res://scripts/worn_arms.gdshader")
static var _hung: RefCounted = Cache.make("hung arms", 120.0)
static func hung(house: Dictionary, colour: Color) -> Material:
	var key := slug(house) if not house.is_empty() else ""
	var path := "res://assets/heraldry/banner-%s.png" % key
	if key == "" or not ResourceLoader.exists(path):
		var plain := StandardMaterial3D.new()
		plain.cull_mode = BaseMaterial3D.CULL_DISABLED
		plain.roughness = 0.95
		plain.albedo_color = colour
		return plain
	var had: Variant = _hung.get_or(key)
	if had is Material:
		return had
	var k := _wear()
	var m := ShaderMaterial.new()
	m.shader = WORN
	m.set_shader_parameter("arms", load(path))
	m.set_shader_parameter("worn_sat", float(k.get("saturation", 0.55)))
	m.set_shader_parameter("worn_value", float(k.get("value", 0.85)))
	_hung.put(key, m)
	return m


## The colour a house's banner is painted in: the mean of its picture's outer band (clear of the arms), so what its
## men wear reads at the banner's value and hue, not its data colour's (Wolfholt's #9aa6b2 is far paler than its
## slate banner). `fallback` for a house with no arms drawn. Measured once a house.
static var _fields := {}
static func field_colour(house: Dictionary, fallback: Color) -> Color:
	var tex := arms(house)
	if tex == null:
		return fallback
	var key := slug(house)
	if _fields.has(key):
		return _fields[key]
	var im := tex.get_image()
	if im == null:
		return fallback
	if im.is_compressed():
		im.decompress()
	im.resize(64, 96)
	var sum := Color(0, 0, 0)
	var n := 0
	for y in 96:
		for x in 64:
			if x < 6 or x > 57 or y < 8:
				sum += im.get_pixel(x, y)
				n += 1
	var c := Color(sum.r / n, sum.g / n, sum.b / n)
	_fields[key] = c
	return c


## The banner cloth material for a house, or a plain one in `fallback`.
static func cloth(house: Dictionary, fallback: Color) -> Material:
	var key := slug(house)
	var path := "res://assets/heraldry/banner-%s.png" % key
	var painted := key != "" and ResourceLoader.exists(path)
	var cache_key := key if painted else "plain:" + fallback.to_html()
	var had: Variant = _cache.get_or(cache_key)
	if had is Material:
		return had
	# Cloth that moves in the wind (banner_cloth.gdshader), turned to face the
	# camera about its pole.
	var m := ShaderMaterial.new()
	m.shader = CLOTH
	m.set_shader_parameter("wind", _wind)
	if painted:
		m.set_shader_parameter("cloth_tex", load(path))
		m.set_shader_parameter("worn_sat", float(_wear().get("saturation", 0.55)))
		m.set_shader_parameter("worn_value", float(_wear().get("value", 0.85)))
		m.set_shader_parameter("use_tex", true)
	else:
		m.set_shader_parameter("cloth_color", fallback)
	_cache.put(cache_key, m)
	return m


## A house's own colour, worked out in one place (consolidation C5): its "color"
## from the bridge, else `default` (as the hex the house would have), else `fallback`.
static func colour(house: Dictionary, fallback := Color.GRAY, default := "#888888") -> Color:
	return Color.from_string(String(house.get("color", default)), fallback)


const CLOTH := preload("res://scripts/banner_cloth.gdshader")
static var _wind := 1.0


## The sky's wind (Sky3D's wind speed, m/s) carried to every banner, so the
## flags stream with the clouds overhead.
static func set_wind(speed: float) -> void:
	_wind = clampf(speed / 6.0, 0.0, 2.0)
	for k in _cache.keys():
		var m: ShaderMaterial = _cache.peek(k)
		if m:
			m.set_shader_parameter("wind", _wind)


## The house's sigil (a pale silhouette, tinted by the caller), or null if
## none has been drawn yet.
static func sigil(house: Dictionary) -> Texture2D:
	var path := "res://assets/heraldry/sigil-%s.png" % slug(house)
	return load(path) if ResourceLoader.exists(path) else null


## The player's own names (bridge names.js, {own word: shown word}), turned round: the arms follow the house, not
## the name the player gave it (House Sharma still flies the Wolfholt wolf). bridge.gd keeps it, at every rename.
static var _own_of := {}  # shown word (lower case) -> own word (as the realm writes it)
static func known_names(names: Dictionary) -> void:
	_own_of.clear()
	for own in names:
		if String(names[own]) != "":
			_own_of[String(names[own]).to_lower()] = String(own)


## A word as the realm itself writes it, from the name the player gave it ("Sharma" -> "Wolfholt"): what a rename
## renames (names.js keys on the realm's own word), so a second rename never chains onto the first.
static func own_word(shown: String) -> String:
	return String(_own_of.get(shown.to_lower(), shown))


## "House Goldcrest" -> "goldcrest", "The Crown" -> "crown", "The Dead" -> "dead"; a renamed house by its own word.
static func slug(house: Dictionary) -> String:
	var name := String(house.get("name", "")).to_lower()
	for shown in _own_of:
		if name.contains(shown):
			name = name.replace(shown, String(_own_of[shown]).to_lower())
	if house.get("crown", false):
		return "crown"
	if house.get("sigil", "") == "banner":
		# A house born from civil war flies its own arms where they've been
		# drawn (assets/heraldry), otherwise the broken crown.
		var own := name.trim_prefix("house ").strip_edges().replace(" ", "-")
		return own if ResourceLoader.exists("res://assets/heraldry/banner-%s.png" % own) else "rebel"
	return name.trim_prefix("house ").trim_prefix("the ").strip_edges().replace(" ", "-")


## Where a standard's pole stands on `node` (its own space): the highest point of its meshes, a cone's tip or a
## roof's ridge, so the pole rises from the roof itself, never from the air over it (Mac 2026-12-04: "the flag is just
## floating"). null if it draws nothing. Read once per piece by its placer (castle_builder.gd flag_sockets, map_seat.gd).
static func peak(node: Node3D) -> Variant:
	var top: Variant = null
	for mi: MeshInstance3D in node.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or mi.visibility_range_begin > 0.0:
			continue  # a far stand-in draws over the near piece's top
		var xf := Transform3D()
		var n: Node = mi
		while n != null and n != node:
			if n is Node3D:
				xf = (n as Node3D).transform * xf
			n = n.get_parent()
		for s in mi.mesh.get_surface_count():
			for v: Vector3 in preload("res://scripts/mesh_cpu.gd").arrays(mi.mesh, s)[Mesh.ARRAY_VERTEX]:  # its CPU copy: never a render-thread read per piece
				var w := xf * v
				if top == null or w.y > (top as Vector3).y:
					top = w
	return top


## A banner on a pole. `height` is the pole's height; the cloth hangs from
## the top, twice as long as it is wide, and always faces the camera.
static func standard(house: Dictionary, fallback: Color, height: float) -> Node3D:
	var b := Node3D.new()
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.28, 0.21, 0.15)
	var pole := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	var r := height * float(_wear().get("pole", 0.009))  # thick enough to read from the castle view (look.json team.banners.pole)
	cyl.top_radius = r
	cyl.bottom_radius = r
	cyl.height = height
	pole.mesh = cyl
	pole.material_override = wood
	pole.position.y = height / 2.0
	b.add_child(pole)
	var w := height * 0.26
	var flag := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(w, w * 2.0)
	q.subdivide_width = 10  # enough to ripple
	q.subdivide_depth = 6
	# Hung beside the pole rather than through it; the offset turns with the cloth.
	q.center_offset = Vector3(w * 0.5 + r * 1.1, 0, 0)
	flag.mesh = q
	flag.material_override = cloth(house, fallback)
	preload("res://scripts/town_store.gd").shader_param(flag, &"span", w)  # kept for a town's copy (town_store.gd)
	preload("res://scripts/town_store.gd").shader_param(flag, &"phase", randf() * TAU)  # no two flags on the same beat
	flag.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	flag.position = Vector3(0, height - w, 0)
	flag.name = "Banner"
	b.add_child(flag)
	return b
