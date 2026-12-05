extends RefCounted
## How much a thing in the world matters this frame: one answer every system asks instead of judging its own
## distance and visibility (P3). Static and cheap: the lens (its place, turn, frustum planes, whether the 3D world is
## drawn at all) is read once a frame, on the frame's first question; every question after is a few dot products.
##   NOW    - on screen and near: everything, every frame.
##   NEAR   - on screen but far, or just off screen and near: about to matter, or matters a little.
##   FAR    - on screen and very far, or off screen within off_far: matters little.
##   HIDDEN - off screen and far, or the 3D world isn't drawn (the painted map, the reign's end, the loading card).
## score() is the same judgement as a number, 1 at the lens on screen falling to 0, for ranking within a tier.
## Thresholds: data/relevance.json. ticker.gd turns a tier into a rate.

enum { NOW, NEAR, FAR, HIDDEN }

const Data := preload("res://scripts/data.gd")
static var NEAR_D: float = Data.num("relevance", "near", 40.0)  # on screen within this: NOW
static var FAR_D: float = Data.num("relevance", "far", 100.0)  # on screen within this: NEAR, past it FAR
static var OFF_NEAR: float = Data.num("relevance", "off_near", 15.0)  # off screen within this: NEAR
static var OFF_FAR: float = Data.num("relevance", "off_far", 50.0)  # off screen within this: FAR, past it HIDDEN
static var LEAD: float = Data.num("relevance", "lead", 4.0)  # added round a point or box on the screen test, so it is ready before it shows
static var MOVE: float = Data.num("relevance", "moved.move", 0.01)
static var TURN: float = Data.num("relevance", "moved.turn", 0.001)

## The frame the lens was last read, and the last frame it moved, turned, zoomed or the window changed: a system
## that only cares when the view changes compares this with its own (the ticker emits camera_moved on it).
static var frame := -1
static var moved_frame := -1
static var _drawn := true
static var _has_lens := false
static var _eye := Vector3.ZERO
static var _xf := Transform3D()
static var _fov := -1.0
static var _size := Vector2.ZERO
static var _planes: Array[Plane] = []


## The tier of a point.
static func tier(pos: Vector3) -> int:
	_refresh()
	if not _drawn:
		return HIDDEN
	if not _has_lens:
		return NOW  # no lens (a headless tool): everything, as ViewTier does
	return _grade(_eye.distance_to(pos), _seen(pos, Vector3.ZERO))


## The tier of a box (a fight's ground, a town's bounds): its nearest point for the distance, the whole box for the screen.
static func tier_aabb(box: AABB) -> int:
	_refresh()
	if not _drawn:
		return HIDDEN
	if not _has_lens:
		return NOW
	var a := box.abs()
	return _grade(_eye.distance_to(_eye.clamp(a.position, a.end)), _seen(a.get_center(), a.size * 0.5))


## The same judgement as a number: 1 at the lens on screen, halved off screen, falling with distance; 0 when hidden.
static func score(pos: Vector3) -> float:
	_refresh()
	if not _drawn:
		return 0.0
	if not _has_lens:
		return 1.0
	var d := _eye.distance_to(pos)
	if _seen(pos, Vector3.ZERO):
		return 1.0 / (1.0 + d / NEAR_D)
	return 0.0 if d > OFF_FAR else 0.5 / (1.0 + d / OFF_NEAR)


## Whether the 3D world is drawn this frame (world_cover.gd is the one writer of disable_3d).
static func drawn() -> bool:
	_refresh()
	return _drawn


## Whether the lens moved this frame.
static func moved() -> bool:
	_refresh()
	return moved_frame == frame


static func _grade(d: float, on: bool) -> int:
	if on:
		return NOW if d <= NEAR_D else NEAR if d <= FAR_D else FAR
	return NEAR if d <= OFF_NEAR else FAR if d <= OFF_FAR else HIDDEN


## A box (centre, half extents; a point has none) touches the frustum grown by LEAD. The planes face outward.
static func _seen(c: Vector3, half: Vector3) -> bool:
	for pl in _planes:
		var r := half.x * absf(pl.normal.x) + half.y * absf(pl.normal.y) + half.z * absf(pl.normal.z)
		if pl.distance_to(c) - r > LEAD:
			return false
	return true


## The lens, read once a frame; its frustum planes only again when it moved (a still camera costs a compare).
static func _refresh() -> void:
	var f := Engine.get_process_frames()
	if f == frame:
		return
	frame = f
	var tree := Engine.get_main_loop() as SceneTree
	var root: Window = tree.root if tree else null
	_drawn = root == null or not root.disable_3d
	var cam: Camera3D = root.get_camera_3d() if root else null
	if cam == null or not cam.is_inside_tree():
		if _has_lens:
			moved_frame = f
		_has_lens = false
		_planes.clear()
		return
	var xf := cam.global_transform
	var size := root.get_visible_rect().size
	if not _has_lens or xf.origin.distance_to(_xf.origin) > MOVE or not _turned_less(xf.basis, _xf.basis) or cam.fov != _fov or size != _size:
		moved_frame = f
		_xf = xf
		_fov = cam.fov
		_size = size
		_planes = cam.get_frustum()
	_has_lens = true
	_eye = xf.origin


static func _turned_less(a: Basis, b: Basis) -> bool:
	return a.x.distance_to(b.x) <= TURN and a.y.distance_to(b.y) <= TURN and a.z.distance_to(b.z) <= TURN
