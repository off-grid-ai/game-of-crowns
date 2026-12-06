extends SceneTree
## How tall the realm's figures stand on screen (no GPU): the real rig (camera_rig.gd) in a 1920x1080 view, placed as
## the game places it, and a person (people.gd make), a soldier (army.json man, the height every baked soldier is
## drawn at) and a cow (animals.gd make) stood at the point it looks at. Their bounds are projected through the lens
## (Camera3D.unproject_position) and their height on screen printed in pixels at 1080p, with the ground the frame
## spans (metres), for:
##   default  the view the game starts on and returns to with Z (camera_rig.town_view: camera.json town_view.dist,
##            never under the floor, at town_view.pitch degrees down)
##   closest  the floor (camera.json floor), at the start view's tilt (a wheel zoom keeps it) and at the rig's own pitch
##   sweep    distances 3-16 at the town view's pitch, to pick the numbers from
##   framings the battle at its least (battle.json field.camera.dist, never under the floor), the castle, host and
##            town go-to (camera.json go_to)
## Target (camera.json readability): a standing person want_px tall at the default and at least closest_px at the
## floor; FAILS (exit 1) when either misses.
##   godot --headless --path realm -s res://tools/figure_size_probe.gd

const Rig := preload("res://scripts/camera_rig.gd")
const Data := preload("res://scripts/data.gd")
const M := 0.12  # world_units.gd M: metres to world units
const SIZE := Vector2i(1920, 1080)
const MeshCpu := preload("res://scripts/mesh_cpu.gd")

