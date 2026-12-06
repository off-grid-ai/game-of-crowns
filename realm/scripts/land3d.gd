extends Node3D
const PerfTools := preload("res://scripts/perf_tools.gd")
## The land drawn by Terrain3D (TokisanGames, MIT): height-blended ground
## textures, rock that appears on its own on slopes, and detail that holds up
## close and far. The heights are the same ones the rest of the game asks for
## through terrain.height_at(), so towns, roads and people stay on the ground.

const LAYERS := ["grass", "dirt", "sand", "snow", "rock", "forest", "mud", "field", "dry_grass", "stony"]  # the order of terrain.tile_mix(): the town's trodden mud and ploughed soil among them; plains' dry grass and the hills' stony ground
const Awareness := preload("res://scripts/awareness.gd")  # the realm's rules as the bridge sends them (season length, bands)
const MUD := 6
const FIELD := 7

var land: Terrain3D
var _grass_tint := Color.WHITE  # the painted grass's own tint (ground.json layers.grass.tint), under the season's
const Data := preload("res://scripts/data.gd")


func build(terrain: Node3D, ground_layer: int) -> void:
	land = Terrain3D.new()
	land.name = "Terrain3D"
	land.free_editor_textures = false  # the layer textures stay with their assets (the set is read once a realm)
	# Nothing in the realm stands on physics (the camera and walkers read the
	# heights directly): no collision shapes rebuilt around the camera.
	land.set("collision_mode", 0)
	add_child(land)
	land.render_layers = 1 | ground_layer  # so painted roads and squares land on it
	land.vertex_spacing = 1.0
	land.region_size = Terrain3D.SIZE_256
	# Terrain3D draws the land in rings that coarsen away from the lens (each ring's
	# vertices twice as far apart). With its default 48-vertex rings, ground 25-50 units
	# off was drawn from points 2 units apart, so the low shore round a lake sagged under
	# the water's surface: a grey sheet of shallows over dry land, with the fields laid on
	# it reading as fields on the lake. Wider rings keep the fine detail out to the mid
	# zoom (realm/data/ground.json mesh; about 32 square units of dry land round Kingsmere
	# were drawn under the water at 2-unit spacing, 1.5 at half a unit).
	land.mesh_size = int(Data.num("ground", "mesh.size", 48))
	land.mesh_lods = int(Data.num("ground", "mesh.lods", 7))
	# The ground layers' textures, built ahead (tools/pack_ground.gd: the packed PNGs, imported VRAM-compressed with
	# mipmaps, and LAYER_SET, the set of them in LAYERS' order), read on Jobs' loader threads: the main thread only
	# hands the finished textures to Terrain3D. Decoding, converting, mipmapping and uploading them here was one 622 ms
	# frame at load (resume.land3d:layers, 2026-12-04).
	Jobs.request(LAYER_SET)
	while Jobs.status(LAYER_SET) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await PerfTools.next_frame(&"land3d:layers")
	var t_l := Time.get_ticks_usec()  # W17: resume.land3d:layers ~250 ms (gate r6 pan 46.5 s), its parts named for the probe
	var layer_set := Jobs.take(LAYER_SET) as Terrain3DAssets
	PerfTools.add("land3d.layers.take", Time.get_ticks_usec() - t_l)
	if layer_set == null:
		push_error("land3d: %s missing (run tools/pack_ground.gd, then --import)" % LAYER_SET)
	# Every layer handed to Terrain3D at once (set_texture_list): set one by one, each set rebuilt the whole texture
	# array, ten rebuilds of twenty 2K layers in one 3.4 s frame after Continue (2026-11-20).
	var list: Array[Terrain3DTextureAsset] = []
	for i in LAYERS.size():
		var ta := Terrain3DTextureAsset.new()
		ta.id = i
		ta.name = LAYERS[i]
		var packed: Terrain3DTextureAsset = layer_set.get_texture_asset(i) if layer_set else null
		if packed:
			ta.albedo_texture = packed.albedo_texture
			ta.normal_texture = packed.normal_texture
		# Each layer's tint and scale (realm/data/ground.json layers: the painted ground).
		ta.albedo_color = Color.WHITE  # the paint is final; a tint only where ground.json layers.<layer>.tint gives one
		var tint: Array = Data.value("ground", "layers.%s.tint" % LAYERS[i], [])
		if tint.size() == 3:
			ta.albedo_color = Color(float(tint[0]), float(tint[1]), float(tint[2]))
			if i == 0:
				_grass_tint = ta.albedo_color  # the season's colour goes over it (set_grass), never in its place
		ta.uv_scale = Data.num("ground", "layers.%s.scale" % LAYERS[i], 2.0)
		# Terrain3D's detiling turns and shifts each tile so the repeat never shows.
		if "detiling_rotation" in ta:
			ta.set("detiling_rotation", 0.3)
			ta.set("detiling_shift", 0.5)
		list.append(ta)
	t_l = Time.get_ticks_usec()
	land.assets.set_texture_list(list)
	PerfTools.add("land3d.layers.list", Time.get_ticks_usec() - t_l)
	t_l = Time.get_ticks_usec()
	var mat := land.material
	mat.world_background = Terrain3DMaterial.NONE
	mat.auto_shader_enabled = true
	# The auto shader shows its overlay on flat ground and its base on slopes.
	mat.set_shader_param("auto_base_texture", 4)
	mat.set_shader_param("auto_overlay_texture", 0)
	# Rock on the hills' and mountains' steep faces and high ground (ground.json auto.slope: higher, rock on gentler
	# slopes; auto.high: higher, rock lower down the mountains; WC3's cliff tiers, so the realm reads its shape).
	mat.set_shader_param("auto_slope", Data.num("ground", "auto.slope", 1.6) if terrain.land else 2.2)
	mat.set_shader_param("auto_height_reduction", Data.num("ground", "auto.high", 0.1))
	# How hard one ground gives way to the next (ground.json blend.sharpness; Terrain3D blends by each layer's painted
	# height, so at 0.87 the brightest, snow, snapped over at any share: g36's snow sheets with hard rims). WC3's
	# transitions are soft painted masks.
	mat.set_shader_param("blend_sharpness", Data.num("ground", "blend.sharpness", 0.87))
	# Terrain3D's own answers to a ground that looks like a carpet: textures
	# projected onto steep faces instead of stretched down them, broad patches
	# of colour and tone across the grass, and a second, larger texture scale
	# blended in with distance so the tiling never shows.
	# Smooth keeps the broad patches but not the two extra passes: projection and the second scale each read every
	# ground texture again, on every pixel of ground on screen (Mac 2026-11-15, the fps round: the land's shading was
	# the dearest part of the frame at play zoom, draw 16-26 ms on 3.6M triangles).
	var smooth: bool = terrain.get_parent().smooth_chosen() if terrain.get_parent().has_method("smooth_chosen") else true
	mat.projection_enabled = not smooth
	mat.macro_variation_enabled = true
	mat.dual_scaling_enabled = not smooth
	# The grass's grain coarser with distance (ground.json dual: near and far, game units from the lens where the second,
	# larger scale blends in; reduction, its size against the first). Terrain3D's 100-170 are metres; in our units the
	# camera never got that far, so the grain was one size near and far (Mac on g3's muster frame).
	var dual: Dictionary = Data.value("ground", "dual", {})
	for k in dual:
		if not String(k).begins_with("_"):
			mat.set_shader_param("dual_scale_" + String(k), float(dual[k]))
	mat.set_shader_param("macro_variation1", Color(0.78, 0.9, 0.7))  # lusher hollows
	mat.set_shader_param("macro_variation2", Color(1.0, 0.86, 0.7))  # drier, sun-burnt rises
	# The ground's broad hue tint (ground.json macro; research #3/#7: Anno's and AoE IV's big low-frequency tint over
	# every layer, WC3's varied green, not one olive): its two colours and the size of its patches, set over the
	# defaults above, painted ground or not (it was set only when painted, then overwritten by the line after).
	for k in [["a", "macro_variation1"], ["b", "macro_variation2"]]:
		var c: Array = Data.value("ground", "macro." + String(k[0]), [])
		if c.size() == 3:
			mat.set_shader_param(String(k[1]), Color(float(c[0]), float(c[1]), float(c[2])))
	if Data.value("ground", "macro.scale", null) != null:
		mat.set_shader_param("noise1_scale", Data.num("ground", "macro.scale", 0.04))  # Terrain3D's macro noise: lower is broader
	# The second, finer noise (macro.fine, Terrain3D's noise2_scale): its default patches are some 270 m across, wider
	# than the army camera sees, so the open country under a host read as one even lawn (g2 command and battle frames;
	# target 03-army: the ground varied within a company's width).
	if Data.value("ground", "macro.fine", null) != null:
		mat.set_shader_param("noise2_scale", Data.num("ground", "macro.fine", 0.076))
	if Data.value("ground", "macro.slope", null) != null:
		mat.set_shader_param("macro_variation_slope", Data.num("ground", "macro.slope", 0.333))
	PerfTools.add("land3d.layers.material", Time.get_ticks_usec() - t_l)
	t_l = Time.get_ticks_usec()
	_drape_atlas(mat, terrain)
	if mat.shader_override_enabled:  # the roads', streets' and fields' paint, drawn into the land's shader (W2)
		paint = GroundPaint.new()
		add_child(paint)
		paint.attach(mat, terrain.height_at)
	PerfTools.add("land3d.layers.drape", Time.get_ticks_usec() - t_l)
	# Winter's snow colour on the land (ground.json winter.snow; the light pass, 38f9f33d: the blown whites in the
	# square's stills were mostly the snow round it).
	var snow: Array = Data.value("ground", "winter.snow", [])
	if snow.size() == 3:
		mat.set_shader_param("snow_col", Color(float(snow[0]), float(snow[1]), float(snow[2])))
	# A mild winter's snow: in patches, whole on the high ground, thin where the town treads (ground.json winter).
	mat.set_shader_param("snow_patch", Data.num("ground", "winter.patch", 0.0))
	mat.set_shader_param("snow_patch_scale", Data.num("ground", "winter.patch_scale", 0.12))
	var high: Array = Data.value("ground", "winter.high", [2.5, 6.0])
	mat.set_shader_param("snow_high", Vector2(float(high[0]), float(high[1])))
	mat.set_shader_param("snow_trod", Data.num("ground", "winter.trod", 0.6))
	mat.set_shader_param("snow_field", Data.num("ground", "winter.field", 0.35))
	# The shore stays bare in winter (ground.json beach.snow: [none below, whole from], heights in game units).
	var shore: Array = Data.value("ground", "beach.snow", [-1.0, -1.0])
	mat.set_shader_param("snow_shore", Vector2(float(shore[0]), float(shore[1])))
	# The hills shaded from a low light below the map's height too (data/map.json relief.near; Mac on Kingsmere drawn
	# back, "flat land": WC3 and AoE2 read their rises from light and shade at play zoom, not only on the map).
	var rl: Array = Data.value("map", "relief.light", [-0.5, 0.7, -0.5])
	mat.set_shader_param("relief_near", Vector4(Data.num("map", "relief.near", 0.0), float(rl[0]), float(rl[1]), float(rl[2])))
	var w: int = terrain.width * int(terrain.TILE)
	var h: int = terrain.height * int(terrain.TILE)
	# Ground layers once per game unit; the eroded heightmap, where the realm has
	# one, at its full resolution (the layers are scaled up to match, unblended).
	var control: Image
	var heights: Image
	if terrain.land:
		heights = terrain.land
		land.vertex_spacing = 1.0 / terrain.land_per_unit
		# The ground's layers come from 1.2 million samples: worked out once for this land (on a background thread) and
		# kept (kept.gd 'land': the bake's copy ships), so a launch reads them back (build once, load only).
		# The starting towns' worn ground laid over them as the bake kept it (town_ground.gd), never painted again; then
		# the starting fields' ploughed soil (field_ground.gd), never ploughed again.
		var at := control_path(terrain)
		var key := String(terrain.land_key())
		var out := [null]
		var task := preload("res://scripts/perf_tools.gd").task("land3d", func(): out[0] = FieldGround.lay_control(key, preload("res://scripts/town_ground.gd").lay_control(key, _control_kept(at, terrain))))
		while not WorkerThreadPool.is_task_completed(task):
			await PerfTools.next_frame(&"land3d:140")
		WorkerThreadPool.wait_for_task_completion(task)
		control = out[0]
	else:
		heights = Image.create_empty(w, h, false, Image.FORMAT_RF)
		control = Image.create_empty(w, h, false, Image.FORMAT_RF)
		for z in h:
			for x in w:
				var y: float = terrain.height_at(x, z)
				heights.set_pixel(x, z, Color(y, 0, 0, 1))
				control.set_pixel(x, z, Color(_control(terrain._layers_at(x, z, y)), 0, 0, 1))
	# The ground is laid in whole regions; what of the last ones lies past the
	# realm's edge is deep sea floor, not flat ground standing out of the water.
	var rs := int(land.region_size)
	var pw := ceili(heights.get_width() / float(rs)) * rs
	var ph := ceili(heights.get_height() / float(rs)) * rs
	if pw != heights.get_width() or ph != heights.get_height():
		var deep := Image.create_empty(pw, ph, false, heights.get_format())
		deep.fill(Color(-3.2, 0, 0, 1))
		deep.blit_rect(heights, Rect2i(Vector2i.ZERO, heights.get_size()), Vector2i.ZERO)
		heights = deep
		var floor := Image.create_empty(pw, ph, false, control.get_format())
		floor.blit_rect(control, Rect2i(Vector2i.ZERO, control.get_size()), Vector2i.ZERO)
		control = floor
	land.data.import_images([heights, control, null], Vector3.ZERO, 0.0, 1.0)
	if terrain.land:
		PerfTools.read("land3d", land)  # the land's heights from its eroded heightmap file (the load inventory, perf_tools.gd)
	else:
		PerfTools.built("land3d", land)


