extends Node
## The realm's look, laid over Sky3D's environment once main has set it up:
## a warm morning sun, one colour grade (look.json lut: assets/grade/v3b.png, fitted to
## 01-town by tools/fit_look_lut.py), light bouncing into
## contact shadows, warm haze in the distance and, at town zoom, the soft focus
## of a tilt-shift photo, so a town reads as a world in miniature.
## GOC_LOOK=noview leaves it all off, for side-by-side renders.

const Ticker := preload("res://scripts/ticker.gd")  # the one tick (P4): called at its relevance tier's rate, with the time since its last call
const Data := preload("res://scripts/data.gd")  # the one loader of realm/data (data.gd)
# The one look (data/look.json; PLAN.md Phase 2 item 1): warm key, cool shade, an earthy kit. Off keeps today's.
static var LOOK: Dictionary = _read_look()
var _tinted := {}  # a kit material -> its re-graded copy, made once
## Clarity (camera_rig.clarity: data/camera.json clarity.on, --clarity=old for the before shot): no near blur, a
## faint far blur only past the town, the haze thin at the town's zoom, the town in its true colours (look.json clarity).
var _clear: bool = preload("res://scripts/camera_rig.gd").clarity()
var _haze := 0.006  # the volumetric haze's density at town zoom (look.json haze.volumetric with the one look)
var _fill: DirectionalLight3D  # the soft light over the camera's shoulder (look.json fill), or null
var _fill_energy := 0.0
var _one := false  # the one look (or v3) is on
var _air := false  # v3: the depth fog thinned by distance here (look.json haze), main.gd's left alone


static func _read_look() -> Dictionary:
	var look: Dictionary = Data.read("look").duplicate(true)
	# The v3 look (look.json v3; docs/review/look-gap.md): its values laid over the one look's, key by key.
	if _v3_on(look):
		look = _overlay(look, look.get("v3", {}))
	return look


## The v3 look (art target 01-town: crisp sun, strong contact shadows, clear air, the fitted grade): look.json v3.on.
static func _v3_on(look: Dictionary) -> bool:
	var v: Variant = look.get("v3", {})
	return v is Dictionary and bool((v as Dictionary).get("on", false))


static func v3() -> bool:
	return _v3_on(LOOK)


## a with b's keys laid over it (dictionaries merged key by key; "_" notes and, at the top, v3's own switch left out).
static func _overlay(a: Dictionary, b: Variant, top := true) -> Dictionary:
	var out := a.duplicate(true)
	if not (b is Dictionary):
		return out
	for k in b:
		if k == "_" or (top and k == "on"):
			continue
		if out.get(k) is Dictionary and b[k] is Dictionary:
			out[k] = _overlay(out[k], b[k], false)
		else:
			out[k] = b[k]
	return out


static func one() -> bool:
	return bool(LOOK.get("on", false)) or v3()



var main: Node
var _attrs: CameraAttributesPractical


static func apply(m: Node) -> void:
	if OS.get_environment("GOC_LOOK").contains("noview"):
		return
	var look := new()
	look.name = "Look"
	look.main = m
	m.add_child(look)


