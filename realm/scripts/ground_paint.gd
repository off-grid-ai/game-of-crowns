extends Node
## The land's painted ground (W2, docs/perf/build-ground.md): every road stretch, street, square and field strip
## (paint_stamp.gd, laid by terrain.gd paint) painted into textures the land's own shader reads (land3d.gd PAINT_*),
## instead of ~1,000 Godot Decals a town looked up for every pixel of every frame (GODOT S3).
##
## The paint is a clipmap of a few levels round the camera (ground.json paint.levels: [span, pixels]), the finest
## nearest, each one SubViewport drawing the same canvas: one canvas item a stamp, its own texture at its own place,
## tint and mix, blended over the stamps under it as Godot blends decals (premultiplied, in linear colour: the land
## mixes ALBEDO * (1 - a) + rgb, which is the decals' mix one after another). Each stamp fades with the camera's
## distance from its centre exactly as a Decal's distance fade does (the canvas shader, from the camera's place), and
## thins under snow by the same share (terrain.gd paint_snow). A level is drawn again only when the camera has moved
## (paint.step), a stamp changed or the snow did: a still camera draws nothing.
##
## Stamps tell it themselves (paint_stamp.gd: in the tree, out of it, shown or hidden, moved); a caller that changes
## a laid stamp's tint, texture or mix says so (changed). New stamps are drawn on the frame's budget (ViewTier).

