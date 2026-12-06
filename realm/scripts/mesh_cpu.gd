extends RefCounted
## A mesh's own arrays (vertices, indices) on the CPU, for whoever measures a mesh (nav_ground's feet, people's
## dress, roadside's hamlets). The renderer is never asked for them during play: a mesh's maker hands its plain arrays
## over (keep: house_builder's ImporterMesh), and a model loaded from a file is read back once and kept here, never
## per copy (supervisor, run 3: each surface_get_arrays waits on the GPU, 'timeout waiting for fence' in people._front_at
## and nav_ground._foot_of).

## mesh instance id -> its maker's ImporterMesh, or the surfaces' arrays read once, on the one cache (cache.gd): let go
## when its mesh is freed (stale), never by age while the mesh lives.
static var _of: RefCounted = preload("res://scripts/cache.gd").make("mesh arrays", 0.0, preload("res://scripts/cache.gd").held_none, Callable(),
	preload("res://scripts/cache.gd").gone_id)


## `mesh`'s arrays are `plain`'s (an ImporterMesh with the same surfaces): nothing is read back for it.
static func keep(mesh: Mesh, plain: ImporterMesh) -> void:
	_of.put(mesh.get_instance_id(), plain)


## The maker's plain arrays `mesh` was made from (keep), or null: what a kept mesh is written from (kept.gd).
## `mesh` let go by its maker (realistic.gd _model_dropped): its plain arrays let go too.
static func forget(mesh: Mesh) -> void:
	_of.erase(mesh.get_instance_id())


static func plain(mesh: Mesh) -> ImporterMesh:
	var got: Variant = _of.get_or(mesh.get_instance_id())
	return got if got is ImporterMesh else null


## Surface `s` of `mesh`, as Mesh.ARRAY_* arrays.
static func arrays(mesh: Mesh, s: int) -> Array:
	var id := mesh.get_instance_id()
	var got: Variant = _of.get_or(id)
	if got == null:
		var light: Variant = mesh.get("cpu")  # a kept mesh's own vertices and indices, as read from its file (kept_mesh.gd)
		if light is Array and (light as Array).size() == mesh.get_surface_count():
			return light[s]
		if mesh is PrimitiveMesh:  # a quad, a cylinder: its arrays made again on the CPU, never read back
			got = [(mesh as PrimitiveMesh).get_mesh_arrays()]
			_of.put(id, got)
			return got[s]
		# Anything else read back from the renderer once (a render-thread sync: makers should keep() their arrays). Named
		# in the log so its maker can be found and made to keep() them.
		print("MESH_CPU read back: %s %s (%s)" % [mesh.get_class(), mesh.resource_path, mesh.resource_name])
		var read: Array = []
		for i in mesh.get_surface_count():
			read.append(mesh.surface_get_arrays(i))
		_of.put(id, read)
		got = read
	if got is ImporterMesh:
		return (got as ImporterMesh).get_surface_arrays(s)
	return got[s]