## The ground's layer set, built ahead by tools/pack_ground.gd (Terrain3D's own texture assets, saved): each layer's two
## imported textures, in LAYERS' order. The game reads only this; nothing about the layers is built at run time.
const LAYER_SET := "res://assets/ground/terrain3d/layers.tres"
const Jobs := preload("res://scripts/jobs.gd")
const TownGround := preload("res://scripts/town_ground.gd")  # each baked town's ground, laid with the land


## A ground layer's two textures (albedo with height, normal with roughness), the one
## place their paths are decided: the game's ground and tools/ground_check.gd both ask here.
static func layer_textures(i: int) -> Array:
	# The photoscanned ground (assets/ground/pbr), packed for Terrain3D (tools/pack_ground.gd, ground.json layers.<layer>.scan).
	var d := "res://assets/ground/terrain3d/%s" % LAYERS[i]
	return [d + "-albedo-height.png", d + "-normal-rough.png"]


static var _beach_top: float = Data.num("ground", "beach.top", 0.02)
## The mountains' snow (ground.json peaks.snow: [from, full] in game units): it starts at from and lies whole at full,
## so the high ground reads as mountains from the drawn-back view (WC3's and AoE2's white-capped ranges).
static var _snow_band: Array = Data.value("ground", "peaks.snow", [6.2, 7.8])
## The ground laid at the waterline (ground.json beach.layer, a name in LAYERS): 02-realm's coasts are rock and shingle,
## not the bright sand bands round every shore in group render g3 (once the auto shader stopped painting them grass).
## A river's banks (ground.json rivers.bank: layer, a name in LAYERS, and strength, how much of it shows at the water's
## edge, fading out with rivers-mask.png's reach): bare earth along the water, so a river reads as a river from the
## mid zoom, not a dark line through the grass.
static var _bank_layer: int = maxi(0, LAYERS.find(String(Data.value("ground", "rivers.bank.layer", "dirt"))))
static var _bank_k: float = Data.num("ground", "rivers.bank.strength", 0.0)
static var _beach_layer: int = maxi(0, LAYERS.find(String(Data.value("ground", "beach.layer", "sand"))))