func _ready() -> void:
	var env: Environment = main.env
	var sky3d: Node = main.sky3d
	var look_one := one()
	_one = look_one
	if look_one:
		_haze = float((LOOK.get("haze", {}) as Dictionary).get("volumetric", 0.008))
	# A shot's own hour (--hour=, shot_harness) stands: the golden hour overwrote it (batch 8b: night shots in daylight).
	if not sky3d.game_time_enabled and not Array(OS.get_cmdline_user_args()).any(func(x): return String(x).begins_with("--hour=")):
		_golden_hour(sky3d, float(LOOK["sun_elevation"]))
	# The one colour grade, whatever else is on (look.json lut).
	env.adjustment_color_correction = _lut(String(LOOK.get("lut", "")))
	if look_one:
		# The one look: a warm key against a cool shade, and a gentle S-curve after AgX.
		env.adjustment_saturation = float(_clarity("saturation", LOOK.get("saturation", 1.1)))
		env.adjustment_contrast = float(_clarity("contrast", LOOK.get("contrast", 1.12)))
		sky3d.sky.sun_light_color = Data.colour(_clarity("sun_color", null), Data.colour(LOOK.get("sun_color"), Color(1.0, 0.86, 0.68)))
		sky3d.sky.sun_horizon_light_color = Data.colour(LOOK.get("horizon_color"), Color(1.0, 0.7, 0.48))
		sky3d.sky_contribution = float(LOOK.get("sky_contribution", 0.7))
		env.ambient_light_color = Data.colour(LOOK.get("ambient_color"), Color(0.5, 0.6, 0.88))
		sky3d.ambient_energy = float(LOOK.get("ambient_energy", 1.8))
		# Bright late-afternoon sun with soft shadows (art target town-b; look.json sun_energy, shadow_opacity).
		sky3d.sun_energy = float(LOOK.get("sun_energy", 1.0))
		sky3d.sun_shadow_opacity = float(LOOK.get("shadow_opacity", 0.85))
		sky3d.tonemap_exposure = float(LOOK.get("exposure", 1.1))
		_tonemap_and_bounce(env)
		# The free kit re-graded as it enters the realm (kit_tints), wherever a placer puts it.
		get_tree().node_added.connect(_tint)
		_tint_all(main)
		_add_fill()
		_add_outline()
	else:
		# The low sun is warm already: the colour main gives back to AgX's grey
		# would turn the grass olive and the earth orange.
		env.adjustment_saturation = 1.05
		# Shade lit by the open sky, not near-black: a low sun leaves half the town in it.
		sky3d.sky_contribution = 1.0
		sky3d.ambient_energy = 1.8
		sky3d.sun_shadow_opacity = 0.85  # a bright morning: shade keeps its colour, people never go to silhouettes
		sky3d.tonemap_exposure = 1.15
	# Light bounced off walls and ground into the corners and under the eaves
	# (screen-space, on top of SDFGI's broad bounce), and softer, wider contact shadow.
	env.ssil_enabled = false  # off in every mode (main.gd _setup_environment)
	env.ssil_radius = 3.0
	env.ssil_intensity = 0.8
	env.ssao_radius = 1.0
	env.ssao_intensity = 2.6
	env.ssao_power = 1.8  # dark where a cart meets the ground or eaves meet the wall, not a grey wash
	env.ssao_light_affect = 0.15
	# Sunlit air: a thin volumetric haze that thickens with distance and glows
	# toward the sun, so far hills fall back in warm light.
	env.volumetric_fog_enabled = false  # off in every mode (main.gd _setup_environment)
	env.volumetric_fog_density = 0.006
	env.volumetric_fog_albedo = Data.colour(_clarity("haze_color", null), Data.colour(LOOK.get("haze_color"), Color(0.95, 0.86, 0.72))) if look_one else Color(0.95, 0.86, 0.72)
	if look_one:
		# Soft contact shadows and bounced light (Tiny Glade's soft edges), and a gentle haze for depth.
		var ao: Dictionary = LOOK.get("ssao", {})
		env.ssao_radius = float(ao.get("radius", 1.6))
		env.ssao_intensity = float(ao.get("intensity", 2.0))
		env.ssao_power = float(ao.get("power", 1.4))
		var il: Dictionary = LOOK.get("ssil", {})
		env.ssil_radius = float(il.get("radius", 4.0))
		env.ssil_intensity = float(il.get("intensity", 1.0))
		env.ssao_light_affect = float(ao.get("light_affect", 0.15))  # v3: contact shadows show in the sun too, not only the shade
		env.fog_density = float((LOOK.get("haze", {}) as Dictionary).get("fog", 0.0016))
		env.fog_light_color = Data.colour(_clarity("haze_color", null), Data.colour(LOOK.get("haze_color"), Color(0.96, 0.86, 0.7)))
	env.volumetric_fog_anisotropy = 0.55
	env.volumetric_fog_length = 160.0
	env.volumetric_fog_detail_spread = 2.5
	env.volumetric_fog_sky_affect = 0.0
	env.volumetric_fog_ambient_inject = 0.4
	# v3 owns the air by distance (look.json haze.fog, fog_far, fog_from, fog_to); main's own thinning stands otherwise.
	_air = look_one and v3()
	main.set("air_by_look", _air)
	_attrs = sky3d.camera_attributes as CameraAttributesPractical
	if _attrs == null:
		_attrs = CameraAttributesPractical.new()
		sky3d.camera_attributes = _attrs


