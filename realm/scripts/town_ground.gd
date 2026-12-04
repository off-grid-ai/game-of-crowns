extends RefCounted
## What the starting realm's towns did to the ground (towns.gd world(): plots levelled, earth worn to mud), baked once
## with the towns (tools/bake.gd: towns.gd keep_ground) and laid with the land at load (Mac 2026-12-04: "bake all of it,
## nothing built at load"): the heights the levelling left (terrain.gd lays them before the land is drawn) and the
## ground layers the mud left (land3d.gd lays them on the land's own layers before they are handed to Terrain3D). The
## felled woods and the towns' tree crowns are already in the kept woods (terrain.gd keep_chunks).
##
## One file a land (its land key, as the realm chunks are): every game on this land loads the starting towns' marks.
## Beside the ground it keeps each town's marks by its tile ("towns": "x_y" -> its marks as baked), so a town read back
## replays only marks the bake did not lay (towns.gd imprint: a town grown in a reign, or one the bake never raised).

const Kept := preload("res://scripts/kept.gd")

static var _got := {}  # land key -> what was read for it ({}: nothing baked)
static var _lock := Mutex.new()


## Where the towns' ground is kept for this land.
static func path(land_key: String) -> String:
	return Kept.path("land", "town_ground_" + land_key.md5_text().substr(0, 16), "bin")


## What the bake kept for this land: {w, h, h_idx, h_val, h_k, c_idx, c_val, towns}, or {} (read once; any thread).
static func of(land_key: String) -> Dictionary:
	_lock.lock()
	if not _got.has(land_key):
		var d := {}
		var p := path(land_key)
		if Kept.has(p):
			var raw: Variant = bytes_to_var(FileAccess.get_file_as_bytes(p))
			if raw is Array and (raw as Array).size() == 2:
				var v: Variant = bytes_to_var((raw[1] as PackedByteArray).decompress(int(raw[0]), FileAccess.COMPRESSION_ZSTD))
				if v is Dictionary:
					d = v
		_got[land_key] = d
	var out: Dictionary = _got[land_key]
	_lock.unlock()
	return out


## The land's ground layers (its control map, `img`) with the towns' mud laid in, as the bake left them.
static func lay_control(land_key: String, img: Image) -> Image:
	var d := of(land_key)
	if d.is_empty() or img == null or img.get_width() != int(d["w"]) or img.get_height() != int(d["h"]):
		return img
	var ints := img.get_data().to_int32_array()
	var idx: PackedInt32Array = d["c_idx"]
	var val: PackedInt32Array = d["c_val"]
	for j in idx.size():
		ints[idx[j]] = val[j]
	return Image.create_from_data(img.get_width(), img.get_height(), false, Image.FORMAT_RF, ints.to_byte_array())


## How many of a town's marks (`marks`, its root's meta "imprint") the bake laid already at tile `at`: the run they share
## from the first. A town grown in a reign carries the baked marks first and its own after (towns.gd _edit).
static func laid(land_key: String, at: Vector2i, marks: Array) -> int:
	var baked: Array = (of(land_key).get("towns", {}) as Dictionary).get("%d_%d" % [at.x, at.y], [])
	var n := mini(baked.size(), marks.size())
	for i in n:
		if baked[i] != marks[i]:
			return i
	return n


## The setts' discs of the towns baked at tile `at` (their "roads" marks' args), which the realm's roads trim at.
static func discs(land_key: String, at: Vector2i) -> Array:
	var out := []
	for e in (of(land_key).get("towns", {}) as Dictionary).get("%d_%d" % [at.x, at.y], []):
		if String(e[0]) == "roads":
			out.append(e[1])
	return out


## The bake's: the ground as the standing towns left it, kept against the land's own (`raw_control`: its layers before
## any town; `heights`, `graded`: terrain.gd's levelled heights and how strongly each pixel was levelled; `control`:
## Terrain3D's layers now), with each town's marks by tile (`towns`). Only what differs is kept. Returns a summary.
static func keep(land_key: String, heights: Image, graded: PackedFloat32Array, raw_control: Image, control: Image, towns: Dictionary) -> String:
	var w := heights.get_width()
	var h := heights.get_height()
	var hs := heights.get_data().to_float32_array()
	var h_idx := PackedInt32Array()
	var h_val := PackedFloat32Array()
	var h_k := PackedFloat32Array()
	for i in graded.size():
		if graded[i] > 0.0:
			h_idx.append(i)
			h_val.append(hs[i])
			h_k.append(graded[i])
	var c_idx := PackedInt32Array()
	var c_val := PackedInt32Array()
	if raw_control and control and raw_control.get_size() == control.get_size() and raw_control.get_size() == Vector2i(w, h):
		var was := raw_control.get_data().to_int32_array()
		var now := control.get_data().to_int32_array()
		for i in now.size():
			if now[i] != was[i]:
				c_idx.append(i)
				c_val.append(now[i])
	var d := {"w": w, "h": h, "h_idx": h_idx, "h_val": h_val, "h_k": h_k, "c_idx": c_idx, "c_val": c_val, "towns": towns}
	var bytes := var_to_bytes(d)
	Kept.keep_bytes(path(land_key), var_to_bytes([bytes.size(), bytes.compress(FileAccess.COMPRESSION_ZSTD)]))
	_lock.lock()
	_got[land_key] = d
	_lock.unlock()
	return "%d towns' marks, %d heights levelled, %d ground pixels worn" % [towns.size(), h_idx.size(), c_idx.size()]


## Forget what was read (a probe that keeps a fresh copy, or takes its own away).
static func forget() -> void:
	_lock.lock()
	_got.clear()
	_lock.unlock()
