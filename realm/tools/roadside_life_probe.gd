extends SceneTree
## Headless check that the roadside's life looks only when the camera moved or a site was raised, and then only at
## the sites near it (Mac 2026-12-04: work only on what changed, only within the view; the frame report had _life
## filter every site and sort them by distance every half second). The real roadside.gd; 900 stand-in sites over a
## 600 x 600 realm, a camera. Asserts:
##   - the first look asks about the sites near the camera only (not all 900);
##   - with the camera still, N half-seconds make no look;
##   - the camera nudged under life.move: still no look; moved past it: one look;
##   - a site raised: one look.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/roadside_life_probe.gd

const Roadside := preload("res://scripts/roadside.gd")
const N := 60
const SIDE := 30

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _ticks(r: Node, n: int) -> void:
	for i in n:
		await process_frame
		r._life(0.5)


func _run() -> void:
	var s := GDScript.new()
	s.source_code = "extends Node\nvar scenes := Node.new()\n"
	s.reload()
	var main := Node.new()
	main.set_script(s)
	root.add_child(main)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.global_position = Vector3(300, 20, 300)
	var r: Node = Roadside.new(main)
	root.add_child(r)
	r.set_process(false)  # the probe steps it itself
	for i in SIDE * SIDE:
		var site := {"kind": "probe", "at": Vector2((i % SIDE) * 20.0 + 5.0, (i / SIDE) * 20.0 + 5.0), "node": Node3D.new()}
		r._sites.append(site)
		r._file(site)
	await _ticks(r, 1)
	_check(r.life_looks == 1, "the first look (%d)" % r.life_looks)
	_check(r.sites_seen > 0 and r.sites_seen < SIDE * SIDE / 10, "it asks about the sites near the camera only: %d of %d" % [r.sites_seen, SIDE * SIDE])
	r.life_looks = 0
	r.sites_seen = 0
	await _ticks(r, N)
	_check(r.life_looks == 0 and r.sites_seen == 0, "camera still: %d ticks make no look (%d looks, %d sites)" % [N, r.life_looks, r.sites_seen])
	cam.global_position += Vector3(0.5, 0, 0.5)
	await _ticks(r, 5)
	_check(r.life_looks == 0, "nudged under life.move: no look (%d)" % r.life_looks)
	cam.global_position += Vector3(10, 0, 0)
	await _ticks(r, 5)
	_check(r.life_looks == 1, "moved past it: one look (%d)" % r.life_looks)
	r.life_looks = 0
	var site := {"kind": "probe", "at": Vector2(312, 300), "node": Node3D.new()}
	r._sites.append(site)
	r._file(site)
	await _ticks(r, 5)
	_check(r.life_looks == 1, "a site raised: one look (%d)" % r.life_looks)
	for x in r._sites:
		x["node"].free()
	print("ROADSIDE LIFE %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
