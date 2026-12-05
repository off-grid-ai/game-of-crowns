extends SceneTree
## Checks paths a played run rarely reaches or a run's probe can't see (ISSUES B10, U10, U16, M13), with the main thread's cost of each, the
## old way beside the new. Fails (exit 1) on a wrong result.
##   B10: blood.gd spray reuses a parent's finished emitters (was a new GPUParticles3D and material per blow).
##   U10: likeness.gd fetches a portrait once however often load_all asks, and decodes it on a Jobs worker.
##   U16: a voice clip made into audio on a Jobs worker (bridge.gd voice) gives a playable AudioStreamWAV.
##   M13: the VAT regiment fades its men stepped together in one _process that stops when they are done (was an empty
##        _process every frame per regiment and a Tween per man).
##   godot --headless --path realm -s res://tools/small_fixes_probe.gd

const Blood := preload("res://scripts/blood.gd")
const PIC := "res://assets/portraits/painted/generated-0b5ee9ef79.jpg"

var _bad := 0


func _initialize() -> void:
	_run.call_deferred()


func _ok(what: String, good: bool) -> void:
	print("SMALL %s %s" % ["ok  " if good else "FAIL", what])
	if not good:
		_bad += 1


func _run() -> void:
	await process_frame
	await _blood()
	await _voice()
	await _likeness()
	await _vat()
	print("SMALL done: %d failed" % _bad)
	quit(1 if _bad > 0 else 0)


# --- B10 -------------------------------------------------------------------------------------------------------------
func _blood() -> void:
	var parent := Node3D.new()
	root.add_child(parent)
	var t0 := Time.get_ticks_usec()
	for i in 12:
		Blood.spray(parent, Vector3(i, 1, 0), Vector3.FORWARD, 0.0, 1.0)
	var first := Time.get_ticks_usec() - t0
	_ok("blood: 12 blows at once make 12 emitters (%d)" % _emitters(parent), _emitters(parent) == 12)
	await create_timer(1.6).timeout  # every burst over (lifetime 0.9 s): all back in the parent's idle list
	t0 = Time.get_ticks_usec()
	for i in 12:
		Blood.spray(parent, Vector3(i, 1, 2), Vector3.LEFT, 0.0, 1.0)
	var again := Time.get_ticks_usec() - t0
	_ok("blood: 12 more blows after the first burst reuse them (%d emitters)" % _emitters(parent), _emitters(parent) == 12)
	# The old way, for its main-thread cost: a new emitter, material and quad per blow.
	var old_parent := Node3D.new()
	root.add_child(old_parent)
	t0 = Time.get_ticks_usec()
	for i in 12:
		_old_spray(old_parent, Vector3(i, 1, 0), Vector3.FORWARD, 1.0)
	var old := Time.get_ticks_usec() - t0
	print("SMALL blood: 12 blows: old way %d us; pooled, first %d us (made), again %d us (reused)" % [old, first, again])
	await create_timer(0.3).timeout  # the spatters laid 0.3 s after each blow, before their parents go
	parent.queue_free()
	old_parent.queue_free()


func _emitters(parent: Node) -> int:
	return parent.get_children().filter(func(c): return c is GPUParticles3D).size()


func _old_spray(parent: Node, at: Vector3, dir: Vector3, unit: float) -> void:
	var p := GPUParticles3D.new()
	p.one_shot = true
	p.amount = 36
	p.lifetime = 0.9
	p.explosiveness = 0.95
	p.local_coords = false
	var m := ParticleProcessMaterial.new()
	m.direction = (dir + Vector3.UP * 0.35).normalized()
	m.spread = 28.0
	m.initial_velocity_min = 1.2 * unit
	m.initial_velocity_max = 3.2 * unit
	m.gravity = Vector3(0, -9.8 * unit, 0)
	p.process_material = m
	var q := QuadMesh.new()
	q.size = Vector2.ONE * 0.05 * unit
	p.draw_pass_1 = q
	parent.add_child(p)
	p.global_position = at
	p.emitting = true
	p.finished.connect(p.queue_free)


# --- U16 -------------------------------------------------------------------------------------------------------------
func _voice() -> void:
	var wav := _wav(22050, 22050 * 4)  # four seconds of a voice line's size
	var t0 := Time.get_ticks_usec()
	var direct := AudioStreamWAV.load_from_buffer(wav)
	var old := Time.get_ticks_usec() - t0
	var got := [null]
	t0 = Time.get_ticks_usec()
	root.get_node("/root/Jobs").run(func() -> Variant: return AudioStreamWAV.load_from_buffer(wav), func(s: Variant) -> void: got[0] = s, "voice")
	var asked := Time.get_ticks_usec() - t0
	for i in 120:
		if got[0] != null:
			break
		await process_frame
	var s: Variant = got[0]
	_ok("voice: the worker's clip is an AudioStreamWAV as long as the main thread's (%.2f s)" % (s.get_length() if s is AudioStreamWAV else -1.0),
		s is AudioStreamWAV and direct != null and absf((s as AudioStreamWAV).get_length() - direct.get_length()) < 0.001)
	print("SMALL voice: a 4 s clip on the main thread: old way %d us, now %d us to hand it to the worker" % [old, asked])


