extends SceneTree
## A guard (culling audit 2026-12-04, docs/perf/culling_audit.md item 1): a castle's curtain, towers and keep hide what
## is behind them (occluders.gd, in the town's occluder), but never its open bailey. For each castle spec in
## data/assets.json (builder "castle"), a castle node is set at a place, turned, with a builder frame, and its boxes made:
## - there are boxes (one each run, tower and the keep: 12 indices x 3 a box);
## - every corner stands inside the castle's outer ring (its half width and depth plus a tower's half, in its frame);
## - no box covers the middle of the bailey (the yard where its folk stand), nor the gate's passage;
## - no box reaches over its stone (the curtain's and towers' storeys, the keep's imported height).
## Prints CHECK lines; exits 1 on a fail.
##   godot --headless --path realm -s res://tools/castle_occluder_probe.gd

const Occluders := preload("res://scripts/occluders.gd")
const Castle := preload("res://scripts/castle_builder.gd")

var _fails := 0


func _check(ok: bool, what: String) -> void:
	print("CHECK %s: %s" % ["ok" if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _init() -> void:
	var specs := []
	var f := FileAccess.open("res://data/assets.json", FileAccess.READ)
	_find_specs(JSON.parse_string(f.get_as_text()), specs)
	_check(not specs.is_empty(), "castle specs found in assets.json: %d" % specs.size())
	for spec: Dictionary in specs:
		var c := Node3D.new()
		var frame := Transform3D(Basis.from_scale(Vector3.ONE * 0.12), Vector3(0, 0.2, 0))
		c.set_meta("castle_spec", spec)
		c.set_meta("castle_frame", frame)
		c.position = Vector3(5, 1, -3)
		c.rotation.y = 0.6
		var out: Array = Occluders.castle(c, 7)
		var verts: PackedVector3Array = out[0]
		var idx: PackedInt32Array = out[1]
		var name := "castle %dx%d" % [int(spec.get("w", 18)), int(spec.get("d", 16))]
		_check(verts.size() >= 8 * 5 and verts.size() % 8 == 0 and idx.size() == verts.size() / 8 * 36, "%s: %d boxes" % [name, verts.size() / 8])
		var first_ok := true
		for i in idx:
			first_ok = first_ok and i >= 7 and i < 7 + verts.size()
		_check(first_ok, "%s: indices counted from the town's own vertices" % name)
		var back := (c.transform * frame).affine_inverse()  # the town's frame -> the builder's metres
		var hx := int(spec.get("w", 18)) * Castle.CELL / 2.0 + 4.0
		var hz := int(spec.get("d", 16)) * Castle.CELL / 2.0 + 4.0
		var top := float(Castle._meshy_size("ck_keep")[2])
		var inside := true
		var under := true
		for v in verts:
			var p: Vector3 = back * v
			inside = inside and absf(p.x) <= hx and absf(p.z) <= hz
			under = under and p.y <= top + 0.01 and p.y >= -0.01
		_check(inside, "%s: every box inside the castle's ring" % name)
		_check(under, "%s: no box over its stone" % name)
		var yard_free := true
		var gate_free := true
		for b in verts.size() / 8:
			var lo := Vector2(INF, INF)
			var hi := Vector2(-INF, -INF)
			for j in 8:
				var p: Vector3 = back * verts[b * 8 + j]
				lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.z))
				hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.z))
			var r := Rect2(lo, hi - lo)
			yard_free = yard_free and not r.has_point(Vector2(0, 0))
			gate_free = gate_free and not r.has_point(Vector2(0, int(spec.get("d", 16)) * Castle.CELL / 2.0 - 1.0))
		_check(yard_free, "%s: the bailey's middle open" % name)
		_check(gate_free, "%s: the gate's passage open" % name)
		c.free()
	print("castle_occluder_probe: %s" % ("PASS" if _fails == 0 else "FAIL (%d)" % _fails))
	quit(1 if _fails > 0 else 0)


func _find_specs(v: Variant, into: Array) -> void:
	if v is Dictionary:
		if String((v as Dictionary).get("builder", "")) == "castle" and (v as Dictionary).get("spec") is Dictionary:
			into.append((v as Dictionary)["spec"])
		for k in v:
			_find_specs(v[k], into)
	elif v is Array:
		for e in v:
			_find_specs(e, into)
