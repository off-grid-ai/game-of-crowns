extends Node
## Where the cursor is, from the mouse's own events: the one place the game reads it (folk_tip, map_tip, the camera
## pad). Viewport.get_mouse_position asks the window system each call (on X11 an XQueryPointer round trip under the
## display lock the render thread holds while it presents): sampled in Kingsmere 2026-12-04, the main thread spent 41%
## of its time there, from the tips each frame and Godot's physics picking each tick (that is off: project.godot
## physics/common/enable_object_picking, nothing in the realm is picked by physics). Here each motion event sets it;
## the window system is asked once, before the first event comes.

static var _at := Vector2.ZERO
static var _heard := false
static var _node: Node = null


## The cursor in `vp`'s coordinates (the root viewport's, as its input events carry them).
static func at(vp: Viewport) -> Vector2:
	if _node == null or not is_instance_valid(_node):
		_node = new()
		_node.name = "Pointer"
		vp.get_tree().root.add_child.call_deferred(_node)
	if not _heard:
		return vp.get_mouse_position()
	return _at


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS  # paused, the cursor still moves


func _input(event: InputEvent) -> void:
	if event is InputEventMouse:
		_at = (event as InputEventMouse).position
		_heard = true
