extends RefCounted
## Towns kept on disk (Mac, 2026-11-19: "once a scene is created, you should be able to use that as the baseline the
## next time"): a town is built once, packed whole (Godot's PackedScene) and kept (kept.gd); from then on it is only
## read back (ResourceLoader's threaded load, made a node on a worker) and edited where it stands (towns.gd _edit: the
## houses it grew added, its banners struck for a new holder), and the edited town written again over its file.
##
## One file a town, keyed by the town alone: its tile on this land (the map's tiles; never Freeciv's city id, which a new
## game numbers afresh, so no baked town ever matched a new reign's and every reign raised all 33 live: 2026-12-03,
## baked ids 180-..., a new reign's 354-501), and in play the chronicle
## it stands in (the reign's id: a new chronicle starts from the game's own towns, never another reign's). The game's
## baked copy (tools/bake.gd: the starting realm, no reign) is every chronicle's baseline; the player's own copy, once a
## town is edited in his reign, is read before it. Its facts (size, buildings, holder) are not in the key: a town that
## grows keeps its file, and what its file stands for is on its root (meta growth, edition).
##
## A packed scene keeps nodes, resources and plain metas. What it can't keep is carried over by hand: a meta that
## points at a node (a town's banners, its stalls) is written as the node's path and turned back on reading; a group
## a node belongs to ("town_roots", "hearths") is written as a meta and joined again.

const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads (never the pool)
const Jobs := preload("res://scripts/jobs.gd")  # a town made or packed on a worker (Jobs.start, Jobs.off)
const Kept := preload("res://scripts/kept.gd")  # where a town is kept: the game's baked copy, else the player's
const Batch := preload("res://scripts/batch.gd")  # a batch keeps where its copies stand; it refills itself when read
const PerfTools := preload("res://scripts/perf_tools.gd")  # the frame-cost probe and the frame wait (next_frame)
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's one staging pot (spend_ok)

static var _land := {}  # the map's tiles -> their hash, for the map last asked


## The file the town on tile `at` of this land is kept in for chronicle `reign` (""; the bake's: no reign): the player's own,
## written whenever the town is built or edited in his reign; the game's own while baking.
static func path_of(at: Vector2i, tiles: Array, reign: String) -> String:
	var p := Kept.path("towns", _name(at, tiles, reign), "scn")
	return p if Kept.baking or not p.begins_with(Kept.BAKED) else Kept.USER + p.trim_prefix(Kept.BAKED)


## The file the town is read from: the player's own if he has one in this reign, else the game's baked copy (the
## chronicle's own if the bake made one, else the starting realm's: every chronicle's baseline), else "" (never built:
## it is laid out once, then kept).
## A copy with no chronicle in the player's folder is never read (keeps): only the bake's is every chronicle's baseline.
static func source(at: Vector2i, tiles: Array, reign: String) -> String:
	for p: String in [path_of(at, tiles, reign), Kept.path("towns", _name(at, tiles, reign), "scn"), Kept.path("towns", _name(at, tiles, ""), "scn")]:
		if not Kept.baking and p.begins_with(Kept.USER) and p.get_file().begins_with(_name(at, tiles, "") + "_" + Kept.code()):
			continue  # the player's no-chronicle copy (a tool's, or one written before a reign was known)
		if FileAccess.file_exists(p):
			return p
	return ""


## Whether a town raised or edited in chronicle `reign` is kept: always while baking (the baseline); in play only in a
## chronicle, its own copy (2026-12-04: a probe with no reign laid Kingsmere at size 1 and edited it 7 times over the
## player's no-chronicle copy, and a new chronicle read it when the bake lacked it: edition 8, its Life never matched).
static func keeps(reign: String) -> bool:
	return Kept.baking or reign != ""


## A town's key on its land: its tile (the city record's x, y), the same in every game on this land.
static func at_of(c: Dictionary) -> Vector2i:
	return Vector2i(int(c.get("x", -1)), int(c.get("y", -1)))


