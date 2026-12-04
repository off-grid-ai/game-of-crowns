extends SceneTree
## Guards "the separate render thread hands back empty pictures" (2026-12-03, rendering/driver/threads/thread_model=2:
## 32 "p_image is empty" errors at boot, heraldry.worn and the cloth dyes read their textures back from the GPU).
## Every picture the game reads pixels from must come back whole with rendering on its own thread. Windowed (the
## render thread needs a renderer), on the virtual screen:
##   DISPLAY=:99 godot --path realm --render-thread separate -s res://tools/readback_probe.gd

func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 60.0)
	_run.call_deferred()


func _run() -> void:
	var Heraldry := preload("res://scripts/heraldry.gd")
	var bad := 0
	var n := 0
	for f in DirAccess.get_files_at("res://assets/heraldry"):
		if not f.begins_with("banner-") or not f.ends_with(".png"):
			continue
		n += 1
		var t: Texture2D = Heraldry.worn(f.trim_prefix("banner-").trim_suffix(".png"))
		var im := t.get_image() if t else null
		if im == null or im.is_empty():
			bad += 1
	print("READBACK %s: %d banners, %d empty (render thread %d)" % ["PASS" if bad == 0 and n > 0 else "FAIL", n, bad, ProjectSettings.get_setting("rendering/driver/threads/thread_model")])
	quit(0 if bad == 0 and n > 0 else 1)