## The tonemapper's range and the bounce light (look.json tonemap, gi; docs/research/quality-deep-dive.md #2): AgX's
## white and contrast (Godot 4.6+; the docs prefer AgX contrast to the adjustment's), so highlights are not capped grey
## at the wide zoom, and SDFGI's bounce (energy, Y scale 50/75/100: less of the olive ground bounced into everything).
## Keys left out keep main.gd's settings.
func _tonemap_and_bounce(env: Environment) -> void:
	var tm: Dictionary = LOOK.get("tonemap", {})
	if tm.has("agx_white"):
		env.tonemap_agx_white = float(tm["agx_white"])
	if tm.has("agx_contrast"):
		env.tonemap_agx_contrast = float(tm["agx_contrast"])
	# The glow (look.json glow; main.gd's 0.5 / 0.08 otherwise): its bloom glowed every pixel, a veil over the square.
	var gl: Dictionary = LOOK.get("glow", {})
	if gl.has("intensity"):
		env.glow_intensity = float(gl["intensity"])
	if gl.has("bloom"):
		env.glow_bloom = float(gl["bloom"])
	if gl.has("hdr_threshold"):
		env.glow_hdr_threshold = float(gl["hdr_threshold"])
	var gi: Dictionary = LOOK.get("gi", {})
	if gi.has("on") and not bool(gi["on"]):
		env.sdfgi_enabled = false
	if gi.has("energy"):
		env.sdfgi_energy = float(gi["energy"])
	if gi.has("y_scale"):
		env.sdfgi_y_scale = {50: Environment.SDFGI_Y_SCALE_50_PERCENT, 75: Environment.SDFGI_Y_SCALE_75_PERCENT}.get(int(gi["y_scale"]), Environment.SDFGI_Y_SCALE_100_PERCENT)


## A colour grade (a 33-slice LUT strip: red across a tile, green down it, blue by tile) as a 3D texture: the imported one, or, before
## Godot has imported a new strip (the v3 grade is made offline by tools/fit_look_lut.py), built from the PNG itself.
static func _lut(path: String) -> Texture3D:
	if path == "":
		return null
	if ResourceLoader.exists(path):
		var t = load(path)
		if t is Texture3D:
			return t
	var img := Image.load_from_file(ProjectSettings.globalize_path(path))
	if img == null or img.is_empty() or img.get_width() != img.get_height() * img.get_height():
		return null
	var n := img.get_height()
	img.convert(Image.FORMAT_RGB8)
	var slices: Array[Image] = []
	for k in n:
		slices.append(img.get_region(Rect2i(k * n, 0, n, n)))
	var tex := ImageTexture3D.new()
	tex.create(Image.FORMAT_RGB8, n, n, n, false, slices)
	return tex


## The morning hour when the sun stands `height` degrees above the horizon (look.json sun_elevation: a warm morning
## sun, shadows long but never swallowing the square): the sky's own clock and latitude decide it, never a sunset.
func _golden_hour(sky3d: Node, height: float) -> void:
	# Morning: from the camera's usual bearing (frame_town's 35°) the sun then
	# lights the faces of the houses; in the afternoon the town is backlit.
	var step := -0.1
	var t := 12.0
	while t > 6.0 and t < 18.0:
		sky3d.current_time = t
		var sun: DirectionalLight3D = sky3d.sun
		if rad_to_deg(asin(clampf(sun.global_basis.z.y, -1.0, 1.0))) <= height:
			break
		t += step


