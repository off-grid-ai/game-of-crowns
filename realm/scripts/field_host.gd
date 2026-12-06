extends "res://scripts/army.gd"
## A host on a battle's field (army_field.gd, field_cells.gd: Mac 2026-11-17, "everything is a cell"). The same host
## as any other, with the answers a battle asks of it: every troop draws a few men by its kind (troop.gd field_men:
## foot 3-3-2, horse 2-2-1), a man a cell (field.cells.size), its troops packed
## close (field.cells.packed), stood where its order puts it (no muster ground cleared around it), and each figure
## drawn where his runner stands, with no chase or sway of its own (the cell rule and his Mover already walked him).

const Troops := preload("res://scripts/troops.gd")  # each regiment as its Troop: how many men it draws, its shape
var _batches := {}  # kit asset -> its draw (army_visual.gd Batch): one draw a kit for the whole side (ISSUES B9)


## A troop's men are rows of its side's one draw of their kit (army_visual.gd Batch, Slice), not a draw of their own.
func _troop_draw(node: Node3D, kit: Dictionary, count: int, worn: Color, house: Dictionary, dress: Dictionary) -> Variant:
	var key := String(kit["asset"])
	if not _batches.has(key):
		_batches[key] = Visual.Batch.new(self, kit)
	return (_batches[key] as Visual.Batch).slice(node, count, worn, house, dress)


func _drawn(spec: Dictionary) -> int:
	return Troops.of({"role": String(_unit(String(spec["unit"])).get("role", "melee"))}).field_men()


func _room(r: Dictionary) -> void:
	r["sf"] = Data.num("battle", "field.cells.size", 0.2)
	r["sr"] = r["sf"]


func _line_form(r: Dictionary) -> String:
	return Troops.of(r).field_form()


func _packed() -> Vector2:
	var pk: Array = Data.value("battle", "field.cells.packed", [0.0, 0.0])
	return Vector2(float(pk[0]), float(pk[1]))


## A battle's troop holds no ground in the walk map (Mac 2026-11-17, "why does the red banner run away first"): a held
## block was a hole in the map, so each man's way to the cell ahead first led him out of it, often backward, and every
## route into a hole searched the whole realm. On the field the cells keep one man a cell (field_cells.gd).
func _claim(_r: Dictionary, _xf: Transform3D, _w := -1.0, _d := -1.0) -> void:
	pass


func _free_near(at: Vector3, _right3: Vector3, _fwd3: Vector3, _w: float, _d: float, _taken: Array, _strict: bool, _own: Variant = null) -> Vector3:
	return Vector3(at.x, 0.0, at.z)  # a battle's host stands where its order puts it (Mac 2026-11-17: no muster rules on the field)


## Figures written to the GPU by _follow since the start (a probe reads it, as anim_lod.gd's moved/thought): one a man
## whose place or facing changed, none for one standing as he was drawn.
static var written := 0


## Each living man drawn at his mark (his runner's place, army_field.gd _follow_runners), turning toward the foe he
## fights (r.duel) or his block's facing at follow.turn. The fallen lie where they fell.
## A man is written only when what he would be drawn with differs from what was last written for him (r.drawn_at,
## r.drawn_yaw; GAME_PRACTICES G11, "skip writes when nothing moved"). Each write marks the troop's MultiMesh dirty,
## and the render thread then sends its buffer again, works its box out afresh over every man and moves it in the
## culling tree: a troop standing its ground (archers loosing, a reserve, the line after the day) wrote all its men
## every frame for the same picture. His facing eases toward its goal and settles on one float32 value, so a man who
## has stopped turning stops being written. Nothing else writes these slots once men_at is set (army.gd _dress writes
## only before it), and a fallen man's slot is forgotten, so whatever drew him last is never trusted.
func _follow(r: Dictionary, dt: float) -> void:
	var node: Node3D = r["node"]
	var vat: Visual.Slice = r["vat"]
	vat.keep_up()  # its men's rows follow its node wherever it is (the side's draw is in the world's space)
	var marks: PackedVector3Array = r.get("marks", PackedVector3Array())
	if marks.is_empty() or not node.is_inside_tree():
		return
	# Off the screen its figures are not written (audit 2026-12-05, battle #2: army.gd's on-screen gate never reached a
	# battle, this override wrote every man of every regiment one call at a time every frame, wherever the lens was).
	# Where each stands is still kept (men_at, shared, not copied: the near men and the dead read it).
	r["men_at"] = marks
	if not ViewTier.on_screen(node.global_position, _span(r, marks)):
		r["men_still"] = false
		return
	var yaws: PackedFloat32Array = r["yaws"]
	var sizes: PackedFloat32Array = r["sizes"]
	var alive: PackedByteArray = r.get("alive", PackedByteArray())
	var face: PackedFloat32Array = r.get("men_yaw", PackedFloat32Array())
	if face.size() != marks.size():
		face = yaws.duplicate()
	var duel: Dictionary = r.get("duel", {})
	var turn := minf(1.0, dt * _FOLLOW_TURN)
	var tall := float(r.get("tall_k", 1.0))
	var still := true
	# What each man was last written with; all of it afresh when the troop's size or height is new.
	var drawn_at: PackedVector3Array = r.get("drawn_at", PackedVector3Array())
	var drawn_yaw: PackedFloat32Array = r.get("drawn_yaw", PackedFloat32Array())
	if drawn_at.size() != marks.size() or float(r.get("drawn_tall", NAN)) != tall:
		drawn_at.resize(marks.size())
		drawn_yaw.resize(marks.size())
		drawn_yaw.fill(NAN)  # NAN equals nothing: every man written once
		r["drawn_tall"] = tall
	for s in marks.size():
		if s < alive.size() and alive[s] == 0:
			drawn_yaw[s] = NAN  # his slot is his fall's now (army_field.gd _fell): never taken as drawn
			continue
		var goal: float = duel.get(s, yaws[s])
		face[s] = lerp_angle(face[s], goal, turn)
		if absf(angle_difference(face[s], goal)) > 0.02:
			still = false
		if face[s] == drawn_yaw[s] and marks[s] == drawn_at[s]:
			continue  # drawn as he stands: the same transform would be written
		drawn_yaw[s] = face[s]
		drawn_at[s] = marks[s]
		written += 1
		vat.set_place(s, Transform3D(Basis(Vector3.UP, face[s]).scaled(Vector3.ONE * tall * sizes[s]), marks[s]))
	r["drawn_at"] = drawn_at
	r["drawn_yaw"] = drawn_yaw
	r["men_yaw"] = face
	r["men_still"] = still
