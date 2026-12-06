extends SceneTree
## Proves the siege camp's palisade drawn in bulk (ISSUES M14, build-battle item 14) draws what the old scene-a-stake
## palisade drew, with no node a stake. Headless, no realm and no bridge:
##   godot --headless --path realm -s res://tools/siege_stakes_probe.gd
## A camp's palisade is pitched twice on the same flat ground with the same seed: once by siege_camp.gd (its stakes in
## streamed batches, Bulk.stream / Bulk.room / Bulk.send), once by the old way kept here (each stake a scene of the
## palisade model, its meshes in the timber, hidden until works() raised it). It fails (exit 1) unless:
##  1. the same stakes stand: as many, each model's piece at the old mesh's place, to a hundred-thousandth;
##  2. each season shows the same ones: works(0) the middle share (siege.json works.first), works(1) all, as the old
##     visible flags did, per model and in all;
##  3. the batches draw as the old meshes did: the timber material, casting shadows, each box holding its copies;
##  4. no node a stake (old: a scene a stake, its nodes counted), the batches gone with the camp.

const SiegeCamp := preload("res://scripts/siege_camp.gd")
const Real := preload("res://scripts/realistic.gd")
const Data := preload("res://scripts/data.gd")
const Ground := preload("res://scripts/ground.gd")
const Bulk := preload("res://scripts/bulk.gd")

const SEED := 4242
const TOWN := Vector3(0.0, 0.0, 0.0)
const MIDDLE := 0.7
const LINE := 6.0

var _bad := 0


## The flat field the camp is pitched on (scenes.gd's two asks of a camp: ground under a point, and whether it is land).
class Flat extends Node:
	func ground(p: Vector3) -> Vector3:
		return Vector3(p.x, 0.0, p.z)

	func _footing(_p: Vector3) -> bool:
		return true


func _initialize() -> void:
	_run.call_deferred()


func _ok(what: String, good: bool) -> void:
	print("STAKES %s %s" % ["ok  " if good else "FAIL", what])
	if not good:
		_bad += 1


func _run() -> void:
	await process_frame
	var flat := Flat.new()
	root.add_child(flat)
	# The new way: siege_camp.gd's palisade, drawn in bulk.
	var siege := Node3D.new()
	root.add_child(siege)
	var camp: Node3D = SiegeCamp.new()
	camp.scenes = flat
	camp.root = siege
	camp.at = TOWN
	camp.base = MIDDLE
	camp.camp_r = LINE
	camp.r = RandomNumberGenerator.new()
	camp.r.seed = SEED
	siege.add_child(camp)
	await camp._palisade()
	camp._stakes.sort_custom(func(x, y): return float(x[0]) < float(y[0]))
	camp._stakes_drawn()
	var n: int = camp._stakes.size()
	var new_first := _drawn(camp, 0)
	var new_all := _drawn(camp, 1)
	var draws: Array = camp._stake_draws
	var mat_ok := true
	var shadow_ok := true
	var box_ok := true
	for d: Dictionary in draws:
		var mmi: MultiMeshInstance3D = d["mmi"]
		mat_ok = mat_ok and mmi.material_override == camp._timber()
		shadow_ok = shadow_ok and mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		var mm := mmi.multimesh
		var buf := RenderingServer.multimesh_get_buffer(mm.get_rid())
		for c in mm.visible_instance_count:
			var o := Vector3(buf[c * 20 + 3], buf[c * 20 + 7], buf[c * 20 + 11])
			box_ok = box_ok and mm.custom_aabb.grow(0.0001).has_point(o)
	var nodes_new := _count(siege) - 2  # the siege root and the camp itself
	var streams := draws.size()
	var new_xf := _places(camp)
	var draws_kept: Array = []
	for d: Dictionary in draws:
		draws_kept.append(d["mmi"])
	siege.queue_free()
	await process_frame
	await process_frame
	var gone := true
	for m in draws_kept:
		gone = gone and not is_instance_valid(m)

	# The old way, the same seed on the same ground (the camp's claims let go with it above).
	var old_root := Node3D.new()
	root.add_child(old_root)
	var old := _old_palisade(old_root, flat)
	var old_first := _old_shown(old, 0)
	var old_all := _old_shown(old, 1)
	var nodes_old := _count(old_root) - 1
	var old_xf: Array = []
	for st: Array in old:
		var piece: Node3D = st[1]
		var meshes: Array = []
		for mi in piece.find_children("*", "MeshInstance3D", true, false):
			meshes.append((mi as MeshInstance3D).global_transform)
		old_xf.append(meshes)

	print("STAKES %d stakes (old %d); %d batches; nodes for the palisade: %d (old %d)" % [n, old.size(), streams, nodes_new, nodes_old])
	_ok("the same number of stakes stand", n == old.size() and n > 10)
	var worst := 0.0
	var same := new_xf.size() == old_xf.size()
	if same:
		for i in n:
			var a: Array = new_xf[i]
			var b: Array = old_xf[i]
			if a.size() != b.size():
				same = false
				break
			for j in a.size():
				var ta: Transform3D = a[j]
				var tb: Transform3D = b[j]
				for v in [ta.basis.x - tb.basis.x, ta.basis.y - tb.basis.y, ta.basis.z - tb.basis.z, ta.origin - tb.origin]:
					worst = maxf(worst, (v as Vector3).length())
	print("STAKES worst difference of a piece's place from the old mesh's: %.9f" % worst)
	_ok("every piece of every stake where the old mesh stood", same and worst < 1e-5)
	_ok("works(0): the same stakes raised (%d of %d; old %d)" % [new_first, n, old_first], new_first == old_first and new_first == ceili(n * float(Data.value("siege", "works", {}).get("first", 0.4))))
	_ok("works(1): every stake raised (%d; old %d)" % [new_all, old_all], new_all == old_all and new_all == n)
	_ok("drawn in the timber, as each old mesh's material_override", mat_ok)
	_ok("casting shadows, as the old meshes did", shadow_ok)
	_ok("each batch's box holds its copies", box_ok)
	_ok("no node a stake (%d nodes, old %d); %d batches" % [nodes_new, nodes_old, streams], nodes_new == 0 and streams <= 4 and nodes_old >= n)
	_ok("the batches go with the camp", gone)
	old_root.free()
	flat.free()
	print("STAKES %d failures" % _bad)
	quit(1 if _bad > 0 else 0)


