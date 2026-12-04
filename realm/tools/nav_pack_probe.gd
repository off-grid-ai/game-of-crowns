extends SceneTree
## Headless guard: a new chronicle reads the bake's navigation pack and rebakes nothing at its opening (frame report
## 2026-12-04: nav_world.bake ~17 s of Recast on every new chronicle, 54 walk chunks judged to differ from the pack,
## nav_world.why.shapes: the bake never stood the roadside's inns and hamlets nor the ruins of the baseline's marks,
## which play stands at once). The starting realm stood up as a new reign opens it (main.gd: the baseline's first
## /world with its marks, the land, the towns read back, the roads, the countryside, the roadside, the ruins), the
## pack laid (nav_world.gd start), then every chunk's inputs read and held against what the pack was baked from.
## Asserts: no land chunk's signature differs from the pack's, held ground (a regiment standing, play's own) aside.
## Prints, per differing chunk, which input moved (shapes, towns, roads, land). Exit 1 on any.
##   perl -e 'alarm shift; exec @ARGV' 900 godot --headless --path realm -s res://tools/nav_pack_probe.gd

const NavWorld := preload("res://scripts/nav_world.gd")
const Ground := preload("res://scripts/ground.gd")
const Kept := preload("res://scripts/kept.gd")
const ViewTier := preload("res://scripts/view_tier.gd")
const Bake := preload("res://tools/bake.gd")

const WAIT_S := 600.0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, WAIT_S + 120.0)
	_run.call_deferred()


func _run() -> void:
	ViewTier.loading = true
	ViewTier.LOAD_MS = 1000.0
	ViewTier.tool_tier = ViewTier.FAR
	var world: Dictionary = Bake.opening_world("aldmere")
	var map: Dictionary = Bake.opening_map("aldmere")
	var store: Node = load("res://scripts/awareness.gd").new()
	root.add_child(store)
	await process_frame
	store.dispatch(store.SYNC, {"world": world})
	var terrain: Node3D = load("res://scripts/terrain.gd").new()
	root.add_child(terrain)
	var towns: Node3D = load("res://scripts/towns.gd").new()
	towns.terrain = terrain
	Ground.towns = towns
	Ground.terrain = terrain
	await terrain.build(map)
	root.add_child(towns)
	towns.sync(store.houses_by_id())
	var t0 := Time.get_ticks_msec()
	while towns.building():
		await process_frame
	print("PROBE towns: %d stand in %.0f s" % [towns.towns.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	var roads: Node3D = load("res://scripts/roads.gd").new()
	roads.terrain = terrain
	root.add_child(roads)
	NavWorld.start(terrain, roads)  # the pack laid on a worker, as a launch lays it
	# The maps' own frame work a launch's NavWorld node does, but no watch: nothing is judged or rebaked here.
	process_frame.connect(func() -> void:
		NavWorld._land_done()
		if not NavWorld._await.is_empty():
			NavWorld._confirm())
	roads.sync()
	await process_frame
	roads.kings_road()
	var stood: Array = await Bake.stand_opening(self, world, terrain, towns, roads, store)
	# The pack landed on every map, and what stands read through (ground.gd brings every root up to date).
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < WAIT_S * 1000.0:
		var pending := 0
		for k in NavWorld._pending:
			pending += (NavWorld._pending[k] as Dictionary).size()
		if pending == 0 and NavWorld._landing.is_empty() and Ground._dirty.is_empty() and Ground._src_dirty.is_empty():
			break
		await process_frame
	var packed := 0
	for c in NavWorld._all:
		if bool(NavWorld._chunks[&"walk"][c].get("packed", false)):
			packed += 1
	print("PROBE pack: %d of %d walk chunks laid from it (%s)" % [packed, NavWorld._all.size(), NavWorld.pack_path()])
	var stale := 0
	var by := {}
	for c: Vector2i in NavWorld._all:
		var inputs := NavWorld._inputs(c, true)
		var ch: Dictionary = NavWorld._chunks[&"walk"][c]
		# Held ground (a regiment standing) is play's own; the pack is judged on what it was baked from.
		if String(inputs["sig"]).get_slice(":", 0) == String(ch["sig"]).get_slice(":", 0):
			continue
		stale += 1
		var from: Dictionary = ch.get("from", {})
		var moved: Array = []
		for k in inputs["parts"]:
			if k != "claims" and inputs["parts"][k] != from.get(k):
				moved.append(k)
				by[k] = int(by.get(k, 0)) + 1
		if stale <= 40:
			print("PROBE stale %s: %s" % [c, ", ".join(moved)])
	print("PROBE nav: %d of %d chunks differ from the pack %s" % [stale, NavWorld._all.size(), by])
	print("PROBE nav inputs dumped: %d chunks (NAV_DUMP)" % preload("res://tools/nav_inputs_dump.gd").dump())
	print("PROBE outlines: %d pieces worked out at load, %d kept in the bake" % [Ground.outlines_built(), Ground._outl.size()])
	var WorldStore := preload("res://scripts/world_store.gd")
	for piece in WorldStore.builds:  # built where it should have been restored (outlines among them)
		print("PROBE built, not restored (%s): %d, e.g. %s" % [piece, WorldStore.builds[piece][0], WorldStore.builds[piece][1]])
	for n in stood:
		if is_instance_valid(n):
			n.set_process(false)
	quit(1 if stale > 0 or packed == 0 or Ground.outlines_built() > 0 else 0)