## Where the land's own ground layers are kept (before any town wore them: town_ground.gd keeps those beside them).
static func control_path(terrain: Node3D) -> String:
	return preload("res://scripts/kept.gd").path("land", "control_" + String(terrain.land_key()).md5_text().substr(0, 16), "bin")


## The ground for an eroded heightmap: sand at the waterline and below and snow on the high peaks from the land
## itself; elsewhere grass (rock on cliffs by the auto shader) with the terrain's own ground laid over it
## (terrain.tile_mix: Freeciv's terrain, blended across tiles, worn earth in patches through the grass).
## The land's ground layers (_control_from_land) read back from `at`, or worked out and kept there (any thread).
func _control_kept(at: String, terrain: Node3D) -> Image:
	var Kept := preload("res://scripts/kept.gd")
	if Kept.has(at):
		var d: Variant = bytes_to_var(FileAccess.get_file_as_bytes(at))
		if d is Array and (d as Array).size() == 3:
			var img := Image.create_from_data(int(d[0]), int(d[1]), false, Image.FORMAT_RF, d[2])
			if img and img.get_width() == terrain.land.get_width() and img.get_height() == terrain.land.get_height():
				PerfTools.read("land3d.control")  # the load inventory (perf_tools.gd)
				return img
	PerfTools.built("land3d.control")  # built at load, not read from the bake (tools/load_builds_probe.gd)
	var made := _control_from_land(terrain)
	Kept.keep_bytes(at, var_to_bytes([made.get_width(), made.get_height(), made.get_data()]))
	return made


func _control_from_land(terrain: Node3D) -> Image:
	var hm: Image = terrain.land
	var w := hm.get_width()
	var h := hm.get_height()
	var per: int = terrain.land_per_unit
	# Terrain3D switches base textures hard from vertex to vertex, which draws
	# stair-steps; overlays blend. So the ground is grass everywhere, with sand,
	# snow and the terrain's own ground laid over it at a blend that ramps smoothly.
	# The auto shader (rock on cliffs) replaces a pixel's own layers outright wherever its auto bit is set, so it is
	# set only where nothing is laid over the grass, or where the land is as steep as a cliff (ground.json auto.cliff:
	# the normal's height under which it is). Set everywhere until g2, it drew every open field, worn patch, plain's
	# dry grass and hill's stones as the one grass: an even lawn under the army (target 03-army: varied ground).
	var cliff := Data.num("ground", "auto.cliff", 0.9)
	var run := 2.0 / per  # units between the neighbours either side
	var over := func(layer: int, weight: float, steep: bool) -> float:
		var enc := Terrain3DUtil.enc_base(0)
		var bl := clampi(int(weight * 255.0), 0, 255)
		if bl > 0:
			enc |= Terrain3DUtil.enc_overlay(layer) | Terrain3DUtil.enc_blend(bl)
		if bl == 0 or steep:
			enc |= Terrain3DUtil.enc_auto(true)
		return Terrain3DUtil.as_float(enc)
	var out := Image.create_empty(w, h, false, Image.FORMAT_RF)
	# The snow's edge ragged by noise in height (ground.json peaks.ragged, game units; peaks.scale, its size a game
	# unit), so it lies in drifts on the peaks, never a shelf's flat sheet with a hard rim (g35: white paper patches).
	var drift := FastNoiseLite.new()
	drift.seed = 7
	drift.frequency = float(Data.num("ground", "peaks.scale", 0.2)) / per
	var ragged := float(Data.num("ground", "peaks.ragged", 1.2))
	for z in h:
		for x in w:
			var y := hm.get_pixel(x, z).r
			var gx := (hm.get_pixel(mini(x + 1, w - 1), z).r - hm.get_pixel(maxi(x - 1, 0), z).r) / run
			var gz := (hm.get_pixel(x, mini(z + 1, h - 1)).r - hm.get_pixel(x, maxi(z - 1, 0)).r) / run
			var steep := 1.0 / sqrt(1.0 + gx * gx + gz * gz) < cliff
			var v: float
			var sand := smoothstep(_beach_top, -0.12, y)  # a beach at the waterline (wider when painted), sand on the sea floor
			var bank: float = terrain.river_near((x + 0.5) / per, (z + 0.5) / per) * _bank_k if _bank_k > 0.0 else 0.0
			if sand > 0.02:
				v = over.call(_beach_layer, sand, steep)
			elif bank > 0.05:
				v = over.call(_bank_layer, minf(bank, 1.0), steep)  # a river's banks worn to earth (WC3's, AoE2's rivers run between bare banks)
			elif y + ragged > _snow_band[0] and _drifts(drift, x, z, y, ragged) > 0.02:
				v = over.call(3, _drifts(drift, x, z, y, ragged), steep)  # snow on the peaks (ground.json peaks.snow), in drifts
			else:
				# The terrain's own ground (terrain.tile_mix): its strongest layer laid over the grass.
				var mix: Array = terrain.tile_mix((x + 0.5) / per, (z + 0.5) / per)
				var top := 1
				for i in range(2, mix.size()):
					if mix[i] > mix[top]:
						top = i
				v = over.call(top, mix[top] / (mix[0] + mix[top] + 0.0001), steep)
			out.set_pixel(x, z, Color(v, 0, 0, 1))
	return out


## How much snow lies at a control-map pixel: the peaks' band (ground.json peaks.snow) at its height jittered by the drift noise.
static func _drifts(drift: FastNoiseLite, x: int, z: int, y: float, ragged: float) -> float:
	return smoothstep(float(_snow_band[0]), float(_snow_band[1]), y + drift.get_noise_2d(x, z) * ragged)


## A pixel of the control map: the two strongest ground layers and their blend.
## Where grass or forest floor leads, the auto shader decides grass or rock by slope.
func _control(weights: Array) -> float:
	var first := 0
	var second := 1
	for i in weights.size():
		if weights[i] > weights[first]:
			second = first
			first = i
		elif i != first and weights[i] > weights[second]:
			second = i
	var total: float = weights[first] + weights[second] + 0.0001
	var bits: int = Terrain3DUtil.enc_base(first) | Terrain3DUtil.enc_overlay(second) | Terrain3DUtil.enc_blend(int(255.0 * weights[second] / total))
	if first == 0 or first == 5:
		bits |= Terrain3DUtil.enc_auto(true)
	return Terrain3DUtil.as_float(bits)


