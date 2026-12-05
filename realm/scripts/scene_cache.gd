extends RefCounted
## SceneCache: the one place play's models are held, read ahead on Jobs' loader threads (jobs.gd) under the loading
## card, so no maker reads a file on the main thread mid-frame (the main thread never loads; it only applies finished
## results). Frame report, new chronicle (2026-12-04): town_scenes.body 202 ms for one body, army.raise.baggage
## 352 ms for four carts, army.raise.scouts 116 ms, life.works 555 ms: each the first load() of a character, horse,
## cart, carter or prop, synchronous on the main thread.
##
## Now a face on the one pipeline (assets.gd): its store holds what is read, its tickets keep it.
##   SceneCache.groups()      play's models by name: people, horse, beasts, arms, props, army, ship, mill
##   SceneCache.want(names)   a ticket for those groups (await t.ready unless t.done()), held by its maker
##   SceneCache.warm()        every group on one ticket (the old gate, until each maker names its own)
##   SceneCache.need()        warm, then done(): a maker's gate before it makes anything
##   SceneCache.done()        every read asked is finished and held (the loading card waits for it)
##   SceneCache.of(path)      the held resource (a PackedScene, a texture); a maker's one way to a model
##   await SceneCache.settled()   an async maker defers until every read is held (never reads it itself)
##   SceneCache.cold          path -> times a maker asked before its read was held (the probe's count; 0 in play)
##
## A path nobody named in paths() and asked cold is read on the loader and waited for (Jobs.take), and counted.

const Jobs := preload("res://scripts/jobs.gd")
const Data := preload("res://scripts/data.gd")

const Assets := preload("res://scripts/assets.gd")  # the one pipeline: what is read, held and let go
static var cold := {}  # path -> times asked by a maker before any ticket named it (the probe's count; 0 in play)
static var hearing := false  # tools/ticket_cover_probe.gd: every path asked of of() is listed in `heard` (off in play)
static var heard := PackedStringArray()


## Play's models by group, from the data and the makers' own tables: the cast's and the crowd's bodies
## (cast.json members, people.gd's outfits, hair and bodies), their dye masks, the horse with its seat and lance, the
## beasts (animals.json kinds), the arms and tools in hand (weapons.gd), the props (assets/props), the troops' baked
## soldiers (army.json units), the ship. A file not on disk comes back null, as load() would.
static func groups() -> Dictionary:
	var g := {}
	var add := func(name: String, p: String) -> void:
		if p == "":
			return
		# A PackedStringArray is a value: appended through `g[name] as ...` it grows a copy and the group stays empty
		# (2026-12-05: every group was empty, so every ticket was done at once and every model read cold in play).
		var ps: PackedStringArray = g.get(name, PackedStringArray())
		if not ps.has(p):
			ps.append(p)
			g[name] = ps
	var People: GDScript = load("res://scripts/people.gd")
	var Real: GDScript = load("res://scripts/realistic.gd")
	var never: Array = People.NEVER
	for o in (People.OUTFITS as Dictionary).values():
		for pick in o:
			if not String(pick[0]) in never:
				add.call("people", "res://assets/people/%s.gltf" % pick[0])
	for sex in ["Male", "Female"]:
		add.call("people", "res://assets/people/base/Superhero_%s_FullBody.gltf" % sex)
		add.call("people", "res://assets/people/%s_Peasant.gltf" % sex)
	for styles in (People.HAIR as Dictionary).values():
		for st in styles:
			if String(st) != "":
				add.call("people", "res://assets/people/hair/%s.gltf" % st)
	add.call("people", "res://assets/people/hair/Hair_Beard.gltf")
	add.call("people", String(Data.value("people", "feet.reference", "res://assets/people/Male_Peasant.gltf")))
	var members: Dictionary = Data.value("cast", "members", {})
	for body in (People.BODIES as Dictionary).keys() + members.keys():
		if String(body) in never:
			continue
		add.call("people", People._path(String(body)))
		add.call("people", String((members.get(body, {}) as Dictionary).get("mask", "")))
	var Horse: GDScript = load("res://scripts/horse.gd")
	for h in [Horse.MODEL, Horse.SEAT, Horse.LANCE]:
		add.call("horse", h)
	for kind in (Data.value("animals", "kinds", {}) as Dictionary).keys():
		var own := String(Data.value("animals", "kinds.%s.model" % kind, ""))
		add.call("beasts", own if own != "" else String(Real.path_of(String(kind))))
	for c in ["sword", "shield"]:
		add.call("arms", String(Real.path_of(c)))
	var W: GDScript = load("res://scripts/weapons.gd")
	for table in [W.KINDS, W.TOOLS]:
		for k in (table as Dictionary).values():
			add.call("arms", String(k.get("path", W.DIR + String(k.get("file", "")) + "/scene.gltf")))
	# Every model under assets/props, its folders too (yard, tools, weapons): the archery target in yard/ was in no group
	# and read cold under the loading card (castle_folk, the pipeline sweep 2026-12-05).
	var dirs := ["res://assets/props"]
	while not dirs.is_empty():
		var dir: String = dirs.pop_back()
		for sub in DirAccess.get_directories_at(dir):
			dirs.append(dir.path_join(sub))
		for f in DirAccess.get_files_at(dir):
			var pname := f.trim_suffix(".remap").trim_suffix(".import")
			if pname.ends_with(".gltf") or pname.ends_with(".glb"):
				add.call("props", dir.path_join(pname))
	var units: Dictionary = Data.value("army", "units", {})
	var assets := {"armies/meshy_knight": {}}
	for u in units.values():
		if u is Dictionary and String(u.get("asset", "")) != "":
			assets[String(u["asset"])] = u
	for a in assets:
		var dir := "res://assets/%s/" % a
		var row: Dictionary = (Data.value("army", "meshes", {}) as Dictionary).get(a, {})
		for f in ["soldier.glb", "offsets.exr", "normals.png", "mask.png", "albedo.png", String(row.get("albedo", "albedo.png")), String((assets[a] as Dictionary).get("albedo", "albedo.png"))]:
			add.call("army", dir + f)
	add.call("ship", "res://assets/meshy/cog/cog.glb")
	for paint in (Data.value("works", "mill.paint", {}) as Dictionary).values():
		if paint is Dictionary:
			add.call("mill", String(paint.get("texture", "")))
	return g


