extends Decal
## One painted ground (terrain.gd paint: a road stretch, a street, a square, a field strip): it holds what is painted
## and where, as a Decal does, but is never drawn as one (W2, docs/perf/build-ground.md). Godot draws ~1,000 Decals a
## town per pixel every frame; the land paints these into its own shader instead (ground_paint.gd), so this node is
## only the record: hidden from every camera (layers 0) and handed to the painter while it stands in the tree. Its
## callers keep the Decal they know (texture_albedo, modulate, albedo_mix, sorting_offset, size, distance fade, metas)
## and say when they change one after it is laid (ground_paint.gd changed).

const GroundPaint := preload("res://scripts/ground_paint.gd")


func _enter_tree() -> void:
	layers = 0  # never drawn as a Decal: the land paints it
	set_notify_transform(true)
	GroundPaint.add(self)


func _exit_tree() -> void:
	GroundPaint.drop(self)


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_TRANSFORM_CHANGED:
		GroundPaint.changed(self)