## The painted line and edge light (look.json outline, set under v3; scripts/outline.gdshader, built on EMBYR's
## and Leo Peltola's MIT post-process outlines): a thin warm-dark line round buildings and people where the depth
## jumps or a surface folds inward, and a soft warm light on the folds that turn outward (a ridge, a beam's corner),
## art target 01-town's bold painted edges. A 2x2 quad on the lens, drawn last over the scene's depth and normals.
func _add_outline() -> void:
	var o: Variant = LOOK.get("outline", {})
	if not (o is Dictionary) or not bool((o as Dictionary).get("on", false)) or main.rig == null:
		return
	var cam: Camera3D = main.rig.get("cam")
	if cam == null:
		return
	var mat := ShaderMaterial.new()
	mat.shader = load("res://scripts/outline.gdshader")
	mat.render_priority = Material.RENDER_PRIORITY_MAX
	for k in o:
		var val: Variant = o[k]
		if k == "on" or k == "_":
			continue
		if val is Array:
			var a: Array = val
			mat.set_shader_parameter(k, Color(float(a[0]), float(a[1]), float(a[2]), float(a[3]) if a.size() > 3 else 1.0))
		elif val is float or val is int:
			mat.set_shader_parameter(k, float(val))
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	quad.flip_faces = true
	var mi := MeshInstance3D.new()
	mi.name = "Outline"
	mi.mesh = quad
	mi.material_override = mat
	mi.extra_cull_margin = 16384.0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = Vector3(0.0, 0.0, -0.1)  # in front of the near plane, never culled with the lens looking down
	cam.add_child(mi)


## The fill (look.json fill; film's key and fill): a soft, shadowless light from over the camera's
## shoulder, so the walls the camera looks at are lit whichever way it faces the sun (batch 6: Kingsmere,
## framed into the sun, showed its street walls near black). Only its direction follows the camera.
func _add_fill() -> void:
	var f: Dictionary = LOOK.get("fill", {})
	if not bool(f.get("on", false)) or float(f.get("energy", 0.0)) <= 0.0:
		return
	_fill = DirectionalLight3D.new()
	_fill.name = "Fill"
	_fill.shadow_enabled = false
	_fill.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY  # no second sun in the sky
	_fill.light_specular = 0.0  # no glints off every wet stone facing the lens
	_fill.light_bake_mode = Light3D.BAKE_DISABLED  # nor a second bounce in the GI: the sun's is the bounce
	_fill.light_color = Data.colour(f.get("color"), Color(1.0, 0.94, 0.84))
	_fill_energy = float(f.get("energy", 0.0))
	_fill.light_energy = _fill_energy
	main.add_child(_fill)
	_aim_fill()


func _aim_fill() -> void:
	var f: Dictionary = LOOK.get("fill", {})
	var yaw: float = main.rig.yaw if main.rig else 0.0
	var el := deg_to_rad(float(f.get("elevation", 28.0)))
	var a := yaw - deg_to_rad(float(f.get("turn", 35.0)))  # the camera stands toward (sin yaw, cos yaw) from what it looks at
	var to_light := Vector3(sin(a) * cos(el), sin(el), cos(a) * cos(el))
	_fill.basis = Basis.looking_at(-to_light, Vector3.UP)
	# Day light only: it fades as the sun goes down (Sky3D dims its sun light with the sun's height).
	var sky3d: Node = main.sky3d
	var day := clampf(float(sky3d.sun.light_energy) / maxf(float(sky3d.sun_energy), 0.01), 0.0, 1.0)
	_fill.light_energy = _fill_energy * day


