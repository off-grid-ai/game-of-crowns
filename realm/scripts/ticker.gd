extends Node
## One tick for every system that used to keep its own _process (P4): a system registers once,
##   Ticker.add(node, callable, rates, where)
## and is called at the rate its relevance tier gives it (relevance.gd), with the real time since its last call, so
## its timers, fades and clocks keep the wall's pace at any rate. Why one place: each system judged its own distance
## and rate, and every one of them ran every frame whether it was seen or not; here the judgement is one (Relevance),
## the off-screen ones cost a compare, and what runs below NOW spends from the frame's one pot (ViewTier.spend_ok).
## rates: [NOW, NEAR, FAR, HIDDEN]; an int is every that many frames, a float every that many seconds, 0 never.
## where: null (always NOW: the sound, the mic, a queue that must drain), WORLD (NOW while the 3D world is drawn,
## else HIDDEN), a Node3D (its place), a CanvasItem or CanvasLayer (NOW while shown, else HIDDEN), a Vector3 or AABB,
## or a Callable giving any of those or a tier.
## A node that can't process (paused, a still cover's realm_view: world_cover.gd) is not called and its time doesn't
## run, as with _process. A node that leaves the tree is dropped. NOW calls are never held back (behaviour on screen
## is what it was); a lower tier's call that the pot can't take waits for the next frame with its time owed.
## Not an autoload: tool scripts (-s) don't know autoload names, so the one Ticker makes itself under the tree's root
## on the first add; callers preload this script.

signal camera_moved  ## once on each frame the lens moved (Relevance.moved_frame)

const Relevance := preload("res://scripts/relevance.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")
const ViewTier := preload("res://scripts/view_tier.gd")

const EVERY := [1, 1, 1, 1]  ## every frame whatever the tier: sound, input, queues
const VIEW := [1, 1, 1, 0]  ## every frame while it can be seen, nothing while not
const SIM := [1, 2, 8, 1.0]  ## a simulation: every frame up close, thinning with distance, once a second unseen so it keeps up
const VISUAL := [1, 2, 8, 0]  ## a look: thinning with distance, nothing unseen
const WORLD := &"world"
const LOOK_EVERY := 8  ## frames between looks at a still lens for a Node3D's tier (it may walk out of a tier on its own)


class Entry:
	var node: Node
	var fn: Callable
	var rates: Array
	var where: Variant
	var who: String
	var owed := 0.0  # seconds run since its last call
	var frames := 0  # frames run since its last call
	var tier := 0
	var looked := -1  # the frame its tier was last judged
	var dead := false


static var _me: Node
var _entries: Array = []
var _adding: Array = []  # joined at the start of the next pass, so a call that adds never changes the walk
var _start := 0  # where the lower tiers' walk starts: after the last one the pot could not take


## Call `fn(delta)` on `node`'s behalf at `rates` by the tier of `where`. Adding the same node and callable again
## only changes its rates and where (a node that leaves and comes back registers from _enter_tree).
static func add(node: Node, fn: Callable, rates: Array = EVERY, where: Variant = null, who := "") -> void:
	var me := _one()
	for e in me._entries + me._adding:
		if not e.dead and e.node == node and e.fn == fn:
			e.rates = rates
			e.where = where
			return
	var e := Entry.new()
	e.node = node
	e.fn = fn
	e.rates = rates
	e.where = where
	e.who = who if who != "" else (node.get_script().resource_path.get_file().get_basename() if node.get_script() else String(node.name))
	e.frames = randi() % maxi(1, _most_frames(rates))  # staggered: a crowd of one kind never all lands on one frame
	me._adding.append(e)


## Stop calling `node` (every callable of it, or only `fn`).
static func remove(node: Node, fn := Callable()) -> void:
	if _me == null:
		return
	for e in _me._entries + _me._adding:
		if e.node == node and (not fn.is_valid() or e.fn == fn):
			e.dead = true


## A node's rates changed (a panel shown wants every frame, hidden only a look now and then).
static func set_rates(node: Node, rates: Array) -> void:
	if _me == null:
		return
	for e in _me._entries + _me._adding:
		if e.node == node and not e.dead:
			e.rates = rates


static func get_one() -> Node:
	return _one()


