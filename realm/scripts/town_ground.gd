extends RefCounted
## What each baked town did to the ground (towns.gd world(): plots levelled, earth worn to mud), kept beside its town
## file by the bake (tools/bake.gd: towns.gd keep_ground, wherever the bake stands towns) and laid with the land at load
## (Mac 2026-12-04: "bake all of it, nothing built at load"): the heights its levelling left (terrain.gd lays them
## before the land is drawn) and the ground layers its mud left (land3d.gd lays them on the land's own layers before
## they are handed to Terrain3D). Only the towns standing in the reign are laid (the world's towns when the land
## forms): a start lays its own towns, never another start's, and a razed town's ground goes with it. The felled woods
## and the towns' tree crowns are the kept woods' (terrain.gd keep_chunks).
##
## One file a town, keyed as its town file is (town_store.gd: its tile on this land), holding its marks as baked, so a
## town read back replays only marks the bake did not lay (towns.gd imprint: a town grown in a reign, or one whose
## ground was not laid).

const Kept := preload("res://scripts/kept.gd")
const TownStore := preload("res://scripts/town_store.gd")

static var _laid := {}  # land key -> {"towns": {"x_y": marks}, "c_idx", "c_val", "w", "h"}: what was laid with the land
static var _lock := Mutex.new()
static var writer := Vector2i(-1, -1)  # the tile of the town whose mark is being laid now (towns.gd _mark), else (-1, -1)
static var _wrote := {}  # tile -> {height pixel: true}: the heights each town's own marks levelled (note), laid or live
static var _worn := {}  # tile -> {Vector2i ground pixel: true}: the ground each town's own mud wore (note_worn), laid or live


## A height pixel levelled now (terrain.gd flatten), noted as the marking town's own (writer): the bake keeps each
## town's ground as only what its own marks made, never a neighbour's levelling in its reach.
static func note(i: int) -> void:
	if writer.x >= 0:
		(_wrote.get_or_add(writer, {}) as Dictionary)[i] = true


## A ground pixel worn to mud now (land3d.gd paint_mud, at world `p` on Terrain3D's grid of `spacing`), noted as the
## marking town's own (writer). Terrain3D takes the pixel a point lies in (floor).
static func note_worn(p: Vector3, spacing: float) -> void:
	if writer.x >= 0:
		(_worn.get_or_add(writer, {}) as Dictionary)[Vector2i(floori(p.x / spacing), floori(p.z / spacing))] = true


## Where the ground of the town on tile `at` of this land (`tiles`, the map's) is kept.
static func path(at: Vector2i, tiles: Array) -> String:
	return Kept.path("town_ground", TownStore._name(at, tiles, ""), "bin")


static func _read(p: String) -> Dictionary:
	if not Kept.has(p):
		return {}
	var raw: Variant = bytes_to_var(FileAccess.get_file_as_bytes(p))
	if raw is Array and (raw as Array).size() == 2:
		var v: Variant = bytes_to_var((raw[1] as PackedByteArray).decompress(int(raw[0]), FileAccess.COMPRESSION_ZSTD))
		if v is Dictionary:
			return v
	return {}


## The ground of the towns standing on tiles `ats`, read from their files and laid together for this land (terrain.gd,
## as the land forms): the levelled heights returned ({h_idx, h_val, h_k}: the strongest levelling where two meet), the
## worn layers held for lay_control, each laid town's marks held for laid.
static func lay(land_key: String, tiles: Array, ats: Array, w: int, h: int) -> Dictionary:
	var heights := {}  # pixel -> [height, levelling]
	var worn := {}  # pixel -> control bits
	var by_tile := {}
	for at: Vector2i in ats:
		var d := _read(path(at, tiles))
		if d.is_empty() or int(d["w"]) != w or int(d["h"]) != h:
			preload("res://scripts/world_store.gd").missing("town_ground", "%s %s" % [at, "not kept" if d.is_empty() else "kept for other land"])  # levelled in play (world_store.gd)
			continue
		by_tile["%d_%d" % [at.x, at.y]] = d["marks"]
		preload("res://scripts/perf_tools.gd").read("town_ground")  # the load inventory: a baked town's ground laid with the land
		var hi: PackedInt32Array = d["h_idx"]
		var hv: PackedFloat32Array = d["h_val"]
		var hk: PackedFloat32Array = d["h_k"]
		var own: Dictionary = _wrote.get_or_add(at, {})
		for j in hi.size():
			own[hi[j]] = true
			if not heights.has(hi[j]) or float(heights[hi[j]][1]) < hk[j]:
				heights[hi[j]] = [hv[j], hk[j]]
		var ci: PackedInt32Array = d["c_idx"]
		var cv: PackedInt32Array = d["c_val"]
		var mine: Dictionary = _worn.get_or_add(at, {})
		for j in ci.size():
			mine[Vector2i(ci[j] % w, ci[j] / w)] = true
			worn[ci[j]] = cv[j]
	var h_val := PackedFloat32Array()
	var h_k := PackedFloat32Array()
	for i in heights:
		h_val.append(float(heights[i][0]))
		h_k.append(float(heights[i][1]))
	var out := {"h_idx": PackedInt32Array(heights.keys()), "h_val": h_val, "h_k": h_k}
	_lock.lock()
	_laid[land_key] = {"towns": by_tile, "c_idx": PackedInt32Array(worn.keys()), "c_val": PackedInt32Array(worn.values()), "w": w, "h": h}
	_lock.unlock()
	return out


