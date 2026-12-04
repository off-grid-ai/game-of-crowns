extends SceneTree
## Headless check that the site signs' sight lines are cast only when the lens moved, a sign came or the buildings
## changed, and only for the signs near the lens (Mac 2026-12-04: work only on what changed, only within the view;
## the frame report had every sign in range ray-cast four times a second). The real camera_rig.gd; 400 signs over a
## 1000 x 1000 realm. Asserts:
##   - the first look casts the signs near the lens only;
##   - the lens still, N looks cast nothing;
##   - a sign made near the lens: one look; the lens moved: one look.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/sign_sight_probe.gd

const Rig := preload("res://scripts/camera_rig.gd")
const N := 60
const SIDE := 20

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _sign(at: Vector3) -> void:
	var holder := Node3D.new()
	var l := Label3D.new()
	l.text = "The Prancing Pony"
	l.visibility_range_end = 30.0
	holder.add_child(l)
	root.add_child(holder)
	holder.global_position = at
	Rig._signs_new.append(l)  # as sign_over files it


func _looks(rig: Node, n: int) -> void:
	for i in n:
		await process_frame
		rig._signs_check = 0.0  # the look's own throttle open each time
		rig._hide_signs()


func _run() -> void:
	var rig: Node = Rig.new()
	root.add_child(rig)
	rig.set_process(false)  # the probe steps it itself
	for i in SIDE * SIDE:
		_sign(Vector3((i % SIDE) * 50.0 + 10.0, 0.0, (i / SIDE) * 50.0 + 10.0))
	rig.cam.global_position = Vector3(500, 15, 515)
	await _looks(rig, 1)
	_check(rig.sign_looks == 1, "the first look (%d)" % rig.sign_looks)
	_check(rig.signs_cast > 0 and rig.signs_cast < SIDE * SIDE / 10, "it casts the signs near the lens only: %d of %d" % [rig.signs_cast, SIDE * SIDE])
	rig.sign_looks = 0
	rig.signs_cast = 0
	await _looks(rig, N)
	_check(rig.sign_looks == 0 and rig.signs_cast == 0, "the lens still: %d looks cast nothing (%d looks, %d cast)" % [N, rig.sign_looks, rig.signs_cast])
	_sign(Vector3(505, 0, 505))
	await _looks(rig, 5)
	_check(rig.sign_looks == 1, "a sign made near the lens: one look (%d)" % rig.sign_looks)
	rig.sign_looks = 0
	rig.cam.global_position = Vector3(200, 15, 215)
	await _looks(rig, 5)
	_check(rig.sign_looks == 1, "the lens moved: one look (%d)" % rig.sign_looks)
	print("SIGN SIGHT %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
