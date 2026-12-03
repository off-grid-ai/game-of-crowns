extends SceneTree
## Guards the crash of 2026-12-03 (heap corruption, "corrupted size vs. prev_size", after "Failed to duplicate node" and
## 'Node not found: "@Node3D@22513/GeneralSkeleton" (relative to "cast_blacksmith")' in town_life.gd _keep_own). Every
## cast body (people.gd make_body) is copied the way a town's people are copied to be kept (Node.duplicate with groups,
## scripts and instantiation): the copy must come back whole, its Armature named Armature (the cast files carry their own
## node of that name, so ours came back auto-named and the paths to the skeleton broke in every copy). Headless.
##   godot --headless --path realm -s res://tools/cast_copy_probe.gd

const FLAGS := Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 120.0)
	_run.call_deferred()


func _run() -> void:
	var People := preload("res://scripts/people.gd")
	var people = People.new()
	var bad := 0
	var n := 0
	for body in People.cast_members():
		var rng := RandomNumberGenerator.new()
		rng.seed = 7
		var p: Node3D = people.make_body(rng, String(body), Color.WHITE, "adult", "average", "")
		if p == null:
			continue
		root.add_child(p)
		var arm := p.get_node_or_null("Armature")
		var copy := p.duplicate(FLAGS) as Node3D
		var whole := copy != null and copy.get_node_or_null("Armature/GeneralSkeleton") != null
		n += 1
		if arm == null or not whole:
			bad += 1
			print("CAST_COPY FAIL %s: armature %s, copy %s" % [body, "named" if arm else "auto-named", "whole" if whole else "broken"])
		if copy:
			copy.free()
		p.free()
	print("CAST_COPY %s: %d bodies, %d broken" % ["PASS" if bad == 0 and n > 0 else "FAIL", n, bad])
	quit(0 if bad == 0 and n > 0 else 1)
