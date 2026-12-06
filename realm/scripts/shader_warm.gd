extends Node
## ShaderWarm: every material variant the game draws, drawn once behind the loading card so its shaders and pipelines
## are compiled before play, not on the first frame a fire, a crowd or a banner comes on screen (P5, 2026-12-05: the
## first sight of each was a hitch). It reads shaders only (small text); no models, no textures (assets.gd owns those).
##
##   preload("res://scripts/shader_warm.gd").start(main)    ## at boot: returns at once; waits for the camera, draws, frees itself
##   preload("res://scripts/shader_warm.gd").season(main)   ## once the realm stands behind the card (intro.gd): the seasons' passes
##
## Each material is drawn as a tiny quad (plain mesh) and as a one-copy streamed batch from the one drawer (bulk.gd
## stream: colours + custom data on), since the game draws both ways (batch.gd, bulk.gd). They sit a hand's breadth in
## front of the camera, a few pixels each, lit and casting shadows so the depth, colour and shadow passes all compile;
## the card (layer 128) covers them. The canvas shaders go on a layer just under the card. Godot's shader and pipeline
## caches (project.godot) keep the result on disk, so the next launch skips the compiles altogether.
##
## What it warms (H7, build 10, 2026-12-06):
## - the game's own shaders and the StandardMaterial3D flag sets it builds in code (FLAG_SETS);
## - the imported models' own material variants (data/shader_variants.json, baked by tools/shader_variants_bake.gd from
##   every model the game loads, the code's own changes to them included): a BaseMaterial3D's shader is keyed by its
##   flags, features and modes, never its colours or textures, so one textureless material per key compiles it;
## - the seasons' passes (season): snow_leaf as the next pass on every leaf material (terrain.gd _leaf_snow) and the
##   weather's overlay on the towns' buildings (weather_fx.gd), each drawn over one mesh of every vertex make the realm
##   has, since Godot's pipeline is keyed by the shader and the mesh's vertex format together. The first winter, or the
##   first rain, then compiles nothing (tools/season_warm_probe.sh counts it).
## The warmed materials are held for the session (held): a BaseMaterial3D frees its shader when its last user goes, so
## freed after the warm-up, the same variant was compiled again at first sight.

