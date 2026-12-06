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
const Kept := preload("res://scripts/kept.gd")
const TiledGround := preload("res://scripts/tiled_ground.gd")  # W3: a tiled ground's art and numbers, tiled here


## The edges' noise (W3): FastNoiseLite's fields as terrain.gd _tiled_image read them (simplex, fractal, 3, 4 and 5
## octaves in r, g, b), seamless, 512 texels at 1/32 a texel; each edge's own seed is an offset into it (CANVAS nz).
## Made once by the bake and kept (kept.gd "ground_art"), read in play.
const NOISE_PX := 512
static func edge_noise() -> Texture2D:
	var path := Kept.path("ground_art", "edge_noise")
	if Kept.has(path):
		var kept := load(path) as Texture2D
		if kept:
			return kept
	if not Kept.baking:
		preload("res://scripts/world_store.gd").missing("ground_art", "edge_noise")
	var img := Image.create(NOISE_PX, NOISE_PX, false, Image.FORMAT_RGB8)
	var chans: Array = []
	for oct in [3, 4, 5]:
		var n := FastNoiseLite.new()
		n.seed = 0
		n.frequency = 1.0 / 32.0
		n.fractal_octaves = oct
		chans.append(n.get_seamless_image(NOISE_PX, NOISE_PX, false, false, 0.1, false))
	for y in NOISE_PX:
		for x in NOISE_PX:
			img.set_pixel(x, y, Color((chans[0] as Image).get_pixel(x, y).r, (chans[1] as Image).get_pixel(x, y).r, (chans[2] as Image).get_pixel(x, y).r))
	var tex := ImageTexture.create_from_image(img)
	Kept.keep(tex, path, img)
	return tex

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
// W3: a tiled ground (tiled_ground.gd) is its art repeated here, every other copy mirrored, its edge worn by
// terrain.gd _tiled_image's formulas in copy units. edge_noise: FastNoiseLite's fields (r 3 octaves, g 4, b 5) at
// 1/32 a texel, seamless, made once by the bake (edge_noise()); knobs: ground.json roads.edge (feather, wander,
// crown, ruts), knob_ends its ends.
uniform sampler2D edge_noise : filter_linear, repeat_enable;
uniform vec4 knobs = vec4(0.2, 0.2, 0.7, 0.22);
uniform float knob_ends = 0.5;
varying vec4 tint;  // its modulate (its mix in the alpha), in linear colour
varying vec4 at_fade;  // xyz: the stamp's centre; w: where its fade begins (< 0: never)
varying vec4 tile;  // x: its fade's length; y, z: copies across and along (0: not tiled); w: its edge (tiled_ground.gd EDGES)
void vertex() {
	tint = COLOR;
	at_fade = CUSTOM0;  // carried on the stamp's own four corners (_draw_one), not as instance uniforms: those take
	tile = CUSTOM1;  // 16 slots of the global buffer each, and a realm has thousands of stamps
}
// FastNoiseLite.get_noise_2d at `p` (its own units) for the noise seeded `seed`, from channel `ch`'s field.
float nz(vec2 p, float seed, int ch) {
	vec2 off = fract(sin(vec2(seed * 12.9898, seed * 78.233)) * 43758.5453) * 16.0;
	vec3 t = texture(edge_noise, (p + off) / 16.0).rgb;
	return (ch == 0 ? t.r : (ch == 1 ? t.g : t.b)) * 2.0 - 1.0;
}
void fragment() {
	vec4 t;
	if (tile.y <= 0.0) {
		t = texture(TEXTURE, UV) * tint;
	} else {
		vec2 cp = tile.yz;
		float mode = tile.w;
		float nx = ceil(cp.x);
		float ny = ceil(cp.y);
		float N = clamp(floor(2048.0 / max(nx, ny)), 32.0, 256.0);  // pixels a copy (tiled_ground.gd per_copy)
		vec2 q = UV * cp;  // copies
		vec2 f = fract(q);
		vec2 cell = floor(q);
		f.x = mod(cell.x, 2.0) >= 1.0 ? 1.0 - f.x : f.x;  // every other copy mirrored (still seamless)
		f.y = mod(cell.y, 2.0) >= 1.0 ? 1.0 - f.y : f.y;
		vec2 gx = dFdx(q);
		vec2 gy = dFdy(q);
		float g = max(max(length(gx), length(gy)), 1e-6);
		float k = max(1.0, 1.0 / (N * g));  // never finer than N texels a copy: the art was resized to N
		vec4 tex = textureGrad(TEXTURE, f, gx * k, gy * k);
		float a = tex.a;
		vec2 dd = 2.0 * q / cp - 1.0;
		float d = length(dd);
		float px = 256.0 / N;  // the edges' noise is sized for 256 pixels a copy
		vec2 X = q * N;  // the image's pixels
		float w = N * cp.x;
		float h = N * cp.y;
		if (mode == 1.0) {  // round: a worn, ragged patch
			float sd = nx * 13.0 + ny;
			float n = nz(X * 0.012 * px, sd, 1);
			a = clamp((0.78 + n * 0.55 - d) * 5.0, 0.0, 1.0);
			a *= d > 0.45 ? clamp(0.75 + nz(X * 4.0 * 0.012 * px, sd, 1) * 0.6, 0.0, 1.0) : 1.0;
		} else if (mode == 2.0 || mode == 3.0) {  // setts, plaza: laid stone breaking up toward its border
			bool plaza = mode == 3.0;
			float wr = nz(X * 0.006 * px, nx * 11.0 + ny, 0);
			float reach = plaza ? 0.93 + wr * 0.05 : 0.8 + wr * 0.22;
			a = clamp((reach - d) * (plaza ? 14.0 : 6.0), 0.0, 1.0);
			if (d > reach - (plaza ? 0.08 : 0.3)) {
				a *= clamp(0.6 + nz(X * 0.04 * px, nx * 5.0 + ny, 2) * 1.4, 0.0, 1.0);
			}
		} else if (mode >= 4.0) {  // sides, track, paved: a road's frayed verges
			bool paved = mode == 6.0;
			float feather = knobs.x * (paved ? 0.5 : 1.0);
			float wander = knobs.y * (paved ? 0.35 : 1.0);
			float crown = paved ? 1.0 : knobs.z;
			float ruts = mode == 5.0 ? knobs.w : 0.0;
			float sw = nx * 7.0 + ny;
			float fw = 0.02 * px;
			float ends = N * knob_ends;
			float end_a = ends <= 0.0 ? 1.0 : clamp(min(X.y, h - 1.0 - X.y) / ends + nz(vec2(X.y * 0.5, 900.0) * fw, sw, 0) * 0.35, 0.0, 1.0);
			float edge_l = w * (0.04 + wander * (nz(vec2(0.0, X.y) * fw, sw, 0) + 1.0) * 0.5);
			float edge_r = w * (0.96 - wander * (nz(vec2(500.0, X.y) * fw, sw, 0) + 1.0) * 0.5);
			float inside = min(X.x - edge_l, edge_r - X.x) / (w * feather);
			a = clamp(inside, 0.0, 1.0);
			if (inside < 1.6) {
				a *= clamp(0.35 + nz(X * 0.045 * px, nx * 3.0 + ny * 5.0, 2) * 1.6 + inside * 0.5, 0.0, 1.0);
			}
			float mid = abs(X.x - w * 0.5) / (w * 0.5);
			if (mid < 0.12) {
				a *= mix(crown, 1.0, mid / 0.12);
			}
			a *= clamp(0.8 + nz(X * 3.0 * fw, sw, 0) * 0.5, 0.0, 1.0);
			a *= end_a;
			if (ruts > 0.0) {
				float r = abs(mid - 0.44) / 0.06;
				float dark = ruts * clamp(1.0 - r, 0.0, 1.0) * (0.75 + nz(vec2(X.x * 2.0, X.y * 0.3) * fw, sw, 0) * 0.5);
				tex.rgb *= 1.0 - dark;
			}
		}
		t = vec4(tex.rgb, a) * tint;
	}
	float f = 1.0;
	float dist = distance(eye, at_fade.xyz);
	if (at_fade.w >= 0.0 && dist > at_fade.w) {
		f = smoothstep(0.0, 1.0, 1.0 - (dist - at_fade.w) / tile.x);  // Godot's decal fade (texture_storage.cpp)
	}
	float alpha = t.a * f * snow;
	COLOR = vec4(t.rgb * alpha, alpha);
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
static var STEP: float = Data.num("ground", "paint.step", 0.25)
static var LOOK_BACK: float = Data.num("ground", "paint.look_back", 0.15)  # a level's share of its span it reaches nearer than where the lens looks (the near ground is the screen's densest)  # how far the camera moves before the paint is drawn again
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
	_mat.set_shader_parameter(&"edge_noise", edge_noise())
	var kn: Dictionary = preload("res://scripts/terrain.gd")._tiled_knobs()
	_mat.set_shader_parameter(&"knobs", Vector4(kn["feather"], kn["wander"], kn["crown"], kn["ruts"]))
	_mat.set_shader_parameter(&"knob_ends", float(kn["ends"]))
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
	# Where the lens looks (its forward ray down to the land's height under it): the screen's middle, which a fine level
	# must hold, lies this far ahead of the eye (a pitched lens at 9 looks ~6 ahead; a level placed by the eye alone
	# held the near ground and left the market's setts to the next, four times coarser).
	var fwd := -cam.global_basis.z
	var look := over * Vector2(fwd.x, fwd.z).length() / maxf(-fwd.y, 0.15) if over < INF else 0.0
	for i in _levels.size():
		var lv: Array = _levels[i]
		var vp: SubViewport = lv[0]
		var span := _span(LEVELS[i], over)
		if span != lv[1]:
			lv[1] = span
			lv[2] = Vector2.INF  # drawn afresh at its new size
		var px := span / float(vp.size.x)  # one texel, in world units
		var want := Vector2(eye.x, eye.z) + ahead * maxf(span * LEAD, look - span * LOOK_BACK) - Vector2(span, span) * 0.5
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
	if not s.is_inside_tree() or not s.is_visible_in_tree() or s.texture_albedo == null or (s.texture_albedo.get_script() == TiledGround and s.texture_albedo.get("art") == null):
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
	var tex: Texture2D = s.texture_albedo
	var flen := Color(maxf(s.distance_fade_length, 0.001), 0.0, 0.0, 0.0)
	if tex.get_script() == TiledGround:  # W3: its art repeated and worn in the canvas shader, no image of its own
		var cp: Vector2 = tex.get("copies")
		flen.g = cp.x
		flen.b = cp.y
		flen.a = float(TiledGround.EDGES.get(String(tex.get("edge")), 0))
		tex = tex.get("art")
	var arrays := []
	arrays.resize(RenderingServer.ARRAY_MAX)
	arrays[RenderingServer.ARRAY_VERTEX] = PackedVector2Array([c - hx - hz, c + hx - hz, c + hx + hz, c - hx + hz])
	arrays[RenderingServer.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	arrays[RenderingServer.ARRAY_COLOR] = PackedColorArray([tint, tint, tint, tint])
	arrays[RenderingServer.ARRAY_CUSTOM0] = PackedFloat32Array([fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a, fade.r, fade.g, fade.b, fade.a])
	arrays[RenderingServer.ARRAY_CUSTOM1] = PackedFloat32Array([flen.r, flen.g, flen.b, flen.a, flen.r, flen.g, flen.b, flen.a, flen.r, flen.g, flen.b, flen.a, flen.r, flen.g, flen.b, flen.a])
	arrays[RenderingServer.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var mesh := RenderingServer.mesh_create()
	RenderingServer.mesh_add_surface_from_arrays(mesh, RenderingServer.PRIMITIVE_TRIANGLES, arrays, [], {}, QUAD_FORMAT)
	RenderingServer.canvas_item_set_z_index(item, clampi(roundi(s.sorting_offset), RenderingServer.CANVAS_ITEM_Z_MIN, RenderingServer.CANVAS_ITEM_Z_MAX))  # a verge (-1) under its track
	RenderingServer.canvas_item_add_mesh(item, mesh, Transform2D.IDENTITY, Color.WHITE, tex.get_rid() if tex else RID())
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
