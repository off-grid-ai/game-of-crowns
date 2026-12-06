extends SceneTree
## Headless proof for the hidden-spike fixes (docs/perf/spikes-hidden.md): code paths, not timings.
##   godot --headless --path . -s tools/hidden_probe.gd
## 1. H4 season: a leaf turn stepped over a 10 s settle at 60 fps writes its turn parameter only when the 8-bit colour
##    moves (Forest.set_turn; no texture since proposal 15), and lands on the same colour as before.
## 2. H2 fps meter: the scene count of 30,000 people is spread over frames by the frame's budget and gives the same
##    count as one pass (G4).
## 3. H1 pool: the lanes our low-priority tasks may take, the play nav cap, and what stays free for the engine's
##    high-priority tasks (navigation region/map builds), from the project's own settings.

func _initialize() -> void:
	await process_frame
	var fails := 0
	# 1. season turn: a leaf (forest.gd leaves, leaf_material.gd) takes its turn as a shader parameter, written only
	# when its 8-bit colour moves; no texture is drawn at all (proposal 15: there was a detail layer of two textures).
	var Forest := load("res://scripts/forest.gd")
	var src := StandardMaterial3D.new()
	src.resource_name = "Leaves_probe"
	src.cull_mode = BaseMaterial3D.CULL_DISABLED
	var mat: ShaderMaterial = Forest.leaves(src, "res://assets/nature/probe.glb", "leaves")
	Forest.set_turn(mat, Color(0, 0, 0, 0))
	var w0: int = Forest.turn_writes
	var was := Color(0.80, 0.55, 0.20, 0.0)
	var goal := Color(0.80, 0.55, 0.20, 0.6)
	var steps := 600
	for i in steps + 1:
		Forest.set_turn(mat, was.lerp(goal, float(i) / steps))
	var writes: int = Forest.turn_writes - w0
	var got: Color = mat.get_shader_parameter("turn")
	var textures := 0
	for u: Dictionary in mat.shader.get_shader_uniform_list():
		if mat.get_shader_parameter(u["name"]) is Texture2D and String(u["name"]) != "texture_albedo":
			textures += 1
	var ok1: bool = writes < steps and got.to_rgba32() == goal.to_rgba32() and textures == 0  # the same 8-bit colour
	print("%s season: %d set_turn calls over the settle, %d turn writes (a parameter; textures redrawn: 0, was up to %d), last %s, goal %s (same 8-bit colour)" % ["PASS" if ok1 else "FAIL", steps + 1, writes, 2 * (steps + 1), got, goal])
	fails += 0 if ok1 else 1
	# 2. fps meter count, sliced
	var Meter := load("res://scripts/fps_meter.gd")
	var main := Node3D.new()
	main.name = "ProbeMain"
	root.add_child(main)
	await process_frame
	var cam := Camera3D.new()
	main.add_child(cam)
	cam.current = true
	var meter: Node = Meter.new()
	main.add_child(meter)
	var n := 30000
	var holder := Node3D.new()
	main.add_child(holder)
	for i in n:
		var b := Node3D.new()
		b.position = Vector3((i % 200) * 0.05 - 5.0, 0, -2.0 - float(i / 200) * 0.05)
		holder.add_child(b)
		b.add_to_group("people")
	var c: RefCounted = meter._Count.new(meter)
	var frames := 0
	while frames < 10000:
		frames += 1
		if c.step(cam):
			break
		await process_frame
	var reach: float = load("res://scripts/people.gd").SEEN_TO
	var one := 0
	for b in get_nodes_in_group("people"):
		if cam.is_position_in_frustum(b.global_position) and cam.global_position.distance_to(b.global_position) < reach:
			one += 1
	var ok2: bool = c.folk == one and frames > 1
	print("%s fps meter: %d people counted over %d frames (before: 1 frame); %d in view, one-pass count %d" % ["PASS" if ok2 else "FAIL", n, frames, c.folk, one])
	fails += 0 if ok2 else 1
	# 3. pool lanes
	var threads := int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1))
	if threads <= 0:
		threads = OS.get_processor_count()
	var ratio := float(ProjectSettings.get_setting("threading/worker_pool/low_priority_thread_ratio", 0.3))
	var ours := clampi(int(threads * ratio), 1, threads - 1)
	var workers := threads - 1  # one thread is the render thread's pump (thread_model 2)
	var nav_play := maxi(3, OS.get_processor_count() / 2)
	var free := workers - ours
	var ok3 := free >= 1 or threads <= 4
	print("%s pool: %d threads (%d workers + the render pump); our low-priority tasks may use %d (ratio %.2f; at 1.0: %d), %d stay free for high-priority engine tasks (at 1.0: %d); nav bakes out in play %d (before: %d)" % ["PASS" if ok3 else "FAIL", threads, workers, ours, ratio, clampi(threads, 1, threads - 1), free, workers - clampi(threads, 1, threads - 1), nav_play, maxi(3, OS.get_processor_count())])
	fails += 0 if ok3 else 1
	print("hidden_probe: %d failures" % fails)
	main.queue_free()
	quit(fails)
