extends Node
## ShaderWarm: every material variant the game draws, drawn once behind the loading card so its shaders and pipelines
## are compiled before play, not on the first frame a fire, a crowd or a banner comes on screen (P5, 2026-12-05: the
## first sight of each was a hitch). It reads shaders only (small text); no models, no textures (assets.gd owns those).
##
##   preload("res://scripts/shader_warm.gd").start(main)   ## returns at once; waits for the camera, draws, frees itself
##
## Each material is drawn as a tiny quad (plain mesh) and as a one-instance MultiMesh (colours + custom data on), since
## the game draws both ways (batch.gd, bulk.gd). They sit a hand's breadth in front of the camera, a few pixels each,
## lit and casting shadows so the depth, colour and shadow passes all compile; the card (layer 128) covers them.
## The canvas shaders go on a layer just under the card. Godot's shader and pipeline caches (project.godot) keep the
## result on disk, so the next launch skips the compiles altogether.

## The game's own shaders and the addons' it draws in play (Sky3D's sky/fog compile with the environment at boot).
const PerfTools := preload("res://scripts/perf_tools.gd")

const SHADERS := [
	"res://scripts/army_banner.gdshader", "res://scripts/army_bar.gdshader", "res://scripts/army_blot.gdshader",
	"res://scripts/army_vat.gdshader", "res://scripts/banner_cloth.gdshader", "res://scripts/charred.gdshader",
	"res://scripts/cloth_dye.gdshader", "res://scripts/crowd_vat.gdshader", "res://scripts/head_only.gdshader",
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

var _holder: Node3D
var _canvas: CanvasLayer
var _left := FRAMES
var _count := 0


## Starts the pass under `host` (main). Returns at once: boot never waits on it.
static func start(host: Node) -> void:
	var w: Node = load("res://scripts/shader_warm.gd").new()
	w.name = "ShaderWarm"
	w.process_mode = Node.PROCESS_MODE_ALWAYS  ## a realm loaded paused still warms
	host.add_child(w)


func _process(_dt: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return  ## the rig's camera comes a few boot steps later
	if _holder == null:
		_build()
	_holder.global_transform = cam.global_transform * Transform3D(Basis.IDENTITY, Vector3(0, 0, -DIST))
	_left -= 1
	if _left < 0:
		PerfTools.mark("shaders warmed (%d materials)" % _count)
		queue_free()


func _build() -> void:
	_holder = Node3D.new()
	_holder.name = "ShaderWarmQuads"
	add_child(_holder)
	var quad := QuadMesh.new()
	quad.size = Vector2(SIZE, SIZE)
	var mats := _materials()
	_count = mats.size()
	var cols := ceili(sqrt(float(mats.size())))
	for i in mats.size():
		var at := Vector3((i % cols - cols * 0.5) * SIZE * 2.5, (floori(float(i) / cols) - cols * 0.5) * SIZE * 2.5, 0)
		var mi := MeshInstance3D.new()
		mi.mesh = quad
		mi.material_override = mats[i]
		mi.position = at
		mi.extra_cull_margin = 1.0  ## a VAT shader moves vertices off the quad: never culled for it
		_holder.add_child(mi)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = quad
		mm.instance_count = 1
		mm.set_instance_transform(0, Transform3D.IDENTITY)
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = mats[i]
		mmi.position = at + Vector3(SIZE * 1.2, 0, 0)
		mmi.extra_cull_margin = 1.0
		_holder.add_child(mmi)
	_canvas = CanvasLayer.new()
	_canvas.layer = 127  ## just under the boot card
	add_child(_canvas)
	for path in CANVAS_SHADERS:
		var sm := ShaderMaterial.new()
		sm.shader = load(path)
		var r := ColorRect.new()
		r.size = Vector2(1, 1)
		r.material = sm
		_canvas.add_child(r)


## Every material to warm: one ShaderMaterial per shader, and the StandardMaterial3D variants the game builds in code
## (fire.gd, towns.gd, weather_fx.gd, blood.gd, stone_wall.gd, host_command.gd ...) and the imported models carry.
## A BaseMaterial3D's shader is keyed by its flags, not its colours or textures, so one of each flag set covers it.
func _materials() -> Array:
	var out: Array = []
	for path in SHADERS:
		if not ResourceLoader.exists(path):
			continue
		var sm := ShaderMaterial.new()
		sm.shader = load(path)
		out.append(sm)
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
