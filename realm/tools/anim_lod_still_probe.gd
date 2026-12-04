extends SceneTree
## anim_lod.gd's still lens and the crowd's VAT reach (2026-12-04 frame report: the per-body distance pass ran every
## frame on the main thread though the lens stood still; most of the ring should be drawn by the VAT crowd).
##  1. A still lens: the distance pass is skipped (AnimLod.skipped counts, no body's look renewed but the one share every
##     lod.still_every frames); a moved lens or a new body runs it again.
##  2. The VAT/skeleton split at people.json lod.vat under the camera's floor and a town's go_to distances: the share
##     of the frame's height whose ground lies nearer than VatCrowd.AT (those keep a skeleton).
##  3. The clips townsfolk may play that the VAT bake leaves out (tools/crowd_vat_bake.gd's list), named.
## Headless: cd realm && godot --headless --path . -s res://tools/anim_lod_still_probe.gd

const AnimLod := preload("res://scripts/anim_lod.gd")
const VatCrowd := preload("res://scripts/vat_crowd.gd")
const People := preload("res://scripts/people.gd")
const Data := preload("res://scripts/data.gd")
const FRAMES := 48

var _fail := 0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 120.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("PASS " if ok else "FAIL ") + what)
	if not ok:
		_fail += 1


func _frames(n: int) -> void:
	for i in n:
		await process_frame


## Bodies looked at afresh over the last `since` frames (their every() answer renewed).
func _renewed(since: int) -> int:
	var now := Engine.get_process_frames()
	var n := 0
	for key in AnimLod._seen:
		if now - int(AnimLod._seen[key][0]) < since:
			n += 1
	return n


