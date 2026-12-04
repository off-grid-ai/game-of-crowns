extends SceneTree
## Guard for the world read (2026-12-03: the bridge's /world parsed and diffed off the main thread). A recorded /world
## body (tools/fixtures/world_sample.json, curl of /world?peek=1) is handed to the real bridge.gd as its HTTPRequest's
## reply; it must reach the real store (awareness.gd): synced fires, the reign and every town are in its records, and
## each town comes as a record_changed. The bridge points at a dead port, so nothing else answers. No GPU needed.
##   godot --headless --path realm --script res://tools/world_read_probe.gd

const Watchdog := preload("res://tools/watchdog.gd")
const Awareness := preload("res://scripts/awareness.gd")
const Bridge := preload("res://scripts/bridge.gd")
const FIXTURE := "res://tools/fixtures/world_sample.json"

var _fails: Array[String] = []


func _ok(cond: bool, what: String) -> void:
	print(("  ok   " if cond else "  FAIL ") + what)
	if not cond:
		_fails.append(what)


func _init() -> void:
	Watchdog.arm(self, 60.0)
	_run.call_deferred()


func _run() -> void:
	var body := FileAccess.get_file_as_bytes(FIXTURE)
	var want: Dictionary = JSON.parse_string(body.get_string_from_utf8())
	_ok(not body.is_empty() and want.get("reign") is Dictionary, "the fixture holds a /world with a reign")
	if root.get_node_or_null("Jobs") == null:  # the autoload, as the game has it
		var jobs: Node = load("res://scripts/jobs.gd").new()
		jobs.name = "Jobs"
		root.add_child(jobs)
	Bridge.BASE = "http://127.0.0.1:9"  # nothing listens: only the recorded reply answers
	var bridge: Node = Bridge.new()
	bridge.active = false  # the title's poll: /world alone
	var store: Node = Awareness.new()
	store.bridge = bridge
	root.add_child(bridge)
	root.add_child(store)
	var synced := [0]
	var towns := {}
	store.synced.connect(func(): synced[0] += 1)
	store.record_changed.connect(func(kind, id, _now, _was): if kind == "cities": towns[id] = true)
	var req: HTTPRequest = null
	for c in bridge.get_children():
		if c is HTTPRequest:
			req = c
	_ok(req != null, "the bridge asked for /world")
	if req:
		req.request_completed.emit(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	for i in 120:
		await process_frame
		if synced[0] > 0:
			break
	_ok(synced[0] == 1, "the store said synced once (%d)" % synced[0])
	var reign: Variant = store.rec("reign", {})
	_ok(reign is Dictionary and String(reign.get("id", "")) == String(want["reign"].get("id", "")), "the reign reached the store (%s)" % str(reign.get("id", "") if reign is Dictionary else reign))
	_ok((store.rec("cities", []) as Array).size() == (want["cities"] as Array).size(), "every town reached the store (%d of %d)" % [(store.rec("cities", []) as Array).size(), (want["cities"] as Array).size()])
	_ok(towns.size() == (want["cities"] as Array).size(), "each town came as a record_changed (%d)" % towns.size())
	_ok(store.dirty.has("cities") and store.dirty.has("cities.place"), "the first world marks the towns changed")
	# The realm held (the Esc menu, a paused chronicle; main.gd _hold_world): the bridge keeps polling (main.gd
	# _keep_running) and its reply must still reach the store, or the pause can never be lifted.
	bridge.process_mode = Node.PROCESS_MODE_ALWAYS
	paused = true
	bridge._busy["/world"] = false
	bridge._poll()
	req = null
	for c in bridge.get_children():
		if c is HTTPRequest and not c.is_queued_for_deletion():
			req = c
	var turned := body.get_string_from_utf8().replace("\"turn\":%d" % int(want["turn"]), "\"turn\":%d" % (int(want["turn"]) + 1)).to_utf8_buffer()
	if req:
		req.request_completed.emit(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), turned)
	for i in 120:
		await process_frame
		if synced[0] > 1:
			break
	_ok(synced[0] == 2 and int(store.rec("turn", 0)) == int(want["turn"]) + 1, "a world read while the realm is held reaches the store (synced %d, turn %d)" % [synced[0], int(store.rec("turn", 0))])
	paused = false
	print("VERDICT %s (%d failed)" % ["PASS" if _fails.is_empty() else "FAIL", _fails.size()])
	quit(1 if not _fails.is_empty() else 0)