var rig: Node3D
var vp: SubViewport
var boxes := {}  # figure -> AABB, feet on y 0, centred on the origin


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	for act in ["cam_left", "cam_right", "cam_up", "cam_down", "cam_fast", "cam_turn_left", "cam_turn_right", "cam_tilt_up", "cam_tilt_down"]:
		if not InputMap.has_action(act):
			InputMap.add_action(act)
	vp = SubViewport.new()
	vp.size = SIZE
	vp.own_world_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(vp)
	rig = Rig.new()
	vp.add_child(rig)
	await process_frame
	await _measure_figures()
	var fails := 0
	var floor_d: float = rig.min_distance
	var start_d := maxf(Data.num("camera", "town_view.dist", 19.0), floor_d)
	var start_pitch := Data.num("camera", "town_view.pitch", 40.0)
	var start_tilt := start_pitch - lerpf(30.0, 55.0, pow(_share(start_d), 0.7))  # town_view's own tilt for its distance
	var want: Array = Data.value("camera", "readability.want_px", [40, 60])
	var least_close := float(Data.num("camera", "readability.closest_px", 60.0))
	print("FIGURE floor %.2f, start distance %.2f at %.1f deg down (tilt %.1f), max distance %.1f" % [floor_d, start_d, start_pitch, start_tilt, rig.max_distance])
	print("FIGURE figures (world units, tall x across): %s" % _figs())
	var d := _row("default", start_d, start_tilt)
	var c := _row("closest", floor_d, start_tilt)
	_row("closest_own_pitch", floor_d, 0.0)
	if d["person"] < float(want[0]) or d["person"] > float(want[1]):
		fails += 1
		print("FIGURE FAIL default: a person %.1f px, want %s" % [d["person"], str(want)])
	if c["person"] < least_close:
		fails += 1
		print("FIGURE FAIL closest: a person %.1f px, want at least %.0f" % [c["person"], least_close])
	for s in [3.0, 4.0, 4.5, 5.0, 5.5, 6.0, 7.0, 8.0, 10.0, 12.0, 16.0]:
		_row("sweep_d%.1f_at%.0f" % [s, start_pitch], s, start_pitch - lerpf(30.0, 55.0, pow(_share(s), 0.7)))
	var bf := maxf(Data.num("battle", "field.camera.dist", 5.0), floor_d)
	_row("battle_least", bf, rig.tilt_for(Data.num("battle", "field.camera.pitch", 45.0), bf))
	_row("go_to_castle", maxf(Data.num("camera", "go_to.castle", 11.0), floor_d), 0.0)
	_row("go_to_host", maxf(Data.num("camera", "go_to.host", 12.0), floor_d), 0.0)
	_row("go_to_town_min", maxf(Data.num("camera", "go_to.town_min", 10.0), floor_d), 0.0)
	_row("go_to_town_max", maxf(Data.num("camera", "go_to.town_max", 16.0), floor_d), 0.0)
	print("FIGURE VERDICT: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _share(dist: float) -> float:
	return clampf((dist - rig.min_distance) / maxf(rig.max_distance - rig.min_distance, 0.001), 0.0, 1.0)


func _figs() -> String:
	var out := []
	for k in boxes:
		var b: AABB = boxes[k]
		out.append("%s %.3f (%.2f m) x %.3f" % [k, b.size.y, b.size.y / M, maxf(b.size.x, b.size.z)])
	return ", ".join(out)


## Each figure's standing bounds, feet at y 0, as the game sizes it.
func _measure_figures() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var P: Object = load("res://scripts/people.gd").new()
	if P is Node:
		root.add_child(P)
	var hs := 0.0
	var ws := 0.0
	var n := 0
	for spec in [["townsfolk", "adult", "male"], ["townsfolk", "adult", "female"], ["peasant", "adult", "male"]]:
		for i in 4:
			var p: Node3D = P.make(rng, String(spec[0]), Color.WHITE, String(spec[1]), "", String(spec[2]))
			root.add_child(p)
			await process_frame
			var b := _bounds(p)
			hs += b.end.y
			ws += maxf(b.size.x, b.size.z)
			n += 1
			p.queue_free()
	boxes["person"] = _upright(hs / n, ws / n, ws / n * 0.5)
	var man := Data.num("army", "man", 0.22)
	boxes["soldier"] = _upright(man, 0.5 * M, 0.3 * M)  # army.json man: every baked soldier is drawn this tall; shoulders 0.5 m
	var cow: Node3D = load("res://scripts/animals.gd").make("cow", rng)
	if cow:
		root.add_child(cow)
		await process_frame
		var b := _bounds(cow)
		boxes["cow"] = _upright(b.end.y, maxf(b.size.x, b.size.z), minf(b.size.x, b.size.z))  # side on: its length across
		cow.queue_free()


func _upright(h: float, w: float, d: float) -> AABB:
	return AABB(Vector3(-w * 0.5, 0.0, -d * 0.5), Vector3(w, h, d))


## A node's drawn bounds relative to it, as it stands now: every vertex of its meshes placed by its skeleton's pose (a
## skinned mesh's own AABB is its bind space, a Meshy beast's a hundredfold), as roadside.gd beast_fit measures them.
func _bounds(n: Node3D) -> AABB:
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for g in n.find_children("*", "MeshInstance3D", true, false):
		var mi := g as MeshInstance3D
		if mi.mesh == null or not mi.is_visible_in_tree():
			continue
		var skel := mi.get_node_or_null(mi.skeleton) as Skeleton3D if mi.skin else null
		var bones: Array[Transform3D] = []
		if skel:
			for b in mi.skin.get_bind_count():
				var bi := mi.skin.get_bind_bone(b)
				if bi < 0:
					bi = skel.find_bone(mi.skin.get_bind_name(b))
				bones.append(skel.global_transform * (skel.get_bone_global_pose(bi) if bi >= 0 else Transform3D.IDENTITY) * mi.skin.get_bind_pose(b))
		for sf in mi.mesh.get_surface_count():
			var a: Array = MeshCpu.arrays(mi.mesh, sf)
			var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var bix: Variant = a[Mesh.ARRAY_BONES]
			var wt: Variant = a[Mesh.ARRAY_WEIGHTS]
			var per := 0 if bones.is_empty() or bix == null or wt == null else (bix as PackedInt32Array).size() / maxi(verts.size(), 1)
			for v in verts.size():
				var q := Vector3.ZERO
				if per > 0:
					for k in per:
						var w: float = (wt as PackedFloat32Array)[v * per + k]
						var bone: int = (bix as PackedInt32Array)[v * per + k]
						if w > 0.0 and bone < bones.size():
							q += (bones[bone] * verts[v]) * w
				else:
					q = mi.global_transform * verts[v]
				lo = lo.min(q)
				hi = hi.max(q)
	if lo == Vector3.INF:
		return AABB()
	return AABB(lo - n.global_position, hi - lo)


## Heights on screen (px at 1080p) of each figure stood at the point looked at, the lens at `dist` with `tilt`.
func _row(label: String, dist: float, tilt: float) -> Dictionary:
	rig.step_floor = dist if dist < rig.min_distance else 0.0  # the sweep may look under the floor
	rig.snap(Vector3.ZERO, dist, 0.6)
	rig.tilt = tilt
	rig.goal_tilt = tilt
	rig.apply()
	var cam: Camera3D = rig.cam
	var res := {}
	var parts := []
	for k in boxes:
		var b: AABB = boxes[k]
		var lo := Vector2(INF, INF)
		var hi := -Vector2(INF, INF)
		for i in 8:
			var q := cam.unproject_position(b.get_endpoint(i))
			lo = lo.min(q)
			hi = hi.max(q)
		# Feet to the top of the head, straight up: how tall it reads (the box adds its depth on top).
		var feet := cam.unproject_position(Vector3(0, 0, 0))
		var top := cam.unproject_position(Vector3(0, b.end.y, 0))
		res[k] = absf(feet.y - top.y)
		parts.append("%s %.1f px (box %.0f x %.0f)" % [k, res[k], hi.y - lo.y, hi.x - lo.x])
	var down := rad_to_deg(asin(clampf(cam.global_transform.basis.z.y, -1.0, 1.0)))
	var span := _span(cam)
	print("FIGURE %s: distance %.2f, %.1f deg down, fov %.0f, eye %.1f m up, ground %.0f m across the middle, %.0f m bottom to top: %s" % [
		label, dist, down, cam.fov, cam.global_position.y / M, span.x / M, span.y / M, ", ".join(parts)])
	rig.step_floor = 0.0
	return res


## The ground the frame spans: across its middle row, and from its bottom edge to its top edge down the middle.
func _span(cam: Camera3D) -> Vector2:
	var hit := func(px: Vector2) -> Vector3:
		var o := cam.project_ray_origin(px)
		var dir := cam.project_ray_normal(px)
		if dir.y >= -0.0001:
			return Vector3.INF
		return o + dir * (-o.y / dir.y)
	var l: Vector3 = hit.call(Vector2(0, SIZE.y * 0.5))
	var r: Vector3 = hit.call(Vector2(SIZE.x, SIZE.y * 0.5))
	var b: Vector3 = hit.call(Vector2(SIZE.x * 0.5, SIZE.y))
	var t: Vector3 = hit.call(Vector2(SIZE.x * 0.5, 0))
	return Vector2(l.distance_to(r) if l.is_finite() and r.is_finite() else INF, b.distance_to(t) if b.is_finite() and t.is_finite() else INF)
