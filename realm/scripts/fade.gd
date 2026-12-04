extends RefCounted
## How a thing leaves the view at the end of its draw distance: it fades, it never pops (Mac 2026-12-04: "I don't want
## to compromise on quality at all"; culling audit item 3). The one rule every layer's visibility range uses (DRY):
## Godot's own visibility range fade (GeometryInstance3D FADE_SELF, its built-in HLOD), over camera.json fade.share of
## the distance. Godot draws a thing in its alpha pass only while it is inside that band, so the cost is the band's.

static var SHARE: float = preload("res://scripts/data.gd").num("camera", "fade.share", 0.15)


## `g` drawn out to `end` (world units from the lens), fading out over SHARE of it.
static func out(g: GeometryInstance3D, end: float) -> void:
	g.visibility_range_end = end
	g.visibility_range_end_margin = end * SHARE
	g.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF


## One tier of a pair that hands over at a distance (a wood's full trees to its middle detail to its cards): drawn from
## `begin` to `end` (0: no end), each edge faded over `margin` world units, so the next tier fades in as this one fades out.
static func tier(g: GeometryInstance3D, begin: float, end: float, margin: float) -> void:
	g.visibility_range_begin = begin
	g.visibility_range_end = end
	g.visibility_range_begin_margin = margin if begin > 0.0 else 0.0
	g.visibility_range_end_margin = margin if end > 0.0 else 0.0
	g.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