static func _name(at: Vector2i, tiles: Array, reign: String) -> String:
	if not _land.has("tiles") or _land["tiles"] != tiles:
		_land = {"tiles": tiles, "hash": str(tiles.hash())}
	return "%d_%d_%s" % [at.x, at.y, _land["hash"]] + ("" if reign == "" else "_" + reign.validate_filename())


## A town just raised, packed and written (the writing on a worker thread). Its metas and groups are made savable on
## a copy of what they hold and put back after packing, so the town in play is untouched.
## A town off the tree (just raised) is packed on a worker thread, the build waiting a frame at a time (Godot builds and
## reads a scene off the tree on any thread; on the main thread a town's pack was one long frame). A standing town (one
## edited, in the tree: Godot reads a node in the tree on the main thread only) is packed where it stands, `layout_only`:
## only the pieces its layout laid (towns.gd _tag_layout), never its life, its dressing or a fire's shell; the file is
## written on a worker either way (Kept.keep). True once written (or its file already holds this edition).
static func save(root: Node3D, path: String, layout_only := false) -> bool:
	if root.is_inside_tree() and layout_only:
		# Its file already holds this edition (P9): nothing changed since the last copy, so nothing is copied or written.
		if int(root.get_meta("kept_edition", -1)) == int(root.get_meta("edition", 0)) and String(root.get_meta("kept_file", "")) == path:
			return true
		# A standing town's layout copied off the tree (its _layout pieces only) and packed on a worker like a new town:
		# packed where it stood, a grown town's save held the main thread 6.4 s (2026-11-20, after every growth).
		var t0 := Time.get_ticks_usec()
		var copy := Node3D.new()
		copy.name = root.name
		copy.transform = root.transform
		for m in root.get_meta_list():
			var v: Variant = root.get_meta(m)
			copy.set_meta(m, v.duplicate(true) if v is Array or v is Dictionary else v)
		for g in root.get_groups():
			if not String(g).begins_with("_"):
				copy.add_to_group(g)
		# A piece copied a step on the frame's pot (ViewTier.spend_ok): copied whole in the edit's frame, a grown town's
		# layout held it 587 ms (allied battle 2026-12-05, towns.save_copy at 209 s). Edited again meanwhile (its
		# edition one more, towns.gd _edit), this copy is let go: the newer edit writes the file.
		var edition := int(root.get_meta("edition", 0))
		for c in root.get_children():
			if not ViewTier.spend_ok(&"town_store"):
				PerfTools.add("towns.save_copy", Time.get_ticks_usec() - t0)
				await PerfTools.next_frame(&"town_store:copy")
				t0 = Time.get_ticks_usec()
				if not is_instance_valid(root) or int(root.get_meta("edition", 0)) != edition:
					copy.free()
					return false
			if is_instance_valid(c) and c.get_parent() == root and c.has_meta("_layout") and not (c is GPUParticles3D or c is CPUParticles3D):
				PerfTools.add("towns.save_copy", Time.get_ticks_usec() - t0)
				# The piece itself copied a node a step on the pot too (_copy_paced): one piece whole was the 30-45 ms
				# town_store:copy frames at a turn's towns.build (gate2 2026-12-06; STUDIO_BAR.md S3, G1).
				var clock := {"us": 0}
				var piece: Node = await _copy_paced(c, root, edition, clock)
				t0 = Time.get_ticks_usec()
				if piece == null:  # edited again or let go while it was copied: the newer edit writes the file
					copy.free()
					return false
				copy.add_child(piece)
				if CHECK_COPY:
					_check_copy(c, piece)
				if PerfTools.probing and int(clock["us"]) > 100000:
					print("TOWN-COPY-SLOW %d ms %s %s children=%d" % [int(clock["us"]) / 1000, c.name, c.get_class(), c.get_child_count()])
		PerfTools.add("towns.save_copy", Time.get_ticks_usec() - t0)
		var written: bool = await save(copy, path, false)
		copy.free()
		if not is_instance_valid(root):
			return written
		root.set_meta("kept_file", path)
		if written:
			root.set_meta("kept_edition", edition)  # the edition its file holds (the guard above)
		return written
	var kept := []  # [node, meta, value as it was]
	var batches := []  # [batch, its MultiMesh]: packed empty, so the file keeps the batch's own list, not the renderer's copy
	for n in [root] + _owned(root, root, [], layout_only):
		if n.get_script() == Batch and (n as MultiMeshInstance3D).multimesh:
			var mm: MultiMesh = (n as MultiMeshInstance3D).multimesh
			batches.append([n, mm])
			(n as MultiMeshInstance3D).multimesh = Batch.packed(mm)
		var groups := PackedStringArray()
		for g in n.get_groups():
			if not String(g).begins_with("_"):
				groups.append(String(g))
		if not groups.is_empty():
			kept.append([n, "_groups", n.get_meta("_groups") if n.has_meta("_groups") else null])
			n.set_meta("_groups", groups)
		for m in n.get_meta_list():
			var v: Variant = n.get_meta(m)
			var w: Variant = paths(v, root)
			if not _same(w, v):
				kept.append([n, m, v])
				n.set_meta(m, w)
	var scene := PackedScene.new()
	var ok := FAILED
	if root.is_inside_tree():
		ok = scene.pack(root)
	else:
		var packed: Variant = await Jobs.off("town_store", func() -> int: return scene.pack(root), "pack " + path.get_file())
		ok = FAILED if packed == null else int(packed)
	for b in batches:
		(b[0] as MultiMeshInstance3D).multimesh = b[1]
	for k in kept:
		if k[2] == null:
			(k[0] as Node).remove_meta(k[1])
		else:
			(k[0] as Node).set_meta(k[1], k[2])
	if ok != OK:
		push_warning("TOWNS a town could not be packed (%s): it is raised again next time" % error_string(ok))
		return false
	Kept.keep(scene, path)
	root.set_meta("kept_file", path)  # the file it is kept in (kept_name): what is made once for it is kept by it
	return true


