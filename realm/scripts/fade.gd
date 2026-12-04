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


## A small light (a torch, a hearth, a burning roof's glow) fading out with distance (Light3D distance fade): past
## camera.json fade.light_from world units from the lens it dims out over fade.light_over, and once gone Godot culls it
## from every cluster it would touch, so a far town's torches cost nothing. Far enough out that a light's glow is a
## few pixels when it goes (culling audit item 4).
static var LIGHT_FROM: float = preload("res://scripts/data.gd").num("camera", "fade.light_from", 40.0)
static var LIGHT_OVER: float = preload("res://scripts/data.gd").num("camera", "fade.light_over", 10.0)
static func light(l: Light3D) -> void:
	l.distance_fade_enabled = true
	l.distance_fade_begin = LIGHT_FROM
	l.distance_fade_length = LIGHT_OVER