## The season's colour for grass and open ground; in winter, snow settles
## over the land (SNOW_COVER, in Terrain3D's shader) in the first quarter of
## the winter and holds; it melts in the first quarter of the spring.
func set_grass(tint: Color, snow := false, settle := -1.0) -> void:
	tint *= _grass_tint  # the season over the painted grass's own tint (it replaced it: layers.grass.tint never showed)
	if settle < 0.0:
		settle = _settle()
	var ta: Terrain3DTextureAsset = land.assets.get_texture_asset(0)
	if ta == null:
		return
	if _snow_laid:
		create_tween().tween_property(ta, "albedo_color", tint, settle)
	else:
		ta.albedo_color = tint
	var goal := Data.num("ground", "winter.cover", 1.0) if snow else 0.0  # a mild winter's cover, not a full one
	if _snow_laid and is_equal_approx(goal, _snow_to):
		return
	_snow_to = goal
	if not _snow_laid:  # the realm opens in its season: the snow already lies, or doesn't
		_snow_laid = true
		_set_snow(goal)
		return
	if _snow_tween:
		_snow_tween.kill()
	_snow_tween = create_tween()
	_snow_tween.tween_method(_set_snow, _snow_now, goal, settle)


## When no settle is given: a quarter of the realm's season (main.gd passes the realm's own).
static func _settle() -> float:
	return maxf(2.0, Awareness.season_seconds / 4.0)
var _snow_now := 0.0
var _snow_to := 0.0
var _snow_laid := false
var _snow_tween: Tween


## How wet the ground is (0 dry, 1 soaked), settling over `settle` seconds.
var _wet_now := 0.0
func set_wet(v: float, settle := -1.0) -> void:
	if settle < 0.0:
		settle = _settle()
	if land == null:
		return
	var g: Array = preload("res://scripts/data.gd").value("weather", "ground", [0.5, 0.4])  # soaked ground's roughness, specular: wet reads darker and a little glossy, never white
	land.material.set_shader_param("wet_rough", float(g[0]))
	land.material.set_shader_param("wet_spec", float(g[1]))
	create_tween().tween_method(func(x: float):
		_wet_now = x
		land.material.set_shader_param("rain_wet", x), _wet_now, clampf(v, 0.0, 1.0), settle)


func _set_snow(v: float) -> void:
	_snow_now = v
	land.material.set_shader_param("snow_cover", v)
	var t := get_parent()
	if t and t.has_method("paint_snow"):
		t.paint_snow(v)  # the roads', squares' and paths' paint under it (terrain.gd paint)


## Winter's snow in Terrain3D's own shader (Terrain3D has no snow layer; its
## docs and its maintainer say to build on the shader). One even cover over
## all ground that faces up, from Terrain3D's own values: none on cliffs
## (w_normal), thinner on the town's trodden earth and ploughed fields (their
## ids in the control map, MUD and FIELD, each its own share) so the ruts and furrows show through
## as in Manor Lords, filling the ground's hollows first as it settles
## (the texture's height), and soft and matte where it lies.
const SNOW_UNIFORMS := """
global uniform float world_time;  // the realm's clock, stopped while paused (world_clock.gd)
uniform float rain_wet = 0.0;
uniform float snow_cover = 0.0;
uniform float snow_patch = 0.0;  // ground.json winter: patch, patch_scale, high, trod (set_grass)
uniform float snow_patch_scale = 0.12;
uniform vec2 snow_high = vec2(2.5, 6.0);
uniform float snow_trod = 0.6;
uniform float snow_field = 0.35;  // ground.json winter.field: ploughed soil's own thinning (its furrows show; the drift lies)
uniform vec3 snow_col : source_color = vec3(0.84, 0.86, 0.91);
uniform vec2 snow_shore = vec2(-1.0, -1.0);  // no snow below x, whole from y (game units of height; ground.json beach.snow)
uniform float rough_floor = 0.72;  // the dry land is matte: rock and grass never shinier than this
uniform float spec_cap = 0.35;
uniform float wet_rough = 0.5;  // soaked ground's roughness and specular (data/weather.json ground)
uniform float wet_spec = 0.4;
"""
## The dry land matte (batch 7 review #14: glossy white specular blobs on the far mountains): its roughness
## floored and its specular capped, before snow and rain set their own (wet ground still glints).
const MATTE := """
	roughness = max(roughness, rough_floor);
	specular = min(specular, spec_cap);
"""
const SNOW_COVER := """
	float snow_k = 0.0;
	if (snow_cover > 0.0) {
		float snow_up = smoothstep(0.62, 0.86, w_normal.y);
		// The trodden share, from Terrain3D's own blend over all four corners of the
		// cell (each corner's two ids by their weights), so the cover thins smoothly
		// toward a road instead of stepping where one corner's id changes.
		// The town's trodden earth (MUD) and the ploughed fields (FIELD) apart: the streets go dark, a field keeps its
		// drift with the furrows showing (2026-12-06: fields counted as trodden left every winter field bare).
		float trod = 0.0;
		float tilled = 0.0;
		for (int i = 0; i < 4; i++) {
			trod += (texture_ids[i].x == %d ? weights_id_0[i] : 0.0) + (texture_ids[i].y == %d ? weights_id_1[i] : 0.0);
			tilled += (texture_ids[i].x == %d ? weights_id_0[i] : 0.0) + (texture_ids[i].y == %d ? weights_id_1[i] : 0.0);
		}
		// A mild winter: snow in broad patches (a slow world-space field, so it lies in some hollows and fields
		// and not others), whole on the high ground, thin on the trodden earth.
		float ps = snow_patch_scale;
		float field = 0.5 + 0.5 * sin(v_vertex.x * ps + sin(v_vertex.z * ps * 0.7) * 2.1) * sin(v_vertex.z * ps * 1.3 + v_vertex.x * ps * 0.4);
		float lies = max(mix(1.0, smoothstep(0.3, 0.7, field), snow_patch), smoothstep(snow_high.x, snow_high.y, v_vertex.y));
		float depth = snow_cover * snow_up * lies * (1.0 - snow_trod * clamp(trod, 0.0, 1.0) - snow_field * clamp(tilled, 0.0, 1.0));
		depth *= smoothstep(snow_shore.x, snow_shore.y, v_vertex.y);  // the tide-washed shore stays bare (g10 crossing: a beach white as snow)
		float bump = mat.albedo_height.a;
		snow_k = smoothstep(bump * 0.6, bump * 0.6 + 0.3, depth);
		roughness = mix(roughness, 0.82, snow_k);
		specular = mix(specular, 0.3, snow_k);
		mat.normal_map_depth *= 1.0 - 0.55 * snow_k;
	}
""" % [MUD, MUD, FIELD, FIELD]
## The land's scars (terrain.politics.set_marks) in the same shader: burnt earth where
## men died or a town burned, ash grey-brown and charred darker at its frayed
## edge, broken up by the ground's own texture (its height), fading with the
## scar's age. Snow, laid after, covers it.
const SCAR_UNIFORMS := """
uniform sampler2D scar_tex : filter_nearest, repeat_disable;
uniform float scar_turn = 0.0;
uniform float scar_on = 0.0;
float scar_left(ivec2 c) {
	c = clamp(c, ivec2(0), ivec2(realm_size) - 1);
	vec4 m = texelFetch(scar_tex, c, 0);
	return m.b > 0.0 ? m.r * clamp(1.0 - (scar_turn - m.g) / m.b, 0.0, 1.0) : 0.0;
}
"""
const SCAR_ALBEDO := """
	if (scar_on > 0.5) {
		vec2 sg = v_vertex.xz / realm_tile - 0.5;
		ivec2 sb = ivec2(floor(sg));
		vec2 sf = smoothstep(0.0, 1.0, fract(sg));
		float sc = mix(mix(scar_left(sb), scar_left(sb + ivec2(1, 0)), sf.x), mix(scar_left(sb + ivec2(0, 1)), scar_left(sb + ivec2(1, 1)), sf.x), sf.y);
		if (sc > 0.0) {
			float sv = sc + (mat.albedo_height.a - 0.5) * 0.55 + (sin(v_vertex.x * 2.3 + sin(v_vertex.z * 1.7)) * 0.5) * 0.12;
			float burnt = smoothstep(0.22, 0.42, sv);
			float charred = burnt * (1.0 - smoothstep(0.42, 0.7, sv));
			float lum = dot(ALBEDO, vec3(0.299, 0.587, 0.114));
			vec3 ash = vec3(0.36, 0.33, 0.30) * (0.55 + 1.1 * lum);
			ALBEDO = mix(ALBEDO, ash, burnt * 0.9);
			ALBEDO = mix(ALBEDO, vec3(0.07, 0.06, 0.05) * (0.6 + lum), charred * 0.75);
		}
	}
"""
## Rain on the ground (weather_fx.gd, the weather's wetness): the earth sheens, a
## touch darker, where no snow lies over it.
const WET_GROUND := """
	if (rain_wet > 0.0) {
		float wet_k = rain_wet * (1.0 - snow_k);
		roughness = mix(roughness, wet_rough, wet_k);
		specular = mix(specular, wet_spec, wet_k);
	}
"""
## Snow with shape (batch 7 review #14: a flat, shadeless white plane): the ground's own texture shows
## faintly through it (its brightness and height), it lies in broad drifts across the land (world space,
## metres apart), and it stops a hair short of pure white so the sun's shading reads on it under the grade.
const SNOW_ALBEDO := "\n\tfloat snow_lum = dot(ALBEDO, vec3(0.299, 0.587, 0.114));\n\tfloat snow_drift = 0.5 + 0.5 * sin(v_vertex.x * 0.9 + sin(v_vertex.z * 0.7) * 1.7) * sin(v_vertex.z * 1.1 + v_vertex.x * 0.3);\n\tALBEDO = mix(ALBEDO, snow_col * (0.8 + 0.12 * mat.albedo_height.a + 0.08 * snow_drift) * mix(1.0, 0.75 + 0.5 * snow_lum, 0.35), snow_k * 0.94);"


