extends SceneTree
## Headless check of danger.gd, the one service every body asks before it runs (docs/review/duplication/REPORT.md M1):
## raise, threats_near, should_flee (distance, nerve, strongest, kind's reach from data), a source renewing its one
## entry, a threat too wide for the grid, expiry on the realm's clock, the watcher's look and its pause, and the paces
## from gait.json.  godot --headless --path realm -s tools/danger_test.gd  (judge by the PASS/FAIL lines)
const Danger := preload("res://scripts/danger.gd")
const WorldClock := preload("res://scripts/world_clock.gd")
const Data := preload("res://scripts/data.gd")
var fails := 0


func check(what: String, ok: bool, got: Variant = "") -> void:
	print("%s %s%s" % ["PASS" if ok else "FAIL", what, "" if str(got) == "" else "  (%s)" % str(got)])
	if not ok:
		fails += 1


func _initialize() -> void:
	WorldClock._t = 100.0
	Danger.clear()
	check("quiet before anything is raised", Danger.quiet())
	check("should_flee is {} with no threat", Danger.should_flee(Vector3.ZERO).is_empty())

	# raise / threats_near
	var at := Vector3(10, 0, 10)
	Danger.raise("fire", at, 1.8, 1.0, "test:fire")
	check("not quiet once raised", not Danger.quiet())
	var near := Danger.threats_near(at + Vector3(0.5, 0, 0))
	check("threats_near sees it within its reach", near.size() == 1 and String(near[0]["kind"]) == "fire" and (near[0]["at"] as Vector3) == at, near)
	check("threats_near carries reach and power", near.size() == 1 and is_equal_approx(float(near[0]["reach"]), 1.8) and is_equal_approx(float(near[0]["power"]), 1.0))
	check("threats_near empty past its reach", Danger.threats_near(at + Vector3(2.5, 0, 0)).is_empty())
	check("threats_near empty in another cell far off", Danger.threats_near(Vector3(-200, 0, 40)).is_empty())
	check("height doesn't matter (flat distance)", Danger.threats_near(at + Vector3(0.5, 30, 0)).size() == 1)

	# should_flee: from, distance by nearness, nerve
	var lo := Data.num("towns", "panic.flee_min", 2.0)
	var hi := Data.num("towns", "panic.flee_max", 3.5)
	var f_close := Danger.should_flee(at + Vector3(0.1, 0, 0))
	var f_edge := Danger.should_flee(at + Vector3(1.6, 0, 0))
	check("should_flee answers {from, dist, kind}", f_close.has("from") and f_close.has("dist") and String(f_close.get("kind", "")) == "fire" and (f_close["from"] as Vector3) == at, f_close)
	check("dist within panic.flee_min..flee_max", float(f_close["dist"]) >= lo - 0.001 and float(f_close["dist"]) <= hi + 0.001 and float(f_edge["dist"]) >= lo - 0.001, [f_close.get("dist"), f_edge.get("dist")])
	check("nearer runs further", float(f_close["dist"]) > float(f_edge["dist"]), [f_close.get("dist"), f_edge.get("dist")])
	check("past its reach: no run", Danger.should_flee(at + Vector3(1.9, 0, 0)).is_empty())
	var p12 := at + Vector3(1.2, 0, 0)
	check("plain nerve (0.5) at 2/3 of reach runs", not Danger.should_flee(p12, 0.5).is_empty())
	check("steady nerve (1.0) there stands", Danger.should_flee(p12, 1.0).is_empty())
	check("jumpy nerve (0.0) runs from past the plain reach", not Danger.should_flee(at + Vector3(2.2, 0, 0), 0.0).is_empty())

	# the same source renews its one entry; a new source adds one
	Danger.raise("fire", at + Vector3(0.3, 0, 0), 1.8, 1.0, "test:fire")
	check("same kind and source: one entry, moved", Danger._threats.size() == 1 and (Danger._threats[0].at as Vector3).is_equal_approx(at + Vector3(0.3, 0, 0)), Danger._threats.size())
	Danger.raise("fire", at + Vector3(0.3, 0, 0), 1.8, 1.0, Danger.key("fire", at + Vector3(0.3, 0, 0)))
	Danger.raise("fire", at + Vector3(0.31, 0, 0), 1.8, 1.0, Danger.key("fire", at + Vector3(0.31, 0, 0)))
	check("Danger.key: the same fire from two posters is one more entry, not two", Danger._threats.size() == 2, Danger._threats.size())

	# reach from data when none is given; strongest threat wins
	Danger.clear()
	var s_at := Vector3(-40, 0, 5)
	Danger.raise("struck", s_at, 0.0)
	var struck_reach := Data.num("towns", "panic.kinds.struck.reach", 1.2)
	var tn := Danger.threats_near(s_at)
	check("reach <= 0 takes the kind's reach from data", tn.size() == 1 and is_equal_approx(float(tn[0]["reach"]), struck_reach), tn)
	Danger.raise("riot", s_at + Vector3(3.0, 0, 0), 4.0, 0.2, "test:riot")
	var f2 := Danger.should_flee(s_at + Vector3(0.2, 0, 0))
	check("the strongest (nearness x power) is the one run from", String(f2.get("kind", "")) == "struck", f2)
	var f3 := Danger.should_flee(s_at + Vector3(2.5, 0, 0))
	check("out of the near one's reach, the other", String(f3.get("kind", "")) == "riot", f3)

	# a threat too wide for the grid
	Danger.raise("battle", Vector3(500, 0, 500), 2000.0, 1.0, "test:battle")
	check("a threat wider than panic.wide_cells goes on the wide list", Danger._index.wide.size() == 1, Danger._index.wide.size())
	check("found far from its middle all the same", not Danger.should_flee(Vector3(500 + 1500, 0, 500), 0.5).is_empty())

	# expiry on the realm's clock: an expired threat is never an answer, and the sweep drops it
	Danger.clear()
	Danger.raise("struck", Vector3.ZERO, 1.0, 1.0, "test:struck")
	Danger.raise("fire", Vector3(1, 0, 0), 2.0, 1.0, "test:fire2")
	var struck_life := Data.num("towns", "panic.kinds.struck.life", 3.0)
	WorldClock._t += struck_life + 0.5
	var after := Danger.threats_near(Vector3.ZERO)
	check("past its life, a threat isn't answered (before any sweep)", after.size() == 1 and String(after[0]["kind"]) == "fire", after)
	Danger.sweep()
	check("the sweep drops the expired, keeps the live", Danger._threats.size() == 1 and Danger._threats[0].kind == "fire", Danger._threats.size())
	check("the watcher still on the tick while one lives", Danger._ticking)
	WorldClock._t += Data.num("towns", "panic.kinds.fire.life", 30.0) + 1.0
	Danger.sweep()
	check("all expired: quiet, and the watcher off the tick", Danger.quiet() and not Danger._ticking)
	check("cells emptied with them", Danger._index.cells.is_empty() and Danger._index.wide.is_empty())

	# the watcher: a body near the camera (no camera here: everything is NOW) within reach reacts once, then rests
	await process_frame  # the root is in the tree from the first frame
	var body := Node3D.new()
	root.add_child(body)
	body.global_position = Vector3(50, 0, 50)
	var calls := [0]
	var last := [{}]
	Danger.watch(body, func(_b: Node3D, f: Dictionary) -> void:
		calls[0] += 1
		last[0] = f)
	var far_body := Node3D.new()
	root.add_child(far_body)
	far_body.global_position = Vector3(-300, 0, -300)
	var far_calls := [0]
	Danger.watch(far_body, func(_b: Node3D, _f: Dictionary) -> void: far_calls[0] += 1)
	Danger.raise("riot", Vector3(50.5, 0, 50), 1.5, 1.0, "test:riot")
	Danger._tick(0.25)
	check("the watcher sends a body within reach its reaction", calls[0] == 1 and (last[0] as Dictionary).has("from"), last[0])
	check("and leaves a body out of reach alone", far_calls[0] == 0)
	Danger._tick(0.25)
	check("not asked again while it runs (panic.again)", calls[0] == 1, calls[0])
	WorldClock._t += Data.num("towns", "panic.again", 2.0) + 0.1
	Danger._tick(0.25)
	check("asked again after panic.again", calls[0] == 2, calls[0])
	body.visible = false
	WorldClock._t += Data.num("towns", "panic.again", 2.0) + 0.1
	Danger._tick(0.25)
	check("a hidden body (indoors) isn't asked", calls[0] == 2, calls[0])
	body.visible = true
	Danger.unwatch(body)
	WorldClock._t += Data.num("towns", "panic.again", 2.0) + 0.1
	Danger._tick(0.25)
	check("unwatched: never asked", calls[0] == 2, calls[0])
	Danger.scare(far_body, Vector3(-301, 0, -300), "struck")
	check("scare: the body's reaction now, whatever the cells say", far_calls[0] == 1)
	far_body.free()
	Danger._compact()
	check("a freed body leaves the watched list", Danger._watched.size() == 0, Danger._watched.size())

	# the paces (gait.json)
	check("gait.json person walk 0.17, panic 0.42", is_equal_approx(Danger.speed("person", "walk"), 0.17) and is_equal_approx(Danger.speed("person", "panic"), 0.42), [Danger.speed("person", "walk"), Danger.speed("person", "panic")])
	check("a class without its own pace takes the person's", is_equal_approx(Danger.speed("nobody", "panic"), Danger.speed("person", "panic")))
	check("flee_goal is dist away, away from the threat", absf(Danger.flee_goal(Vector3.ZERO, Vector3(-1, 0, 0), 3.0).length() - 3.0) < 0.001 and Danger.flee_goal(Vector3.ZERO, Vector3(-1, 0, 0), 3.0).x > 0.0)

	# cost: a question with threats about, and with none
	Danger.clear()
	for i in 40:
		Danger.raise("fire", Vector3(i * 7.0, 0, (i % 5) * 9.0), 1.8, 1.0, "cost:%d" % i)
	var t0 := Time.get_ticks_usec()
	var hits := 0
	for i in 20000:
		if not Danger.should_flee(Vector3(fmod(i * 0.37, 280.0), 0, fmod(i * 0.11, 45.0))).is_empty():
			hits += 1
	var us := float(Time.get_ticks_usec() - t0) / 20000.0
	check("should_flee with 40 threats about: %.2f us a question (%d of 20000 ran)" % [us, hits], us < 50.0)
	Danger.clear()
	t0 = Time.get_ticks_usec()
	for i in 20000:
		Danger.should_flee(Vector3(i, 0, i))
	us = float(Time.get_ticks_usec() - t0) / 20000.0
	check("should_flee in a quiet realm: %.3f us" % us, us < 5.0)

	body.free()
	print("danger_test: %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
