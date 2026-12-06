extends SceneTree
## Proves the steady-frame write skips in a field battle (docs/perf/MEDIAN.md) give the same picture with less work.
## Headless, no realm and no bridge:
##   godot --headless --path realm -s res://tools/steady_writes_probe.gd
## It checks, failing (exit 1) on a wrong result:
##  1. field_host.gd _follow writes a figure only when his place or facing changed, and after every frame each living
##     man's slot holds exactly what the old every-frame write would have put there (drawn_at/drawn_yaw equal his mark
##     and facing), through a stand, a step, a turn toward a foe, a fall and a raise again;
##  2. army_field.gd _follow_runners marks a troop for re-dressing only when a runner stands somewhere new; a turn on
##     the spot still reaches the yaws field_host reads;
##  3. army_field.gd _fly sends, through Bulk.send, a room sized by Bulk.room to the arrows in the air (64 for a volley
##     of a dozen, was 2048) with a box holding every arrow, and the drawn count as before; Bulk.room grows a buffer as
##     vat_crowd.gd's batches always grew (64, then doubling), so moving them onto it changes nothing.
## Counts are printed against the old way's (every man every frame; every troop every frame; 2048 slots a send).

const FieldHost := preload("res://scripts/field_host.gd")
const ArmyField := preload("res://scripts/army_field.gd")
const Bulk := preload("res://scripts/bulk.gd")
const Visual := preload("res://scripts/army_visual.gd")

const TROOPS := 8
const MEN := 8
const FRAMES := 600  # ten seconds at 60 fps
const DT := 1.0 / 60.0

var _bad := 0
var _side: Node3D
var _batch: Visual.Batch


func _initialize() -> void:
	_run.call_deferred()


func _ok(what: String, good: bool) -> void:
	print("STEADY %s %s" % ["ok  " if good else "FAIL", what])
	if not good:
		_bad += 1


func _run() -> void:
	await process_frame
	_figures()
	_runners()
	_arrows()
	print("STEADY %d failures" % _bad)
	quit(1 if _bad > 0 else 0)


## A troop as field_host.gd's _follow reads it: its node in the tree, its men's marks, facings, sizes, alive, figures.
func _troop(i: int) -> Dictionary:
	var node := Node3D.new()
	node.position = Vector3(i * 3.0, 0.0, 0.0)
	root.add_child(node)
	if _side == null:  # a battle side's one draw of the knight's kit: each troop its rows of it (army_visual.gd Batch)
		_side = Node3D.new()
		root.add_child(_side)
		_batch = Visual.Batch.new(_side, Visual.soldier(Visual.KNIGHT, {}, true))
	var vat := _batch.slice(node, MEN, Color.RED, {}, {})
	var marks := PackedVector3Array()
	var yaws := PackedFloat32Array()
	var sizes := PackedFloat32Array()
	var alive := PackedByteArray()
	for s in MEN:
		marks.append(Vector3((s % 4) * 0.2, 0.0, (s / 4) * 0.2))
		yaws.append(0.1 * s)
		sizes.append(1.0)
		alive.append(1)
	return {"node": node, "vat": vat, "marks": marks, "yaws": yaws, "sizes": sizes, "alive": alive, "tall_k": 0.5}


## Every living man's slot holds what the old code wrote this frame: his mark and his facing.
func _drawn_as_old(r: Dictionary) -> bool:
	var at: PackedVector3Array = r["drawn_at"]
	var yaw: PackedFloat32Array = r["drawn_yaw"]
	var face: PackedFloat32Array = r["men_yaw"]
	var marks: PackedVector3Array = r["marks"]
	var alive: PackedByteArray = r["alive"]
	for s in marks.size():
		if alive[s] == 1 and (at[s] != marks[s] or yaw[s] != face[s]):
			return false
	return true


func _figures() -> void:
	var host = FieldHost.new(null, 0)
	var rows: Array = []
	for i in TROOPS:
		rows.append(_troop(i))
	var same := true
	FieldHost.written = 0
	var old := 0
	for f in FRAMES:
		# Two troops fight from frame 300: each cell tick (0.26 s) their men step a cell and turn on a new foe.
		if f >= 300 and f % 16 == 0:
			for i in 2:
				var r: Dictionary = rows[i]
				var marks: PackedVector3Array = r["marks"]
				var duel := {}
				for s in MEN:
					marks[s] += Vector3(0.0, 0.0, 0.2)
					duel[s] = randf_range(-PI, PI)
				r["marks"] = marks
				r["duel"] = duel
		if f == 450 or f == 500:  # a man falls (his slot goes to his death), and at 500 he stands again
			var alive3: PackedByteArray = rows[3]["alive"]  # a packed array is a value: changed, then put back
			alive3[2] = 0 if f == 450 else 1
			rows[3]["alive"] = alive3
		for r in rows:
			host._follow(r, DT)
			var alive: PackedByteArray = r["alive"]
			old += alive.count(1)
			if not _drawn_as_old(r):
				same = false
	_ok("field_host: every living man's slot holds the old write's place and facing, every frame", same)
	var w := FieldHost.written
	print("STEADY field_host figures written over %d frames, %d troops of %d: %d (old way %d, %.1f%%)" % [FRAMES, TROOPS, MEN, w, old, 100.0 * w / maxf(old, 1)])
	_ok("field_host: standing troops are not written again", w < old / 3)
	_ok("field_host: the fallen man was not counted while he lay (old way %d of %d)" % [old, FRAMES * TROOPS * MEN], old == FRAMES * TROOPS * MEN - 50)
	# The man raised at 500 was written again: his slot is not trusted after his fall.
	_ok("field_host: a man standing again is written", (rows[3]["drawn_yaw"] as PackedFloat32Array)[2] == (rows[3]["men_yaw"] as PackedFloat32Array)[2])
	for r in rows:
		(r["node"] as Node).queue_free()
	host.free()