## The painted ground (ground_paint.gd, W2): the roads, streets, squares and fields that were ~1,000 Godot Decals a
## town, read from the painter's clipmap (paint_tex: finest level first, each blending into the next over its last
## paint_edge of span) and laid over the land as the decals were, one after another: ALBEDO * (1 - a) + rgb. Each
## fades where the ground turns steep under it, as Decal.normal_fade did (ground.json paint.normal_fade, against the
## land's own normal, which is what Godot's decals read).
const GroundPaint := preload("res://scripts/ground_paint.gd")
var paint: Node  # the painter (ground_paint.gd), made with the land's shader
const PAINT_UNIFORMS := """
uniform sampler2D paint_tex[3] : filter_linear, repeat_disable;
uniform vec4 paint_rect[3];  // each level: xy its least world x/z, z 1 / its span
uniform float paint_on = 0.0;
uniform float paint_steep = 0.0;
uniform float paint_edge = 0.08;
"""
const PAINT_ALBEDO := """
	if (paint_on > 0.5) {
		vec4 pc = vec4(0.0);
		float pleft = 1.0;
		for (int pi = 0; pi < 3; pi++) {
			vec2 puv = (v_vertex.xz - paint_rect[pi].xy) * paint_rect[pi].z;
			float pw = clamp(min(min(puv.x, puv.y), min(1.0 - puv.x, 1.0 - puv.y)) / paint_edge, 0.0, 1.0) * pleft;
			pc += texture(paint_tex[pi], puv) * pw;
			pleft -= pw;
		}
		float pf = paint_steep > 0.0 ? smoothstep(paint_steep, 1.0, w_normal.y * 0.5 + 0.5) : 1.0;
		ALBEDO = ALBEDO * (1.0 - pc.a * pf) + pc.rgb * pf;
	}
"""


## The realm's atlas (assets/maps/atlas.png, Azgaar's map drawn from its own
## data by bridge/tools/make_atlas.sh) laid over the ground: Terrain3D's own
## shader, with one line added that blends toward the atlas by atlas_mix, which
## the camera raises as it pulls back. Up close the ground is the 3D ground;
## from across the realm it reads with a map's detail.
func _drape_atlas(mat: Terrain3DMaterial, terrain: Node3D) -> void:
	var atlas: Texture2D = load("res://assets/maps/atlas.png") if ResourceLoader.exists("res://assets/maps/atlas.png") else null
	if atlas == null:
		return
	mat.shader_override_enabled = true
	var sh: Shader = mat.shader_override
	if sh == null or not sh.code.contains("varying vec3 v_vertex;"):
		mat.shader_override_enabled = false
		return
	var code := sh.code.replace("varying vec3 v_vertex;", "varying vec3 v_vertex;\nuniform sampler2D atlas_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;\nuniform vec2 atlas_size = vec2(1.0);\nuniform float atlas_mix = 0.0;\n" + SNOW_UNIFORMS + REALM_UNIFORMS + SCAR_UNIFORMS + PAINT_UNIFORMS)
	# The snow, worked out where Terrain3D sets its roughness and specular, before it applies them.
	code = code.replace("\t// Apply PBR", MATTE + SNOW_COVER + WET_GROUND + "\n\t// Apply PBR")
	var at := code.find("ALBEDO = ")
	var end := code.find("\n", at)
	# The atlas under the snow, never over it: a summer-green painted map laid over the season turned winter's land
	# green as the camera drew back (fps5, Mac: "in between I saw it turn green").
	# The painted ground last of all, over everything the land drew (where Godot laid its decals: after the material).
	code = code.insert(end, SCAR_ALBEDO + "\n\tif (atlas_mix > 0.0) { ALBEDO = mix(ALBEDO, texture(atlas_tex, v_vertex.xz / atlas_size).rgb, atlas_mix); }" + SNOW_ALBEDO + REALM_WASH + PAINT_ALBEDO)
	var drape := Shader.new()
	drape.code = code
	mat.shader_override = drape
	mat.set_shader_param("atlas_tex", atlas)
	mat.set_shader_param("atlas_size", Vector2(terrain.width * terrain.TILE, terrain.height * terrain.TILE))
	mat.set_shader_param("realm_size", Vector2(terrain.width, terrain.height))
	mat.set_shader_param("realm_tile", float(terrain.TILE))


# --- the houses' land: each house's colour washed over what it holds ----------

