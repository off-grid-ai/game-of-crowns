extends RefCounted
## The view's tunables, read from realm/data/<name>.json (docs/TUNING.md): the one
## loader, so no script opens and parses its own file. The shape is Paradox's
## common/defines and RimWorld's Defs: the designer changes a number in a data
## file between sessions; the code reads it and never retypes it.
## A missing file or key keeps the caller's fallback (today's value), so a
## half-filled file never breaks the game.

static var _files := {}  # name -> its parsed Dictionary, read once
static var _found := {}  # "file:path" -> the value there (null: none), found once (value)
## Both caches are asked from every thread: the main thread and Godot's workers (nav_world.gd's bakes, people.gd
## _measure on a Jobs group, a script's static vars first read off the main thread). A Dictionary is not safe to
## write on one thread while another reads or writes it: an insert that grows it frees the table a worker is
## walking (2026-12-05: unlocked, a headless test of 12 workers and the main thread asking new keys at once,
## tools/data_threads_probe.gd, segfaulted in its first round; the play tree died loading with "double free or
## corruption" and the probe tree hung loading Mac's save, main thread asleep, three workers at 100%). Every touch of
## either is under _lock.
static var _lock := Mutex.new()
const _UNSEEN := &"__data_unseen__"


## The whole file, parsed once ({} when it's missing or malformed).
static func read(name: String) -> Dictionary:
	_lock.lock()
	var d: Variant = _files.get(name)
	if d == null:
		var f := FileAccess.open("res://data/%s.json" % name, FileAccess.READ)
		var parsed: Variant = JSON.parse_string(f.get_as_text()) if f else null
		d = parsed if parsed is Dictionary else {}
		_files[name] = d
	_lock.unlock()
	return d


## A value by its dotted path in a file ("hit.victors"), or the fallback.
static func value(name: String, path: String, fallback: Variant) -> Variant:
	# Found once a file and path (audit 2026-12-05, battle #11: asked inside per-man loops every frame, each ask split
	# its path and walked the file again). The files are read once and never changed, so a found value stands; what
	# is not there is kept as not there, and each ask gets its own fallback.
	var key := name + ":" + path
	_lock.lock()
	var v: Variant = _found.get(key, _UNSEEN)
	_lock.unlock()
	if is_same(v, _UNSEEN):
		v = read(name)  # the parsed file is never changed after it is read: walked outside the lock
		for k in path.split("."):
			v = (v as Dictionary).get(k) if v is Dictionary else null
		_lock.lock()
		_found[key] = v
		_lock.unlock()
	return fallback if v == null else v


## A colour as data writes it: [r, g, b] or [r, g, b, a] (0-1), or a string Godot reads ("#c8a050", "gold"); else the fallback.
## The one place a data colour becomes a Color (integration audit #18).
static func colour(v: Variant, fallback: Color) -> Color:
	if v is Array and (v as Array).size() >= 3:
		return Color(float(v[0]), float(v[1]), float(v[2]), float(v[3]) if (v as Array).size() > 3 else 1.0)
	if v is String and v != "":
		return Color.from_string(v, fallback)
	return fallback


## A number by its dotted path, or the fallback.
static func num(name: String, path: String, fallback: float) -> float:
	var v: Variant = value(name, path, fallback)
	return float(v) if (v is float or v is int) else fallback
