extends RefCounted
## Smoke, fire and sparks on the GPU. Every effect is made straight as a GPUParticles3D with a ParticleProcessMaterial
## (make, then its knobs, then fit): nothing is simulated on the main thread (Mac 2026-12-03: the main thread never
## calculates; the GPU does everything it can). Far away it isn't drawn at all, and each one's box is fitted to where
## its particles can reach, so it is culled like any mesh.

const Data := preload("res://scripts/data.gd")
static var FAR: float = Data.num("fire", "particles_far", 40.0)  # world units: beyond this, smoke and fire are out of sight (fire.json particles_far)
static var _chimneys := {}  # a chimney thread's look (its knobs) -> the GPU effect built once, copied for every hearth


## A thread of chimney smoke, thin, grey and drifting, never a pillar: the towns' hearths and the roadside's (k: its
## knobs, realm/data/roadside.json smoke). Built once per look, then copied: a town raised a dozen hearths in a
## frame, each built afresh (Godot's profiler in play, 2026-11-19: 25 ms a frame while towns streamed in). A copy
## shares the effect's process material and mesh. Made straight on the GPU (2026-12-03: it was set up as a CPU effect
## and converted, and showed in profiles).
static func chimney(k: Dictionary, material: Material) -> GPUParticles3D:
	var key := var_to_str(k)
	if not _chimneys.has(key):
		var q := QuadMesh.new()
		q.size = Vector2(0.6, 0.6)
		q.material = material
		var g := make(int(k.get("amount", 10)), float(k.get("life", 4.0)), q, float(k.get("far", 45.0)))
		var pm := g.process_material as ParticleProcessMaterial
		pm.direction = Vector3(0.3, 1, 0)
		pm.spread = 10
		pm.initial_velocity_min = float(k.get("rise", [0.1, 0.2])[0])
		pm.initial_velocity_max = float(k.get("rise", [0.1, 0.2])[1])
		pm.gravity = Vector3(0.05, 0.01, 0)
		pm.scale_min = float(k.get("size", [0.08, 0.16])[0])
		pm.scale_max = float(k.get("size", [0.08, 0.16])[1])
		pm.scale_curve = grow(0.3, 1.2)
		pm.color_ramp = fade(Color(0.6, 0.59, 0.57, float(k.get("alpha", 0.22))), Color(0.55, 0.55, 0.55, 0.0))
		pm.angle_min = -180.0
		pm.angle_max = 180.0
		fit(g)
		_chimneys[key] = g
	return copy_of(_chimneys[key] as GPUParticles3D)


## A new effect sharing `g`'s process material and mesh, made field by field: Node.duplicate() walks a
## GeometryInstance3D's property list, which asks the render thread for its instance uniforms and waits for it
## (RenderingServer synchronization, once per copy: a town's dozen hearths were a dozen stalls of the main thread).
static func copy_of(g: GPUParticles3D) -> GPUParticles3D:
	var c := GPUParticles3D.new()
	c.amount = g.amount
	c.lifetime = g.lifetime
	c.fixed_fps = g.fixed_fps
	c.local_coords = g.local_coords
	c.process_material = g.process_material
	c.draw_pass_1 = g.draw_pass_1
	c.visibility_range_end = g.visibility_range_end
	c.visibility_range_end_margin = g.visibility_range_end_margin
	c.visibility_range_fade_mode = g.visibility_range_fade_mode
	c.visibility_aabb = g.visibility_aabb
	c.cast_shadow = g.cast_shadow
	return c


## A GPU effect of `amount` particles living `life` seconds, each drawn as `mesh`, drawn only within `far` of the
## camera. Its knobs go on its ParticleProcessMaterial (pm); fit() last. Stepped every frame and interpolated
## (fixed_fps 0), so it moves as smoothly as the frame rate (2026-12-03).
static func make(amount: int, life: float, mesh: Mesh, far := FAR) -> GPUParticles3D:
	var g := GPUParticles3D.new()
	g.amount = maxi(1, amount)
	g.lifetime = life
	g.fixed_fps = 0
	g.process_material = ParticleProcessMaterial.new()
	g.draw_pass_1 = mesh
	g.visibility_range_end = far
	g.visibility_range_end_margin = 4.0
	g.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	if mesh:
		for si in mesh.get_surface_count():
			near_fade(mesh.surface_get_material(si))
	return g


## An effect's process material, for its knobs.
static func pm(g: GPUParticles3D) -> ParticleProcessMaterial:
	return g.process_material as ParticleProcessMaterial