## Freeciv's owner layer on the ground, in the same shader: each house's land
## takes its colour at the land's own brightness (the minimap's colour, the
## ground still showing through), fading into the next house's across a tile,
## with no outline between houses at peace; a line only where their dealings mark
## the seam (red where they are at war) and a vassal's thin seam, the same few
## pixels wide at every zoom, on a smooth contour between tiles. When land changes hands the new
## colour floods out from each changed patch (flood_at, in tiles) over the old
## (realm_prev). realm_tex: rgb = colour, a = owner id / 64.
const REALM_UNIFORMS := """
uniform sampler2D realm_tex : filter_nearest, repeat_disable;
uniform sampler2D realm_prev : filter_nearest, repeat_disable;
uniform sampler2D war_tex : filter_nearest, repeat_disable;
uniform vec2 realm_size = vec2(1.0);
uniform float realm_tile = 4.0;
uniform vec2 flood_at[8];
uniform int flood_n = 0;
uniform float flood_r = 100000.0;
uniform float realm_on = 0.0;
// The political map (data/look.json politics; terrain.politics.set_realm): per owner id, how firm its hold (0..1)
// and the colour of the house it is slipping toward (black: none).
uniform float politics = 0.0;
uniform float hold[64];
uniform vec3 lean[64];
uniform vec4 pol_k = vec4(0.18, 0.38, 0.6, 0.4);  // wash.mid, wash.realm, wash.bright, stripes_below
uniform vec4 pol_b = vec4(0.0, 3.0, 1.4, 0.0);  // unused, border_px (a marked seam's width), stripe_width, unused
uniform vec4 pol_z = vec4(12.0, 24.0, 40.0, 0.0);  // wash.from, wash.mid_at, wash.realm_at: the camera's height over the ground; unused
uniform vec4 relief = vec4(0.0, -0.5, 0.7, -0.5);  // the land's relief at the map's height (data/map.json relief): strength, the light it is shaded from
uniform vec4 relief_near = vec4(0.0, -0.5, 0.7, -0.5);  // the same below the map's height (data/map.json relief.near): strength, light
uniform vec4 pol_l = vec4(9.0, 22.0, 0.22, 0.55);  // line_from, line_to (camera height where borders fade in), soft (the painted band's width, tile share), crisp (the fine line's share)
uniform float pol_vassal = 0.35;  // a vassal's border with its liege (both in the liege's colour): the line's width as a share of a realm's (look.json politics.vassal_line)
float flood_d(vec2 t) {
	float d = 100000.0;
	for (int i = 0; i < flood_n; i++) d = min(d, distance(t, flood_at[i]));
	return d;
}
vec4 realm_owner(ivec2 c) {
	c = clamp(c, ivec2(0), ivec2(realm_size) - 1);
	if (flood_n > 0 && flood_d(vec2(c) + 0.5) > flood_r) return texelFetch(realm_prev, c, 0);
	return texelFetch(realm_tex, c, 0);
}
"""
const REALM_WASH := """
	// The land's relief at the map's height (data/map.json relief; target 02-realm: hills and mountains stand out):
	// each slope shaded from a low light, as a painted map draws its hills; flat ground keeps its colour.
	float relief_zoom = smoothstep(pol_l.x, pol_l.y, CAMERA_POSITION_WORLD.y - v_vertex.y);
	float relief_lit = dot(normalize(w_normal), normalize(relief.yzw));
	ALBEDO *= mix(1.0, clamp(0.3 + relief_lit * 0.99, 0.5, 1.3), relief.x * relief_zoom);
	float near_lit = dot(normalize(w_normal), normalize(relief_near.yzw));
	ALBEDO *= mix(1.0, clamp(0.3 + near_lit * 0.99, 0.5, 1.3), relief_near.x * (1.0 - relief_zoom));
	if (realm_on > 0.5) {
		vec2 rt = v_vertex.xz / realm_tile;
		vec2 rg = rt - 0.5;
		ivec2 rb = ivec2(floor(rg));
		vec2 rw = fract(rg);
		// The four tiles round this spot, each fetched once.
		ivec2 cs[4] = {rb, rb + ivec2(1, 0), rb + ivec2(0, 1), rb + ivec2(1, 1)};
		vec4 o[4] = {realm_owner(cs[0]), realm_owner(cs[1]), realm_owner(cs[2]), realm_owner(cs[3])};
		float w[4] = {(1.0 - rw.x) * (1.0 - rw.y), rw.x * (1.0 - rw.y), (1.0 - rw.x) * rw.y, rw.x * rw.y};
		// Who holds this spot: the house with most weight among the four (a smooth contour, not tile steps).
		int best = 0;
		float lead = -1.0;
		int other = -1;
		for (int i = 0; i < 4; i++) {
			float sc = 0.0;
			for (int j = 0; j < 4; j++) sc += abs(o[i].a - o[j].a) < 0.001 ? w[j] : 0.0;
			if (sc > lead) { lead = sc; best = i; }
		}
		// A border only between two holders: water and unheld ground (alpha 0) never make one, so no line is drawn
		// along a shore (g38: a house's line round the lake inside its land; 02-realm: borders run on land only).
		for (int i = 0; i < 4; i++) if (abs(o[i].a - o[best].a) > 0.001 && o[i].a > 0.0 && o[best].a > 0.0) other = i;
		vec4 own = o[best];
		// The tint's colour, mixed from the four tiles' holders by their weight (Total War's campaign tint, CK3's realm
		// map mode: one house's colour fades into the next across a tile, no step, no outline), and how much of the
		// spot is held at all (cov: the tint fades out toward water and unheld ground the same way).
		vec3 mixc = vec3(0.0);
		float cov = 0.0;
		int bo = -1;
		float bw = -1.0;
		for (int i = 0; i < 4; i++) if (o[i].a > 0.0) { mixc += o[i].rgb * w[i]; cov += w[i]; if (w[i] > bw) { bw = w[i]; bo = i; } }
		vec4 town = own.a > 0.0 ? own : (bo >= 0 ? o[bo] : own);  // whose hold and lean the tint reads
		vec3 trgb = cov > 0.0 ? mixc / cov : own.rgb;
		// The house's colour at full value (its brightest channel 1): the wash multiplies the land by it.
		vec3 vfull = trgb / max(max(trgb.r, trgb.g), max(trgb.b, 0.05));
		// The border: a few pixels wide at any zoom, where the leading house barely leads.
		float px = max(fwidth(rt.x), fwidth(rt.y));
		float gap = lead - 0.5;
		float edge = other >= 0 ? 1.0 - smoothstep(px * 1.2, px * 2.6 + 0.01, gap) : 0.0;
		if (politics > 0.5 && other >= 0) edge = 1.0 - smoothstep(px * pol_b.y * 0.5, px * pol_b.y + 0.01, gap);  // a crisp, bolder line
		// A vassal's land wears its liege's colour (political_overlay.gd): where two holders share one colour the seam is
		// within one realm, drawn as a thin inner line, no band, glow or keyline (CK3's vassal borders inside a realm).
		bool kin = other >= 0 && own.a > 0.0 && o[other].a > 0.0 && distance(o[other].rgb, own.rgb) < 0.004;
		if (kin) edge = 1.0 - smoothstep(px * pol_b.y * pol_vassal * 0.5, px * pol_b.y * pol_vassal + 0.01, gap);
		// The two houses' standing across this border (terrain.politics.set_realm): r war, g truce, b sworn.
		vec4 sa = texelFetch(war_tex, clamp(cs[best], ivec2(0), ivec2(realm_size) - 1), 0);
		vec4 sb = other >= 0 ? texelFetch(war_tex, clamp(cs[other], ivec2(0), ivec2(realm_size) - 1), 0) : vec4(0.0);
		bool both = other >= 0 && own.a > 0.0 && o[other].a > 0.0;
		bool at_war = both && sa.r > 0.5 && sb.r > 0.5;
		bool truce = both && !at_war && sa.g > 0.5 && sb.g > 0.5;
		bool sworn = other >= 0 && own.a > 0.0 && sa.b > 0.5;
		// The houses' schemes on the same seam (terrain.politics.set_realm SCHEME, in alpha): an
		// envoy's road (a silver dash moving along it), a revealed pact (a faint dark
		// line), a marriage (the two houses' colours in turn).
		bool envoy = both && !at_war && abs(sa.a - 0.75) < 0.1 && abs(sb.a - 0.75) < 0.1;
		bool pact = both && !at_war && abs(sa.a - 0.5) < 0.1 && abs(sb.a - 0.5) < 0.1;
		bool wed = both && !at_war && abs(sa.a - 0.25) < 0.1 && abs(sb.a - 0.25) < 0.1;
		float front = flood_n > 0 ? exp(-abs(flood_d(rt) - flood_r) * 2.0) : 0.0;
		if (cov > 0.0) {
			// Just tinted colour (Mac): a light wash multiplied over the land's own colours, never paint over them, so
			// grass stays grass and snow white-grey (Total War's campaign map, CK3's realm mode). The house's colour at
			// full value (its brightest channel 1), so the wash only takes away. None at town zoom; a light wash at mid
			// zoom (look.json politics.wash.mid); stronger only at the realm zoom (wash.realm); by the camera's height.
			float lum = dot(ALBEDO, vec3(0.299, 0.587, 0.114));
			vec3 col = vfull;
			float hd = 1.0;
			if (politics > 0.5) {
				// The house's colour as strong as its hold; land slipping away striped in the colour of the house it leans to.
				int oid = clamp(int(round(town.a * 64.0)) - 1, 0, 63);
				hd = hold[oid];
				vec3 ln = lean[oid];
				if (hd < pol_k.w && dot(ln, vec3(1.0)) > 0.01) {
					float st = step(0.5, fract((rt.x - rt.y) / max(pol_b.z, 0.1)));
					col = mix(col, ln / max(max(ln.r, ln.g), max(ln.b, 0.05)), st);
					hd = max(hd, 0.6);  // the stripes themselves are the reading: drawn clearly
				}
			}
			float high = CAMERA_POSITION_WORLD.y - v_vertex.y;
			float k = smoothstep(pol_z.x, pol_z.y, high) * pol_k.x + smoothstep(pol_z.y, pol_z.z, high) * (pol_k.y - pol_k.x);
			// Snow and pale fields take no more than the grass: bright ground's share eases down (wash.bright).
			k *= hd * mix(1.0, pol_k.z, smoothstep(0.35, 0.75, lum));
			k += front * 0.3 * smoothstep(pol_z.x, pol_z.y, high);
			ALBEDO *= mix(vec3(1.0), col, clamp(k * cov, 0.0, 0.6));
		}
		// War: red. A truce: muted gold, dashed (held, not settled). Sworn to the crown:
		// a fine crown-gold edge. Otherwise the house's own colour, darkened.
		vec3 line = at_war ? vec3(0.85, 0.12, 0.1) : truce ? vec3(0.62, 0.52, 0.3) : sworn ? vec3(0.79, 0.66, 0.35) : (own.a > 0.0 ? own.rgb * 0.4 : vec3(0.1));
		float dash = truce ? step(0.45, fract((rt.x + rt.y) * 2.5)) : 1.0;
		float strength = 0.9;
		if (envoy) { line = vec3(0.86, 0.86, 0.9); dash = step(0.5, fract((rt.x + rt.y) * 2.0 - world_time * 0.6)); }
		else if (pact) { line = vec3(0.22, 0.12, 0.3); strength = 0.5; }
		else if (wed) { line = step(0.5, fract((rt.x + rt.y) * 1.5)) > 0.5 ? own.rgb : o[other].rgb; }
		// No outline between two houses at peace (Mac: "we dont need the outlines, just tinted colour"): a line only where
		// the houses' dealings mark the seam (war, truce, an oath, a scheme) and a vassal's thin seam inside a realm.
		bool marked = at_war || truce || sworn || envoy || pact || wed || kin;
		// Never on the ground at roof or town height (the ground stays ground, Warcraft III); fading in as
		// the lens rises, and drawn as a painted border, a soft brush band under a finer line, not a hard rule.
		float line_zoom = smoothstep(pol_l.x, pol_l.y, CAMERA_POSITION_WORLD.y - v_vertex.y);
		float soft = other >= 0 ? 1.0 - smoothstep(0.0, pol_l.z, gap) : 0.0;
		float paint = marked ? max(edge * pol_l.w, soft * soft * (1.0 - pol_l.w)) * (kin ? 0.75 : 1.0) : 0.0;
		ALBEDO = mix(ALBEDO, line, paint * strength * dash * line_zoom);
	}
"""
var _flood_t := -1.0  # seconds into a flood; -1: none running
var _flood_reach := 0.0  # tiles from where it began to the farthest land that changed
var _floods: Array = []  # floods waiting their turn: [realm, prev, war, {at, reach}]