## The stakes a camp's batches draw after works(seasons): each model's first batch's drawn copies, added up.
func _drawn(camp: Node3D, seasons: int) -> int:
	camp.works(seasons)
	var all := 0
	var counted := {}
	for d: Dictionary in camp._stake_draws:
		var of: PackedInt32Array = d["of"]
		var model := int(camp._stakes[of[0]][1]) if not of.is_empty() else -1
		if counted.has(model):
			continue
		counted[model] = true
		all += (d["mmi"] as MultiMeshInstance3D).multimesh.visible_instance_count
	return all


## Each stake's pieces as the batches hold them, in the stakes' order.
func _places(camp: Node3D) -> Array:
	var out: Array = []
	for i in camp._stakes.size():
		out.append([])
	for d: Dictionary in camp._stake_draws:
		var mm: MultiMesh = (d["mmi"] as MultiMeshInstance3D).multimesh
		var buf := RenderingServer.multimesh_get_buffer(mm.get_rid())
		var of: PackedInt32Array = d["of"]
		for c in of.size():
			var k := c * 20
			var xf := Transform3D(Vector3(buf[k], buf[k + 4], buf[k + 8]), Vector3(buf[k + 1], buf[k + 5], buf[k + 9]), Vector3(buf[k + 2], buf[k + 6], buf[k + 10]), Vector3(buf[k + 3], buf[k + 7], buf[k + 11]))
			(out[of[c]] as Array).append(xf)
	return out


## The old palisade (siege_camp.gd before build-battle item 14), kept here as the reference: a scene a stake.
func _old_palisade(old_root: Node3D, flat: Flat) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	var k: Dictionary = Data.value("siege", "palisade", {})
	var rad := LINE + float(k.get("at", 0.35))
	var w := float(k.get("width", 0.22))
	var span := float(k.get("span", 0.95))
	var gaps: Array = k.get("gaps", [])
	var half := float(k.get("gap_half", 0.09))
	var models: Array = Real.variants("palisade")
	var step := w / rad
	var a := -span
	var i := 0
	var stakes: Array = []
	var claims := 0
	var mat: Material = Real.dyed(null, {"like": "Prop_WoodenFence_Single", "triplanar": 0.9})
	while a <= span:
		if not gaps.any(func(g): return absf(a - float(g)) < half):
			var p: Vector3 = flat.ground(TOWN + Vector3(cos(MIDDLE + a), 0, sin(MIDDLE + a)) * rad)
			var t := Vector3(-sin(MIDDLE + a), 0, cos(MIDDLE + a))
			if _old_set_piece(p, Vector2(w * 0.5, float(k.get("depth", 0.06)) * 0.5), atan2(-t.z, t.x), claims):
				claims += 1
				var piece: Node3D = load(Real.path_of("palisade", i % maxi(models.size(), 1))).instantiate()
				piece.scale = Vector3.ONE * w
				for mi in piece.find_children("*", "MeshInstance3D", true, false):
					(mi as MeshInstance3D).material_override = mat
				piece.position = p
				piece.rotation.y = atan2(-t.z, t.x) + rng.randf_range(-0.05, 0.05)
				piece.visible = false
				old_root.add_child(piece)
				stakes.append([absf(a), piece])
		a += step
		i += 1
	for c in claims:
		Ground.release("old camp %d" % c)
	stakes.sort_custom(func(x, y): return float(x[0]) < float(y[0]))
	return stakes


func _old_set_piece(p: Vector3, half: Vector2, yaw: float, n: int) -> bool:
	var poly := PackedVector2Array()
	for c in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
		var q: Vector3 = Transform3D(Basis(Vector3.UP, yaw), p) * Vector3((c as Vector2).x, 0, (c as Vector2).y)
		poly.append(Vector2(q.x, q.z))
	if not Ground.area_free(poly):
		return false
	Ground.claim("old camp %d" % n, poly, "camp")
	return true


## The old works(): the first share of the stakes made visible; how many show.
func _old_shown(stakes: Array, seasons: int) -> int:
	var share := 1.0 if seasons >= 1 else float(Data.value("siege", "works", {}).get("first", 0.4))
	var shown := 0
	for i in stakes.size():
		(stakes[i][1] as Node3D).visible = i < ceili(stakes.size() * share)
		if (stakes[i][1] as Node3D).visible:
			shown += 1
	return shown


func _count(n: Node) -> int:
	var c := 1
	for ch in n.get_children():
		c += _count(ch)
	return c