## A colour ramp from `a` at birth to `b` at death, as the GPU reads it.
static func fade(a: Color, b: Color) -> GradientTexture1D:
	var grad := Gradient.new()
	grad.set_color(0, a)
	grad.set_color(1, b)
	var t := GradientTexture1D.new()
	t.gradient = grad
	return t


## A size curve from `a` times its size at birth to `b` at death (max_value raised so a curve past 1 isn't clipped).
static func grow(a: float, b: float) -> CurveTexture:
	var c := Curve.new()
	c.max_value = maxf(1.0, maxf(a, b))
	c.add_point(Vector2(0, a))
	c.add_point(Vector2(1, b))
	var t := CurveTexture.new()
	t.curve = c
	return t


## The effect's box fitted to where its particles can reach in a lifetime (velocity along its cone, its gravity, its
## largest puff), so culling works: Godot's default is a fixed 8-unit cube (2026-12-03). `extra` widens it, for a
## trail left behind in the world by something moving (local_coords off).
static func fit(g: GPUParticles3D, extra := 0.0) -> void:
	var p := pm(g)
	var t := g.lifetime
	var dir := p.direction.normalized()
	var v := p.initial_velocity_max
	var big := p.scale_max
	if p.scale_curve is CurveTexture and (p.scale_curve as CurveTexture).curve:
		var c := (p.scale_curve as CurveTexture).curve
		var top := 0.0
		for i in c.point_count:
			top = maxf(top, c.get_point_position(i).y)
		big *= top
	var quad := 1.0
	if g.draw_pass_1 is QuadMesh:
		var s := (g.draw_pass_1 as QuadMesh).size
		quad = maxf(s.x, s.y)
	var box := AABB()
	for f in [0.5, 1.0]:  # halfway and at the end: sparks thrown up come back down
		box = box.expand(dir * v * t * f + p.gravity * 0.5 * t * t * f * f)
	var side := v * t * sin(deg_to_rad(minf(p.spread, 90.0)))
	box = box.grow(side + big * quad * 0.5 + extra)
	if p.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_BOX:
		box = box.grow(maxf(p.emission_box_extents.x, maxf(p.emission_box_extents.y, p.emission_box_extents.z)))
	var lim := 8.0 + extra  # a falling puff (default gravity) sinks into the ground long before this
	box = box.intersection(AABB(-Vector3.ONE * lim, Vector3.ONE * lim * 2.0))
	g.visibility_aabb = box


## The GPU copy of a CPU effect (the CPU one is freed), placed where it was, drawn only within `far` of the camera.
## Only for what still describes an effect as CPU data: people_store.gd keeps a baked town's particles as inert CPU
## twins (packed GPU particles drew torn sheets, Mac 2026-11-15) and decisions_world.gd's smoke (another builder's).
static func to_gpu(cpu: CPUParticles3D, far := FAR) -> GPUParticles3D:
	var gpu := GPUParticles3D.new()
	gpu.convert_from_particles(cpu)
	if cpu.name != "":
		gpu.name = cpu.name
	gpu.transform = cpu.transform
	gpu.emitting = cpu.emitting
	gpu.one_shot = cpu.one_shot
	gpu.fixed_fps = 0
	gpu.visibility_range_end = far
	gpu.visibility_range_end_margin = 4.0
	gpu.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	for i in gpu.draw_passes:
		var mesh := gpu.get_draw_pass_mesh(i)
		for si in mesh.get_surface_count() if mesh else 0:
			near_fade(mesh.surface_get_material(si))
	near_fade(gpu.material_override)
	if gpu.process_material is ParticleProcessMaterial:
		fit(gpu)
	cpu.free()
	return gpu


## Smoke, dust and sparks thin out as the lens comes near them, gone nearer than camera.json clarity.smoke.gone and
## whole from solid (Godot's own per-pixel distance fade), so no puff ever fills the view (supervisor's Kingsmere
## render: a cream cloud over a third of the square). Every effect's material passes here: to_gpu's, the hearths',
## fire's smoke.
static func near_fade(mat: Material) -> void:
	if not mat is BaseMaterial3D or (mat as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED:
		return
	var m := mat as BaseMaterial3D
	m.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
	m.distance_fade_min_distance = Data.num("camera", "clarity.smoke.gone", 2.0)
	m.distance_fade_max_distance = Data.num("camera", "clarity.smoke.solid", 3.5)
