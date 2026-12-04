extends SceneTree
## A guard (culling audit 2026-12-04 item 2, docs/perf/culling_audit.md): hills hide what is behind them, and the
## woods' last tier ends. Headless, no GPU, nothing written. Checks:
## - occluders.gd land gives a realm chunk one occluder, a grid every ground.json occlude.step over the whole chunk;
## - every corner lies under the ground anywhere within a step of it (at least half occlude.sink between its samples) (on a rolling fake land),
##   so it never shows over the ground or hides what stands on it;
## - realm_chunks.gd keep takes the land (`land_of`) and makes the layer carry one occluder a chunk;
## - the woods' last tier (forest.gd, map and card past MID) has a finite range that fades out (forest.json map.to, map.fade).
## Prints CHECK lines; exits 1 on a fail.
##   godot --headless --path realm -s res://tools/land_occluder_probe.gd

const Occluders := preload("res://scripts/occluders.gd")
const Chunks := preload("res://scripts/realm_chunks.gd")
const Forest := preload("res://scripts/forest.gd")
const Data := preload("res://scripts/data.gd")


class FakeLand extends Node3D:
	const TILE := 4.0
	var width := 20
	var height := 12
	func height_at(x: float, z: float) -> float:
		return sin(x * 0.11) * 12.0 + cos(z * 0.07) * 9.0 + sin((x + z) * 0.5) * 1.5


var _fails := 0


func _check(ok: bool, what: String) -> void:
	print("CHECK %s: %s" % ["ok" if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _init() -> void:
	var g := FakeLand.new()
	var step := Data.num("ground", "occlude.step", 4.0)
	var sink := Data.num("ground", "occlude.sink", 2.0)
	for cell in [Vector2i(0, 0), Vector2i(1, 1), Vector2i(2, 0)]:
		var oi: OccluderInstance3D = Occluders.land(g, cell, Chunks.CELL)
		var occ := oi.occluder as ArrayOccluder3D
		var n := ceili(Chunks.CELL / step)
		_check(occ != null and occ.vertices.size() == (n + 1) * (n + 1) and occ.indices.size() == n * n * 6, "chunk %s: one occluder, a %dx%d grid" % [cell, n, n])
		_check(oi.name == "Land" and oi.get_meta("cell", Vector2i(-1, -1)) == cell, "chunk %s: named Land, knows its cell" % [cell])
		var lo := Vector2(INF, INF)
		var hi := Vector2(-INF, -INF)
		var under := true
		for v in occ.vertices:
			lo = Vector2(minf(lo.x, v.x), minf(lo.y, v.z))
			hi = Vector2(maxf(hi.x, v.x), maxf(hi.y, v.z))
			for dz in range(-4, 5):
				for dx in range(-4, 5):
					under = under and v.y <= g.height_at(v.x + dx * step / 4.0, v.z + dz * step / 4.0) - sink * 0.5 + 0.001
		_check(under, "chunk %s: every corner at least %.1f under the ground within a step (half the sink between samples)" % [cell, sink * 0.5])
		var o := Vector2(cell) * Chunks.CELL
		_check(lo.is_equal_approx(o) and hi.is_equal_approx(o + Vector2.ONE * Chunks.CELL), "chunk %s: covers the whole chunk" % [cell])
	var keep_args := -1
	for m in (Chunks as Script).get_script_method_list():
		if String(m["name"]) == "keep":
			keep_args = (m["args"] as Array).size()
	_check(keep_args == 5, "realm_chunks.keep takes the land that carries the occluders (%d args)" % keep_args)
	var f: Node3D = Forest.new()
	var last: GeometryInstance3D = f._tier("0:map", [], PackedColorArray(), Forest.MAP - 2.0, Forest.MAP_TO, false, "map")
	_check(Forest.MAP_TO > Forest.MAP and Forest.MAP_TO < 2000.0, "the woods' last tier ends at %.0f, before the far plane" % Forest.MAP_TO)
	_check(last.visibility_range_end == Forest.MAP_TO and last.visibility_range_end_margin > 0.0 and last.visibility_range_fade_mode != GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED, "the last tier fades out over %.0f" % last.visibility_range_end_margin)
	last.free()
	f.free()
	g.free()
	print("land_occluder_probe: %s" % ("PASS" if _fails == 0 else "FAIL (%d)" % _fails))
	quit(1 if _fails > 0 else 0)