func _runners() -> void:
	var field = ArmyField.new(null, "60")
	# not in the tree: _follow_runners needs only the troop
	var node := Node3D.new()
	root.add_child(node)
	var runners := {}
	var local := PackedVector3Array()
	var yaws := PackedFloat32Array()
	field.crowd = preload("res://scripts/mover.gd").Crowd.new()  # the battle's men as data (mover.gd Crowd)
	for s in MEN:
		runners[s] = field.crowd.add(Vector3(s * 0.2, 0.0, 0.0), 0.0)
		local.append(Vector3.ZERO)
		yaws.append(0.0)
	var r := {"node": node, "runners": runners, "local": local, "yaws": yaws, "moved": false}
	ArmyField.redressed = 0
	for f in 120:
		if f == 60:
			var at: PackedVector3Array = field.crowd.at
			at[runners[3]] += Vector3(0.0, 0.0, 0.2)  # one man steps
			field.crowd.at = at
		if f == 90:
			var yaw: PackedFloat32Array = field.crowd.yaw
			yaw[runners[4]] = 1.0  # one man turns where he stands
			field.crowd.yaw = yaw
		field._follow_runners(r)
		r["moved"] = false  # _keep_up's part: dressed and cleared
	print("STEADY follow_runners re-dress marks over 120 frames: %d (old way 120)" % ArmyField.redressed)
	_ok("follow_runners: re-dressed on the first look and the one step only", ArmyField.redressed == 2)
	_ok("follow_runners: the stepped man's place reached local", is_equal_approx((r["local"] as PackedVector3Array)[3].z, 0.2))
	_ok("follow_runners: the turned man's facing reached yaws", is_equal_approx((r["yaws"] as PackedFloat32Array)[4], 1.0))
	field.free()
	node.free()


func _arrows() -> void:
	var field = ArmyField.new(null, "60")
	field._arrows = field._arrow_pool()
	var mm: MultiMesh = field._arrows.multimesh
	_ok("arrows: no room before any flies (was 2048)", mm.instance_count == 0)
	var same := true
	for cap: int in [0, 64, 128, 256]:
		for want: int in [1, cap, cap + 1, cap * 3 + 1]:
			var was: int = cap if want <= cap else maxi(64, cap * 2)  # vat_crowd.gd _add before (one copy added at a time)
			if want == cap + 1 or want <= cap:
				same = same and Bulk.room(cap, want) == was
	_ok("Bulk.room grows as vat_crowd's batches did (64, then doubling)", same)
	_ok("Bulk.room stops at the most", Bulk.room(1024, 5000, 2048) == 2048 and Bulk.room(2048, 5000, 2048) == 2048)
	for i in 12:
		field._loose(Vector3(i, 0, 0), Vector3(i, 0, 20), 0.0, 2.0, 0.2, func() -> void: pass)
	field.clock = 1.0
	field._fly()
	_ok("arrows: a dozen in the air drawn from a room of 64 (%d floats a send, was %d)" % [mm.instance_count * 12, 2048 * 12],
		mm.instance_count == 64 and mm.visible_instance_count == 12)
	var box: AABB = mm.custom_aabb
	var held := true
	for i in 12:
		var p: Vector3 = field._on_arc(field._flights[i], 0.5)
		held = held and box.has_point(p)
	_ok("arrows: the box holds every arrow", held and box.has_volume())
	for i in 200:
		field._loose(Vector3(i * 0.1, 0, 0), Vector3(i * 0.1, 0, 20), 0.0, 2.0, 0.2, func() -> void: pass)
	field._fly()
	_ok("arrows: 212 in the air grow the room to 256 and draw them all (%d shown)" % mm.visible_instance_count,
		mm.instance_count == 256 and mm.visible_instance_count == 212)
	field._arrows.free()
	field.free()
