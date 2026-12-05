extends RefCounted
## SceneCache: the one place play's models are held, read ahead on Jobs' loader threads (jobs.gd) under the loading
## card, so no maker reads a file on the main thread mid-frame (the main thread never loads; it only applies finished
## results). Frame report, new chronicle (2026-12-04): town_scenes.body 202 ms for one body, army.raise.baggage
## 352 ms for four carts, army.raise.scouts 116 ms, life.works 555 ms: each the first load() of a character, horse,
## cart, carter or prop, synchronous on the main thread.
##
##   SceneCache.warm()        every path paths() names starts reading on the loader threads (main, at boot)
##   SceneCache.done()        every read asked is finished and held (the loading card waits for it)
##   SceneCache.of(path)      the held resource (a PackedScene, a texture); a maker's one way to a model
##   await SceneCache.settled()   an async maker defers until every read is held (never reads it itself)
##   SceneCache.cold          path -> times a maker asked before its read was held (the probe's count; 0 in play)
##
## A path nobody named in paths() and asked cold is read on the loader and waited for (Jobs.take), and counted.

const Jobs := preload("res://scripts/jobs.gd")
const Data := preload("res://scripts/data.gd")

## path -> the resource read (null: nothing there), on the one cache (cache.gd). Never let go by age: a body, horse or
## prop asked cold is waited on (of), so they stay read ahead; the registry counts them.
static var _held: RefCounted = preload("res://scripts/cache.gd").make("scenes", 0.0)
static var _asked := {}  # path -> true: asked of the loader, not yet held
static var cold := {}  # path -> times asked by a maker before it was held
static var _mutex := Mutex.new()  # makers also run on a bake's worker threads (lives slices)


## Every model and texture play instances, from the data and the makers' own tables: the cast's and the crowd's bodies
## (cast.json members, people.gd's outfits, hair and bodies), their dye masks, the horse with its seat and lance, the
## beasts (animals.json kinds), the arms and tools in hand (weapons.gd), the props (assets/props), the troops' baked
## soldiers (army.json units), the ship. A file not on disk comes back null, as load() would.
static func paths() -> PackedStringArray:
	var out := PackedStringArray()
	var People: GDScript = load("res://scripts/people.gd")
	var Real: GDScript = load("res://scripts/realistic.gd")
	var never: Array = People.NEVER
	for o in (People.OUTFITS as Dictionary).values():
		for pick in o:
			if not String(pick[0]) in never:
				out.append("res://assets/people/%s.gltf" % pick[0])
	for sex in ["Male", "Female"]:
		out.append("res://assets/people/base/Superhero_%s_FullBody.gltf" % sex)
		out.append("res://assets/people/%s_Peasant.gltf" % sex)
	for styles in (People.HAIR as Dictionary).values():
		for s in styles:
			if String(s) != "":
				out.append("res://assets/people/hair/%s.gltf" % s)
	out.append("res://assets/people/hair/Hair_Beard.gltf")
	out.append(String(Data.value("people", "feet.reference", "res://assets/people/Male_Peasant.gltf")))
	var members: Dictionary = Data.value("cast", "members", {})
	for body in (People.BODIES as Dictionary).keys() + members.keys():
		if String(body) in never:
			continue
		out.append(People._path(String(body)))
		var mask := String((members.get(body, {}) as Dictionary).get("mask", ""))
		if mask != "":
			out.append(mask)
	var Horse: GDScript = load("res://scripts/horse.gd")
	out.append_array([Horse.MODEL, Horse.SEAT, Horse.LANCE])
	for kind in (Data.value("animals", "kinds", {}) as Dictionary).keys():
		var own := String(Data.value("animals", "kinds.%s.model" % kind, ""))
		out.append(own if own != "" else String(Real.path_of(String(kind))))
	for c in ["sword", "shield"]:
		out.append(String(Real.path_of(c)))
	var W: GDScript = load("res://scripts/weapons.gd")
	for table in [W.KINDS, W.TOOLS]:
		for k in (table as Dictionary).values():
			out.append(String(k.get("path", W.DIR + String(k.get("file", "")) + "/scene.gltf")))
	var props := "res://assets/props"
	for f in DirAccess.get_files_at(props):
		var name := f.trim_suffix(".remap").trim_suffix(".import")
		if name.ends_with(".gltf"):
			out.append(props.path_join(name))
	var units: Dictionary = Data.value("army", "units", {})
	var assets := {"armies/meshy_knight": {}}
	for u in units.values():
		if u is Dictionary and String(u.get("asset", "")) != "":
			assets[String(u["asset"])] = u
	for a in assets:
		var dir := "res://assets/%s/" % a
		var row: Dictionary = (Data.value("army", "meshes", {}) as Dictionary).get(a, {})
		for f in ["soldier.glb", "offsets.exr", "normals.png", "mask.png", "albedo.png", String(row.get("albedo", "albedo.png")), String((assets[a] as Dictionary).get("albedo", "albedo.png"))]:
			out.append(dir + f)
	out.append("res://assets/meshy/cog/cog.glb")
	for paint in (Data.value("works", "mill.paint", {}) as Dictionary).values():
		if paint is Dictionary:
			out.append(String(paint.get("texture", "")))
	var seen := {}
	var unique := PackedStringArray()
	for p in out:
		if p != "" and not seen.has(p):
			seen[p] = true
			unique.append(p)
	return unique