const PerfTools := preload("res://scripts/perf_tools.gd")
const Bulk := preload("res://scripts/bulk.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Forest := preload("res://scripts/forest.gd")

## The game's own shaders and the addons' it draws in play (Sky3D's sky/fog compile with the environment at boot).
const SHADERS := [
	"res://scripts/army_banner.gdshader", "res://scripts/army_bar.gdshader", "res://scripts/army_blot.gdshader",
	"res://scripts/army_vat.gdshader", "res://scripts/banner_cloth.gdshader", "res://scripts/charred.gdshader",
	"res://scripts/cloth_dye.gdshader", "res://scripts/crowd_vat.gdshader", "res://scripts/head_only.gdshader",
	"res://scripts/leaf.gdshader", "res://scripts/leaf_cut.gdshader", "res://scripts/leaf_near.gdshader",
	"res://scripts/leaf_cut_near.gdshader", "res://scripts/leaf_cut_maps.gdshader", "res://scripts/leaf_cut_near_maps.gdshader",
	"res://scripts/outline.gdshader", "res://scripts/plant_wind.gdshader", "res://scripts/plant_wind_solid.gdshader",
	"res://scripts/snow.gdshader", "res://scripts/snow_leaf.gdshader", "res://scripts/stone_block.gdshader",
	"res://scripts/stylized_fire.gdshader", "res://scripts/team_colour.gdshader", "res://scripts/terrain.gdshader",
	"res://scripts/worn_arms.gdshader",
	"res://addons/Imposter/imposter/materials/shaders/ImpostorShader.gdshader",
	"res://addons/waterways/shaders/river.gdshader",
]
const CANVAS_SHADERS := ["res://scripts/glass.gdshader", "res://scripts/seal_sheen.gdshader"]
const FRAMES := 3  ## drawn this many frames: Godot finishes specialised pipelines a frame or two after first use
const DIST := 0.4  ## metres in front of the lens (camera_rig's near is 0.02)
const SIZE := 0.004  ## each quad's side: ~2 px at 1080p
const COPY_FLOATS := 20  ## a streamed copy in bulk.gd's buffer: 12 transform, 4 colour, 4 custom

## The seasons' passes, by what takes them: the owner's own shader (terrain.gd's leaves' snow, weather_fx.gd's roofs).
static var SEASON_PASSES := {
	"leaf": preload("res://scripts/terrain.gd").SNOW_LEAF,
	"roof": preload("res://scripts/weather_fx.gd").SNOW,
}

static var held: Array[Material] = []  ## every material warmed, kept for the session (see the header)
static var season_formats := {}  ## "pass:vertex make" -> true, warmed (a later season() draws only new ones)
static var season_drawn := {}  ## pass -> vertex makes drawn under it, all told (the mark; tools/season_warm_probe.sh)

var _holder: Node3D
var _canvas: CanvasLayer
var _streams: Array[MultiMeshInstance3D] = []
var _at: Array[Transform3D] = []  ## each stream's place in the holder's frame
var _left := FRAMES
var _count := 0
var _todo: Array = []  ## [mesh, material] to draw; empty until the season walk is done
var _season := false
var _walked := false


## Starts the pass under `host` (main). Returns at once: boot never waits on it.
static func start(host: Node) -> void:
	var w: Node = load("res://scripts/shader_warm.gd").new()
	w.name = "ShaderWarm"
	w.process_mode = Node.PROCESS_MODE_ALWAYS  ## a realm loaded paused still warms
	w._todo = _boot_materials()
	w._walked = true
	host.add_child(w)


## The seasons' passes, once the realm stands (intro.gd, behind the card): walks what the realm draws on the frame's
## budget (ViewTier.pace), keeps one mesh of each vertex make that a pass goes on, and draws the pass over it.
static func season(host: Node) -> void:
	var w: Node = load("res://scripts/shader_warm.gd").new()
	w.name = "ShaderWarmSeason"
	w.process_mode = Node.PROCESS_MODE_ALWAYS
	w._season = true
	host.add_child(w)
	w._walk(host)


func _process(_dt: float) -> void:
	if not _walked:
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return  ## the rig's camera comes a few boot steps later
	if _holder == null:
		_build()
	_holder.global_transform = cam.global_transform * Transform3D(Basis.IDENTITY, Vector3(0, 0, -DIST))
	_place()
	_left -= 1
	if _left < 0:
		if _season:
			PerfTools.mark("season passes warmed (%d meshes; vertex makes by pass, all told: %s)" % [_count, str(season_drawn)])
		else:
			PerfTools.mark("shaders warmed (%d materials)" % _count)
		for s in _streams:
			Bulk.unstream(s)
		queue_free()


## Each streamed copy at its place in front of the lens, sent through the one drawer (bulk.gd send) each frame.
func _place() -> void:
	var buf := PackedFloat32Array()
	buf.resize(COPY_FLOATS)
	for i in _streams.size():
		var t: Transform3D = _holder.global_transform * _at[i]
		var b := t.basis
		var row := [b.x.x, b.y.x, b.z.x, t.origin.x, b.x.y, b.y.y, b.z.y, t.origin.y, b.x.z, b.y.z, b.z.z, t.origin.z, 1, 1, 1, 1, 0, 0, 0, 0]
		for k in COPY_FLOATS:
			buf[k] = row[k]
		Bulk.send(_streams[i], buf, 1, 1, AABB(t.origin - Vector3.ONE, Vector3.ONE * 2.0))


func _build() -> void:
	_holder = Node3D.new()
	_holder.name = "ShaderWarmQuads"
	add_child(_holder)
	var quad := QuadMesh.new()
	quad.size = Vector2(SIZE, SIZE)
	_count = _todo.size()
	var cols := ceili(sqrt(float(maxi(_todo.size(), 1))))
	for i in _todo.size():
		var mesh: Mesh = _todo[i][0] if _todo[i][0] != null else quad
		var mat: Material = _todo[i][1]
		if not held.has(mat):
			held.append(mat)
		var at := Transform3D(Basis.IDENTITY, Vector3((i % cols - cols * 0.5) * SIZE * 2.5, (floori(float(i) / cols) - cols * 0.5) * SIZE * 2.5, 0))
		if mesh != quad:  ## a realm mesh (season): shrunk to a quad's size about its own middle
			var box := mesh.get_aabb()
			var k := SIZE / maxf(box.get_longest_axis_size(), 0.001)
			at = at * Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * k), -box.get_center() * k)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		mi.transform = at
		mi.extra_cull_margin = 1.0  ## a VAT shader moves vertices off the quad: never culled for it
		_holder.add_child(mi)
		var s := Bulk.stream(mesh, self)  ## the one drawer's streamed batch (rules_check one-drawer)
		s.material_override = mat
		s.extra_cull_margin = 1.0
		_streams.append(s)
		_at.append(at * Transform3D(Basis.IDENTITY, Vector3(SIZE * 1.2, 0, 0)))
	if _season:
		return
	_canvas = CanvasLayer.new()
	_canvas.layer = 127  ## just under the boot card
	add_child(_canvas)
	for path in CANVAS_SHADERS:
		var sm := ShaderMaterial.new()
		sm.shader = load(path)
		held.append(sm)
		var r := ColorRect.new()
		r.size = Vector2(1, 1)
		r.material = sm
		_canvas.add_child(r)