## A clarity value from look.json clarity when clarity is on, else the fallback.
func _clarity(key: String, fallback: Variant) -> Variant:
	var c: Variant = LOOK.get("clarity", {})
	return (c as Dictionary).get(key, fallback) if _clear and c is Dictionary else fallback




## Every frame on the one tick (ticker.gd): the light and lens follow the camera and the sun, and a film draws the
## realm with the same environment while the window's own 3D is off. Each write is gated on a change already.
func _enter_tree() -> void:
	Ticker.add(self, _process_timed)


## The main thread only applies (Mac 2026-12-03; look was 543 ms over 13821 frames in Kingsmere): the fill light and
## the lens's blur, haze and depth fog are all read from the camera's turn and distance, the sun and the graphics
## setting, so each is set again only when those changed; a still camera writes nothing to the renderer.
var _fill_sig: Array = []
var _air_sig: Array = []
func _process_timed(_delta: float) -> void:
	if _fill:
		var sky3d: Node = main.sky3d
		var fs: Array = [main.rig.yaw if main.rig else 0.0, sky3d.sun.light_energy if sky3d else 0.0, sky3d.sun_energy if sky3d else 0.0]
		if fs != _fill_sig:
			_fill_sig = fs
			_aim_fill()
	if _attrs == null or main.rig == null:
		return
	var sig: Array = [main.rig.distance, main.get("graphics_smooth"), main.get("sky3d")]
	if sig == _air_sig:
		return
	_air_sig = sig
	# Tilt-shift at town zoom: the town in focus, the near ground and the far
	# land softly out of it. It fades out as the camera pulls back to the realm.
	var d: float = main.rig.distance
	# Smooth graphics (Settings) go without the blur: a full-screen pass every frame.
	var town := 0.0 if main.get("graphics_smooth") else 1.0 - smoothstep(18.0, 30.0, d)
	_attrs.dof_blur_far_enabled = town > 0.0
	_attrs.dof_blur_near_enabled = town > 0.0 and not _clear  # clarity: never a smeared foreground
	_attrs.dof_blur_far_distance = d * (float(_clarity("farBlurFrom", 1.8)) if _clear else 1.25)
	_attrs.dof_blur_far_transition = d * 1.6
	_attrs.dof_blur_near_distance = d * 0.55
	_attrs.dof_blur_near_transition = d * 0.35
	_attrs.dof_blur_amount = (float(_clarity("farBlur", 0.02)) if _clear else 0.05) * town
	# The haze is for the far hills seen across the land; from high over the
	# realm the camera looks down through a hundred units of it and the whole
	# map goes grey, so it thins away as the camera pulls back.
	var near := lerpf(float(_clarity("hazeTown", 0.2)), 1.0, smoothstep(0.0, float(_clarity("hazeFull", 30.0)), d)) if _clear else 1.0
	var hz: Dictionary = LOOK.get("haze", {}) if _one else {}
	main.env.volumetric_fog_density = _haze * near * (1.0 - smoothstep(float(hz.get("fade_from", 30.0)), float(hz.get("fade_to", 70.0)), d))
	if _air:
		# Drawn back, the land recedes by depth (look.json haze.depth; WC3's and AoE2's far land fades into the air while
		# what the camera looks at stays clear): Godot's depth fog, clear to begin camera-distances past the lens and
		# rising to most by end, coming in between from and to. Below from, the depth fog thinned as the camera pulls
		# back (research #2: d16-30 read grey and hazy, highlights capped).
		# At town and army zoom the far land seen past the town fades into the haze too (Total War, Age of Empires IV: a
		# low view's horizon is soft blue-grey air, never the land's far rings stretched flat): the depth fog clear
		# to near_begin camera-distances, most (near_most) by near_end, eased into the drawn-back values between from
		# and to.
		var dp: Dictionary = hz.get("depth", {})
		var deep := smoothstep(float(dp.get("from", 45.0)), float(dp.get("to", 70.0)), d) if not dp.is_empty() else 0.0
		if not dp.is_empty() and (deep > 0.0 or float(dp.get("near_most", 0.0)) > 0.0):
			main.env.fog_mode = Environment.FOG_MODE_DEPTH
			main.env.fog_depth_begin = d * lerpf(float(dp.get("near_begin", 1.3)), float(dp.get("begin", 1.3)), deep)
			main.env.fog_depth_end = d * lerpf(float(dp.get("near_end", 5.0)), float(dp.get("end", 5.0)), deep)
			main.env.fog_depth_curve = float(dp.get("curve", 1.6))
			main.env.fog_density = lerpf(float(dp.get("near_most", 0.0)), float(dp.get("most", 0.45)), deep)
		else:
			main.env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
			main.env.fog_density = lerpf(float(hz.get("fog", 0.0012)), float(hz.get("fog_far", 0.00015)), smoothstep(float(hz.get("fog_from", 45.0)), float(hz.get("fog_to", 110.0)), d))
	_map_air_at(d)