## A standing town's piece copied off the tree for its file (save) without one question to the RenderingServer.
## Node.duplicate() reads every property a node lists, and a GeometryInstance3D lists its instance shader parameters
## by asking the render thread (instance_geometry_get_shader_parameter_list, _default_value, _parameter): each a sync
## that waits out the frame the render thread is drawing (gate r4: this copy made 271 such syncs, each up to a whole
## draw long, ~13 ms a copying frame in the allied battle). Here a node's stored properties are read from its class's
## and script's own lists (ClassDB, no renderer), a mesh's surface overrides and blend shapes through its own API, and
## its instance shader parameters from the "_isp" meta their setters keep (shader_param; _make for a town read back).
## A piece instanced whole from a file, or one Godot builds the insides of (a skeleton, an animation player), is
## duplicated as before: its packed state is the file's.
static var CHECK_COPY := OS.get_environment("GOC_TOWN_COPY_CHECK") == "1"  # each copy checked against duplicate() (a test aid)
static var _class_props := {}  # class -> the names of its stored properties
static var _script_props := {}  # script -> the names of its stored properties
static func copy_piece(n: Node) -> Node:
	var c := _copy_one(n)
	if _whole(n):
		return c
	for ch in n.get_children():
		if ch is GPUParticles3D or ch is CPUParticles3D:
			continue  # never kept (_owned): towns.gd relights them
		c.add_child(copy_piece(ch))
	return c


## A piece copied as copy_piece copies it, a node a step on the frame's pot (ViewTier.pace): the same nodes, made the
## same way, in the same order. Null when `root` was let go, edited again (its edition past `edition`) or the piece
## changed under it while it waited. `clock["us"]`: the copying's own time, waits left out, named towns.save_copy
## (a lap that waits is named town_store:copy by PerfTools).
static var copied_nodes := 0  # nodes copied by _copy_paced, and the steps it waited (tools/town_copy_paced_probe.gd)
static var copy_waits := 0
static func _copy_paced(n: Node, root: Node, edition: int, clock: Dictionary) -> Node:
	var t := Time.get_ticks_usec()
	var c := _copy_one(n)
	copied_nodes += 1
	var spent := Time.get_ticks_usec() - t
	clock["us"] = int(clock["us"]) + spent
	PerfTools.add("towns.save_copy", spent)
	if _whole(n):
		return c
	for ch in n.get_children():
		if ch is GPUParticles3D or ch is CPUParticles3D:
			continue  # never kept (_owned): towns.gd relights them
		if await ViewTier.pace(&"town_store", &"town_store:copy"):
			copy_waits += 1
			if not is_instance_valid(root) or int(root.get_meta("edition", 0)) != edition or not is_instance_valid(ch) or ch.get_parent() != n:
				c.free()
				return null
		var sub: Node = await _copy_paced(ch, root, edition, clock)
		if sub == null:
			c.free()
			return null
		c.add_child(sub)
	return c


