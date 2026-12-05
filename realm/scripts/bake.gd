extends RefCounted
## The assets' and data's own constants, worked out once and kept (P7): what play would otherwise compute from fixed
## inputs on every boot (a body's measures, a table read off a mesh) is kept in res://baked/<name>.txt under a key of
## everything it was made from, and made again only when that key changes. Written by any dev run that made it (res://
## is writable there), so the export carries the last one; a shipped game (read-only) never writes and makes it again
## on a stale key, as it did before. The bytes go down through kept.gd's keep_bytes (written beside, then moved in), so
## a half-written file is never read; the kept version fingerprint is not part of the name: the key is the version.
##
##   var key := Bake.key([LIBRARY, "people.json", FEET_ON])
##   var rows: Variant = Bake.read("people/measures", key)
##   if rows == null: rows = make(); Bake.write("people/measures", key, rows)

const Kept := preload("res://scripts/kept.gd")
const ROOT := "res://baked/"


## The key of `inputs`: a res:// or user:// path by its .import's md5 (the import settings and source stamp: cheap,
## and what changes when the source does), else its own md5 ("-" when missing); a bare "<name>.json" by
## res://data/<name>.json's md5 (data.gd's files); anything else by str().
static func key(inputs: Array) -> String:
	var parts := PackedStringArray()
	for v: Variant in inputs:
		parts.append(_part(v))
	return ",".join(parts).md5_text()


static func _part(v: Variant) -> String:
	if v is String or v is StringName:
		var s := String(v)
		var p := ""
		if s.begins_with("res://") or s.begins_with("user://"):
			p = s
		elif s.ends_with(".json") and not s.contains("/"):
			p = "res://data/" + s
		if p != "":
			if FileAccess.file_exists(p + ".import"):
				return FileAccess.get_md5(p + ".import")
			return FileAccess.get_md5(p) if FileAccess.file_exists(p) else "-"
		return s
	return str(v)


## The file `name` (a path under res://baked/, no extension) is kept in.
static func path(name: String) -> String:
	return ROOT + name + ".txt"


## What was kept as `name` under `key`; null when nothing is, or it was made from other inputs.
static func read(name: String, key: String) -> Variant:
	var p := path(name)
	if not FileAccess.file_exists(p):
		return null
	var kept: Variant = str_to_var(FileAccess.get_file_as_string(p))
	if kept is Dictionary and String((kept as Dictionary).get("key", "")) == key:
		return (kept as Dictionary).get("value")
	return null


## `value` kept as `name` under `key`. Skipped silently in an exported game: its res:// is read-only and the next
## boot makes it again, as before the bake.
static func write(name: String, key: String, value: Variant) -> void:
	if not writable():
		return
	Kept.keep_bytes(path(name), var_to_str({"key": key, "value": value}).to_utf8_buffer(), true)


## Whether res:// takes writes (a run from the project, not an exported game).
static func writable() -> bool:
	return not OS.has_feature("template")