static func _wav(rate: int, samples: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(44 + samples * 2)
	b.encode_u32(0, 0x46464952)  # RIFF
	b.encode_u32(4, 36 + samples * 2)
	b.encode_u32(8, 0x45564157)  # WAVE
	b.encode_u32(12, 0x20746d66)  # "fmt "
	b.encode_u32(16, 16)
	b.encode_u16(20, 1)  # PCM
	b.encode_u16(22, 1)  # mono
	b.encode_u32(24, rate)
	b.encode_u32(28, rate * 2)
	b.encode_u16(32, 2)
	b.encode_u16(34, 16)
	b.encode_u32(36, 0x61746164)  # data
	b.encode_u32(40, samples * 2)
	for i in samples:
		b.encode_s16(44 + i * 2, int(sin(i * 0.05) * 8000.0))
	return b


# --- U10 -------------------------------------------------------------------------------------------------------------
## A stand-in for main with a stand-in bridge: /portraits lists one portrait, /portrait gives its bytes.
func _likeness() -> void:
	var scene := Node.new()
	var fake := GDScript.new()
	fake.source_code = "extends Node\nvar bridge: Node\n"
	fake.reload()
	scene.set_script(fake)
	var br := Node.new()
	var bs := GDScript.new()
	bs.source_code = """extends Node
var pic := PackedByteArray()
var fetches := 0
func fetch_raw(path: String, cb: Callable) -> void:
	if path == "/portraits":
		cb.call.call_deferred(200, JSON.stringify({"ids": ["r1"], "painting": []}).to_utf8_buffer(), "application/json")
	else:
		fetches += 1
		cb.call.call_deferred(200, pic, "image/jpeg")
"""
	bs.reload()
	br.set_script(bs)
	br.set("pic", FileAccess.get_file_as_bytes(PIC) if FileAccess.file_exists(PIC) else _jpg())
	scene.set("bridge", br)
	scene.add_child(br)
	root.add_child(scene)
	current_scene = scene
	var lk: Node = preload("res://scripts/likeness.gd").new()
	scene.add_child(lk)
	var arrived := [0]
	lk.changed.connect(func(_id): arrived[0] += 1)
	lk.load_all()
	lk.load_all()  # main.gd asks on the menu closing and again 8 s on
	for i in 240:
		if arrived[0] > 0:
			break
		await process_frame
	await create_timer(0.3).timeout
	_ok("likeness: load_all twice fetches the portrait once (%d)" % int(br.get("fetches")), int(br.get("fetches")) == 1)
	_ok("likeness: the portrait arrives once, decoded (%d)" % arrived[0], arrived[0] == 1)
	var img := Image.new()
	var bytes: PackedByteArray = br.get("pic")
	var t0 := Time.get_ticks_usec()
	img.load_jpg_from_buffer(bytes)
	print("SMALL likeness: a %dx%d portrait decoded on the main thread takes %d us (the old way, once per fetch); now on a worker" % [img.get_width(), img.get_height(), Time.get_ticks_usec() - t0])


static func _jpg() -> PackedByteArray:
	var img := Image.create(256, 256, false, Image.FORMAT_RGB8)
	img.fill(Color(0.6, 0.4, 0.3))
	return img.save_jpg_to_buffer()


# --- M13 -------------------------------------------------------------------------------------------------------------
const MEN := 2000


func _vat() -> void:
	var vat := VATMultiMeshInstance3D.new()
	vat.multimesh = MultiMesh.new()
	vat.instance_count = MEN
	root.add_child(vat)
	await process_frame
	_ok("vat: a regiment standing does not process", not vat.is_processing())
	for i in MEN:
		vat.update_instance_alpha(i, 1.0)
	var t0 := Time.get_ticks_usec()
	for i in MEN:
		vat.fade_out_instance(i, 1.0, randf_range(0.0, 0.5))
	var ask_new := Time.get_ticks_usec() - t0
	var during_new := await _process_ms(1.8)
	var faded := true
	for i in MEN:
		faded = faded and vat._custom_of(i).a <= 0.0001
	_ok("vat: %d men faded to nothing" % MEN, faded)
	_ok("vat: the regiment stops processing once they are done", not vat.is_processing())
	# The old way: a Tween per man on the same node.
	for i in MEN:
		vat.update_instance_alpha(i, 1.0)
	t0 = Time.get_ticks_usec()
	for i in MEN:
		var tw := vat.create_tween()
		tw.tween_method(vat._do_tween_fade.bind(i), 1.0, 0.0, 1.0).set_delay(randf_range(0.0, 0.5))
	var ask_old := Time.get_ticks_usec() - t0
	var during_old := await _process_ms(1.8)
	print("SMALL vat: %d men's fades asked: old way %d us, now %d us; main-thread process per frame while fading: old %.2f ms, now %.2f ms" % [MEN, ask_old, ask_new, during_old, during_new])
	vat.queue_free()


## The engine's process time per frame (ms), averaged over `secs`.
func _process_ms(secs: float) -> float:
	var total := 0.0
	var n := 0
	var end := Time.get_ticks_msec() + int(secs * 1000.0)
	while Time.get_ticks_msec() < end:
		await process_frame
		total += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		n += 1
	return total / maxi(n, 1)