## The air at the map's height (look.json map_air; target 02-realm: warm, bright land seen from high over the realm):
## between from and to (camera distance) the sky's share of the ambient light falls to sky_contribution (its blue
## sky light cast the land blue-green at the map zoom, group render g4: 0.17/0.36/0.29 against 02-realm's
## 0.24/0.37/0.16) and the haze warms to haze_color. Below from (the town and army views) nothing changes. Sky3D
## tweens to the contribution set here and keeps its own night boost.
var _map_air := -1.0
var _air_base := []  # [sky contribution, haze colour] as the look set them
func _map_air_at(d: float) -> void:
	var ma: Dictionary = LOOK.get("map_air", {}) if _one else {}
	var sky3d: Node = main.get("sky3d")
	if ma.is_empty() or sky3d == null:
		return
	if _air_base.is_empty():
		_air_base = [float(sky3d.sky_contribution), main.env.fog_light_color]
	var f := smoothstep(float(ma.get("from", 40.0)), float(ma.get("to", 60.0)), d)
	if absf(f - _map_air) < 0.02 and not (f == 0.0 and _map_air != 0.0) and not (f == 1.0 and _map_air != 1.0):
		return
	_map_air = f
	sky3d.sky_contribution = lerpf(float(_air_base[0]), float(ma.get("sky_contribution", 0.3)), f)
	main.env.fog_light_color = (_air_base[1] as Color).lerp(Data.colour(ma.get("haze_color"), _air_base[1]), f)


## The kit's materials, re-graded by name (data/look.json kit_tints): a copy of each with its colour
## multiplied by the tint, made once and shared, so every house of the kit wears the same earthy palette.
func _tint(n: Node) -> void:
	if n is MeshInstance3D:
		_tint_mesh(n as MeshInstance3D)


func _tint_all(n: Node) -> void:
	_tint(n)
	for c in n.get_children():
		_tint_all(c)


func _tint_mesh(mi: MeshInstance3D) -> void:
	var tints: Dictionary = LOOK.get("kit_tints", {})
	if mi.mesh == null or tints.is_empty():
		return
	for i in mi.mesh.get_surface_count():
		var m := mi.get_surface_override_material(i)
		if m == null:
			m = mi.mesh.surface_get_material(i)
		if not (m is BaseMaterial3D) or _tinted.values().has(m) or m.has_meta("graded"):
			continue  # a tiered kit house's wash, honey stone and timber are already its look (house_tiers.gd)
		var mat_name := String(m.resource_name)
		for key in tints:
			if mat_name.begins_with(String(key)):
				if not _tinted.has(m):
					var t: BaseMaterial3D = (m as BaseMaterial3D).duplicate()
					var a: Array = tints[key]
					t.albedo_color = t.albedo_color * Color(float(a[0]), float(a[1]), float(a[2]))
					_tinted[m] = t
				mi.set_surface_override_material(i, _tinted[m])
				break