const Data := preload("res://scripts/data.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's one budget: a town's stamps drawn a share a frame
const PerfTools := preload("res://scripts/perf_tools.gd")

static var _one: Node  # the land standing now's painter (land3d.gd makes it); null before the land is built
static var _early: Array = []  # stamps laid before it: handed over when it starts


## A stamp come into the tree (paint_stamp.gd).
static func add(s: Decal) -> void:
	if _one:
		_one._due[s.get_instance_id()] = s
	else:
		_early.append(s)


## A stamp gone from the tree: its paint goes with it.
static func drop(s: Decal) -> void:
	_early.erase(s)
	if _one:
		_one._forget(s.get_instance_id())


## A laid stamp changed (its tint, texture, mix, visibility or place): drawn again.
static func changed(s: Decal) -> void:
	if _one and s.is_inside_tree():
		_one._due[s.get_instance_id()] = s


## Snow lying: every stamp's mix times `k` (terrain.gd paint_snow: 1 - winter.paint * cover), kept for a painter
## started later.
static var _snow := 1.0
static func snow(k: float) -> void:
	if _snow == k:
		return
	_snow = k
	if _one:
		RenderingServer.material_set_param(_one._mat.get_rid(), &"snow", k)
		_one._dirty = true


const CANVAS := """
shader_type canvas_item;
render_mode blend_premul_alpha, unshaded;
uniform vec3 eye;  // the camera's place, as a Decal's distance fade measures from
uniform float snow = 1.0;  // the share of each stamp's mix the snow leaves (terrain.gd paint_snow)
varying vec4 at_fade;  // xyz: the stamp's centre; w: where its fade begins (< 0: never)
varying float fade_len;
void vertex() {
	at_fade = CUSTOM0;  // carried on the stamp's own four corners (_draw_one), not as instance uniforms: those take
	fade_len = CUSTOM1.x;  // 16 slots of the global buffer each, and a realm has thousands of stamps
}
void fragment() {
	vec4 t = COLOR;  // its texture times its tint (modulate), its mix in the tint's alpha, in linear colour
	float f = 1.0;
	float d = distance(eye, at_fade.xyz);
	if (at_fade.w >= 0.0 && d > at_fade.w) {
		f = smoothstep(0.0, 1.0, 1.0 - (d - at_fade.w) / fade_len);  // Godot's decal fade (texture_storage.cpp)
	}
	float a = t.a * f * snow;
	COLOR = vec4(t.rgb * a, a);
}
"""

var _world := World2D.new()  # the one canvas every level draws
var _mat := ShaderMaterial.new()
var _items := {}  # stamp instance id -> [its canvas item, its quad (a mesh)]
var _due := {}  # stamp instance id -> stamp: to be drawn (new or changed)
var _levels: Array = []  # [SubViewport, span, least corner (Vector2)]
var _land: Resource  # the land's Terrain3DMaterial
var _height := Callable()  # the land's height at a world x, z (terrain.height_at): how high the camera stands over it
var _eye := Vector3.INF  # where the camera stood when the levels were last drawn
var _dirty := false
static var LEVELS: Array = Data.value("ground", "paint.levels", [[1.6, 2048, 7.0, 24.0], [6.4, 2048, 28.0, 96.0], [0.0, 2048, 400.0, 400.0]])
static var ZOOM_STEPS: float = Data.num("ground", "paint.zoom_steps", 4.0)  # a level's span changes in steps of 2^(1/this), not with every ease of the zoom
static var STEP: float = Data.num("ground", "paint.step", 0.25)  # how far the camera moves before the paint is drawn again
static var LEAD: float = Data.num("ground", "paint.lead", 0.25)  # a level stands this share of its span ahead of the camera
static var SNAP: float = Data.num("ground", "paint.snap", 8.0)  # a level moves in steps of this many of its pixels


## Starts painting the land whose material is `mat` (land3d.gd, once its shader holds PAINT_ALBEDO).
func attach(mat: Resource, height: Callable) -> void:
	_land = mat
	_height = height
	var sh := Shader.new()
	sh.code = CANVAS
	_mat.shader = sh
	_mat.set_shader_parameter(&"snow", _snow)
	var texs: Array = []
	for l in LEVELS:
		var vp := SubViewport.new()
		vp.size = Vector2i(int(l[1]), int(l[1]))
		vp.transparent_bg = true
		vp.use_hdr_2d = true  # linear colour, as decals blend
		vp.world_2d = _world
		vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
		add_child(vp)
		_levels.append([vp, float(l[3]), Vector2.INF])
		texs.append(vp.get_texture())
	_land.set_shader_param("paint_tex", texs)
	_land.set_shader_param("paint_steep", Data.num("ground", "paint.normal_fade", 0.0))
	_land.set_shader_param("paint_edge", Data.num("ground", "paint.edge", 0.08))
	_land.set_shader_param("paint_on", 1.0)
	_one = self
	for s in _early:
		if is_instance_valid(s):
			_due[s.get_instance_id()] = s
	_early.clear()


func _exit_tree() -> void:
	if _one == self:
		_one = null
	for id in _items:
		_free(_items[id])
	_items.clear()


## How many stamps are painted now, and how many wait (tools/ground_paint_probe.gd).
func painted() -> int:
	return _items.size()


func waiting() -> int:
	return _due.size()


func _process(_delta: float) -> void:
	PerfTools.timed("ground_paint", _paint)


func _paint() -> void:
	if not _due.is_empty():
		for id: int in _due.keys():
			if not ViewTier.spend_ok(&"ground_paint"):
				break
			var s: Variant = _due[id]
			_due.erase(id)
			if is_instance_valid(s):
				_draw_one(s)
			_dirty = true
	var cam := get_viewport().get_camera_3d()
	if cam == null or _levels.is_empty():
		return
	var eye := cam.global_position
	if not _dirty and eye.distance_squared_to(_eye) < STEP * STEP:
		return  # nothing moved: the levels hold
	_dirty = false
	_eye = eye
	RenderingServer.material_set_param(_mat.get_rid(), &"eye", eye)
	var ahead := Vector2(-cam.global_basis.z.x, -cam.global_basis.z.z)
	ahead = ahead.normalized() if ahead.length_squared() > 0.0001 else Vector2.ZERO
	var rects: Array = []
	var over := maxf(eye.y - float(_height.call(eye.x, eye.z)), 0.0) if _height.is_valid() else INF
	for i in _levels.size():
		var lv: Array = _levels[i]
		var vp: SubViewport = lv[0]
		var span := _span(LEVELS[i], over)
		if span != lv[1]:
			lv[1] = span
			lv[2] = Vector2.INF  # drawn afresh at its new size
		var px := span / float(vp.size.x)  # one texel, in world units
		var want := Vector2(eye.x, eye.z) + ahead * span * LEAD - Vector2(span, span) * 0.5
		var corner: Vector2 = lv[2]
		if corner == Vector2.INF or want.distance_to(corner) > span * 0.125:
			corner = (want / (px * SNAP)).floor() * px * SNAP  # whole steps, so a texel never slides
			lv[2] = corner
			vp.canvas_transform = Transform2D(0.0, Vector2.ONE / px, 0.0, -corner / px)
		rects.append(Vector4(corner.x, corner.y, 1.0 / span, 0.0))
		vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	_land.set_shader_param("paint_rect", rects)


## A level's span (world units) with the camera this high over the land: its height times the level's share, between
## its least and most, so its texels stay about as fine as the screen's pixels at every zoom (ground.json paint.levels:
## the decals it replaces sampled their own textures at the screen's own density). In whole steps of 2^(1/ZOOM_STEPS).
static func _span(level: Array, over: float) -> float:
	var least := float(level[2])
	var most := float(level[3])
	var want := clampf(over * float(level[0]), least, most)
	if want >= most:
		return most
	return minf(least * pow(2.0, roundf(log(want / least) / log(2.0) * ZOOM_STEPS) / ZOOM_STEPS), most)


## A stamp's canvas item made, or made again, from what it holds now; none while it is hidden or holds no texture.
## Its quad is a four-corner mesh in the land's x/z, carrying its tint (its mix in the alpha, which is how a decal's
## albedo_mix scales its texture's alpha), its centre and its fade (CUSTOM0, CUSTOM1) to the canvas shader.
const QUAD_FORMAT := RenderingServer.ARRAY_FLAG_USE_2D_VERTICES | (RenderingServer.ARRAY_CUSTOM_RGBA_FLOAT << RenderingServer.ARRAY_FORMAT_CUSTOM0_SHIFT) | (RenderingServer.ARRAY_CUSTOM_RGBA_FLOAT << RenderingServer.ARRAY_FORMAT_CUSTOM1_SHIFT)
func _draw_one(s: Decal) -> void:
	var id := s.get_instance_id()
	if not s.is_inside_tree() or not s.is_visible_in_tree() or s.texture_albedo == null:
		_forget(id)
		return
	var held: Array = _items.get(id, [])
	var item: RID
	if held.is_empty():
		item = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_parent(item, _world.canvas)
		RenderingServer.canvas_item_set_material(item, _mat.get_rid())
		RenderingServer.canvas_item_set_default_texture_filter(item, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC)
	else:
		item = held[0]
		RenderingServer.canvas_item_clear(item)
		RenderingServer.free_rid(held[1])
	var g := s.global_transform
	var hx := Vector2(g.basis.x.x, g.basis.x.z) * s.size.x * 0.5  # its box's x and z on the land: u along x, v along z
	var hz := Vector2(g.basis.z.x, g.basis.z.z) * s.size.z * 0.5
	var c := Vector2(g.origin.x, g.origin.z)
	var tint := s.modulate
	tint.a *= s.albedo_mix
	var fade := Color(g.origin.x, g.origin.y, g.origin.z, s.distance_fade_begin if s.distance_fade_enabled else -1.0)
	var flen := Color(maxf(s.distance_fade_length, 0.001), 0.0, 0.0, 0.0)
	var arrays := []
	arrays.resize(RenderingServer.ARRAY_MAX)
	arrays[RenderingServer.ARRAY_VERTEX] = PackedVector2Array([c - hx - hz, c + hx - hz, c + hx + hz, c - hx + hz])
	arrays[RenderingServer.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	arrays[RenderingServer.ARRAY_COLOR] = PackedColorArray([tint, tint, tint, tint])
	arrays[RenderingServer.ARRAY_CUSTOM0] = PackedFloat32Array([fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a])
	arrays[RenderingServer.ARRAY_CUSTOM1] = PackedFloat32Array([flen.r, 0, 0, 0, flen.r, 0, 0, 0, flen.r, 0, 0, 0, flen.r, 0, 0, 0])
	arrays[RenderingServer.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var mesh := RenderingServer.mesh_create()
	RenderingServer.mesh_add_surface_from_arrays(mesh, RenderingServer.PRIMITIVE_TRIANGLES, arrays, [], {}, QUAD_FORMAT)
	RenderingServer.canvas_item_set_z_index(item, clampi(roundi(s.sorting_offset), RenderingServer.CANVAS_ITEM_Z_MIN, RenderingServer.CANVAS_ITEM_Z_MAX))  # a verge (-1) under its track
	RenderingServer.canvas_item_add_mesh(item, mesh, Transform2D.IDENTITY, Color.WHITE, s.texture_albedo.get_rid())
	_items[id] = [item, mesh]


func _forget(id: int) -> void:
	_due.erase(id)
	var held: Array = _items.get(id, [])
	if not held.is_empty():
		_free(held)
		_items.erase(id)
		_dirty = true


func _free(held: Array) -> void:
	RenderingServer.free_rid(held[0])
	RenderingServer.free_rid(held[1])
