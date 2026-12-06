extends SceneTree
## Proves the battle's men as data (mover.gd Crowd, ISSUES B6, build-battle item 3) move exactly as their old runners
## did: a Node3D and a Mover each, steered toward() their cells. In the realm itself (main.tscn headless, against a
## private bridge: tools/battle_crowd_probe.sh), the test aid's field battle is raised beside a town. Its crowd is a
## Shadow here: every man it holds also gets the old runner (a "Fighter" node with its Mover, on_screen kept on, clip "",
## fights(true)), added where the old code added it and asked the same toward() each frame, so the old way walks beside
## the new in the same frames, on the same ground, with the same lens. At the start of every frame (after the last
## frame's steps) each man's place in the crowd is compared with his old runner's.
## It fails (exit 1) unless, over the whole battle:
##   - every living man's place equals his old runner's, bit for bit, every frame;
##   - his facing is within YAW_MOST of the runner's (a Node3D's rotation.y is read back through its basis, a float32
##     round trip a crowd's yaw never takes: the turn is the same, the last bits differ);
##   - men did walk (the comparison was of a moving battle) for at least FRAMES_LEAST frames;
##   - the crowd adds no node a man (the old runners' nodes are counted: two a man).
## Exits 2 if the realm or the battle never came up.
##   zsh realm/tools/battle_crowd_probe.sh

const Mover := preload("res://scripts/mover.gd")
const SECS := 60.0  # of the battle's clock at most (field battles are over in 4-14 s, ISSUES B16)
const YAW_MOST := 0.0005  # radians
const FRAMES_LEAST := 120
const TRACE := 0  # the man whose every state is printed for the first TRACE_FRAMES frames (TRACE lines), to read a difference
const TRACE_FRAMES := 14

var main: Node
var fail := 0
var _was_pause: Variant = true


## The battle's crowd, with the old runner of every man walking beside it.
class Shadow extends Mover.Crowd:
	var host: Node3D
	var bodies: Array[Node3D] = []

	func _init(field: Node3D) -> void:
		host = field

	func add(p: Vector3, facing: float) -> int:
		var m := super.add(p, facing)
		# army_field.gd _into_cells before the crowd, line for line.
		var man := Node3D.new()
		man.name = "Fighter"
		host.add_child(man)
		man.global_position = p
		man.rotation.y = facing
		var mo: Node = Mover.of(man)
		preload("res://scripts/on_screen.gd").keep_on(man)
		mo.clip = ""
		mo.fights(true)
		bodies.append(man)
		return m

	func toward(m: int, goal: Vector3, pace: float, look := Vector3.ZERO) -> void:
		super.toward(m, goal, pace, look)
		if is_instance_valid(bodies[m]):
			Mover.of(bodies[m]).toward(goal, pace, look)

	func drop(m: int) -> void:
		super.drop(m)
		if m < bodies.size() and is_instance_valid(bodies[m]):
			bodies[m].queue_free()  # as the old _fell and _free_runners did


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 900.0)
	_run.call_deferred()


func _check(ok: bool, text: String) -> void:
	print("CROWD %s %s" % ["ok  " if ok else "FAIL", text])
	if not ok:
		fail += 1


