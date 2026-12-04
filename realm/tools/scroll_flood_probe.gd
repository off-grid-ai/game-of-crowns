extends SceneTree
## Headless probe for the message-queue flood (2026-12-04: "Message queue out of memory", millions of "Object was
## deleted while awaiting a callback", signal 11, ~30 s into a new chronicle). Caught under gdb (scratchpad
## flood_gdb.cmd): the main thread inside one MessageQueue flush, the chronicle drawer (glass PanelContainer > VBox >
## ScrollContainer > wrapped cards) sorting itself forever: the vertical bar shows, the cards' width and wrapped height
## change, the list's minimum_size_changed asks for a refit, the refit (call_deferred, so in the same flush) resizes
## the scroll, the bar hides, and round again.
## This builds that drawer shape across many card lengths and heights and counts how often its refit runs within a
## single flush. The old way (bar AUTO, refit by call_deferred) must be caught looping, or the probe proves nothing;
## the drawer's way (chronicle_panel.gd: bar RESERVE, refit next frame) must run it at most once a frame.
## Exit 1 on a failure.
##   godot --headless --path realm -s res://tools/scroll_flood_probe.gd

const LOOP := 200  # refits in one flush taken as a loop (the crash ran ~1.4 million)

var _refits := 0
var _due := false


func _init() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	var fails := 0
	var src := FileAccess.get_file_as_string("res://scripts/chronicle_panel.gd")
	if not src.contains("SCROLL_MODE_RESERVE"):
		print("FAIL chronicle_panel.gd: the drawer's scroll no longer reserves its bar")
		fails += 1
	var refit := src.substr(src.find("func _refit()"), 600)
	if refit.contains(").call_deferred()") or not refit.contains("process_frame"):
		print("FAIL chronicle_panel.gd: _refit no longer waits a frame")
		fails += 1
	var old_loops := 0
	var new_worst := 0
	var cases := 0
	for words in range(6, 60, 3):
		for most in [80.0, 120.0, 160.0, 220.0]:
			cases += 1
			if await _case(words, most, ScrollContainer.SCROLL_MODE_AUTO, false) >= LOOP:
				old_loops += 1
			new_worst = maxi(new_worst, await _case(words, most, ScrollContainer.SCROLL_MODE_RESERVE, true))
	print("old way (bar AUTO, call_deferred refit): %d of %d drawer shapes looped in one flush" % [old_loops, cases])
	print("drawer's way (bar RESERVE, refit next frame): at most %d refits in one flush" % new_worst)
	if new_worst > 1:
		print("FAIL the drawer refits more than once in a flush")
		fails += 1
	if old_loops == 0:
		print("FAIL the old loop no longer shows: this probe no longer reproduces the crash it guards")
		fails += 1
	print("PASS" if fails == 0 else "FAIL %d" % fails)
	quit(1 if fails else 0)


## One drawer: `words` words in each of three cards, the scroll's tallest `most`. Returns the most refits seen in a flush.
func _case(words: int, most: float, mode: int, next_frame: bool) -> int:
	var panel := PanelContainer.new()
	root.add_child(panel)
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.offset_left = -370.0
	panel.offset_right = -10.0
	var v := VBoxContainer.new()
	panel.add_child(v)
	var head := Label.new()
	head.text = "Chronicle of the realm"
	v.add_child(head)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = mode
	v.add_child(scroll)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.custom_minimum_size.x = 360.0 - 32.0 - 12.0
	scroll.add_child(list)
	for i in 3:
		var l := Label.new()
		l.text = " ".join(PackedStringArray(range(words + i * 2).map(func(n): return "word%d" % n)))
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size.x = 1.0
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		list.add_child(l)
	var worst := 0
	var fit := func():
		_refits += 1
		if _refits > LOOP:
			return  # a loop: stop it here, or the probe itself would run out of memory
		scroll.custom_minimum_size.y = clampf(list.get_combined_minimum_size().y, 24.0, most)
		panel.offset_bottom = 12.0
		panel.reset_size()
	list.minimum_size_changed.connect(func():
		if _due:
			return
		_due = true
		if next_frame:
			process_frame.connect(func():
				_due = false
				fit.call(), CONNECT_ONE_SHOT)
		else:
			(func():
				_due = false
				fit.call()).call_deferred())
	for f in 6:
		_refits = 0
		await process_frame
		worst = maxi(worst, _refits)
	_due = false
	panel.free()
	return worst