static func _of(land_key: String) -> Dictionary:
	_lock.lock()
	var d: Dictionary = _laid.get(land_key, {})
	_lock.unlock()
	return d


## The land's ground layers (its control map, `img`) with the laid towns' mud in them (land3d.gd, on its worker).
static func lay_control(land_key: String, img: Image) -> Image:
	var d := _of(land_key)
	if d.is_empty() or img == null or img.get_width() != int(d["w"]) or img.get_height() != int(d["h"]):
		return img
	var idx: PackedInt32Array = d["c_idx"]
	if idx.is_empty():
		return img
	var ints := img.get_data().to_int32_array()
	var val: PackedInt32Array = d["c_val"]
	for j in idx.size():
		ints[idx[j]] = val[j]
	return Image.create_from_data(img.get_width(), img.get_height(), false, Image.FORMAT_RF, ints.to_byte_array())


## How many of a town's marks (`marks`, its root's meta "imprint") were laid with the land at tile `at`: the run they
## share from the first (none if its ground was not laid). A town grown in a reign carries its baked marks first.
static func laid(land_key: String, at: Vector2i, marks: Array) -> int:
	var baked: Array = (_of(land_key).get("towns", {}) as Dictionary).get("%d_%d" % [at.x, at.y], [])
	var n := mini(baked.size(), marks.size())
	for i in n:
		if baked[i] != marks[i]:
			return i
	return n


## The setts' discs of the town laid at tile `at` (its "roads" marks' args), which the realm's roads trim at.
static func discs(land_key: String, at: Vector2i) -> Array:
	var out := []
	for e in (_of(land_key).get("towns", {}) as Dictionary).get("%d_%d" % [at.x, at.y], []):
		if String(e[0]) == "roads":
			out.append(e[1])
	return out


## The bake's: each standing town's ground (`towns`: tile -> its marks) kept in its own file, as it differs from the
## land's own: the heights its own marks levelled (`heights`, with `graded`, how strongly each pixel was levelled; note)
## and the ground its own mud wore (`control` against `raw_control`; note_worn).
static func keep(tiles: Array, towns: Dictionary, heights: Image, graded: PackedFloat32Array, raw_control: Image, control: Image) -> String:
	var w := heights.get_width()
	var h := heights.get_height()
	var hs := heights.get_data().to_float32_array()
	var ok_c := raw_control != null and control != null and raw_control.get_size() == Vector2i(w, h) and control.get_size() == Vector2i(w, h)
	var was := raw_control.get_data().to_int32_array() if ok_c else PackedInt32Array()
	var now := control.get_data().to_int32_array() if ok_c else PackedInt32Array()
	var nh := 0
	var nc := 0
	for at: Vector2i in towns:
		var marks: Array = towns[at]
		var h_idx := PackedInt32Array()  # packed arrays are values: filled here, put in the file whole
		var h_val := PackedFloat32Array()
		var h_k := PackedFloat32Array()
		var c_idx := PackedInt32Array()
		var c_val := PackedInt32Array()
		for i: int in _wrote.get(at, {}):
			if i < graded.size() and graded[i] > 0.0:
				h_idx.append(i)
				h_val.append(hs[i])
				h_k.append(graded[i])
		for px: Vector2i in _worn.get(at, {}):
			var i := px.y * w + px.x
			if ok_c and px.x >= 0 and px.x < w and px.y >= 0 and px.y < h and now[i] != was[i]:
				c_idx.append(i)
				c_val.append(now[i])
		nh += h_idx.size()
		nc += c_idx.size()
		var d := {"w": w, "h": h, "marks": marks, "h_idx": h_idx, "h_val": h_val, "h_k": h_k, "c_idx": c_idx, "c_val": c_val}
		var bytes := var_to_bytes(d)
		Kept.keep_bytes(path(at, tiles), var_to_bytes([bytes.size(), bytes.compress(FileAccess.COMPRESSION_ZSTD)]))
	return "%d towns' ground kept: %d heights levelled, %d ground pixels worn" % [towns.size(), nh, nc]


## Forget what was laid (a probe standing the land again).
static func forget() -> void:
	_lock.lock()
	_laid.clear()
	_wrote.clear()
	_worn.clear()
	_lock.unlock()
