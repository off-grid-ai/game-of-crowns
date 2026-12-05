extends RefCounted
## A test aid for the hand driver (autoplay.gd "gpu" step): the GPU's own time for a frame, with one drawing
## feature switched at a time, so Finest's cost can be split pass by pass (2026-12-04, the 144 fps round).
##
##   gpu ms <label> [frames]     the median and mean GPU ms over frames (default 90), after 20 to settle
##   gpu set <key> <value>       one switch: scale, mode (bilinear|fsr|fsr2), msaa (0|2|4|8), taa, fxaa, sharp,
##                               lod, ssao, ssil, sdfgi, vol, glow, fog, dof, outline, shadow, atlas, softq,
##                               ssaoq (quality 0-4, half 0|1), ssilq, volsize (size depth), sdfgirays (0-6),
##                               sdfgiconv (0-5), cascades, shadowdist, splits (1|2|4)
## Results go to <hand dir>/gpu.csv as label,median,mean,min,max.

static var _ms: PackedFloat32Array = []  # appended on the render thread (_read): every touch under _ms_lock
static var _ms_lock := Mutex.new()


static func step(main: Node, w: PackedStringArray, out: String) -> String:
	var tree := main.get_tree()
	var vp := main.get_viewport()
	if w.size() < 2:
		return "gpu: ms or set"
	match w[1]:
		"ms":
			var label := w[2] if w.size() > 2 else "run"
			var n := int(w[3]) if w.size() > 3 else 90
			RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)
			for i in 20:
				await RenderingServer.frame_post_draw
			_ms_lock.lock()
			_ms.clear()
			_ms_lock.unlock()
			for i in n:
				await RenderingServer.frame_post_draw
				RenderingServer.call_on_render_thread(_read.bind(vp.get_viewport_rid()))
			await RenderingServer.frame_post_draw
			await RenderingServer.frame_post_draw
			_ms_lock.lock()
			var s := _ms.duplicate()
			_ms_lock.unlock()
			s.sort()
			if s.is_empty():
				return "gpu ms %s: no samples" % label
			var mean := 0.0
			for v in s:
				mean += v
			mean /= s.size()
			var med := s[s.size() / 2]
			var mb := func(k: int) -> int: return int(RenderingServer.get_rendering_info(k) / 1048576)
			var line := "%s,%.2f,%.2f,%.2f,%.2f,%dx%d,video %dMB,textures %dMB,buffers %dMB" % [label, med, mean, s[0], s[s.size() - 1],
				vp.get_texture().get_width(), vp.get_texture().get_height(),
				mb.call(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED), mb.call(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED),
				mb.call(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED)]
			var path := out + "/gpu.csv"
			var f := FileAccess.open(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
			f.seek_end()
			f.store_line(line)
			f.close()
			return "gpu " + line
		"set":
			return _apply(main, vp, w[2], w.slice(3))
	return "gpu: unknown " + w[1]


static func _read(rid: RID) -> void:
	var v := RenderingServer.viewport_get_measured_render_time_gpu(rid)
	_ms_lock.lock()
	_ms.append(v)
	_ms_lock.unlock()


static func _apply(main: Node, vp: Viewport, key: String, a: PackedStringArray) -> String:
	var env: Environment = main.get("env")
	var sun: DirectionalLight3D = main.get("sun")
	var v := a[0] if a.size() > 0 else "1"
	var on := v != "0" and v != "off"
	match key:
		"scale":
			vp.scaling_3d_scale = float(v)
		"mode":
			vp.scaling_3d_mode = {"bilinear": Viewport.SCALING_3D_MODE_BILINEAR, "fsr": Viewport.SCALING_3D_MODE_FSR,
				"fsr2": Viewport.SCALING_3D_MODE_FSR2}.get(v, Viewport.SCALING_3D_MODE_BILINEAR)
		"msaa":
			vp.msaa_3d = {"0": Viewport.MSAA_DISABLED, "2": Viewport.MSAA_2X, "4": Viewport.MSAA_4X, "8": Viewport.MSAA_8X}.get(v, Viewport.MSAA_DISABLED)
		"taa":
			vp.use_taa = on
		"fxaa":
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if on else Viewport.SCREEN_SPACE_AA_DISABLED
		"sharp":
			vp.fsr_sharpness = float(v)
		"lod":
			vp.mesh_lod_threshold = float(v)
		"ssao":
			env.ssao_enabled = on
		"ssil":
			env.ssil_enabled = on
		"sdfgi":
			env.sdfgi_enabled = on
		"vol":
			env.volumetric_fog_enabled = on
		"glow":
			env.glow_enabled = on
		"fog":
			env.fog_enabled = on
		"dof":
			var attrs: CameraAttributes = main.get_viewport().get_camera_3d().attributes
			if attrs == null and main.get("sky3d"):
				attrs = main.sky3d.camera_attributes
			if attrs is CameraAttributesPractical:
				(attrs as CameraAttributesPractical).dof_blur_far_enabled = on
				(attrs as CameraAttributesPractical).dof_blur_near_enabled = on
		"outline":
			var cam := main.get_viewport().get_camera_3d()
			var o := cam.get_node_or_null("Outline") as Node3D if cam else null
			if o:
				o.visible = on
		"shadow":
			sun.shadow_enabled = on
		"atlas":
			RenderingServer.directional_shadow_atlas_set_size(int(v), true)
		"softq":
			RenderingServer.directional_soft_shadow_filter_set_quality(int(v))
		"ssaoq":
			RenderingServer.environment_set_ssao_quality(int(v), a.size() > 1 and a[1] == "1", 0.5, 2, 50.0, 300.0)
		"ssilq":
			RenderingServer.environment_set_ssil_quality(int(v), a.size() > 1 and a[1] == "1", 0.5, 4, 50.0, 300.0)
		"volsize":
			RenderingServer.environment_set_volumetric_fog_volume_size(int(v), int(a[1]) if a.size() > 1 else 64)
		"sdfgirays":
			RenderingServer.environment_set_sdfgi_ray_count(int(v))
		"sdfgiconv":
			RenderingServer.environment_set_sdfgi_frames_to_converge(int(v))
		"cascades":
			env.sdfgi_cascades = int(v)
		"shadowdist":
			sun.directional_shadow_max_distance = float(v)
		"splits":
			sun.directional_shadow_mode = {"1": DirectionalLight3D.SHADOW_ORTHOGONAL, "2": DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS}.get(v, DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS)
		_:
			return "gpu set: unknown " + key
	return "gpu set %s %s" % [key, " ".join(a)]
