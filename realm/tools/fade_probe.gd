extends SceneTree
## A guard (culling audit 2026-12-04 item 3, docs/perf/culling_audit.md): things leave the view by fading, never by
## popping. Headless, nothing drawn. Checks:
## - fade.gd out() and tier() set Godot's fade-self with a margin (camera.json fade.share of the distance);
## - none of the layers that draw by distance (bulk, countryside, forest, towns, vegetation, particles, roadside) sets a
##   visibility range that pops (VISIBILITY_RANGE_FADE_DISABLED), and each uses fade.gd.
## - fade.gd light() dims a small light out with distance, and the torches, hearths and fires use it (item 4).
## Prints CHECK lines; exits 1 on a fail.
##   godot --headless --path realm -s res://tools/fade_probe.gd

const Fade := preload("res://scripts/fade.gd")

var _fails := 0


func _check(ok: bool, what: String) -> void:
	print("CHECK %s: %s" % ["ok" if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _init() -> void:
	var g := MeshInstance3D.new()
	Fade.out(g, 40.0)
	_check(g.visibility_range_end == 40.0 and is_equal_approx(g.visibility_range_end_margin, 40.0 * Fade.SHARE) and Fade.SHARE > 0.0 and g.visibility_range_fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF, "out(): fades over %.0f%% of its reach" % (Fade.SHARE * 100.0))
	Fade.tier(g, 6.0, 24.0, 2.0)
	_check(g.visibility_range_begin_margin == 2.0 and g.visibility_range_end_margin == 2.0 and g.visibility_range_fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF, "tier(): fades in and out over its margin")
	g.free()
	for f in ["bulk", "countryside", "forest", "towns", "vegetation", "particles", "roadside"]:
		var src := FileAccess.get_file_as_string("res://scripts/%s.gd" % f)
		_check(not src.contains("VISIBILITY_RANGE_FADE_DISABLED"), "%s.gd: no visibility range pops" % f)
		_check(src.contains("fade.gd"), "%s.gd: fades through fade.gd" % f)
	var l := OmniLight3D.new()
	Fade.light(l)
	_check(l.distance_fade_enabled and l.distance_fade_begin == Fade.LIGHT_FROM and l.distance_fade_length > 0.0, "light(): dims out past %.0f over %.0f" % [Fade.LIGHT_FROM, Fade.LIGHT_OVER])
	l.free()
	for f in ["traffic", "castle_life", "scene_kinds/sack"]:
		_check(FileAccess.get_file_as_string("res://scripts/%s.gd" % f).contains("fade.gd\").light("), "%s.gd: its lights dim out far off" % f)
	print("fade_probe: %s" % ("PASS" if _fails == 0 else "FAIL (%d)" % _fails))
	quit(1 if _fails > 0 else 0)