func _wait(cond: Callable, secs: float) -> bool:
	var until := Time.get_ticks_msec() + int(secs * 1000.0)
	while Time.get_ticks_msec() < until:
		if cond.call():
			return true
		await process_frame
	return false


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	await _wait(func() -> bool: return main.get("title") != null, 30.0)
	var Settings := preload("res://scripts/settings.gd")
	_was_pause = Settings.get_value("pause_when_needed")
	Settings.set_value("pause_when_needed", false)
	main.title.visible = false
	main.title.closed.emit()
	var up: bool = await _wait(func() -> bool: return main.terrain != null and main.terrain.width > 0 and main.towns != null \
			and not main.towns.towns.is_empty() and not main.towns.building(), 500.0)
	if not up:
		print("CROWD the realm never came up: FAIL")
		_end(2)
		return
	await _wait(func() -> bool:
		var intro: Node = main.get("intro")
		if intro and intro.visible:
			var k := InputEventKey.new()
			k.keycode = KEY_SPACE
			k.pressed = true
			Input.parse_input_event(k)
		var ui: Node = main.get("ui")
		if ui and bool(ui.get("paused")) and (intro == null or not intro.visible):
			ui.top_bar._toggle_pause()
		return (intro == null or not intro.visible), 300.0)
	var field: Node3D = load("res://scripts/army_field.gd").new(main, "900")
	var shadow := Shadow.new(field)
	field.set("crowd", shadow)  # the battle's crowd: the new way, the old walking beside it
	main.add_child(field)
	if not await _wait(func() -> bool: return (field.get("sides") as Array).size() == 2, 180.0):
		print("CROWD the battle was never raised: FAIL")
		_end(2)
		return
	if not await _wait(func() -> bool: return float(field.get("clock")) >= 0.0, 180.0):
		print("CROWD the battle never began: FAIL")
		_end(2)
		return
	var frames := 0
	var moving_frames := 0
	var compared := 0
	var off_frames := 0
	var off_men := 0
	var worst := 0.0
	var worst_yaw := 0.0
	var first_off := ""
	var was := PackedVector3Array()
	var report := 0.0
	var nodes_new := -1
	var nodes_old := -1
	var men_most := 0
	while float(field.get("clock")) < SECS and not bool(field.get("_over")) and is_instance_valid(field):
		await process_frame
		frames += 1
		var off := 0
		var moved := false
		var live := 0
		var at: PackedVector3Array = shadow.at
		var yaw: PackedFloat32Array = shadow.yaw
		for m in at.size():
			if shadow._gone[m] == 1 or not is_instance_valid(shadow.bodies[m]):
				continue
			live += 1
			var body := shadow.bodies[m]
			var bp := body.global_position
			compared += 1
			if at[m] != bp:
				off += 1
				worst = maxf(worst, at[m].distance_to(bp))
				if first_off == "":
					first_off = "frame %d man %d: crowd %s runner %s" % [frames, m, str(at[m]), str(bp)]
			worst_yaw = maxf(worst_yaw, absf(angle_difference(yaw[m], body.rotation.y)))
			if m < was.size() and was[m] != at[m]:
				moved = true
		if frames <= TRACE_FRAMES and TRACE < at.size() and is_instance_valid(shadow.bodies[TRACE]):
			var mo: Node = shadow.bodies[TRACE].get_node("Mover")
			var t := TRACE
			print("TRACE f%d crowd at %s on %d owed %.5f steer %d vel %s i %d way %d lapse %.4f | runner at %s proc %s owed %.5f steer %s vel %s i %d way %d lapse %.4f | frame %d" % [frames,
				str(at[t]), shadow._on[t], shadow._owed[t], shadow._steer[t], str(shadow._vel[t]), shadow._i[t], shadow._way[t].size(), shadow._lapse[t],
				str(shadow.bodies[t].global_position), str(mo.is_processing()), float(mo.get("_owed")), str(mo.get("_steer")), str(mo.get("_vel")), int(mo.get("_i")), (mo.get("_way") as PackedVector3Array).size(), float(mo.get("_lapse")), Engine.get_process_frames()])
		was = at.duplicate()
		men_most = maxi(men_most, live)
		if moved:
			moving_frames += 1
		if off > 0:
			off_frames += 1
			off_men += off
		if nodes_new < 0 and live > 0:
			var shadows := 0
			for b in shadow.bodies:
				if is_instance_valid(b):
					shadows += _count(b)
			nodes_old = _count(field)
			nodes_new = nodes_old - shadows
		report += 1.0
		if int(report) % 60 == 0:
			print("CROWD t=%.1f frame %d: %d men, %d frames moving, %d men-frames compared, %d off" % [float(field.get("clock")), frames, live, moving_frames, compared, off_men])
	print("CROWD battle over at t=%.1f after %d frames; most men %d" % [float(field.get("clock")), frames, men_most])
	print("CROWD nodes in the battle's field: %d with the crowd (old way %d: %d more, the runners)" % [nodes_new, nodes_old, nodes_old - nodes_new])
	if first_off != "":
		print("CROWD first difference: %s" % first_off)
	_check(off_men == 0, "every man's place equals his old runner's, every frame (%d men-frames, %d off in %d frames, worst %.9f)" % [compared, off_men, off_frames, worst])
	_check(worst_yaw <= YAW_MOST, "every man's facing within %.4f rad of his runner's (worst %.7f)" % [YAW_MOST, worst_yaw])
	_check(moving_frames >= FRAMES_LEAST, "men walked on %d frames (at least %d)" % [moving_frames, FRAMES_LEAST])
	_check(nodes_new >= 0 and nodes_old - nodes_new >= 2 * men_most, "no node a man: %d nodes, old way %d (%d men)" % [nodes_new, nodes_old, men_most])
	print("CROWD %d failures" % fail)
	_end(1 if fail > 0 else 0)


func _count(n: Node) -> int:
	var c := 1
	for ch in n.get_children():
		c += _count(ch)
	return c


func _end(code: int) -> void:
	preload("res://scripts/settings.gd").set_value("pause_when_needed", _was_pause)
	quit(code)
