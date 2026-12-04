extends SceneTree
## Gate: a townsman past the ring (people.json lod.vat) is a GPU crowd instance and a small record, never a scene
## (Mac 2026-12-04: "crowds on the GPU, nothing built on the main thread"). N townsmen are made the way a town makes
## them (People.make, a post's mind from npc_mind.give) and stood FAR world units from the lens, with the realm's
## animation tier (anim_lod.gd, its vat_crowd.gd) running. After SETTLE frames, under them all there must be no
## Skeleton3D, AnimationPlayer, AnimationTree, Timer or BTPlayer, and the nodes a townsman costs stay at most
## NODES_EACH. Then one is walked inside the ring: he must be made whole (a Skeleton3D and his Motion) within
## WHOLE_FRAMES, and walked back out he is let go again.
##   godot --headless --path realm -s res://tools/far_crowd_probe.gd
## Prints "FAR CROWD ..." lines; PASS / FAIL last.

const People := preload("res://scripts/people.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")
const AnimLOD := preload("res://scripts/anim_lod.gd")
const NpcMind := preload("res://scripts/npc_mind.gd")
const N := 40
const FAR := 12.0  # world units from the lens: past lod.vat (7.5) and inside SEEN_TO (18)
const SETTLE := 120  # frames: the crowd takes a few in a frame on the staging pot, and makes them their records as paced
const NODES_EACH := 3  # the townsman's root, his Mover and his OnScreen notifier at most
const WHOLE_FRAMES := 60  # a still lens looks at a share of the townsmen every lod.still_every frames: RECHECK x 12 = 48 at most
const BANNED := ["Skeleton3D", "AnimationPlayer", "AnimationTree", "Timer", "BTPlayer"]


func _init() -> void:
	_run.call_deferred()
	create_timer(240.0, true, false, true).timeout.connect(func() -> void:
		print("FAR CROWD FAIL (timed out)")
		quit(1))


