extends SceneTree
## Headless guard: the navigation works only where something changed (Mac 2026-12-04: "incremental only, never re-walk
## the whole world"; frame report: nav_world.watch and .shapes 140 ms peaks, .dispatch 33 ms, round-robin sweeps every
## frame). nav_probe's made-up land, 4 x 4 chunks, baked and settled. Asserts:
##   1. 120 quiet frames: no chunk judged, nothing gathered off the ground, nothing baked (nav_world.gd _watch's dirty
##      set stays empty; _process returns at once);
##   2. one cottage set down in chunk (1, 1): only its chunk and the eight round it are judged (ground.gd's changed cell,
##      _dirty_cell), only chunk (1, 1) is baked again (one bake on every land map), and the maps answer round it;
##   3. 120 quiet frames after: nothing judged again.
## Exit 1 on any failure.
##   perl -e 'alarm shift; exec @ARGV' 300 godot --headless --path realm -s res://tools/nav_quiet_probe.gd

const NavWorld := preload("res://scripts/nav_world.gd")
const Ground := preload("res://scripts/ground.gd")
const NavProbe := preload("res://tools/nav_probe.gd")

const QUIET := 120
const AT := Rect2(22.0, 22.0, 2.0, 3.0)  # the cottage, inside chunk (1, 1) (16 units a chunk)

var _bad := 0
var _land: Node3D
var _src := Cottage.new()


class Cottage extends RefCounted:
	var up := false
	func obstacles(area: Rect2) -> Array:
		if not up or not AT.intersects(area):
			return []
		return [PackedVector2Array([AT.position, Vector2(AT.end.x, AT.position.y), AT.end, Vector2(AT.position.x, AT.end.y)])]
	func forget(_area: Rect2) -> void:
		pass


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 280.0)
	_land = NavProbe.FakeLand.new()
	_land.width = 16  # 16 tiles of 4: 64 units, 4 x 4 chunks
	_land.height = 16
	var t3d: Node3D = NavProbe.FakeTerrain3D.new()
	t3d.land = _land
	_land.land3d = NavProbe._Holder.new(t3d)
	root.add_child(_land)
	root.add_child(NavWorld.new())
	Ground.terrain = _land
	Ground.blocked_by(_src)
	_run.call_deferred()


func _run() -> void:
	NavWorld.start(_land, null)
	await _until(func() -> bool: return NavWorld.settled(), 200.0)
	_check(NavWorld.settled(), "the realm's maps are baked and settled (%d chunks, %d layers)" % [NavWorld._all.size(), NavWorld.baked])
	for i in 10:
		await process_frame
	var j0 := NavWorld.judged
	var g0 := NavWorld.gathered
	var b0 := NavWorld.baked
	for i in QUIET:
		await process_frame
	_check(NavWorld.judged == j0 and NavWorld.gathered == g0 and NavWorld.baked == b0,
		"%d quiet frames: %d chunks judged, %d gathered, %d layers baked (none)" % [QUIET, NavWorld.judged - j0, NavWorld.gathered - g0, NavWorld.baked - b0])
	var sig_before := {}
	for c: Vector2i in NavWorld._all:
		sig_before[c] = String(NavWorld._chunks[&"walk"][c]["sig"])
	_src.up = true
	Ground.forget(AT)  # the keeper says its things changed there (as forest.gd does)
	j0 = NavWorld.judged
	b0 = NavWorld.baked
	var t0 := Time.get_ticks_msec()
	await _until(func() -> bool: return String(NavWorld._chunks[&"walk"][Vector2i(1, 1)]["sig"]) != sig_before[Vector2i(1, 1)] and NavWorld.settled(), 60.0)
	var moved: Array = []
	for c: Vector2i in NavWorld._all:
		if String(NavWorld._chunks[&"walk"][c]["sig"]) != sig_before[c]:
			moved.append(c)
	var layers := 0
	for k in NavWorld.LAND_KINDS:
		layers += (NavWorld._chunks[k][Vector2i(1, 1)]["regions"] as Dictionary).size()
	_check(moved == [Vector2i(1, 1)], "one cottage set down: only chunk (1, 1) baked again (%s), %.1f s" % [str(moved), (Time.get_ticks_msec() - t0) / 1000.0])
	_check(NavWorld.judged - j0 <= 9 + 9, "only its chunk and those round it judged: %d judgements of %d chunks (its 3 x 3 on the change and once more as its bakes land)" % [NavWorld.judged - j0, NavWorld._all.size()])
	_check(NavWorld.baked - b0 <= layers, "baked once: %d layers (one bake on every land map: %d)" % [NavWorld.baked - b0, layers])
	var mid := Vector3(AT.get_center().x, 0.5, AT.get_center().y)
	for i in 10:
		await process_frame  # the navigation server takes the landed regions into its map on its next sync
	_check(not NavWorld.on_map(mid, &"walk"), "the walk map no longer reaches inside the cottage")
	for i in 10:
		await process_frame
	j0 = NavWorld.judged
	g0 = NavWorld.gathered
	for i in QUIET:
		await process_frame
	_check(NavWorld.judged == j0 and NavWorld.gathered == g0, "%d quiet frames after: %d judged, %d gathered (none)" % [QUIET, NavWorld.judged - j0, NavWorld.gathered - g0])
	print("NAV QUIET %s" % ("PASS" if _bad == 0 else "FAIL (%d)" % _bad))
	quit(0 if _bad == 0 else 1)


func _until(ok: Callable, secs: float) -> void:
	var end := Time.get_ticks_msec() + int(secs * 1000.0)
	while not ok.call() and Time.get_ticks_msec() < end:
		await process_frame


func _check(ok: bool, what: String) -> void:
	print("%s %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		_bad += 1
