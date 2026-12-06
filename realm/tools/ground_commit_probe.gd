extends SceneTree
## Headless check of ground.gd's commit over frames (ISSUES G13 note in spikes-towns.md; GAME_PRACTICES G13: colliders
## never added in bulk in one frame). A place of 64 pieces over many bins is read on the frame's budget (Ground._tick)
## with a small pot, and:
##   - how many bins entered or changed in the space in one frame, at most (printed: main commits every bin of a root in
##     the frame its read ends; this branch a bin at a time on the pot);
##   - its bins end exactly as a twin place's read whole in one ask (Ground.area_free over it: _fresh, unbudgeted):
##     the same bins, the same shapes in each, the same bodies in the space (printed as a signature, the same on main);
##   - an ask over a bin still waiting for its commit sees it committed first (a third place, asked mid-commit).
## Exit 1 on a failure.  godot --headless --path realm -s res://tools/ground_commit_probe.gd

const Ground := preload("res://scripts/ground.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const SIDE := 8  # pieces a side
const GAP := 2.5  # world units between pieces
const AWAY := 100.0  # world units between the places (a multiple of the bin)
const FRAMES_MOST := 3000

var _fails := 0


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 300.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


## A place at `x`: SIDE x SIDE boxes a world unit wide set under it (no owner: read off them, never from a bake).
func _place(x: float) -> Node3D:
	var r := Node3D.new()
	r.name = "Place%d" % int(x)
	r.position = Vector3(x, 0.0, 0.0)
	root.add_child(r)
	for i in SIDE:
		for j in SIDE:
			var box := MeshInstance3D.new()
			var bm := BoxMesh.new()
			bm.size = Vector3(1.0, 1.0, 1.0)
			box.mesh = bm
			box.position = Vector3(0.5 + i * GAP, 0.5, 0.5 + j * GAP)
			r.add_child(box)
	return r


func _area(r: Node3D) -> Rect2:
	return Rect2(r.position.x - 1.0, r.position.z - 1.0, SIDE * GAP + 2.0, SIDE * GAP + 2.0)


static func _rec(r: Node3D) -> Dictionary:
	return Ground._roots.get(r.get_instance_id(), {})


## Each bin of a place's record (keyed by its place, the root's offset taken out): whether its body stands in the space,
## and its shapes (place, kind, data) as the engine holds them.
static func _bins(r: Node3D) -> Dictionary:
	var rec := _rec(r)
	var space: RID = Ground._space
	var off := Vector3i(roundi(r.position.x / Ground.BIN), 0, 0)
	var out := {}
	for bk: Vector3i in rec.get("bins", {}):
		var body: RID = rec["bins"][bk]["body"]
		var shapes: Array = []
		for s in PhysicsServer3D.body_get_shape_count(body):
			var xf := PhysicsServer3D.body_get_shape_transform(body, s)
			xf.origin.x -= r.position.x
			var sh := PhysicsServer3D.body_get_shape(body, s)
			shapes.append(str([xf.origin.snapped(Vector3.ONE * 0.001), xf.basis.get_euler().snapped(Vector3.ONE * 0.001), PhysicsServer3D.shape_get_type(sh), var_to_str(PhysicsServer3D.shape_get_data(sh)).md5_text()]))
		shapes.sort()
		out[bk - off] = [PhysicsServer3D.body_get_space(body) == space, shapes]
	return out


static func _signature(bins: Dictionary) -> String:
	var keys := bins.keys()
	keys.sort()
	var lines: Array = []
	for k in keys:
		lines.append(str([k, bins[k]]))
	return "\n".join(lines)


static func _busy(r: Node3D) -> bool:
	var rec := _rec(r)
	var iid := r.get_instance_id()
	return rec.is_empty() or Ground._dirty.has(iid) or Ground._flying.has(iid) or rec.has("reading") or not (rec["refill"] as Dictionary).is_empty()


func _run() -> void:
	await process_frame
	ViewTier.STAGE_MS = 0.02  # a small pot: the read and the commit carry on over many frames

	# A, on the frame's budget: the bins that change each frame counted.
	var a := _place(0.0)
	Ground.stands(a, _area(a))
	var was := {}
	var most := 0
	var frames := 0
	var changed_frames := 0
	while frames < FRAMES_MOST:
		await process_frame
		frames += 1
		var now := _bins(a)
		var n := 0
		for k in now:
			if not was.has(k) or str(was[k]) != str(now[k]):
				n += 1
		for k in was:
			if not now.has(k):
				n += 1
		if n > 0:
			changed_frames += 1
		most = maxi(most, n)
		was = now
		if not _busy(a):
			break
	_check(not _busy(a), "the place read on the budget is done in %d frames" % frames)
	var standing := 0
	for k in was:
		standing += 1 if bool(was[k][0]) else 0
	print("GROUND bins: %d, standing %d; at most %d changed in one frame, over %d frames" % [was.size(), standing, most, changed_frames])

	# B, its twin, read whole in one ask: the same bins and shapes.
	var b := _place(AWAY)
	Ground.stands(b, _area(b))
	var poly := PackedVector2Array([Vector2(AWAY, 0), Vector2(AWAY + SIDE * GAP, 0), Vector2(AWAY + SIDE * GAP, SIDE * GAP), Vector2(AWAY, SIDE * GAP)])
	Ground.area_free(poly)
	_check(not _busy(b), "the twin read whole in one ask")
	var sa := _signature(was)
	var sb := _signature(_bins(b))
	_check(sa == sb and was.size() > 4, "the budgeted place's bins equal its twin's read in one ask (%d bins)" % was.size())
	print("GROUND signature %s" % sa.md5_text())

	# C, asked over a bin still waiting for its commit (this branch: the commit runs over frames).
	var c := _place(AWAY * 2.0)
	Ground.stands(c, _area(c))
	var asked := false
	for f in FRAMES_MOST:
		await process_frame
		var rec := _rec(c)
		if rec.is_empty() or rec.has("reading") or (rec["refill"] as Dictionary).is_empty():
			if not _busy(c):
				break
			continue
		var bk: Vector3i = (rec["refill"] as Dictionary).keys()[-1]
		var p := Vector3((bk.x + 0.5) * Ground.BIN, 0.5, (bk.y + 0.5) * Ground.BIN)
		var hit := Vector3.INF
		for box in c.get_children():
			var w := (box as Node3D).global_position
			if floori(w.x / Ground.BIN) == bk.x and floori(w.z / Ground.BIN) == bk.y:
				hit = w
				break
		if hit == Vector3.INF:
			continue
		var clear := Ground.is_clear(hit, 0.0)
		_check(not clear, "an ask over a bin waiting for its commit (%s) finds its piece there (%s)" % [bk, p])
		_check((rec["refill"] as Dictionary).is_empty(), "the ask committed the rest of the place first")
		asked = true
		break
	if not asked:
		print("NOTE no bin was ever left waiting for its commit across a frame (every bin committed with its read)")
	for r in [a, b, c]:
		root.remove_child(r)
		r.free()
	await process_frame
	print("ground commit probe: %d failures" % _fails)
	quit(1 if _fails > 0 else 0)