func _run() -> void:
	SceneCache.warm()
	People.warm()
	await SceneCache.settled()
	People.library()
	var P: GDScript = load("res://scripts/people.gd")
	if P.get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "warm_measures"):
		P.call("warm_measures")
		while not P.call("measured"):
			await process_frame
	var world := Node3D.new()
	root.add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	cam.current = true
	var lod := AnimLOD.new()
	world.add_child(lod)
	for i in 20:
		await process_frame  # the crowd's bakes in (VatCrowd.warm)
	var town := Node3D.new()
	world.add_child(town)
	var before := _count(town)
	var maker := People.new()
	var made: Array[Node3D] = []
	for i in N:
		var rng := RandomNumberGenerator.new()
		rng.seed = 100 + i
		var p: Node3D = maker.make(rng, "peasant" if i % 2 == 0 else "townsfolk")
		if p == null:
			continue
		var a := (float(i) / float(N) - 0.5) * deg_to_rad(50.0)  # all in the lens's view
		p.position = Vector3(sin(a) * FAR, 0.0, -cos(a) * FAR)
		town.add_child(p)
		NpcMind.give(p, "trade", func(_q: Vector3) -> float: return 0.0, i)
		made.append(p)
	var armed: Node3D = made[N / 2]
	preload("res://scripts/weapons.gd").arm(armed, "sword", true)
	for i in SETTLE:
		await process_frame
	var fails: Array[String] = []
	# A townsman in a kit outfit (people.gd _make: only when the one cast body there is would stand beside itself) has no
	# crowd bake: he stays whole, and is named, not counted.
	var kits := made.filter(func(p: Node3D) -> bool: return not p.has_meta("body"))
	made = made.filter(func(p: Node3D) -> bool: return p.has_meta("body"))
	print("FAR CROWD %d in kit outfits (no bake: whole at any distance)" % kits.size())
	var banned := {}
	for p in made:
		for b in BANNED:
			banned[b] = int(banned.get(b, 0)) + p.find_children("*", b, true, false).size()
	var nodes := _count(town) - before
	for k in kits:
		nodes -= _count(k)
	var crowd: Node = lod.get("_crowd")
	var drawn := made.filter(func(p: Node3D) -> bool: return crowd.has(p)).size()
	print("FAR CROWD %d of %d drawn by the GPU crowd; not: %s" % [drawn, made.size(), made.filter(func(p: Node3D) -> bool: return not crowd.has(p)).map(func(p: Node3D) -> String: return "%s (%s)" % [p.get_meta("body", "-"), p.position])])
	if drawn < made.size():
		fails.append("%d of %d townsmen past the ring are not in the GPU crowd" % [made.size() - drawn, made.size()])
	print("FAR CROWD %d townsmen at %.1f: %d nodes (%.1f each), %s" % [made.size(), FAR, nodes, float(nodes) / maxf(made.size(), 1), banned])
	for b in BANNED:
		if int(banned[b]) > 0:
			fails.append("%d %s under townsmen past the ring (none)" % [banned[b], b])
	if nodes > NODES_EACH * made.size():
		fails.append("%d nodes for %d townsmen past the ring (most %d each)" % [nodes, made.size(), NODES_EACH])
	# One comes near: made whole, paced; and back out: let go.
	var near: Node3D = made[0]
	near.position = Vector3(0, 0, -3.0)
	var whole := -1
	for f in WHOLE_FRAMES:
		await process_frame
		if near.find_children("*", "Skeleton3D", true, false).size() > 0 and near.get_node_or_null("Motion") != null:
			whole = f
			break
	print("FAR CROWD near one whole after %d frames (gait %s, motion %s, made %s)" % [whole, People.gait(near) != null, People.motion(near) != null, near.has_meta("made")])
	if whole < 0:
		fails.append("a townsman walked inside the ring was not made whole in %d frames" % WHOLE_FRAMES)
	near.position = Vector3(0, 0, -FAR)
	var gone := -1
	for f in WHOLE_FRAMES * 4:
		await process_frame
		if near.find_children("*", "Skeleton3D", true, false).is_empty():
			gone = f
			break
	print("FAR CROWD walked back out, let go after %d frames" % gone)
	if gone < 0:
		fails.append("a townsman walked back past the ring kept his skeleton")
	# What making one whole and his record again costs the frame it is paced on (anim_lod.gd _reshape); both on one frame
	# (on the next, the tier makes a whole one standing past the ring his record again by itself).
	var other := armed
	var rec: Object = (crowd.get("_rec") as Dictionary).get(other.get_instance_id())
	var on_bones := (rec.get("parts") as Array).size() - 1 if rec else -1
	print("FAR CROWD an armed one drawn as his record: %d meshes on his bones (sword, shield)" % on_bones)
	if on_bones < 2:
		fails.append("an armed townsman made his record lost what he holds from the crowd (%d on his bones)" % on_bones)
	var t0 := Time.get_ticks_usec()
	var ok := People.whole(other)
	var whole_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var sk := other.find_child("GeneralSkeleton", true, false)
	if sk == null or sk.get_node_or_null("Weapon") == null or sk.get_node_or_null("Shield") == null:
		fails.append("an armed townsman made whole again is not armed as he was")
	t0 = Time.get_ticks_usec()
	(lod.get("_crowd") as Node).call("hollowed", other)
	var ok2 := People.hollow(other)
	var hollow_ms := (Time.get_ticks_usec() - t0) / 1000.0
	print("FAR CROWD made whole in %.1f ms (%s), his record again in %.1f ms (%s)" % [whole_ms, ok, hollow_ms, ok2])
	if not ok or not ok2:
		fails.append("People.whole / hollow refused a townsman past the ring")
	for f in fails:
		print("FAR CROWD FAIL " + f)
	print("FAR CROWD %s" % ("PASS" if fails.is_empty() else "FAIL"))
	quit(0 if fails.is_empty() else 1)


func _count(n: Node) -> int:
	var c := 1
	for k in n.get_children():
		c += _count(k)
	return c
