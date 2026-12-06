extends ColorRect
## Signs at the edge of the screen when the reign goes badly: blood and soot
## creep in from the edges as the realm's peace falls, and the colour drains out
## of the world's edges as the royal treasury starves. Never in the middle of the view,
## never over the interface (it sits under every card): the world itself
## darkens at its edges, so the King feels a bad reign before he reads it.

## 0 at peace, 1 when the realm is all war.
var blood := 0.0
## 0 with a full treasury, 1 when it is empty.
var drain := 0.0
var _blood := 0.0
var _drain := 0.0
var _surge := 0.0  # a moment's blood at the edge (a war declared), fading back to the realm's own


## The edge goes to war for a moment (WAR.md step 7: the declaration), then fades back to what the realm's peace says.
func surge(v: float) -> void:
	_surge = maxf(_surge, v)
	set_process(true)

const SHADER := """
shader_type canvas_item;
uniform sampler2D screen : hint_screen_texture, filter_linear;
uniform float blood = 0.0;
uniform float drain = 0.0;
uniform float drain_most = 0.8;
uniform float drain_from = 0.75;
uniform float drain_to = 1.35;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}
float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 5; i++) { v += a * noise(p); p *= 2.03; a *= 0.5; }
	return v;
}
void fragment() {
	vec2 uv = SCREEN_UV;
	vec3 col = texture(screen, uv).rgb;
	// How near the edge, ragged so it reads as smoke and stain, not a lens.
	vec2 c = (uv - 0.5) * vec2(SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x, 1.0) * 1.6;
	float r = length(c);
	// A starving treasury: the colour leaches out of the world's edges, toward a cold grey; the middle, where the King
	// looks, keeps its colours (2026-12-04: drained whole-screen, an empty purse turned all Kingsmere grey).
	float g = dot(col, vec3(0.299, 0.587, 0.114));
	col = mix(col, vec3(g) * vec3(0.94, 0.97, 1.02), drain * drain_most * smoothstep(drain_from, drain_to, r));
	float ragged = (fbm(uv * 5.0) - 0.5) * 0.35;
	// A rim, never the middle: the more the war, the thicker it grows, a sixth of the way in at most.
	float soot = smoothstep(1.25 - blood * 0.12, 1.55, r + ragged * 0.6) * blood;
	// The stains come from the same noise, read further out: one pass, not two.
	float stain = smoothstep(0.66, 0.78, fbm(uv * 5.0) + noise(uv * 23.0) * 0.25) * smoothstep(1.2 - blood * 0.1, 1.45, r + ragged * 0.4) * blood;
	col = mix(col, vec3(0.05, 0.04, 0.035), soot * 0.7);
	col = mix(col, vec3(0.3, 0.03, 0.02), stain * 0.6);
	col *= 1.0 - drain * smoothstep(0.7, 1.4, r) * 0.45;
	COLOR = vec4(col, 1.0);
}
"""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var sh := Shader.new()
	sh.code = SHADER
	material = ShaderMaterial.new()
	material.shader = sh
	# How far the colour drains and where (ui.json omens).
	var Data := preload("res://scripts/data.gd")
	for k in ["drain_most", "drain_from", "drain_to"]:
		(material as ShaderMaterial).set_shader_parameter(k, Data.num("ui", "omens." + k, {"drain_most": 0.8, "drain_from": 0.75, "drain_to": 1.35}[k]))
	visible = false
	# Settled, the signs sleep (Mac 2026-12-03: the main thread only applies; omens set its shader every frame with
	# nothing moving): read() and surge() wake them, and a resized window while they show.
	get_viewport().size_changed.connect(func(): set_process(true))


## Read from the realm: its peace (0-1) and the royal treasury against what a
## season of rule costs (-1: not known yet, or no crown: nothing drains). A
## healthy realm shows nothing at all.
func read(peace: float, purse: float) -> void:
	blood = 1.0 - smoothstep(0.1, 0.55, peace)
	drain = 0.0 if purse < 0.0 else 1.0 - smoothstep(0.0, 150.0, purse)
	set_process(true)


func _process(delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	preload("res://scripts/perf_tools.gd").add("omens", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	# The signs creep in and out over a few seconds, never in a jump.
	_blood = move_toward(_blood, blood, delta * 0.25)
	_drain = move_toward(_drain, drain, delta * 0.25)
	_surge = move_toward(_surge, 0.0, delta * 0.12)
	var b := maxf(_blood, _surge)
	visible = b > 0.01 or _drain > 0.01
	if visible:
		# The whole screen, always (it once came up with no size and drew nothing).
		var screen := get_viewport().get_visible_rect().size
		if size != screen:
			position = Vector2.ZERO
			size = screen
		(material as ShaderMaterial).set_shader_parameter("blood", b)
		(material as ShaderMaterial).set_shader_parameter("drain", _drain)
	if _blood == blood and _drain == drain and _surge == 0.0:
		set_process(false)  # all eased in: nothing changes until the realm reads again
