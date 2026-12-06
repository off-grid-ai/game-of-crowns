extends "res://tools/load_builds_probe.gd"
## Probe (item 8, docs/perf/build-ground.md): the starting fields are the bake's, none raised in play. The real game
## loads a new chronicle as tools/load_builds_probe.gd does (its gate runs too); once the opening view stands and the
## land the towns work has settled, every worked tile must have been read back whole (land_use.gd _read: the load
## inventory's "land_use.fields" read, never built), its ploughed soil laid with the land (field_ground.gd: the
## inventory's "field_ground", every tile with soil laid), and nothing laid in play: no strip painted, ploughed or sown
## (the tally's land.field, land.plough, land.sow at 0 calls).
## Run through tools/fields_kept_probe.sh (a private bridge, started and stopped). Prints "FIELDS KEPT ..." lines and
## "FIELDS KEPT PASS" or "FIELDS KEPT FAIL n" before the load gate's own verdict; quits 0/1.

const FieldGround := preload("res://scripts/field_ground.gd")
const Kept := preload("res://scripts/kept.gd")

const SETTLE := 180.0  # seconds for the land the towns work to settle after the opening view stands


func _end(fails: Array) -> void:
	var own: Array = []
	var lu: Node = _main.get("land_use") if _main else null
	if lu == null:
		own.append("no land use (the load never stood)")
	else:
		var t0 := Time.get_ticks_msec()
		while ((lu._queue as Array).size() > 0 or lu._laying) and Time.get_ticks_msec() - t0 < SETTLE * 1000.0:
			await process_frame
		var tiles: Dictionary = lu._tiles
		var standing := 0  # tiles waiting whose town stands (they should have been laid or read)
		for t in lu._queue:
			if lu._town_node(int((lu._want.get(t, {}) as Dictionary).get("town", -1))) != null:
				standing += 1
		print("FIELDS KEPT worked map: %d tiles wanted, %d waiting (%d of them by a standing town), %d towns standing" % [(lu._want as Dictionary).size(), (lu._queue as Array).size(), standing, (_main.towns.get("towns") as Dictionary).size() if _main.towns and _main.towns.get("towns") is Dictionary else -1])
		var key := String(_main.terrain.land_key())
		var inv: Dictionary = PerfTools.inventory.get("land_use.fields", {})
		var soil_inv: Dictionary = PerfTools.inventory.get("field_ground", {})
		var with_soil := 0
		var soil_laid := 0
		for t: Vector2i in tiles:
			if not (tiles[t]["soil"] as Array).is_empty():
				with_soil += 1
				if FieldGround.laid(key, t):
					soil_laid += 1
		print("FIELDS KEPT %d worked tiles standing, %d read back, %d built in play" % [tiles.size(), int(inv.get("n", 0)) - int(PerfTools.builds.get("land_use.fields", 0)), int(PerfTools.builds.get("land_use.fields", 0))])
		print("FIELDS KEPT soil: %d tiles' soil laid with the land (inventory %d), %d of %d tiles with soil" % [soil_laid, int(soil_inv.get("n", 0)), soil_laid, with_soil])
		var miss := {}
		for t: Vector2i in tiles:
			var rec: Dictionary = tiles[t]
			var town: Node3D = lu._town_node(int(rec["town"]))
			if town == null or Kept.has(lu._kept_path(t, {"sig": rec["sig"]}, town)):
				continue
			var soil := FieldGround._read(FieldGround.path(key, t))
			var why := "no soil file" if soil.is_empty() else ("its plan was %s at the bake, %s now" % [soil["sig"], rec["sig"]] if String(soil["sig"]) != String(rec["sig"]) else "same plan: its town's edge or ways differ from the bake's")
			miss[why] = int(miss.get(why, 0)) + 1
		for why in miss:
			print("FIELDS KEPT not kept as stood: %d tiles, %s" % [miss[why], why])
		if tiles.is_empty():
			own.append("no worked tile stood in %.0f s" % SETTLE)
		if int(PerfTools.builds.get("land_use.fields", 0)) > 0:
			own.append("%d worked tiles laid in play" % int(PerfTools.builds["land_use.fields"]))
		var read_n := int(inv.get("n", 0)) - int(PerfTools.builds.get("land_use.fields", 0))
		if read_n < tiles.size():
			own.append("not every worked tile read back (%d of %d)" % [read_n, tiles.size()])
		if soil_laid < with_soil or int(soil_inv.get("n", 0)) == 0:
			own.append("soil not laid with the land for %d of %d tiles" % [with_soil - soil_laid, with_soil])
		for step in ["land.field", "land.plough", "land.sow", "land.batch"]:
			var n := int((PerfTools.tally.get(step, [0, 0]) as Array)[1])
			print("FIELDS KEPT %s: %d calls in play" % [step, n])
			if n > 0:
				own.append("%s ran %d times in play" % [step, n])
	for f in own:
		print("FIELDS KEPT FAIL %s" % f)
	print("FIELDS KEPT %s" % ("PASS" if own.is_empty() else "FAIL %d" % own.size()))
	super._end(fails + own)
