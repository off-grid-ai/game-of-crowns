extends SceneTree
## Headless check that the land's scars are painted again only when a mark was added or dropped or the season turned,
## never by hashing the whole list each sync (Mac 2026-12-04: work only on what changed). The real
## political_overlay.gd set_marks; a stand-in terrain that counts its scar paints. Asserts:
##   - the first reading paints once;
##   - the same marks, read N times (a new list each time, as each /world brings), paint nothing;
##   - a mark added: one paint; the oldest dropped: one paint; the season turned: one paint.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/scars_gen_probe.gd

const Overlay := preload("res://scripts/political_overlay.gd")
const N := 100

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _node(src: String) -> Node3D:
	var s := GDScript.new()
	s.source_code = "extends Node3D\n" + src
	s.reload()
	var n := Node3D.new()
	n.set_script(s)
	return n


func _marks(from: int, to: int) -> Array:
	var out: Array = []
	for i in range(from, to):
		out.append({"kind": ["battle", "sack", "razed"][i % 3], "x": 3 + i % 20, "y": 4 + i / 20, "turn": i, "seasons": 6})
	return out


func _run() -> void:
	var land3d := _node("var land := Node.new()\nvar painted := 0\nfunc set_scars(_tex, _turn):\n\tpainted += 1\n")
	var terrain := _node("var land3d\nvar width := 40\nvar height := 40\n")
	terrain.land3d = land3d
	var o = Overlay.new(terrain)
	o.set_marks(_marks(0, 30), 40)
	_check(land3d.painted == 1, "the first reading paints once (%d)" % land3d.painted)
	for i in N:
		o.set_marks(_marks(0, 30), 40)
	_check(land3d.painted == 1, "the same marks read %d times paint nothing (%d)" % [N, land3d.painted - 1])
	o.set_marks(_marks(0, 31), 40)
	_check(land3d.painted == 2 and o.marks_gen == 2, "a mark added: one paint (%d)" % (land3d.painted - 1))
	o.set_marks(_marks(1, 31), 40)
	_check(land3d.painted == 3, "the oldest dropped: one paint (%d)" % (land3d.painted - 2))
	o.set_marks(_marks(1, 31), 41)
	_check(land3d.painted == 4 and o.marks_gen == 3, "the season turned: one paint, the counter still (%d)" % o.marks_gen)
	land3d.land.free()
	for n in [land3d, terrain]:
		n.free()
	print("SCARS GEN %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