## The houses' land as the realm reports it (terrain.gd builds the textures).
## flood: {at: PackedVector2Array of tiles, reach: tiles} to flood it out from
## there, or {} to show it at once. A flood that comes while one is crossing the
## land waits for it to finish, so nothing pops.
func set_realm(realm: Texture2D, prev: Texture2D, war: Texture2D, flood: Dictionary) -> void:
	if land == null:
		return
	if _flood_t >= 0.0 and not flood.is_empty():
		_floods.append([realm, prev, war, flood])
		return
	if _flood_t >= 0.0:
		_floods.append([realm, realm, war, {}])
		return
	_show_realm(realm, prev, war, flood)


func _show_realm(realm: Texture2D, prev: Texture2D, war: Texture2D, flood: Dictionary) -> void:
	var mat: Terrain3DMaterial = land.material
	mat.set_shader_param("realm_tex", realm)
	mat.set_shader_param("realm_prev", prev if not flood.is_empty() else realm)
	mat.set_shader_param("war_tex", war)
	mat.set_shader_param("realm_on", 1.0)
	if flood.is_empty():
		mat.set_shader_param("flood_n", 0)
		mat.set_shader_param("flood_r", 100000.0)
		_flood_t = -1.0
	else:
		mat.set_shader_param("flood_at", flood["at"])
		mat.set_shader_param("flood_n", (flood["at"] as PackedVector2Array).size())
		mat.set_shader_param("flood_r", 0.0)
		_flood_reach = float(flood["reach"]) + 2.0
		_flood_t = 0.0


## The political map's per-house numbers (terrain.politics.set_realm): hold and lean by owner id, and the knobs.
func set_politics(on: bool, hold: PackedFloat32Array, lean: PackedVector3Array, k: Vector4, b: Vector4, z: Vector4, l: Vector4, r: Vector4) -> void:
	if land == null:
		return
	var mat: Terrain3DMaterial = land.material
	mat.set_shader_param("politics", 1.0 if on else 0.0)
	mat.set_shader_param("hold", hold)
	mat.set_shader_param("lean", lean)
	mat.set_shader_param("pol_k", k)
	mat.set_shader_param("pol_b", b)
	mat.set_shader_param("pol_z", z)
	mat.set_shader_param("pol_l", l)
	mat.set_shader_param("pol_vassal", Data.num("look", "politics.vassal_line", 0.35))
	mat.set_shader_param("relief", r)


## The scars as terrain.politics.set_marks drew them, and the season it is now.
func set_scars(tex: Texture2D, turn: int) -> void:
	if land == null:
		return
	var mat: Terrain3DMaterial = land.material
	mat.set_shader_param("scar_tex", tex)
	mat.set_shader_param("scar_turn", float(turn))
	mat.set_shader_param("scar_on", 1.0)




static var FLOOD_S: float = preload("res://scripts/data.gd").num("map", "flood_seconds", 1.5)  # how long new land takes to fill with its new colour


## Each frame, timed for the frame-cost probe (perf_tools.gd, GOC_PERF_PROBE=1; off in play).
func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var pt := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("land3d", Time.get_ticks_usec() - pt)


func _process_timed(delta: float) -> void:
	if _flood_t < 0.0 or land == null:
		return
	_flood_t += delta
	var k := clampf(_flood_t / FLOOD_S, 0.0, 1.0)
	land.material.set_shader_param("flood_r", _flood_reach * (1.0 - pow(1.0 - k, 2.0)))
	if k >= 1.0:
		# Done: the flood's loop leaves the shader, and the next waiting flood begins.
		_flood_t = -1.0
		land.material.set_shader_param("flood_n", 0)
		# An instant change shows and the queue goes on; a flood plays and waits its turn.
		while not _floods.is_empty() and _flood_t < 0.0:
			var f: Array = _floods.pop_front()
			_show_realm(f[0], f[1], f[2], f[3])