## Boot's list: [null (the quad), material] for every shader, flag set and model variant.
static func _boot_materials() -> Array:
	var out: Array = []
	for m in materials():
		out.append([null, m])
	return out


## Every material to warm at boot: one ShaderMaterial per shader, the StandardMaterial3D flag sets the game builds in
## code (flag_sets), and the imported models' own variants (model_variants).
static func materials() -> Array:
	var out: Array = []
	for path in SHADERS:
		if not ResourceLoader.exists(path):
			continue
		var sm := ShaderMaterial.new()
		sm.shader = load(path)
		out.append(sm)
	out.append_array(flag_sets())
	out.append_array(model_variants())
	return out


## The StandardMaterial3D variants the game builds in code (fire.gd, towns.gd, weather_fx.gd, blood.gd, stone_wall.gd,
## host_command.gd ...): one of each flag set.
static func flag_sets() -> Array:
	var out: Array = []
	## [transparency, blend, shading, vertex colour, billboard, cull, proximity fade, extra]
	var variants := [
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, ""],  ## plain lit (roads, wood, stone)
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, true, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, ""],  ## vertex-coloured lit
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "normal"],  ## imported model
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "nospec"],  ## sea floor
		[BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_DISABLED, false, ""],  ## leaves, cards
		[BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "normal"],  ## imported cut-out
		[BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, false, ""],  ## blood drops
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, ""],  ## still water, glassy
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, ""],  ## markers, studs
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, false, BaseMaterial3D.BILLBOARD_ENABLED, BaseMaterial3D.CULL_BACK, false, ""],  ## rain, snow
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, false, BaseMaterial3D.BILLBOARD_FIXED_Y, BaseMaterial3D.CULL_BACK, false, ""],  ## driving rain
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, false, ""],  ## dust
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, true, ""],  ## soft fire, chimney puffs
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_ADD, BaseMaterial3D.SHADING_MODE_UNSHADED, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, true, ""],  ## fire core
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_ADD, BaseMaterial3D.SHADING_MODE_UNSHADED, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, false, ""],  ## sparks, glow
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, true, BaseMaterial3D.BILLBOARD_PARTICLES, BaseMaterial3D.CULL_BACK, true, ""],  ## lit smoke
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_UNSHADED, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_DISABLED, false, "nodepth"],  ## overlays
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "emission"],  ## embers, lit windows
		[BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "fade"],  ## distance fade
		[BaseMaterial3D.TRANSPARENCY_DISABLED, BaseMaterial3D.BLEND_MODE_MIX, BaseMaterial3D.SHADING_MODE_PER_PIXEL, false, BaseMaterial3D.BILLBOARD_DISABLED, BaseMaterial3D.CULL_BACK, false, "dither"],  ## near fade (realistic.gd)
	]
	for v in variants:
		var m := StandardMaterial3D.new()
		m.transparency = v[0]
		m.blend_mode = v[1]
		m.shading_mode = v[2]
		m.vertex_color_use_as_albedo = v[3]
		m.billboard_mode = v[4]
		m.cull_mode = v[5]
		m.proximity_fade_enabled = v[6]
		match String(v[7]):
			"normal":
				m.normal_enabled = true
			"nospec":
				m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			"nodepth":
				m.no_depth_test = true
			"emission":
				m.emission_enabled = true
			"fade":
				m.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
			"dither":
				m.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
		out.append(m)
	return out


## The imported models' material variants (data/shader_variants.json, tools/shader_variants_bake.gd): each a shader
## key (key_of), made back into a textureless material of that key.
static func model_variants() -> Array:
	var out: Array = []
	for k: Dictionary in preload("res://scripts/data.gd").value("shader_variants", "variants", []):
		var m := from_key(k)
		if m != null:
			out.append(m)
	return out


## What a BaseMaterial3D's shader is keyed by (Godot's BaseMaterial3D::_compute_key): its class (ORM or not), its
## features and flags, and these modes. Materials of one key share one shader, whatever their colours and textures.
const KEY_PROPS := ["detail_uv_layer", "blend_mode", "depth_draw_mode", "depth_test", "cull_mode", "texture_filter",
	"transparency", "shading_mode", "roughness_texture_channel", "detail_blend_mode", "diffuse_mode", "specular_mode",
	"billboard_mode", "heightmap_deep_parallax", "grow", "proximity_fade_enabled", "distance_fade_mode",
	"emission_operator", "alpha_antialiasing_mode", "stencil_mode", "stencil_flags", "stencil_compare", "stencil_reference"]