func _run() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.global_position = Vector3(0, 6, 8)
	cam.look_at(Vector3.ZERO, Vector3.UP)
	var lod := AnimLod.new()
	root.add_child(lod)
	var bodies := 40
	for i in bodies:
		var b := Node3D.new()
		root.add_child(b)
		b.global_position = Vector3(float(i % 8) - 4.0, 0, float(i / 8) * 2.0 - 4.0)
		var mesh := MeshInstance3D.new()
		mesh.mesh = BoxMesh.new()
		b.add_child(mesh)
		var ap := AnimationPlayer.new()
		b.add_child(ap)
		AnimLod.add(ap)
	await _frames(8)  # every body looked at once
	_check(AnimLod._meshes.size() >= bodies, "each body's meshes found once as it was handed over (%d)" % AnimLod._meshes.size())

	# 1. Still lens.
	var p0 := AnimLod.passes
	var s0 := AnimLod.skipped
	await _frames(FRAMES)
	var still_passes := AnimLod.passes - p0
	var still_skips := AnimLod.skipped - s0
	var still_renewed := _renewed(FRAMES)
	var share := ceili(float(bodies) / AnimLod.RECHECK)
	var sweeps := ceili(float(FRAMES) / AnimLod.STILL_EVERY)
	print("STILL %d frames: %d passes, %d skipped, %d looks renewed (one share of %d every %d frames)" % [FRAMES, still_passes, still_skips, still_renewed, share, AnimLod.STILL_EVERY])
	_check(still_passes == 0 and still_skips == FRAMES, "a still lens skips the per-body distance pass every frame")
	_check(still_renewed <= share * sweeps, "a still lens looks at no more than its one share each still_every frames (%d <= %d)" % [still_renewed, share * sweeps])

	# A moved lens: the pass every frame, every body looked at afresh each RECHECK frames.
	p0 = AnimLod.passes
	for i in FRAMES:
		cam.global_position += Vector3(0.1, 0, 0)
		await process_frame
	var moved_passes := AnimLod.passes - p0
	var moved_renewed := _renewed(AnimLod.RECHECK * 2)
	print("MOVING %d frames: %d passes, %d looks renewed in the last %d frames" % [FRAMES, moved_passes, moved_renewed, AnimLod.RECHECK * 2])
	_check(moved_passes == FRAMES, "a moving lens runs the pass every frame")
	_check(moved_renewed >= bodies, "a moving lens looks at every body within RECHECK frames")

	# A lens moved under still_move in all: still; a new body: one pass.
	await _frames(2)
	p0 = AnimLod.passes
	for i in 10:
		cam.global_position += Vector3(AnimLod.STILL_MOVE * 0.05, 0, 0)
		await process_frame
	_check(AnimLod.passes - p0 == 0, "a lens drifting under still_move stays still")
	var nb := Node3D.new()
	root.add_child(nb)
	var nap := AnimationPlayer.new()
	nb.add_child(nap)
	AnimLod.add(nap)
	p0 = AnimLod.passes
	await _frames(3)
	_check(AnimLod.passes - p0 == 1, "a body handed over ends the still spell for one pass (%d)" % (AnimLod.passes - p0))

	# 2. The split at VatCrowd.AT.
	var at := VatCrowd.AT
	_check(is_equal_approx(at, Data.num("people", "lod.vat", -1.0)), "VatCrowd.AT is people.json lod.vat (%.1f)" % at)
	VatCrowd.use_graphics("lod_rich")
	_check(is_equal_approx(VatCrowd.AT, Data.num("people", "lod_rich.vat", -1.0)), "Finest's AT is lod_rich.vat (%.1f)" % VatCrowd.AT)
	var lens_floor := Data.num("camera", "floor", 10.0)
	var near := float((Data.value("camera", "rig", {}) as Dictionary).get("pitch", {}).get("near", 30.0))
	for dist in [lens_floor, 13.0, 16.0]:
		for pitch in [near, 36.0, 40.0]:
			var whole := _share_nearer(dist, pitch, 45.0, at)
			print("SPLIT lens %.0f, %.0f deg down, fov 45: bottom edge %.1f from the lens, centre %.1f; %.0f%% of the frame's height keeps skeletons, %.0f%% VAT" % [dist, pitch, _ground_at(dist, pitch, -22.5), dist, whole * 100.0, (1.0 - whole) * 100.0])
			if dist > lens_floor:
				_check(whole == 0.0, "at a town's go_to distance %.0f every body on screen is VAT" % dist)
			else:
				_check(whole > 0.0 and whole < 0.3, "at the floor only the foreground keeps skeletons")

	# 3. Clips the bake leaves out.
	var bake: GDScript = load("res://tools/crowd_vat_bake.gd")
	var listed: Array = Data.value("people", "vat.clips", [])
	if listed.is_empty():
		listed = bake.get_script_constant_map()["CENSUS"] + People.IDLES + People.TALKS + People.WALKS
	var lib := People.library()
	var data_text := ""
	for f in DirAccess.get_files_at("res://data"):
		if f.ends_with(".json"):
			data_text += FileAccess.get_file_as_string("res://data/" + f)
	var missing: Array[String] = []
	var named: Array[String] = []
	for c in lib.get_animation_list():
		if String(c) in listed:
			continue
		missing.append(String(c))
		if ("\"%s\"" % c) in data_text:
			named.append(String(c))
	print("CLIPS library %d, baked list %d, not baked %d" % [lib.get_animation_list().size(), listed.size(), missing.size()])
	print("CLIPS not baked and named in data/*.json (%d): %s" % [named.size(), ", ".join(named)])
	print("CLIPS not baked (all): %s" % ", ".join(missing))
	_check(named.is_empty(), "every clip named in data/*.json is baked for the crowd (no Idle stand-in far off)")
	print("CROWD bake on disk: %s" % ("yes" if DirAccess.dir_exists_absolute(VatCrowd.DIR) else "NO (res://baked/crowd missing: run tools/crowd_vat_bake.gd; until then every body keeps a skeleton)"))

	print("ANIM_LOD_STILL %s" % ("PASS" if _fail == 0 else "FAIL (%d)" % _fail))
	quit(0 if _fail == 0 else 1)


## World units from the lens to the ground along a ray `off` degrees above the view's middle.
static func _ground_at(dist: float, pitch: float, off: float) -> float:
	var h := dist * sin(deg_to_rad(pitch))
	var down := deg_to_rad(pitch - off)
	return h / sin(down) if down > 0.0 else INF


## Share of the frame's height (rows evenly in angle tangent, as a pinhole lens) whose ground is nearer than `at`.
static func _share_nearer(dist: float, pitch: float, fov: float, at: float) -> float:
	var rows := 200
	var t := tan(deg_to_rad(fov * 0.5))
	var n := 0
	for r in rows:
		var v := -1.0 + 2.0 * (r + 0.5) / rows
		var off := rad_to_deg(atan(v * t))
		if _ground_at(dist, pitch, off) < at:
			n += 1
	return float(n) / rows