## Copied whole by Godot (a scene instance, a skeleton, a mixer: duplicate() keeps what they hold), never node by node.
static func _whole(n: Node) -> bool:
	return n.scene_file_path != "" or n is Skeleton3D or n is AnimationMixer


## One node of a piece without its children: its class, script, stored properties, transform, metas, groups, surface
## materials, blend shapes and instance parameters (the whole of it for _whole).
static func _copy_one(n: Node) -> Node:
	if _whole(n):
		return n.duplicate()
	var c: Node = ClassDB.instantiate(n.get_class())
	var scr: Script = n.get_script()
	if scr:
		c.set_script(scr)
	c.name = n.name
	for p: StringName in _stored(n.get_class(), scr):
		var v: Variant = n.get(p)
		c.set(p, v.duplicate(true) if v is Array or v is Dictionary else v)
	if n is Node3D:
		(c as Node3D).transform = (n as Node3D).transform  # Node3D stores its rotation by its edit mode (a dynamic list)
	for m in n.get_meta_list():
		var v: Variant = n.get_meta(m)
		c.set_meta(m, v.duplicate(true) if v is Array or v is Dictionary else v)
	for g in n.get_groups():
		c.add_to_group(g, true)
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		for i in mi.get_surface_override_material_count():
			(c as MeshInstance3D).set_surface_override_material(i, mi.get_surface_override_material(i))
		for i in mi.get_blend_shape_count():
			(c as MeshInstance3D).set_blend_shape_value(i, mi.get_blend_shape_value(i))
	if n is GeometryInstance3D and n.has_meta(&"_isp"):
		var isp: Dictionary = n.get_meta(&"_isp")
		for k in isp:
			(c as GeometryInstance3D).set_instance_shader_parameter(k, isp[k])
	return c


static func _stored(cls: String, scr: Script) -> Array:
	var out: Array = _class_props.get(cls, [])
	if not _class_props.has(cls):
		# A blank one's own list, not ClassDB's: a class turns some on for itself (_validate_property: a decal's
		# sorting_offset). Once a class, off the tree (a blank geometry's instance parameters are none).
		var blank: Object = ClassDB.instantiate(cls)
		for d in blank.get_property_list():
			if int(d["usage"]) & PROPERTY_USAGE_STORAGE and String(d["name"]) != "script":
				out.append(StringName(d["name"]))
		if blank is Node:
			(blank as Node).free()
		_class_props[cls] = out
	if scr == null:
		return out
	if not _script_props.has(scr):
		var sp: Array = []
		for d in scr.get_script_property_list():
			if int(d["usage"]) & PROPERTY_USAGE_STORAGE:
				sp.append(StringName(d["name"]))
		_script_props[scr] = sp
	return out + (_script_props[scr] as Array)


## A GeometryInstance3D's instance shader parameter set and kept in its "_isp" meta, so a town's copy (copy_piece)
## carries it without asking the renderer. Every setter of a parameter a kept town can hold goes through here.
static func shader_param(g: GeometryInstance3D, param: StringName, v: Variant) -> void:
	g.set_instance_shader_parameter(param, v)
	var isp: Dictionary = g.get_meta(&"_isp", {})
	if v == null:
		isp.erase(param)
	else:
		isp[param] = v
	if isp.is_empty():
		g.remove_meta(&"_isp")
	else:
		g.set_meta(&"_isp", isp)