static func _one() -> Node:
	if _me == null or not is_instance_valid(_me):
		_me = new()
		_me.name = "Ticker"
		_me.process_mode = Node.PROCESS_MODE_ALWAYS  # each node's own can_process() decides, pause included
		_me.process_priority = 50  # after the camera and the movers (0), before the bodies are posed (anim_lod.gd, 100)
		var tree := Engine.get_main_loop() as SceneTree
		if tree:
			tree.root.add_child.call_deferred(_me)  # deferred: the first add comes from a node's _ready, mid-setup
	return _me


static func _most_frames(rates: Array) -> int:
	var n := 1
	for r in rates:
		if r is int:
			n = maxi(n, r)
	return n


func _exit_tree() -> void:
	if _me == self:
		_me = null


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec() if PerfTools.probing else 0
	if not _adding.is_empty():
		_entries.append_array(_adding)
		_adding.clear()
	if Relevance.moved():
		camera_moved.emit()
	var f := Engine.get_process_frames()
	var n := _entries.size()
	var keep: Array = []
	var due_low: Array = []  # lower tiers due this frame, in the order the walk takes them
	for i in n:
		var e: Entry = _entries[(i + _start) % n]
		if e.dead or not is_instance_valid(e.node) or not e.node.is_inside_tree():
			continue
		keep.append(e)
		if not e.node.can_process():
			continue  # paused or a still cover's: no call and no time, as with _process
		e.owed += delta
		e.frames += 1
		e.tier = _tier_of(e, f)
		var r: Variant = e.rates[e.tier] if e.tier < e.rates.size() else 0
		var due: bool = (r is int and r > 0 and e.frames >= r) or (r is float and r > 0.0 and e.owed >= r)
		if not due:
			continue
		if e.tier == Relevance.NOW:
			_call(e)
		else:
			due_low.append(e)
	_entries = keep
	_start = 0
	for j in due_low.size():
		var e: Entry = due_low[j]
		if not ViewTier.spend_ok(&"ticker"):
			_start = maxi(0, keep.find(e))  # the next frame's walk starts with the first one left waiting
			break
		if not e.dead and is_instance_valid(e.node):
			_call(e)
	if PerfTools.probing:
		PerfTools.add("ticker", Time.get_ticks_usec() - t0)


func _call(e: Entry) -> void:
	var dt := e.owed
	e.owed = 0.0
	e.frames = 0
	if not PerfTools.probing:
		e.fn.call(dt)
		return
	var t0 := Time.get_ticks_usec()
	e.fn.call(dt)
	PerfTools.add(e.who, Time.get_ticks_usec() - t0)  # each system's share of the frame, under its own name (GOC_PERF_PROBE)


## An entry's tier this frame. A Node3D's place is judged again when the lens moved or every LOOK_EVERY frames;
## everything else is cheap enough to judge each frame.
func _tier_of(e: Entry, f: int) -> int:
	var w: Variant = e.where
	if w == null:
		return Relevance.NOW
	if w is StringName:
		return Relevance.NOW if Relevance.drawn() else Relevance.HIDDEN
	if w is Callable:
		return _tier_value((w as Callable).call())
	if typeof(w) == TYPE_OBJECT and not is_instance_valid(w):
		return Relevance.HIDDEN
	if w is Node3D:
		if not Relevance.drawn():
			e.looked = -1  # judged afresh the frame the world is drawn again
			return Relevance.HIDDEN
		if e.looked >= 0 and f - e.looked < LOOK_EVERY and Relevance.moved_frame < e.looked:
			return e.tier
		e.looked = f
		return Relevance.tier((w as Node3D).global_position)
	if w is CanvasItem:
		return Relevance.NOW if (w as CanvasItem).is_visible_in_tree() else Relevance.HIDDEN
	if w is CanvasLayer:
		return Relevance.NOW if (w as CanvasLayer).visible else Relevance.HIDDEN
	return _tier_value(w)


func _tier_value(v: Variant) -> int:
	if v == null:
		return Relevance.NOW
	if v is int:
		return v
	if v is Vector3:
		return Relevance.tier(v)
	if v is AABB:
		return Relevance.tier_aabb(v)
	return Relevance.NOW