## Every group's paths, once each (the whole of play's models).
static func paths() -> PackedStringArray:
	var seen := {}
	var unique := PackedStringArray()
	for ps in groups().values():
		for p in ps:
			if not seen.has(p):
				seen[p] = true
				unique.append(p)
	return unique


## The whole of play's models on one ticket (assets.gd), asked once: the old gate (need/settled) for makers that have not
## named their own groups yet. Held for the session, as before the pipeline; a maker with its own ticket holds only
## what it names, and that is let go when it goes.
static var _all: RefCounted = null
static func warm() -> void:
	if _all != null:
		return
	if OS.get_environment("GOC_WARM_WHO") == "1":
		print("WARM-WHO ", get_stack())
	_all = Assets.want(paths())


## A ticket for the named groups (groups()): the maker holds it while it shows what it made.
static func want(names: Array, first := false) -> RefCounted:
	return Assets.want_groups(names, first)


## `path` asked of the pipeline (nothing more if held or out); kept by the store, not a maker.
static func ask(path: String) -> void:
	if path != "" and not Assets.has(path) and not Assets.out(path):
		_asks.append(Assets.want(PackedStringArray([path])))


static var _asks: Array = []  # lone asks' tickets, held so their reads stay in


static func ready(path: String) -> bool:
	return Assets.has(path)


## Every read asked (warm, once), and whether all are held: a maker's gate, `if not SceneCache.need(): await settled()`.
## Nothing is read ahead at boot (W15, 2026-12-05: ~1.4 GB at the title); the first maker that needs a model asks.
static func need() -> bool:
	warm()
	return done()


## Whether every read asked is finished and held.
static func done() -> bool:
	if _all != null and not _all.done():
		return false
	for t in _asks:
		if not t.done():
			return false
	return true


## The resource held for `path` (null: nothing there). Asked before any ticket named it, it is a bug (a maker with no
## ticket): printed with its caller in probe runs, counted in `cold`, and read on the loader threads and waited for.
static func of(path: String) -> Resource:
	if hearing and not heard.has(path):
		heard.append(path)
	if Assets.has(path):
		return Assets.peek(path)
	# Off the main thread (a Jobs.group worker: people._measure, _height_of): only the read itself. `cold` and the
	# store's tickets are the main thread's; landing it here would emit a ticket's `ready` on the worker, resuming a
	# main-thread coroutine there (thread_safe_apis: the tree and its signals belong to the main thread).
	if OS.get_thread_caller_id() != OS.get_main_thread_id():
		if not ResourceLoader.exists(path):
			return null
		Jobs.request(path, "", false, true)
		var got := Jobs.take(path)
		var land := func() -> void:
			if not Assets.has(path):
				Assets.keep(path, got)  # stored on the main thread, as any read
		land.call_deferred()
		return got
	cold[path] = int(cold.get(path, 0)) + 1
	if int(cold[path]) == 1 and OS.get_environment("GOC_PERF_PROBE") == "1":
		print("SCENE-COLD %s %s" % [path, get_stack().slice(1, 5)])
	if not ResourceLoader.exists(path):
		Assets.keep(path, null)
		return null
	Jobs.request(path, "", false, true)
	var res := Jobs.take(path)  # waits on the loader's read (a bug: see SCENE-COLD)
	Assets.keep(path, res)
	return res


## An async maker's defer: waits, frame by frame, until every read asked is held.
static func settled() -> void:
	warm()
	var tree := Engine.get_main_loop() as SceneTree
	while not done() and tree != null:
		await tree.process_frame
