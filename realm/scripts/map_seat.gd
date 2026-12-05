extends Node3D
const Ticker := preload("res://scripts/ticker.gd")  # the one tick (P4): called at its relevance tier's rate, with the time since its last call
const PerfTools := preload("res://scripts/perf_tools.gd")
## A house seat as the realm map shows it (docs/art/target/02-realm.jpg: every seat a castle you can read from map
## height under a tall banner in its house's colours and arms; Total War's campaign map grows its settlements as the
## camera draws back): the castle set's keep (ck_keep) with the house's standard over it, standing on the seat's own
## castle. Hidden up close, where the town's real castle stands; from towns.json map_seat.from away it shows, and past
## map_seat.ref it grows with the camera's distance (at most map_seat.most times), so it keeps its size on the screen.
## It decides nothing: its house and banner are the town's (town_banners.gd map_seat raises it).

const Data := preload("res://scripts/data.gd")

# Exported so a town kept on disk (town_store.gd) keeps them: what build set, not the defaults.
@export var _from := 40.0
@export var _ref := 40.0
@export var _most := 4.0
@export var _base := 1.0
var _k := -1.0  # the scale last set (U14)


## Built over a seat's castle: the keep `keep_h` world units tall (towns.json map_seat.keep), its standard over it.
## `comp`: a vassal's manor stands as its own manor house instead (towns.json map_seat.manor), the same rule.
## Returns where its standard's pole stands: the top of the keep's (or the manor's) roof (heraldry.gd peak).
func build(keep_h: float, ms: Dictionary = {}, comp := "") -> Vector3:
	if ms.is_empty():
		ms = Data.value("towns", "map_seat", {})
	_from = float(ms.get("from", 40.0))
	_ref = maxf(float(ms.get("ref", _from)), 0.01)
	_most = float(ms.get("most", 4.0))
	var path := "res://assets/meshy/ck_keep/ck_keep.glb"
	if comp != "":
		var Real := preload("res://scripts/realistic.gd")
		var house: Node3D = Real.make(Real.one(comp))
		if house:
			house.scale = Vector3.ONE * keep_h / maxf(Real.height(Real.one(comp)), 0.01)
			add_child(house)
	elif ResourceLoader.exists(path):
		var keep: Node3D = (load(path) as PackedScene).instantiate()
		var tall := 20.0  # metres, the piece as imported (assets/meshy/ck_keep/import.json size_m)
		var f := FileAccess.open("res://assets/meshy/ck_keep/import.json", FileAccess.READ)
		var j: Variant = JSON.parse_string(f.get_as_text()) if f else null
		if j is Dictionary and (j as Dictionary).has("size_m"):
			tall = float((j as Dictionary)["size_m"][2])
		keep.scale = Vector3.ONE * keep_h / maxf(tall, 0.01)
		add_child(keep)
	visible = false
	var top: Variant = null
	for c in get_children():
		if c is Node3D:
			var p: Variant = preload("res://scripts/heraldry.gd").peak(c)
			var w: Vector3 = (c as Node3D).transform * (p as Vector3) if p != null else Vector3(0, -INF, 0)
			if p != null and (top == null or w.y > (top as Vector3).y):
				top = w
	return top if top != null else Vector3(0, keep_h, 0)


## Every frame while the seat could be seen (ticker.gd), nothing while off screen and far or the realm isn't drawn.
## Judged by the box it could grow to (map_seat.most times its keep and standard), so it is sized before it shows.
func _enter_tree() -> void:
	Ticker.add(self, _process_timed, Ticker.VIEW, _where)


func _where() -> AABB:
	return AABB(global_position - Vector3(_most, 0.0, _most), Vector3(2.0, 5.0, 2.0) * _most)


func _process_timed(_delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var d := cam.global_position.distance_to(global_position)
	var show := d >= _from
	if show != visible:
		visible = show  # set only on a change: a write marks the node and its children dirty (U14)
	if show:
		var k := clampf(d / _ref, 1.0, _most)
		if absf(k - _k) > 0.002:
			_k = k
			scale = Vector3.ONE * k