## GOC_TOWN_COPY_CHECK=1: the piece's copy against duplicate()'s, every stored property, mismatches printed (TOWN-COPY-DIFF).
static func _check_copy(src: Node, mine: Node) -> void:
	var dup := src.duplicate()
	var diffs := PackedStringArray()
	_diff(dup, mine, "", diffs)
	dup.free()
	print("TOWN-COPY-CHECK %s %s: %s" % [src.name, src.get_class(), "same" if diffs.is_empty() else "DIFF " + "; ".join(diffs.slice(0, 12))])


static func _diff(a: Node, b: Node, at: String, out: PackedStringArray) -> void:
	if a.get_class() != b.get_class() or a.get_script() != b.get_script():
		out.append("%s class %s/%s" % [at, a.get_class(), b.get_class()])
		return
	for d in a.get_property_list():
		if not (int(d["usage"]) & PROPERTY_USAGE_STORAGE) or String(d["name"]) == "script":
			continue
		var va: Variant = a.get(d["name"])
		var vb: Variant = b.get(d["name"])
		if typeof(va) != typeof(vb) or va != vb:
			out.append("%s.%s %s/%s" % [at, d["name"], str(va).left(40), str(vb).left(40)])
	for m in a.get_meta_list():
		if not b.has_meta(m) or typeof(a.get_meta(m)) != typeof(b.get_meta(m)) or (typeof(a.get_meta(m)) != TYPE_OBJECT and a.get_meta(m) != b.get_meta(m)):
			out.append("%s meta %s" % [at, m])
	var ka := a.get_children().filter(func(x): return not (x is GPUParticles3D or x is CPUParticles3D))
	var kb := b.get_children()
	if ka.size() != kb.size():
		out.append("%s children %d/%d" % [at, ka.size(), kb.size()])
		return
	for i in ka.size():
		_diff(ka[i], kb[i], at + "/" + String(ka[i].name), out)


## The town's own nodes, each owned by the town so it is packed. A model placed whole from a file (a mill's sails, the
## map seat's keep) is packed as a link to that file, its insides left its own: the town's file never carries a copy.
## A node that builds its own insides (a horse: Godot's way, it owns them) is packed alone; it builds them again.
static func _owned(n: Node, root: Node, out: Array, layout_only := false) -> Array:
	for c in n.get_children():
		if layout_only and n == root and not c.has_meta("_layout"):
			continue  # not the town's layout (its life, dressing, a fire's shell): never in its file
		if c is GPUParticles3D or c is CPUParticles3D:
			c.owner = null  # never kept: a kept town's particles drew giant torn sheets and hung the GPU; towns.gd relights them
			continue
		var o := c.owner
		if o != null and o != root and root.is_ancestor_of(o) and o.get_script() != null:
			continue
		c.owner = root
		out.append(c)
		if c.scene_file_path == "":
			_owned(c, root, out)
	return out


## The name what is made once for a kept town (ground.gd's outlines of what stands, dressing.gd's dressing) is kept
## under (Kept.path): its town file's and its edition (meta edition, one more with each edit: towns.gd _edit), so it is
## made anew whenever the town changes. "" for a town not (yet) kept, or one whose file is not the one the towns say it
## stands for now (`file`, towns.gd towns[id].path).
static func kept_name(root: Node3D, file: String) -> String:
	var at := String(root.get_meta("kept_file", ""))
	if at == "" or at != file:
		return ""
	return "%s_e%d" % [at.get_file().get_basename().trim_suffix("_" + Kept.code()), int(root.get_meta("edition", 0))]


