extends RefCounted
## What each walk chunk's carved shapes are made of, by owner (tools/nav_pack_probe.gd and tools/load_builds_probe.gd,
## with NAV_DUMP=<file>): per chunk, each owner of what stands over it (a town's or a place's root by its name and
## tile, the woods, a claim) and a signature of its outlines, written as JSON. Two dumps diffed (the bake's opening
## against a new chronicle's) name which owner's pieces differ where a packed chunk is baked again at load.

const NavWorld := preload("res://scripts/nav_world.gd")
const Ground := preload("res://scripts/ground.gd")


## Written to $NAV_DUMP when set: how many chunks.
static func dump() -> int:
	var path := OS.get_environment("NAV_DUMP")
	if path == "":
		return 0
	var out := {}
	for c: Vector2i in NavWorld._all:
		var area := NavWorld._area(c)
		var per := {}
		var seen := {}
		var cell := Ground.SHAPES_CELL
		for x in range(floori(area.position.x / cell), floori(area.end.x / cell) + 1):
			for z in range(floori(area.position.y / cell), floori(area.end.y / cell) + 1):
				for body: RID in (Ground._cell_bodies.get(Vector2i(x, z), {}) as Dictionary):
					if seen.has(body) or not Ground._owner.has(body):
						continue
					seen[body] = true
					var who := _who(Ground._owner[body])
					for sh: Array in Ground._body_shapes.get(body, []):
						if (sh[2] as Rect2).intersects(area, true):
							var o := NavWorld._outline(Ground.shape_info(sh[1]), sh[0], sh[2])
							if o.size() >= 3:
								if not per.has(who):
									per[who] = []
								(per[who] as Array).append(o)
		var sigs := {}
		for who in per:
			sigs[who] = "%d:%d" % [(per[who] as Array).size(), NavWorld._snap_sig(per[who])]
		if not sigs.is_empty():
			out[str(c)] = sigs
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(out, " ", true))
	return out.size()


## An owner named the same in any run: its kind and, for a root, its node's name and where it stands.
static func _who(owner: Array) -> String:
	var what := String(owner[0])
	var key: Variant = owner[1]
	if key is int and is_instance_id_valid(key):
		var n: Object = instance_from_id(key)
		if n is Node3D:
			var p: Vector3 = (n as Node3D).global_position
			var name := String((n as Node3D).name)
			if name.contains("@"):
				name = (n as Node3D).get_class()
			return "%s|%s|%s@%.0f,%.0f" % [what, (n.get_script() as Script).resource_path.get_file() if n.get_script() else "", name, p.x, p.z]
	return "%s|%s" % [what, str(key).left(40) if not (key is int) else "id"]