var _atlas_mix := -1.0
func set_atlas_mix(v: float) -> void:
	# Only when it really changes: setting a value on Terrain3D's material every
	# frame is far from free, and the camera usually holds still.
	if land and absf(v - _atlas_mix) > 0.002:
		_atlas_mix = v
		land.material.set_shader_param("atlas_mix", v)


## Plants on the ground through Terrain3D's own instancer: `lods` are the
## plant's meshes from finest to coarsest, `ranges` how far each is drawn (the
## last is where it disappears), and only the first `shadow_lods` cast shadows.
## The instancer culls and swaps detail by ground cell. Returns its mesh id.
func plant(lods: Array, ranges: Array, shadow_lods: int, xfs: Array) -> int:
	var root := Node3D.new()
	for i in lods.size():
		var mi := MeshInstance3D.new()
		mi.name = "LOD%d" % i  # how Terrain3D finds each detail level
		mi.mesh = lods[i]
		root.add_child(mi)
		mi.owner = root
	var scene := PackedScene.new()
	scene.pack(root)
	root.free()
	var asset := Terrain3DMeshAsset.new()
	asset.scene_file = scene
	for i in ranges.size():
		asset.set_lod_range(i, float(ranges[i]))
	asset.last_lod = lods.size() - 1
	asset.last_shadow_lod = shadow_lods - 1
	asset.cast_shadows = RenderingServer.SHADOW_CASTING_SETTING_ON if shadow_lods > 0 else RenderingServer.SHADOW_CASTING_SETTING_OFF
	var id := land.assets.get_mesh_count()
	land.assets.set_mesh_asset(id, asset)
	var typed: Array[Transform3D] = []
	typed.assign(xfs)
	land.instancer.add_transforms(id, typed, PackedColorArray(), false)
	land.instancer.update_mmis(id)
	return id


## Trodden mud painted into Terrain3D's own ground (its control map), solid at
## the heart and blending out to the land around it at a ragged edge, as the
## ground round a square or a gate wears. Drawn at the next commit_grading.
func paint_mud(at: Vector3, r: float, seed: int) -> void:
	var noise := FastNoiseLite.new()
	noise.seed = seed
	noise.frequency = 2.0
	var step := land.vertex_spacing
	var reach := r * 1.35
	var x := at.x - reach
	while x <= at.x + reach:
		var z := at.z - reach
		while z <= at.z + reach:
			var p := Vector3(x, 0.0, z)
			var d := Vector2(x - at.x, z - at.z).length() / (r * (0.85 + 0.3 * noise.get_noise_2d(x, z)))
			if d < 1.0 and land.data.has_regionp(p):
				land.data.set_control_auto(p, false)
				TownGround.note_worn(p, step)  # the marking town's own mud (town_ground.gd: kept as its ground by the bake)
				if d < 0.7:
					land.data.set_control_base_id(p, MUD)
					land.data.set_control_blend(p, 0.0)
				else:
					# The worn edge: the land shows through the mud. Never weaker mud than is there already: the
					# next stamp's edge took back the last one's mud, so a yard stamped in a grid of overlapping
					# patches (the bailey, round 5) came out mostly grass.
					var edge := 1.0 - (d - 0.7) / 0.3
					if land.data.get_control_base_id(p) == MUD and land.data.get_control_blend(p) <= 0.0:
						z += step
						continue
					if land.data.get_control_overlay_id(p) == MUD and land.data.get_control_blend(p) >= edge:
						z += step
						continue
					land.data.set_control_overlay_id(p, MUD)
					land.data.set_control_blend(p, edge)
			z += step
		x += step


## A ploughed plot painted into Terrain3D's ground: `size` across and along,
## turned by `yaw`, its edge worn soft into the land around it.
## How far a strip's ploughed soil fades into the grass round it (land_use.json fields.soil_feather, game units; was 0.12:
## g33 landuse, hard-edged blocks).
static var _soil_feather: float = maxf(0.05, Data.num("land_use", "fields.soil_feather", 0.12))


const FieldGround := preload("res://scripts/field_ground.gd")  # the starting fields' soil, kept by the bake, laid here with the land


func paint_field(at: Vector3, size: Vector2, yaw: float) -> void:
	var b := Basis(Vector3.UP, -yaw)
	var step := land.vertex_spacing
	var reach := size.length() * 0.5 + _soil_feather + 0.1
	_soiled(at, reach)
	var x := at.x - reach
	while x <= at.x + reach:
		var z := at.z - reach
		while z <= at.z + reach:
			var p := Vector3(x, 0.0, z)
			var l := b * (p - Vector3(at.x, 0.0, at.z))
			var out := maxf(absf(l.x) - size.x * 0.5, absf(l.z) - size.y * 0.5)
			if out < _soil_feather and land.data.has_regionp(p):  # off the land: nothing to plough
				FieldGround.note(p, step)  # the ploughing tile's own soil, for the bake to keep (field_ground.gd)
				land.data.set_control_auto(p, false)
				land.data.set_control_overlay_id(p, FIELD)
				land.data.set_control_blend(p, clampf(1.0 - out / _soil_feather, 0.0, 1.0) if out > 0.0 else 1.0)
			z += step
		x += step


var _soil_regions: Array = []  # the regions whose soil changed since the ground last took it


## The regions a field `reach` round `at` lies in, marked for the ground to take their new soil: once, after this
## frame's painting, and only those regions' control maps (one upload, never the realm's maps per field: run 3's
## 'timeout waiting for fence' in land_use._lay).
func _soiled(at: Vector3, reach: float) -> void:
	if _soil_regions.is_empty():
		_upload_soil.call_deferred()
	for c in [Vector3(-1, 0, -1), Vector3(1, 0, -1), Vector3(-1, 0, 1), Vector3(1, 0, 1)]:
		var r = land.data.get_regionp(at + c * reach)
		if r and not _soil_regions.has(r):
			r.set_edited(true)
			_soil_regions.append(r)


func _upload_soil() -> void:
	if land and not _soil_regions.is_empty():
		var t0 := Time.get_ticks_usec()
		land.data.update_maps(Terrain3DRegion.TYPE_CONTROL, false, false)
		PerfTools.add("land3d.upload_soil", Time.get_ticks_usec() - t0)  # a deferred call: 'process_frame listeners' (GOC_PERF_PROBE)
	for r in _soil_regions:
		r.set_edited(false)
	_soil_regions = []


## Ploughed soil taken back out of the ground (land_use.gd: a tile no longer worked, or worked another way): the
## ground under the field goes back to the land's own layers.
func unpaint_field(at: Vector3, size: Vector2, yaw: float) -> void:
	var b := Basis(Vector3.UP, -yaw)
	var step := land.vertex_spacing
	var reach := size.length() * 0.5 + 0.2
	_soiled(at, reach)
	var x := at.x - reach
	while x <= at.x + reach:
		var z := at.z - reach
		while z <= at.z + reach:
			var p := Vector3(x, 0.0, z)
			var l := b * (p - Vector3(at.x, 0.0, at.z))
			if maxf(absf(l.x) - size.x * 0.5, absf(l.z) - size.y * 0.5) < 0.12 and land.data.has_regionp(p):
				land.data.set_control_auto(p, true)
				land.data.set_control_blend(p, 0.0)
			z += step
		x += step