## Whether a town is kept at `path`; if so its reading is started on Godot's loader threads.
## Left on Jobs, not an Assets ticket: a town's file is read once, made a node and let go at once (take); it is no
## shared asset, and the store would hold each town's whole scene IDLE_S seconds past its use.
static func ask(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	if Loader.status(path) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
		Loader.request(path)
	return true


## The town kept at `path`, once read (null while it is still being read or made, or false if it couldn't be): made a
## node again on a worker thread (Godot builds a scene off the tree on any thread; on the main thread a town's
## instantiate held the frame ~15 ms, combined run round11 resume.towns:377), its node metas and groups turned back.
static var _making := {}  # path -> [the worker's Jobs ticket, [the town once made]]
static func take(path: String) -> Variant:
	if _making.has(path):
		var job: Array = _making[path]
		if not (job[0] as Jobs.Ticket).done():
			return null
		_making.erase(path)
		return job[1][0] if not (job[1] as Array).is_empty() else false
	var st := Loader.status(path)
	if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		return null
	var scene := Loader.take(path) as PackedScene if st == ResourceLoader.THREAD_LOAD_LOADED else null
	if scene == null:
		if path.begins_with(Kept.USER):
			DirAccess.remove_absolute(path)  # unreadable: raised again
		return false
	var made: Array = []
	_making[path] = [Jobs.start("town_store", _make.bind(scene, path, made), "town " + path.get_file()), made]  # the ticket holds its payload (the scene) till after the wait (Jobs.Ticket)
	return null


## A kept town's scene made a node (on a worker: off the tree), its node metas and groups turned back, into `out`.
static func _make(scene: PackedScene, path: String, out: Array) -> void:
	var root := scene.instantiate() as Node3D
	if root == null:
		return
	root.set_meta("kept_file", path)  # read back from this file (kept_name)
	# Its meshes' instance shader parameters as the file holds them, kept in "_isp" (shader_param) for its next copy.
	var state := scene.get_state()
	for i in state.get_node_count():
		var isp := {}
		for k in state.get_node_property_count(i):
			var pn := String(state.get_node_property_name(i, k))
			if pn.begins_with("instance_shader_parameters/"):
				isp[StringName(pn.trim_prefix("instance_shader_parameters/"))] = state.get_node_property_value(i, k)
		if not isp.is_empty():
			var g := root.get_node_or_null(state.get_node_path(i)) as GeometryInstance3D
			if g:
				g.set_meta(&"_isp", isp)
	for n in [root] + root.find_children("*", "", true, false):
		for g in n.get_meta("_groups", PackedStringArray()):
			n.add_to_group(g)
		if n.has_meta("_groups"):
			n.remove_meta("_groups")
		for m in n.get_meta_list():
			var v: Variant = n.get_meta(m)
			var w: Variant = nodes(v, root)
			if not _same(w, v):
				n.set_meta(m, w)
	out.append(root)


## A meta's value with every node in it written as {"_node": its path from the town's root}.
static func paths(v: Variant, root: Node) -> Variant:
	if typeof(v) == TYPE_OBJECT and not is_instance_valid(v):
		return null  # a node gone since the meta was set (reading `is` on it errors first)
	if v is Node:
		return {"_node": root.get_path_to(v)} if is_instance_valid(v) and (v == root or root.is_ancestor_of(v)) else null
	if v is Array:
		var a: Array = []
		var changed := false
		for x in v:
			var y: Variant = paths(x, root)
			changed = changed or not _same(y, x)
			a.append(y)
		return a if changed else v
	if v is Dictionary:
		var d := {}
		var changed := false
		for k in v:
			var y: Variant = paths(v[k], root)
			changed = changed or not _same(y, v[k])
			d[k] = y
		return d if changed else v
	return v


## The inverse of _out: {"_node": path} back to the node.
static func nodes(v: Variant, root: Node) -> Variant:
	if v is Dictionary and (v as Dictionary).size() == 1 and (v as Dictionary).has("_node"):
		return root.get_node_or_null(v["_node"])
	if v is Array:
		var a: Array = []
		var changed := false
		for x in v:
			var y: Variant = nodes(x, root)
			changed = changed or not _same(y, x)
			a.append(y)
		return a if changed else v
	if v is Dictionary:
		var d := {}
		var changed := false
		for k in v:
			var y: Variant = nodes(v[k], root)
			changed = changed or not _same(y, v[k])
			d[k] = y
		return d if changed else v
	return v


## Whether two meta values are the same (a node and its written path are not: the types differ first).
static func _same(a: Variant, b: Variant) -> bool:
	return typeof(a) == typeof(b) and a == b
