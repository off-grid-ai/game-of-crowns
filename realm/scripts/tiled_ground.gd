extends Texture2D
## A tiled ground as the paint draws it (W3): its art repeated `copies` times across and along, every other copy
## mirrored, its edge worn the `edge` way, drawn by the land's painter's canvas shader (ground_paint.gd), never as an
## image of its own. What terrain.tiled() hands a stamp (terrain.gd paint): no pixels are drawn for it, in play or in
## the bake, and a kept scene holds only these few numbers and its art's kept copy.
##
## The pixels it stands for are the ones terrain.gd _tiled_image drew (its art resized to N a copy, N = 2048 over the
## most copies, between 32 and 256; the edge's noise sized for 256 pixels a copy): the shader keeps that density (no
## finer mip than N a copy) and the same edge formulas, in copy units.

## Its art: the kept copy of the ground's source (terrain.gd ground_art: its pixels, mipmapped, made by the bake).
@export var art: Texture2D
## Copies across (x) and along (y), as terrain.gd _tiled_snap left them.
@export var copies := Vector2.ONE
## How its edge wears ("", "round", "setts", "plaza", "sides", "track", "paved": terrain.gd tiled).
@export var edge := ""

## Each edge kind's number in the paint's quads (ground_paint.gd: CUSTOM1.w's whole part).
const EDGES := {"": 0, "round": 1, "setts": 2, "plaza": 3, "sides": 4, "track": 5, "paved": 6}


static func make(art_tex: Texture2D, fx: float, fy: float, edge_kind: String) -> Texture2D:
	var t := new()
	t.art = art_tex
	t.copies = Vector2(fx, fy)
	t.edge = edge_kind
	return t


## Pixels a copy in the image it stands for (terrain.gd _tiled_image's N).
func per_copy() -> int:
	return clampi(2048 / maxi(ceili(copies.x), ceili(copies.y)), 32, 256)


func _get_width() -> int:
	return maxi(1, roundi(per_copy() * copies.x))


func _get_height() -> int:
	return maxi(1, roundi(per_copy() * copies.y))


func _has_alpha() -> bool:
	return true
