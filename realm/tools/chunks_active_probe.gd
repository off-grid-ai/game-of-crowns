extends SceneTree
## Headless check of realm_chunks.gd's active list (ISSUES H6, GAME_PRACTICES G5): each frame it walks only the chunks
## with something to do (wanted and not standing, read, being made, made, standing and no longer wanted) instead of
## every chunk of the layer, and the realm streams exactly as the full walk streamed it.
## The baked woods (res://baked/realm, read-only) streamed under a lens moved over the map, stop by stop, each stop
## waited on until nothing is in flight:
##   - the chunks standing at each stop (printed as CHUNKS stop lines: the same on main and on this branch);
##   - every frame, every chunk the full walk would act on is in the active list (none is ever missed), and the
##     active list is walked in the layer's own order (the order the frame's budget is handed out in);
##   - chunks looked at per frame: the active list's size against the layer's whole count (the old walk).
## On a tree without the list (main) it prints the stops and the old walk's count only.
## Exit 1 on a failure.  godot --headless --path realm -s res://tools/chunks_active_probe.gd

const Chunks := preload("res://scripts/realm_chunks.gd")
const LAND := "599306098"  # the baked land (res://baked/realm)
const REACH := 48.0
const SETTLE_MOST := 1200  # frames a stop may take to settle

var _fails := 0


func _initialize() -> void:
	preload("res://tools/watchdog.gd").arm(self, 600.0)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		print("FAIL " + what)
		_fails += 1


static func _no_mesh(_key: String) -> Mesh:
	return null


func _run() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	var rc: Node3D = Chunks.new()
	rc.layer = "woods"
	rc.land = LAND
	rc.reach = REACH
	rc.meshes = _no_mesh
	root.add_child(rc)
	await process_frame
	var cells: Array = rc.get("_cells")
	var all: Dictionary = rc.get("_chunks")
	_check(cells.size() > 4, "the baked woods hold %d chunks" % cells.size())
	var listed := "_active" in rc
	var lo := Vector2(INF, INF)
	var hi := -lo
	for c: Vector2i in cells:
		lo = lo.min(Vector2(c))
		hi = hi.max(Vector2(c))
	var at := func(f: Vector2) -> Vector3:
		var p := (lo + (hi - lo) * f) * Chunks.CELL
		return Vector3(p.x, 30.0, p.y)
	var stops: Array = [at.call(Vector2(0.2, 0.2)), at.call(Vector2(0.5, 0.5)), at.call(Vector2(0.8, 0.3)), at.call(Vector2(0.2, 0.2))]
	var frames := 0
	var walked := 0  # chunks the active list walked (this branch)
	var whole := 0  # chunks the full walk walks (every chunk, every frame)
	for i in stops.size():
		cam.position = stops[i]
		var quiet := 0
		var n := 0
		while n < SETTLE_MOST and quiet < 12:
			await process_frame
			n += 1
			frames += 1
			whole += all.size()
			var busy := false
			for c: Vector2i in all:
				var ch: Dictionary = all[c]
				var st := int(ch["state"])
				var want := bool(ch.get("want", false))
				var acts := (st == Chunks.IDLE and want) or st == Chunks.READING or st == Chunks.MAKING or st == Chunks.MADE or (st == Chunks.IN and not want and not (rc.get("_dirty") as Dictionary).has(c))
				busy = busy or acts
				if listed and acts:
					_check((rc.get("_active") as Dictionary).has(c), "stop %d frame %d: chunk %s (state %d, want %s) has work and is not in the active list" % [i, n, c, st, want])
			if listed:
				var act: Dictionary = rc.get("_active")
				walked += act.size()
				var order: Array = rc.call("_in_order")
				for j in range(1, order.size()):
					_check(cells.find(order[j - 1]) < cells.find(order[j]), "the active list walked out of the layer's order")
			quiet = 0 if busy else quiet + 1
		var standing: Array = []
		for c: Vector2i in all:
			if int(all[c]["state"]) == Chunks.IN:
				standing.append(c)
		standing.sort()
		_check(not standing.is_empty(), "stop %d: nothing stands" % i)
		print("CHUNKS stop %d at %s: %d standing %s" % [i, Vector2(stops[i].x, stops[i].z), standing.size(), str(standing).md5_text()])
	print("CHUNKS looked at: %d frames, the full walk %d chunks (%d a frame)%s" % [frames, whole, all.size(),
		", the active list %d (%.1f a frame)" % [walked, float(walked) / maxi(frames, 1)] if listed else " (no active list on this tree)"])
	rc.queue_free()  # its chunks' tasks waited for as it leaves (_exit_tree)
	await process_frame
	await process_frame
	print("chunks active probe: %d failures" % _fails)
	quit(1 if _fails > 0 else 0)
