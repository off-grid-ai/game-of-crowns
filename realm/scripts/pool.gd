extends RefCounted
## The one pool of nodes made and let go in bursts (P6: arrows, stones, dust, blood marks; a new node and its free each
## time spiked the frame and churned memory). Things many and identical that need no node of their own go to Bulk
## (bulk.gd, one MultiMesh); this is for the ones that must be nodes (particles, decals, a stone on a tween).
##
##   const Pool := preload("res://scripts/pool.gd")
##   var d: Decal = Pool.take(&"blood_stain", func(): return Decal.new())   # a parked one, else made; out of the tree
##   parent.add_child(d)                                                     # the caller places it
##   Pool.tween(d)...                                                        # a tween killed when it goes back
##   Pool.give(d)                                                            # back: reset, hidden, parked (or freed past the cap)
##
## A node's reset is its own: a `_pool_reset()` method or a "pool_reset" meta Callable, called on give. Each kind keeps
## at most its cap parked (data/pool.json caps.<kind>, else default_cap); past it give() frees. report() for the probe.

const Data := preload("res://scripts/data.gd")
const KIND := &"pool_kind"
const PARKED := &"pool_parked"
const TWEENS := &"pool_tweens"
const RESET := &"pool_reset"

static var _root: Node  # parked nodes' parent: disabled, so nothing parked processes; freed with the tree
static var _parked := {}  # kind -> Array of parked nodes
static var _out := {}  # kind -> {instance id: true}, taken and not given back (pruned of the freed on report)
static var _made := {}  # kind -> made in all
static var _freed := {}  # kind -> freed past the cap
static var _caps := {}  # kind -> cap, read once


## A node of `kind`: a parked one if any, else `make.call()`. Returned out of the tree, shown, ready to add_child.
static func take(kind: StringName, make: Callable) -> Node:
	var list: Array = _parked.get(kind, [])
	var n: Node = null
	while n == null and not list.is_empty():
		var c: Variant = list.pop_back()
		if is_instance_valid(c):
			n = c
	if n != null:
		if n.get_parent():
			n.get_parent().remove_child(n)
		n.remove_meta(PARKED)
		n.process_mode = Node.PROCESS_MODE_INHERIT
		if n is Node3D:
			(n as Node3D).visible = true
		elif n is CanvasItem:
			(n as CanvasItem).visible = true
	else:
		n = make.call()
		if n == null:
			return null
		n.set_meta(KIND, kind)
		_made[kind] = int(_made.get(kind, 0)) + 1
	(_out.get_or_add(kind, {}) as Dictionary)[n.get_instance_id()] = true
	return n


## `n` back: its tweens killed, its reset run, hidden and parked under the pool's root; freed past its kind's cap, or
## if it never came from the pool. Twice is harmless.
static func give(n: Node) -> void:
	if n == null or not is_instance_valid(n) or n.has_meta(PARKED):
		return
	if not n.has_meta(KIND):
		n.queue_free()
		return
	var kind: StringName = n.get_meta(KIND)
	(_out.get(kind, {}) as Dictionary).erase(n.get_instance_id())
	for t in n.get_meta(TWEENS, []):
		if is_instance_valid(t):
			(t as Tween).kill()
	n.remove_meta(TWEENS)
	if n.has_method(&"_pool_reset"):
		n.call(&"_pool_reset")
	var reset: Variant = n.get_meta(RESET) if n.has_meta(RESET) else null
	if reset is Callable and (reset as Callable).is_valid():
		(reset as Callable).call(n)
	var list: Array = _parked.get_or_add(kind, [])
	if list.size() >= _cap(kind) or not _ensure_root():
		_freed[kind] = int(_freed.get(kind, 0)) + 1
		n.queue_free()
		return
	n.set_meta(PARKED, true)
	if n is GPUParticles3D:
		(n as GPUParticles3D).emitting = false
	if n is Node3D:
		(n as Node3D).visible = false
	elif n is CanvasItem:
		(n as CanvasItem).visible = false
	if n.get_parent() != _root:
		if n.get_parent():
			n.get_parent().remove_child(n)
		_root.add_child(n)
	list.append(n)


## A tween on `n` that give() kills: a parked node's bound tween would otherwise wake with it on its next take.
static func tween(n: Node) -> Tween:
	var t := n.create_tween()
	var ts: Array = n.get_meta(TWEENS, [])
	ts = ts.filter(func(x): return is_instance_valid(x) and (x as Tween).is_valid())
	ts.append(t)
	n.set_meta(TWEENS, ts)
	return t


## Every kind's out/parked (and made, freed past the cap), for the probe's PERF line: "arrow_miss 120/30 m150 f0".
static func report() -> String:
	var out := PackedStringArray()
	var kinds := {}
	for k in _made:
		kinds[k] = true
	for k in kinds:
		var live: Dictionary = _out.get(k, {})
		for id in live.keys():
			if not is_instance_id_valid(id):
				live.erase(id)  # freed with its parent while out
		var parked: Array = _parked.get(k, [])
		out.append("%s %d/%d m%d f%d" % [k, live.size(), parked.size(), int(_made.get(k, 0)), int(_freed.get(k, 0))])
	return " ".join(out)


static func _cap(kind: StringName) -> int:
	if not _caps.has(kind):
		_caps[kind] = int(Data.num("pool", "caps." + String(kind), Data.num("pool", "default_cap", 24)))
	return _caps[kind]


static func _ensure_root() -> bool:
	if _root != null and is_instance_valid(_root):
		return true
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return false
	_root = Node.new()
	_root.name = "Pool"
	_root.process_mode = Node.PROCESS_MODE_DISABLED  # parked: no process, no physics, no bound tween steps
	tree.root.add_child.call_deferred(_root)  # deferred: the root may be busy setting up children
	return true