## Every path paths() names starts reading on the loader threads; done() says when all are held.
static func warm() -> void:
	for p in paths():
		ask(p)


## `path` asked of the loader threads (once; nothing more if it is held or out).
static func ask(path: String) -> void:
	if path == "":
		return
	_mutex.lock()
	var fresh: bool = not _held.has(path) and not _asked.has(path)
	if fresh:
		_asked[path] = true
	_mutex.unlock()
	if fresh and Jobs.request(path) != OK:
		_mutex.lock()
		_asked.erase(path)
		_held.put(path, null)
		_mutex.unlock()


## Whether `path`'s read is held, taking it from the loader if it has just finished.
static func ready(path: String) -> bool:
	_mutex.lock()
	var held: bool = _held.has(path)
	var asked := _asked.has(path)
	var st := Jobs.status(path) if asked and not held else ResourceLoader.THREAD_LOAD_LOADED
	_mutex.unlock()
	if held:
		return true
	if not asked or st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		return false
	# Finished: handed over, no wait. Taken already by another reader of the same file (realistic.gd, countryside.gd):
	# the copy it left in ResourceLoader's cache, else asked again.
	var res: Resource = Jobs.take(path) if st != ResourceLoader.THREAD_LOAD_INVALID_RESOURCE else ResourceLoader.get_cached_ref(path)
	if res == null and st == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
		_mutex.lock()
		_asked.erase(path)
		_mutex.unlock()
		ask(path)
		return false
	_mutex.lock()
	_held.put(path, res)
	_asked.erase(path)
	_mutex.unlock()
	return true


## Whether every read asked is finished and held.
static func done() -> bool:
	_mutex.lock()
	var out := _asked.keys()
	_mutex.unlock()
	var all := true
	for p in out:
		all = ready(String(p)) and all
	return all


## The resource held for `path` (null: nothing there). Asked before it was read (a maker the warm-up missed, or one
## run before warm()), it is read on the loader threads and waited for, and counted in `cold`: never read here.
static func of(path: String) -> Resource:
	if ready(path):
		return _held.get_or(path)
	_mutex.lock()
	cold[path] = int(cold.get(path, 0)) + 1
	var first := int(cold[path]) == 1
	_mutex.unlock()
	if first and OS.is_debug_build():
		print_verbose("SceneCache cold: %s (not warmed ahead)" % path)
	if not ResourceLoader.exists(path):
		_none(path)
		return null
	ask(path)
	var res := Jobs.take(path)  # waits on the loader's read
	_mutex.lock()
	_held.put(path, res)
	_asked.erase(path)
	_mutex.unlock()
	return res


static func _none(path: String) -> void:
	_mutex.lock()
	_held.put(path, null)
	_asked.erase(path)
	_mutex.unlock()


## An async maker's defer: waits, frame by frame, until every read asked is held (no-op once the card is down).
static func settled() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	while not done() and tree != null:
		await tree.process_frame