## A material's shader key: {"class", "features" and "flags" (bit masks), "set": the KEY_PROPS that differ from a new one}.
static func key_of(m: BaseMaterial3D) -> Dictionary:
	var fresh: BaseMaterial3D = ClassDB.instantiate(m.get_class())
	var features := 0
	for i in BaseMaterial3D.FEATURE_MAX:
		if m.get_feature(i):
			features |= 1 << i
	var flags := 0
	for i in BaseMaterial3D.FLAG_MAX:
		if m.get_flag(i):
			flags |= 1 << i
	var set_ := {}
	for p: String in KEY_PROPS:
		if m.get(p) != fresh.get(p):
			set_[p] = m.get(p)
	return {"class": m.get_class(), "features": features, "flags": flags, "set": set_}


## A key as one comparable string (its fields in order; anything else in the dictionary, "seen", left out).
static func key_id(k: Dictionary) -> String:
	var s: Dictionary = k.get("set", {})
	var keys := s.keys()
	keys.sort()
	return "%s|%d|%d|%s" % [k.get("class", ""), int(k.get("features", 0)), int(k.get("flags", 0)), ",".join(keys.map(func(p): return "%s=%d" % [p, int(s[p])]))]


## A textureless material of the key `k` (key_of's, or read back from JSON: numbers as floats).
static func from_key(k: Dictionary) -> BaseMaterial3D:
	var m: Variant = ClassDB.instantiate(String(k.get("class", "StandardMaterial3D")))
	if not m is BaseMaterial3D:
		return null
	var b := m as BaseMaterial3D
	var set_: Dictionary = k.get("set", {})
	for p: String in set_:
		b.set(p, set_[p] if set_[p] is bool else int(set_[p]))
	for i in BaseMaterial3D.FEATURE_MAX:
		b.set_feature(i, (int(k.get("features", 0)) >> i) & 1 == 1)
	for i in BaseMaterial3D.FLAG_MAX:
		b.set_flag(i, (int(k.get("flags", 0)) >> i) & 1 == 1)
	return b


## The season walk: every drawn mesh under `host` and the one drawer's batches, a few at a time on the frame's budget.
## A leaf material (Forest.marked) or a building batch the weather roofs (WeatherFx.takes_roof) keeps its mesh as the
## one of its vertex make for that pass; then those are drawn (_process).
func _walk(host: Node) -> void:
	var leaves := {}
	for m in Forest.marked:
		leaves[m.get_instance_id()] = true
	var pass_mat := {}
	for k: String in SEASON_PASSES:
		var sm := ShaderMaterial.new()
		sm.shader = SEASON_PASSES[k]
		pass_mat[k] = sm
	var WeatherFx: GDScript = preload("res://scripts/weather_fx.gd")
	var stack: Array = [host]
	var bulk := get_tree().root.get_node_or_null("Bulk")
	if bulk:
		stack.append(bulk)
	while not stack.is_empty():
		await ViewTier.pace(&"shader_warm", &"shader_warm")
		for i in 64:
			if stack.is_empty():
				break
			var held_: Variant = stack.pop_back()
			if not is_instance_valid(held_):
				continue
			var n: Node = held_
			if n == self:
				continue
			stack.append_array(n.get_children())
			var mesh: Mesh = null
			if n is MultiMeshInstance3D:
				mesh = (n as MultiMeshInstance3D).multimesh.mesh if (n as MultiMeshInstance3D).multimesh else null
			elif n is MeshInstance3D:
				mesh = (n as MeshInstance3D).mesh
			if mesh == null:
				continue
			var g := n as GeometryInstance3D
			var roof: bool = WeatherFx.takes_roof(g)
			for s in mesh.get_surface_count():
				var mat: Material = g.material_override
				if mat == null and g is MeshInstance3D:
					mat = (g as MeshInstance3D).get_active_material(s)
				if mat == null:
					mat = mesh.surface_get_material(s)
				var make := _make_of(mesh, s)
				if mat != null and leaves.has(mat.get_instance_id()):
					_keep("leaf", make, mesh, pass_mat)
				if roof:
					_keep("roof", make, mesh, pass_mat)
	_walked = true


## A mesh surface's vertex make: its format bits (which arrays, compressed or not) and primitive; a mesh made in code
## that isn't an ArrayMesh by its class.
static func _make_of(mesh: Mesh, s: int) -> String:
	if mesh is ArrayMesh:
		return "%d:%d" % [(mesh as ArrayMesh).surface_get_format(s), (mesh as ArrayMesh).surface_get_primitive_type(s)]
	return mesh.get_class()


func _keep(pass_: String, make: String, mesh: Mesh, pass_mat: Dictionary) -> void:
	var key := pass_ + ":" + make
	if season_formats.has(key):
		return
	season_formats[key] = true
	season_drawn[pass_] = int(season_drawn.get(pass_, 0)) + 1
	_todo.append([mesh, pass_mat[pass_]])
