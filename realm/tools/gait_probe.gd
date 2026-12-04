extends SceneTree
## Gate: how a person moves is decided as data (gait.gd), with no node, so a townsman past the ring needs no
## AnimationTree (Mac 2026-12-04: "crowds on the GPU, nothing built on the main thread"); a whole one's AnimationTree
## (motion.gd) only draws what his gait decided.
##  1. A gait on a bare Node3D: a one-off plays and goes back to rest when its time on the realm's clock runs out; a
##     talk asked while walking waits and comes back SETTLE after he stops; a load is carried over the walk; a death
##     holds and nothing leads out of it.
##  2. A whole townsman (People.make): his Motion's machine is given each move his gait decides.
##   godot --headless --path realm -s res://tools/gait_probe.gd
## Prints "GAIT ..." lines; PASS / FAIL last.

const People := preload("res://scripts/people.gd")
const Gait := preload("res://scripts/gait.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")
const Clock := preload("res://scripts/world_clock.gd")

var _fails: Array[String] = []


func _init() -> void:
	_run.call_deferred()
	create_timer(120.0, true, false, true).timeout.connect(func() -> void:
		print("GAIT FAIL (timed out)")
		quit(1))


func _check(ok: bool, what: String) -> void:
	print("GAIT %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_fails.append(what)


func _run() -> void:
	SceneCache.warm()
	People.warm()
	await SceneCache.settled()
	var lib := People.library()
	var holder := Node3D.new()
	root.add_child(holder)
	var man := Node3D.new()
	holder.add_child(man)
	var g := Gait.new()
	g.setup(man, lib, "Idle")
	g.strides = {"Walk": 1.0, "Running": 2.6}
	g.rig_k = 1.0
	_check(man.get_child_count() == 0 and g.st == "rest" and g.current() == "Idle", "a bare gait stands in rest, Idle, with no node made")
	var len_hit := g.play("Hit")
	_check(g.st.begins_with("once") and g.current() == "Hit", "a one-off plays (%s)" % g.st)
	Clock._t += len_hit + 0.05
	_check(g._now() == "rest", "and is back in rest once its %.2f s have run on the realm's clock" % len_hit)
	# Walking: 0.17 a second for a second of frames.
	g.play("Talking")
	_check(g.st.begins_with("loop") and g.current() == "Talking", "a talk loops while he stands")
	for i in 30:
		man.position.x += 0.17 / 30.0
		Clock._t += 1.0 / 30.0
		g.track(1.0 / 30.0)
	_check(g.st == "rest" and g.current() == "Walk" and g._wish == "Talking", "walking, the talk gives way to the legs (%s, %s)" % [g.st, g.current()])
	for i in 30:
		Clock._t += 1.0 / 30.0
		g.track(1.0 / 30.0)
	_check(g.current() == "Talking", "stood SETTLE, the talk comes back (%s)" % g.current())
	for i in 10:
		man.position.x += 0.17 / 30.0
		Clock._t += 1.0 / 30.0
		g.track(1.0 / 30.0)
	g.play("Carrying")
	_check(g.carry_on and g.held_clip() == "Carrying" and g.st == "rest", "a load asked on the move rides over the walk (%s)" % g.held_clip())
	g.die("Death01")
	g.play("Talking")
	Clock._t += 10.0
	_check(g.dead() and g.current() == "Death01", "a death holds; nothing leads out of it")
	# A whole townsman: the picture follows his gait.
	var maker := People.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var p: Node3D = maker.make(rng, "peasant")
	holder.add_child(p)
	var mo := People.motion(p)
	var pg := People.gait(p)
	_check(mo != null and pg != null and mo.get("gait") == pg, "a whole townsman's Motion draws his gait")
	for ask in [["Talking", false], ["Hit", true], ["Idle", false]]:
		if ask[1]:
			People.once(p, String(ask[0]))
		else:
			People.play(p, String(ask[0]))
		# The machine's slot for the gait's state holds the gait's move (headless, the machine's own travel is not stepped
		# on a tree out of the render loop: the same before the gait).
		var nodes: Dictionary = mo.get("_nodes")
		var drawn := String((nodes[pg.st] as AnimationNodeAnimation).animation) if nodes.has(pg.st) else "-"
		_check(drawn == pg.clip or pg.st == "rest", "asked %s: the machine's %s plays %s, the gait %s" % [ask[0], pg.st, drawn, pg.clip])
	for f in _fails:
		print("GAIT FAIL " + f)
	print("GAIT %s" % ("PASS" if _fails.is_empty() else "FAIL"))
	quit(0 if _fails.is_empty() else 1)
