extends RefCounted
## What each starting worked tile's fields did to the ground (land_use.gd: its strips ploughed, land3d.gd paint_field),
## kept by the bake beside the tile's kept fields (land_use.gd keep_fields) and laid with the land at load, as the
## towns' worn ground is (town_ground.gd lay_control): the soil's ground layers written into the land's control map on
## the worker that reads it, before it is handed to Terrain3D. Nothing is ploughed again in play for a tile laid so.
## Only the tiles the reign works as the bake did (same tile, same plan: land_use.gd wants) are laid: a tile worked
## another way since is ploughed live, and its kept soil left out.
##
## One file a tile, keyed by the land and the tile; it holds the plan it was ploughed for (its sig), so a tile worked
## differently in this reign never takes it.

const Kept := preload("res://scripts/kept.gd")
const Data := preload("res://scripts/data.gd")

static var _laid := {}  # land key -> {"tiles": {Vector2i: true}, "c_idx", "c_val", "w", "h", "in": bool}: what was laid with the land (in: written into its control map)
static var _lock := Mutex.new()
static var writer := Vector2i(-1, -1)  # the tile whose strip is being ploughed now (land_use.gd _field), else (-1, -1)
static var _ploughed := {}  # tile -> {Vector2i control pixel: true}: the ground each tile's own strips ploughed


## A control pixel ploughed now (land3d.gd paint_field, at world `p` on Terrain3D's grid of `spacing`), noted as the
## ploughing tile's own (writer). Terrain3D takes the pixel a point lies in (floor).
static func note(p: Vector3, spacing: float) -> void:
	if writer.x >= 0:
		(_ploughed.get_or_add(writer, {}) as Dictionary)[Vector2i(floori(p.x / spacing), floori(p.z / spacing))] = true


## Where the soil of tile `t` on the land `land_key` is kept.
static func path(land_key: String, t: Vector2i) -> String:
	return Kept.path("field_ground", ("%s_%d_%d" % [land_key, t.x, t.y]).md5_text(), "bin")


## The bake's: each tile's ploughed soil (`tiles`: tile -> its sig) as the land's control map holds it now (`control`,
## read once) where it differs from the land's own layers (`raw`, land3d.gd _control_kept), into its own file: the
## pixels its strips ploughed and their neighbours (however Terrain3D rounds a point to its pixel). What was kept, said.
static func keep(land_key: String, tiles: Dictionary, control: Image, raw: Image) -> String:
	var w := control.get_width()
	var h := control.get_height()
	if raw == null or raw.get_size() != control.get_size():
		return "no soil kept (the land's own layers unread)"
	var now := control.get_data().to_int32_array()
	var was := raw.get_data().to_int32_array()
	var n := 0
	for t: Vector2i in tiles:
		var c_idx := PackedInt32Array()
		var c_val := PackedInt32Array()
		var seen := {}
		for px: Vector2i in _ploughed.get(t, {}):
			for dy in [-1, 0, 1]:
				for dx in [-1, 0, 1]:
					var q := px + Vector2i(dx, dy)
					var i := q.y * w + q.x
					if q.x >= 0 and q.x < w and q.y >= 0 and q.y < h and not seen.has(i) and now[i] != was[i]:
						seen[i] = true
						c_idx.append(i)
						c_val.append(now[i])
		n += c_idx.size()
		var d := {"sig": String(tiles[t]), "w": w, "h": h, "c_idx": c_idx, "c_val": c_val}
		var bytes := var_to_bytes(d)
		Kept.keep_bytes(path(land_key, t), var_to_bytes([bytes.size(), bytes.compress(FileAccess.COMPRESSION_ZSTD)]))
	return "%d worked tiles' soil kept: %d ground pixels ploughed" % [tiles.size(), n]


static func _read(p: String) -> Dictionary:
	if not Kept.has(p):
		return {}
	var raw: Variant = bytes_to_var(FileAccess.get_file_as_bytes(p))
	if raw is Array and (raw as Array).size() == 2:
		var v: Variant = bytes_to_var((raw[1] as PackedByteArray).decompress(int(raw[0]), FileAccess.COMPRESSION_ZSTD))
		if v is Dictionary:
			return v
	return {}


## The soil of the tiles the reign works as the bake did (`wanted`: tile -> sig, land_use.gd wants), read from their
## files and held for lay_control (terrain.gd, as the land forms). The tiles laid.
static func lay(land_key: String, wanted: Dictionary, w: int, h: int) -> Dictionary:
	if not bool(Data.value("land_use", "fields.bake_soil", false)):
		return {}  # off: every tile ploughed as it is read (land_use.gd _read), as main did
	var px := {}  # control index -> value
	var tiles := {}
	for t: Vector2i in wanted:
		var d := _read(path(land_key, t))
		if d.is_empty() or String(d.get("sig", "")) != String(wanted[t]) or int(d["w"]) != w or int(d["h"]) != h:
			continue
		tiles[t] = true
		preload("res://scripts/perf_tools.gd").read("field_ground")  # the load inventory: a worked tile's soil laid with the land
		var ci: PackedInt32Array = d["c_idx"]
		var cv: PackedInt32Array = d["c_val"]
		for j in ci.size():
			px[ci[j]] = cv[j]
	_lock.lock()
	_laid[land_key] = {"tiles": tiles, "c_idx": PackedInt32Array(px.keys()), "c_val": PackedInt32Array(px.values()), "w": w, "h": h}
	_lock.unlock()
	return tiles


static func _of(land_key: String) -> Dictionary:
	_lock.lock()
	var d: Dictionary = _laid.get(land_key, {})
	_lock.unlock()
	return d


## The land's ground layers (its control map, `img`) with the laid tiles' soil in them (land3d.gd, on its worker).
static func lay_control(land_key: String, img: Image) -> Image:
	var d := _of(land_key)
	if d.is_empty() or img == null or img.get_width() != int(d["w"]) or img.get_height() != int(d["h"]):
		return img
	var idx: PackedInt32Array = d["c_idx"]
	if idx.is_empty():
		_lock.lock()
		d["in"] = true  # nothing ploughed in its tiles: none to plough again
		_lock.unlock()
		return img
	var ints := img.get_data().to_int32_array()
	var val: PackedInt32Array = d["c_val"]
	for j in idx.size():
		ints[idx[j]] = val[j]
	_lock.lock()
	d["in"] = true  # its tiles' soil is in the land now (laid)
	_lock.unlock()
	return Image.create_from_data(img.get_width(), img.get_height(), false, Image.FORMAT_RF, ints.to_byte_array())


## Whether tile `t`'s soil was laid with the land (land_use.gd: then its strips plough nothing).
static func laid(land_key: String, t: Vector2i) -> bool:
	var d := _of(land_key)
	return bool(d.get("in", false)) and (d.get("tiles", {}) as Dictionary).has(t)


## Forget what was laid (a probe standing the land again).
static func forget() -> void:
	_lock.lock()
	_laid.clear()
	_ploughed.clear()
	_lock.unlock()
