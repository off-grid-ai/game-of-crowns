extends SceneTree
func _init() -> void:
	var rows := []
	for dir in []:
		for f in DirAccess.get_files_at(dir):
			var r := ResourceLoader.load(dir + "/" + f, "", ResourceLoader.CACHE_MODE_IGNORE)
			var meshes := []
			if r is Mesh: meshes.append(r)
			for m: Mesh in meshes:
				var t := 0
				var lods := []
				for s in m.get_surface_count():
					var a := m.surface_get_arrays(s)
					t += (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3 if a[Mesh.ARRAY_INDEX] != null else (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
					var sd: Dictionary = RenderingServer.mesh_get_surface(m.get_rid(), s)
					for l in (sd.get("lods", []) as Array):
						lods.append("%.2f:%d" % [l["edge_length"], (l["index_data"] as PackedByteArray).size() / (2 if (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() <= 65535 else 4) / 3])
				rows.append([t, f, m.get_surface_count(), lods.slice(0, 6)])
	rows.sort_custom(func(a, b): return a[0] > b[0])
	for r in rows.slice(0, 25):
		print("%7d %s surf=%d lods=%s" % r)
	quit()
