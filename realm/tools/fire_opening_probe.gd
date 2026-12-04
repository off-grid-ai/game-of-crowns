extends SceneTree
## Headless check that standing the opening's burnt houses never lands in one frame (Mac 2026-12-04: the main thread
## only applies finished results; the new chronicle's frame report had fire at 1.41 s, 1.409 s of it in ONE frame).
## The cause: fire.gd made its flame, smoke and scorch textures on the main thread the first time a burnt house was
## charred, each sprite read back from the GPU (CompressedTexture2D.get_image: a render-thread sync and a full GPU stall,
## ~15 of them) and redrawn pixel by pixel in GDScript; and every house of every burnt town on screen charred at once.
## Headless has no GPU, so the readback's stall can't be timed here: the probe asserts no sheet is painted on the main
## thread (Fire.painted_on_main), and times the rest. The real fire.gd and view_tier.gd; a stand-in store and main; a razed town of HOMES
## houses in kit batches among FILLER other nodes. Asserts:
##   - no flame, smoke or scorch sheet is painted on the main thread (each get_image there: a render-thread sync and a
##     GPU stall), and the first flame, smoke and hearth materials cost under MAT_MS on the main thread;
##   - no frame spends more than BUDGET_MS of main thread in fire while the opening's burnt houses stand;
##   - every house the fact names burnt stands charred within FRAMES frames, each with its scorch textured.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/fire_opening_probe.gd

const Fire := preload("res://scripts/fire.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Batch := preload("res://scripts/batch.gd")
const HOMES := 60
const KINDS := 6
const FILLER := 800
const FRAMES := 600
const BUDGET_MS := 12.0
const MAT_MS := 8.0

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _node(base: String, src: String) -> Node:
	var s := GDScript.new()
	s.source_code = "extends %s\n%s" % [base, src]
	s.reload()
	var n: Node = ClassDB.instantiate(base)
	n.set_script(s)
	return n


func _run() -> void:
	var st := _node("Node", "signal synced\nsignal cleared\nsignal record_changed(kind: String, id: int, now: Dictionary, was: Dictionary)\nvar scopes := {}\nfunc town(id: int) -> Blackboard:\n\tif not scopes.has(id):\n\t\tscopes[id] = Blackboard.new()\n\treturn scopes[id]\nfunc emit(_k, _at):\n\tpass\n")
	root.add_child(st)
	var towns := _node("Node3D", "var towns := {}\nvar _queue := {}\n")
	root.add_child(towns)
	var t := Node3D.new()
	towns.add_child(t)
	t.set_meta("city", 0)
	for i in FILLER:
		t.add_child(Node3D.new())  # a town's other pieces: people, props, wares
	var homes := []
	var per := {}  # kind -> transforms
	for i in HOMES:
		var kind := "kit_%d" % (i % KINDS)
		var at := Vector3((i % 10) * 0.6 - 3.0, 0.0, (i / 10) * 0.6 - 1.8)
		var list: Array = per.get(kind, [])
		homes.append([at + Vector3(0, 0, 0.15), Vector3.BACK, at, kind, list.size(), "h%d" % i])
		list.append(Transform3D(Basis(), at))
		per[kind] = list
	for kind in per:
		var mesh := BoxMesh.new()
		mesh.size = Vector3(0.24, 0.3, 0.24)
		mesh.material = StandardMaterial3D.new()
		var b: MultiMeshInstance3D = Batch.make(kind, mesh, per[kind])
		b.set_meta("kind", kind)
		t.add_child(b)
	t.set_meta("homes", homes)
	towns.towns[0] = {"node": t, "data": {"id": 0}}
	st.town(0).set_var(&"burnt", 1.0)  # razed in the opening: every house stands burnt
	var main := _node("Node", "var towns\nvar awareness\nvar bridge\nvar villagers\n")
	main.towns = towns
	main.awareness = st
	root.add_child(main)
	root.size = Vector2i(1600, 900)  # headless opens a 100 x 100 window
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.look_at_from_position(Vector3(0, 6, 6), Vector3.ZERO)
	var vt: Node = ViewTier.new()
	root.add_child(vt)
	var m0 := Time.get_ticks_usec()
	Fire._soft_material(false, 2.0)
	Fire._smoke_material()
	Fire._flame_material(true)
	var mat_ms := (Time.get_ticks_usec() - m0) / 1000.0
	var fire: Node = Fire.new()
	fire.main = main
	root.add_child(fire)
	fire.set_process(false)  # the probe steps it and times each frame
	var worst := 0.0
	var spent := 0.0
	var done_at := -1
	for f in FRAMES:
		await process_frame
		var t0 := Time.get_ticks_usec()
		fire._process_timed(1.0 / 60.0)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		worst = maxf(worst, ms)
		spent += ms
		if done_at < 0 and _charred(fire) == HOMES:
			done_at = f
	_check(Fire.painted_on_main == 0, "no sheet painted on the main thread (%d)" % Fire.painted_on_main)
	_check(mat_ms < MAT_MS, "the first flame, smoke and hearth materials cost %.1f ms of main thread (< %.0f)" % [mat_ms, MAT_MS])
	print("FIRE OPENING worst frame %.1f ms, %.1f ms in all, %d houses charred by frame %d" % [worst, spent, _charred(fire), done_at])
	_check(worst < BUDGET_MS, "no frame spends %.0f ms or more in fire standing the opening's burnt houses (worst %.1f ms)" % [BUDGET_MS, worst])
	_check(done_at >= 0, "every burnt house stands charred within %d frames (%d of %d)" % [FRAMES, _charred(fire), HOMES])
	var textured := true
	for k in fire._burnt:
		for c in (fire._burnt[k]["shell"] as Node).get_children():
			if c is Decal and (c as Decal).texture_albedo == null:
				textured = false
	_check(textured and not fire._burnt.is_empty(), "each charred house's scorch has its texture")
	print("FIRE OPENING %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)


func _charred(fire: Node) -> int:
	var n := 0
	for k in fire._burnt:
		if is_instance_valid(fire._burnt[k]["shell"]):
			n += 1
	return n
