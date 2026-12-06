extends Node3D
## A host of regiments: the army layer's massed army (docs/research/army-layer-2026-11-12.md; targets
## docs/art/target/03-army.jpg and docs/research/army-and-town-rules.md section 1: Total War's regiment and banner,
## Warcraft III's worn colour, Age of Empires' column and line). The far look of every army in the realm: the
## muster by the seat (--army-spike=<men> in a shot, --dist=<height>; --army-spike=host for the crown's largest
## host as the bridge reports it, /world hosts, bridge/hosts.js), both sides of a field battle and the storm of a
## siege (army_field.gd raises them as battle sides and gives their regiments their minds).
##
## Every regiment is one body with one Mover (mover.gd, CLAUDE.md's one way to move) on the realm's host map
## (nav_world.gd: round water, houses, walls and every other block): it marches the road in by the way the roads gave
## (Mover.follow), goes to its place in the line by a route (Mover.go), and a battle steers it (Mover.toward). Its
## men hold their places in it, laid out by the formation rows in data/army.json (line, column); changing shape
## walks each man from his place in the one to his place in the other.
##
## The host is commanded by regiment, never by man. A regiment (100-200 men) is one VATMultiMeshInstance3D
## (antzGames' VAT plugin, MIT) of its unit's baked soldier, wearing the house colour (army_vat.gdshader), under
## ONE banner (army_banner.gdshader: house colour, its type's glyph, strength as pips). The host has one larger
## standard over the commander's regiment. Two shapes, chosen by the game: a column 4-6 men wide marching along
## the road, then a line at the muster (melee in front, archers behind, cavalry on the wings); ranks loose, each
## man a little off his mark. Marching men keep their regiment's step, each a little off it; men at ease shift,
## turn and change their stance now and then. The men are drawn at every distance, on their lighter levels
## from afar, with their banners and standard. select(id) lays a rectangle on the ground under a regiment and lights its banner;
## regiments() lists them (the command card will call both). Ids follow the bridge: a regiment is a company (its
## Freeciv unit id), the host its lead company's; a made-up host's regiments have negative ids.
##
## Switches: --army-shape=auto (march in, then form the line; the default), march (stay in column), line (stand
## in line from the start); --army-select=<n>|all (select the n-th regiment, or the whole host by its standard,
## once it stands). Prints "ARMY …" lines (a test aid). Off in play; nothing else reads it. Numbers in
## data/army.json (docs/TUNING.md); units, their roles, meshes and clips are rows there (tools/rig/README.md's hook).

const PerfTools := preload("res://scripts/perf_tools.gd")  # the frame-cost probe
const Later := preload("res://scripts/later.gd")
const WorldClock := preload("res://scripts/world_clock.gd")  # the realm's clock: stops while paused
const Formation := preload("res://scripts/army_formation.gd")  # its shapes: line, column, places, order
const Visual := preload("res://scripts/army_visual.gd")
const HostPick := preload("res://scripts/host_pick.gd")  # a click on a regiment picks it by its own body  # its baked soldiers, their look and lighter levels
const KNIGHT := Visual.KNIGHT
const Data := preload("res://scripts/data.gd")
const SceneCache := preload("res://scripts/scene_cache.gd")  # the soldiers', horses' and carters' files read ahead and held
const Mover := preload("res://scripts/mover.gd")  # the one way to move (CLAUDE.md)
const Footing := preload("res://scripts/ground.gd")  # the realm's one answer to where a body may stand
const ViewTier := preload("res://scripts/view_tier.gd")  # the one frame budget staged work draws on
const Heraldry := preload("res://scripts/heraldry.gd")
const Bulk := preload("res://scripts/bulk.gd")  # the one drawer of repeated small things: the men's shadows
const VAT := preload("res://addons/godot_vat/vat_multi_mesh_instance_3d.gd")
const Banners := preload("res://scripts/army_banners.gd")  # its banners and standard (READY.md line 4)
const Terrain := preload("res://scripts/terrain.gd")
const Awareness := preload("res://scripts/awareness.gd")  # how long a season lasts (a field host's march fills it)
const HOUSES := [Color(0.82, 0.62, 0.12), Color(0.72, 0.12, 0.12), Color(0.15, 0.32, 0.72), Color(0.18, 0.5, 0.22), Color(0.45, 0.2, 0.55), Color(0.85, 0.85, 0.82)]

## A regiment is shown or selected (the command card listens; no one else does yet).
signal selection_changed(ids: Array)

var main: Node
var men := 0
var host_id := 0  # the bridge's host id (its lead company), 0 for a made-up host
var _regiments: Array = []  # see _regiment()
var _by_id := {}  # regiment id -> its regiment
var _shade_t := 0.0  # seconds to the next look at who casts shadows (army_visual.gd cast_near)
var banners := Banners.new()  # every regiment's banner and the host's standard (army_banners.gd)
var _commander: Dictionary = {}
var _report := 0.0
var battle_order := ""  # the battle order it stands in (data/battle_orders.json; battle_orders.gd picks it)
var _field := Vector3.ZERO  # the line's middle, on the ground
var _face := 0.0  # the line's facing (yaw; the soldier faces +Z)
var _path := PackedVector3Array()  # the column's road in, ending where it turns off for the muster
var _cum := PackedFloat32Array()  # distance along _path at each point
var _goal := "line"  # the shape the game wants: line (form at the muster) or column (stay on the road)
var _stood := []  # [at, yaw] the host was last told to stand on (_stand_on_tile); [] on the march


## A town just rose (towns.gd _raise, through the host_views group). A host standing at ease inside its ground (placed
## before the town stood, as every load places the hosts before the towns in view rise) stands again outside its walls
## (Mac 2026-12-03: "they are just standing in the middle of the fucking castle", the King's host in Kingsmere's square
## on a new reign). tools/host_outside_probe.gd.
func town_stood(_root: Node3D) -> void:
	if _stood.is_empty() or _outside_walls(_field, _field) == _field:
		return
	_stand_on_tile(_stood[0], float(_stood[1]))
var _dist := 12.0
var _hold := false  # the camera held on the army (the whole take)
var _focus := Vector3.ZERO
var _yaw := 0.6  # the lens's heading now
var _yaw_line := 0.6  # onto the line, from its front quarter
var _yaw_march := 0.6  # onto the column, from its front quarter
var _tilt := 0.0
var _want_select := ""
var _rng := RandomNumberGenerator.new()
## One side of a battle (army_field.gd raises two): {side: 0 or 1, field: the line's middle, face: its facing,
## colour, house, shape}. Empty for the muster by the seat. A host in
## the field (units.gd keeps one per King's host on the map): {host: its /world hosts entry, quiet}.
var battle := {}
var _pending := Vector3.INF  # a field host's march Freeciv gave before its regiments were raised (march_to)
var mustered := false
var _order_face := NAN  # the way its order says its front looks (/world hosts[i].order.face), NAN for its own
var _seat_root: Node3D = null  # the seat's town (towns.gd), whose edge the muster forms past (_form_on_way)
const ArmyCamp := preload("res://scripts/army_camp.gd")  # a field host's camp where it holds
const Horse := preload("res://scripts/horse.gd")  # the scouts' mounts
var _order_kind := "?"  # a field host's order now (/world hosts[].order.kind; "" at ease), as units.gd last gave it
var _camp: Node3D = null  # its camp while it holds (army_camp.gd)
var _hungry := false  # short of supply (/world hosts[].hungry, bridge hosts.js): its camp huddles at more fires
var _scouts: Array = []  # a field host's horsemen riding ahead of its column (Horse with a rider)
var _baggage: Array = []  # a field host's carts behind its column: {node, carter, off, s}
var _assets: RefCounted = null  # its ticket (assets.gd): every file its men, horses and carts are made from, held while it stands
var _aboard := false  # taken ship (board): its regiments filing to the hulls, then on their decks
var _pending_hulls: Array = []  # hulls to board once mustered
var _out := false  # marching out (march_out): halted at the road's end, it is gone after march.linger
var _gone_in := 0.0
var _held := {}  # regiment id -> the rectangle it was set down on (world XZ, _set_down), while it stands there
var _extent := Vector2.ZERO  # the line's width and depth (for re-placing it: stand_at)  # its regiments raised and its line placed (the battle waits on both sides)
signal raised


func _init(owner: Node, count: int, side: Dictionary = {}) -> void:
	main = owner
	men = count
	battle = side
	name = "ArmySpike" if side.is_empty() else ("Host%d" % int((side["host"] as Dictionary).get("id", 0)) if side.has("host") else "ArmySide%d" % int(side.get("side", 0)))
	add_to_group(&"host_views")  # the command card (host_command.gd) finds host views here: regiments(), select_host()


func _ready() -> void:
	preload("res://scripts/perf_tools.gd").per_reign("army", self)  # the load inventory (perf_tools.gd, tools/load_builds_probe.gd)
	_rng.seed = 3017 + int(battle.get("side", 0)) * 101
	var shape := String(battle.get("shape", "auto"))
	for a in (OS.get_cmdline_user_args() if battle.is_empty() else PackedStringArray()):
		if a.begins_with("--dist="):
			_dist = float(a.substr(7))
		elif a.begins_with("--army-shape="):
			shape = a.substr(13)
		elif a.begins_with("--army-select="):
			_want_select = a.substr(14)
	for a in (OS.get_cmdline_user_args() if battle.has("out_to") else PackedStringArray()):
		if a.begins_with("--dist="):  # a muster shot's lens (shot_harness --muster takes the army's own: _hold)
			_dist = float(a.substr(7))  # g6: unread for a muster, the lens stood at 12, high over two towns
	# Wait for the land and the realm's towns as the bridge reports them.
	while main.terrain.width == 0 or not main.terrain.built or (_rec("cities", []) as Array).is_empty():
		await get_tree().create_timer(0.5, false).timeout
	var in_field := battle.has("field") or battle.has("host")  # a battle side or a host in the field: no seat to muster by
	var seat := _seat() if not in_field else {"name": "the field"}
	var town: Vector3 = _ground_at(battle["field"]) if battle.has("field") else Vector3.ZERO
	if battle.has("host"):
		town = main.terrain.world_pos(float(battle["host"].get("x", 0)), float(battle["host"].get("y", 0)))
	if not in_field:
		if seat.is_empty():
			push_error("ARMY no seat in the realm to muster by")
			return
		var id := int(seat["id"])
		# Its town raised first (its buildings are what the field keeps clear of); a while at most.
		main.towns.ensure(id)
		var waited := 0.0
		while not main.towns.towns.has(id) and waited < 30.0:
			await get_tree().create_timer(0.5, false).timeout
			waited += 0.5
		_seat_root = main.towns.towns[id]["node"] if main.towns.towns.has(id) else null
		town = _seat_root.global_position if _seat_root else main.terrain.world_pos(float(seat["x"]), float(seat["y"]))
	# A battle side brings its own regiments (army_field.gd: one per company that fought, from Freeciv's types).
	var specs: Array = battle["specs"] if battle.has("specs") else (_made_up(men) if men > 0 else (_from_world() if not battle.has("house") else []))
	if specs.is_empty() and battle.has("out_to"):  # a muster with no host in the field (or a house's): new levies
		specs = _made_up(int(Data.num("army", "march.men", 600)))
	if specs.is_empty():
		push_error("ARMY no host to show (the crown has no soldiers, and no head count was given)")
		return
	var colours := _colours()
	# Raised a regiment at a time on the one frame budget (ViewTier.spend_ok), never in the sync that made it (round11:
	# units.sync 232 ms over 7 calls, army.raise.host 154 ms over 3 hosts, all inside the sync's frame).
	await get_tree().process_frame
	# Its own ticket (assets.gd): its own units' baked soldiers, the scouts' and carts' horses, the scouts, carters and
	# camp's men, the camp's canvas (uses: what it makes, not whole groups; P12). Held while the host stands (freed with
	# it); its men are made only once every file is in, never read here.
	_assets = preload("res://scripts/assets.gd").want(uses(specs))
	var assets: RefCounted = _assets
	if not assets.done():
		await assets.ready
		if not is_inside_tree():
			return
	var spent := 0
	for i in specs.size():
		if not await _budget():
			return
		var t_one := Time.get_ticks_usec()
		var k := i % colours.size() if colour_mode() == "houses" else 0
		var r := _regiment(specs[i], specs[i].get("colour", battle["colour"]), specs[i].get("house", battle.get("house", {}))) if battle.has("colour") else _regiment(specs[i], colours[k], _worn[k] if k < _worn.size() else {})
		spent += Time.get_ticks_usec() - t_one
		PerfTools.add("army.raise.regiment", Time.get_ticks_usec() - t_one)  # this frame's own (the sum below spans frames)
		if r.is_empty():
			continue
		_regiments.append(r)
		_by_id[r["id"]] = r
	if _regiments.is_empty():
		push_error("ARMY no soldier mesh to raise the host with")
		return
	print_verbose("ARMY raised %d regiments, %d ms over frames" % [_regiments.size(), spent / 1000])
	if not await _budget():
		return
	var t_raise := Time.get_ticks_usec()
	# The line: where it stands and the way it faces, every regiment's place in it.
	# A battle side stands in the order its commander picks (battle_orders.gd, through battle.pick: army_field.gd); a
	# muster stands in the realm's default.
	battle_order = String(battle["pick"].call(_regiments)) if battle.get("pick") is Callable else ""
	var placed := Formation.line_places(_regiments, battle_order, bool(battle.get("mirror", false)), _packed())
	battle_order = String(placed["order"])
	var extent: Vector2 = placed["extent"]
	_commander = placed["commander"]
	_extent = extent
	if battle.has("host"):  # a host in the field: in column on its tile, marching where Freeciv moves it (march_to)
		# Each step on its own turn of the frame budget: the carts and their carters, the column stood on its tile, the
		# scouts and their horses (army.raise.host is the sum of the steps).
		if not await _raise_baggage():  # a cart a turn of the frame budget (army.raise.baggage is each cart's own)
			return
		t_raise = Time.get_ticks_usec()
		_stand_on_tile(town, _bound_yaw(battle["host"], town))
		spent += Time.get_ticks_usec() - t_raise
		PerfTools.add("army.raise.stand", Time.get_ticks_usec() - t_raise)
		if not await _budget():
			return
		t_raise = Time.get_ticks_usec()
		_raise_scouts(town, _bound_yaw(battle["host"], town))
		for r in _regiments:
			var mo: Node = Mover.of(r["node"]).fights(false)  # the realm's navigation, as every marcher on the map
			mo.nav = &"host"
			mo.clip = ""
			mo.turn_rate = 3.0
		_standard_up()
		PerfTools.add("army.raise.scouts", Time.get_ticks_usec() - t_raise)  # each step booked to its own frame (GOC_PERF_PROBE)
		mustered = true
		raised.emit()
		if not _hunger_was.is_empty():
			hunger_now(_hunger_was)  # told while it was still being raised
		if not _pending_hulls.is_empty():
			board(_pending_hulls)
		elif _pending != Vector3.INF:
			march_to(_pending)
		return
	var on_road := false
	if battle.has("field"):  # a battle side stands where the battle puts it
		_face = float(battle.get("face", 0.0))
		_field = _ground_at(battle["field"])
		_take_field(extent)
	elif battle.has("out_to"):
		_form_on_way(town, battle["out_to"], _seat_root)
		on_road = true  # war: the host forms in column on its way out, as 03-army marches
	elif not _field_for(town, extent):
		push_error("ARMY no open ground by the seat")
		_regiments.clear()
		return
	if not is_nan(_order_face):  # its order's facing (the card's drag): the line turns to it where it stands
		_face = _order_face
		_take_field(extent)
	PerfTools.add("army.raise.place", Time.get_ticks_usec() - t_raise)  # its share of the frame (GOC_PERF_PROBE)
	t_raise = Time.get_ticks_usec()
	for r in _regiments:
		var mo: Node = Mover.of(r["node"]).fights(true)
		mo.nav = &"host"
		mo.keep = _block_keep(r)
		mo.clip = ""  # its men's clips are the regiment's (VAT tracks)
		mo.turn_rate = 3.0
		mo.speed = float(r["speed"])
	_standard_up()
	# The column on the road in, unless the host starts in line (or already stands in column on the road out).
	_goal = "column" if shape == "march" or on_road else "line"
	if on_road:
		pass
	elif shape == "line":
		for r in _regiments:
			_stand_in_line(r)
	else:
		_road_in(town)
		_column_up()
	# 03-army's pitch at the shot's own distance (camera_rig.tilt_for): pass 2243's host5 at d9 and the old -8 under the
	# map's pitch looked 24 degrees down, the column a thread across the fields.
	_tilt = main.rig.tilt_for(Data.num("army", "camera.pitch", 38.0), maxf(_dist, main.rig.min_distance)) if main.rig else 0.0
	# The spike's own lens (it fells the trees in its way): never for a battle side, which frames nothing.
	_yaw_line = _lens_yaw(_field, _face + Data.num("army", "camera.quarter", 0.4)) if battle.is_empty() else _face
	_yaw = _yaw_line
	_focus = _middle()
	if shape != "line" and battle.is_empty():
		var mid := _at(maxf(0.0, _cum[_cum.size() - 1] - Data.num("army", "march.lead", 5.0) - Formation.column_length(_regiments) * 0.5))
		var ahead := _at(_cum[_cum.size() - 1]) - mid
		_yaw_march = _lens_yaw(mid, atan2(ahead.x, ahead.z) + Data.num("army", "camera.marchQuarter", 0.9))
		_yaw = _yaw_march
	elif on_road:  # war's muster: ahead of the column, a little off its line, looking back down it (03-army), whatever it does next
		# far enough back for the column to run from the near blocks, each man readable, up the frame into the distance
		# (03-army: low and along the column; g37: from 38 degrees and the whole column's length it sat high and far)
		_dist = maxf(_dist, Formation.column_length(_regiments) * Data.num("army", "camera.musterHold", 0.4))
		_tilt = main.rig.tilt_for(Data.num("army", "camera.musterPitch", 28.0), maxf(_dist, main.rig.min_distance)) if main.rig else 0.0
		# Ahead of the column, looking back down it with the town behind (03-army: the column comes up the road at the
		# lens, the castle on the far hill; g40 muster: from behind it at the gate the lens looked over the castle's
		# roofs and the column was out of shot).
		_yaw_march = _lens_yaw(_middle(), _face + Data.num("army", "camera.musterOff", 0.5))
		_yaw_line = _yaw_march
		_yaw = _yaw_march
	var roles := {}
	for r in _regiments:
		roles[r["role"]] = int(roles.get(r["role"], 0)) + 1
	if not battle.get("quiet", false):
		print("ARMY mustered men=%d regiments=%d %s host=%d shape=%s by %s at %s, line at %s facing %.2f, road in %.1f units" % [_men(), _regiments.size(), str(roles), host_id, shape,
		String(seat.get("name", "?")), str(town), str(_field), _face, _cum[_cum.size() - 1] if not _cum.is_empty() else 0.0])
	PerfTools.add("army.raise.form", Time.get_ticks_usec() - t_raise)  # its share of the frame (GOC_PERF_PROBE)
	_hold = battle.is_empty()  # the camera on the army itself, at the shot's own --dist, for the whole take (a test aid); a battle frames itself
	mustered = true
	raised.emit()
	if battle.has("out_to"):  # war: formed at its seat a while, then out along the roads (march_out)
		await get_tree().create_timer(Data.num("army", "march.form", 6.0), false).timeout
		march_out(battle["out_to"])


## Waits, frame by frame, until the frame's staging pot has room for the next piece of the raise (ViewTier.spend_ok,
## the one budget every staged loop draws on); false when the host was taken away meanwhile.
func _budget() -> bool:
	while not ViewTier.spend_ok(&"army.raise"):
		await get_tree().process_frame
		if not is_inside_tree():
			return false
	return is_inside_tree()


## March out (READY.md line 3, war; casebook, War and sieges: "The march feeds the battle"): the host formed in line
## at its seat turns into column and goes out along the roads to `to` (roads.route: the realm's road graph, Godot's
## AStar3D), in column.order at its slowest regiment's pace. Each regiment turns into column and leaves once the one
## ahead has gone its column's length up the road, follows it by its Mover on the realm's navigation (off the
## muster's ground), and halts at its own place in the column at the road's end; the host is gone march.linger
## seconds after the last halts. It marches on along the way it formed on (_form_on_way: its _path runs to `to`).
func march_out(_to: Vector3) -> void:
	_goal = "column"
	_out = true
	var first := -1.0
	for r in Formation.column_order(_regiments):
		first = float(r["off"]) if first < 0.0 else first
		r["leave"] = (float(r["off"]) - first) / maxf(float(r["speed"]), 0.01)
		r["state"] = "out"
		Mover.of(r["node"]).fights(false)


## Where a host bound for `at` stands: outside the walls of any town whose ground `at` lies in (Mac: "it makes no
## sense for it to be inside"; Total War's army camped beside a settlement, never in its streets), its town's walls
## or else its reach (towns.gd root metas town_wall, reach) plus army.json camp.outside plus `beyond` further out, on the side it comes from
## (`from`), turned round the walls to the nearest dry land; anywhere else `at` itself.
func _outside_walls(at: Vector3, from: Vector3, beyond := 0.0) -> Vector3:
	var towns: Node = main.get("towns")
	if towns == null:
		return at
	for id in towns.towns:
		var root: Node3D = towns.towns[id]["node"]
		if not is_instance_valid(root):
			continue
		var c := root.global_position
		# Out past its walls where it has them (towns.gd's plan, meta town_wall: every curtain bay), else its reach (Mac:
		# a host stood in Kingsmere's square, its walls further out than the town's reach).
		var r := float(root.get_meta("reach", 3.0))
		var plan: Variant = (root.get_meta("town_wall") if root.has_meta("town_wall") else null)
		if plan is Dictionary:
			for bay in (plan as Dictionary).get("bays", []):
				var w := root.to_global(bay[0] as Vector3)
				r = maxf(r, Vector2(w.x - c.x, w.z - c.z).length())
		r += Data.num("army", "camp.outside", 1.5)
		if Vector2(at.x - c.x, at.z - c.z).length() >= r:
			continue
		r += beyond
		var way := Vector2(from.x - c.x, from.z - c.z)
		var base := atan2(way.x, way.y) if way.length() > 0.01 else 0.0
		for k in 13:  # its own side first, then a twelfth of the way round either side in turn
			var a := base + ceili(k / 2.0) * (TAU / 12.0) * (1.0 if k % 2 == 1 else -1.0)
			var p := Vector3(c.x + sin(a) * r, 0, c.z + cos(a) * r)
			if Footing.on_land(p):
				p.y = main.terrain.height_at(p.x, p.z)
				return p
		return at
	return at


## A host in the field stands in column with its head on its lead company's tile, facing `yaw`, closed up behind it
## (03-army: a column of regiments, each under its banner), halted and at ease.
func _stand_on_tile(at: Vector3, yaw: float) -> void:
	_stood = [at, yaw]  # where it was told to stand: stood again if a town rises round it (town_stood)
	var tail := _baggage_tail() + 1.0
	_unclaim()  # the whole column stands anew: its old ground is no one's
	# At a town: the whole column outside its walls, its head a column's length further out, facing away from the town
	# (Mac: the head stood outside, its tail ran back through the gate into the square).
	var out := _outside_walls(at, at - Vector3(sin(yaw), 0, cos(yaw)), tail + _column_half() * 2.0)
	if out != at:
		yaw = atan2(out.x - at.x, out.z - at.z)
		at = out
	at = Footing.nearest_clear(at, _column_half(), Footing.REACH)
	yaw = _dry_yaw(at, yaw, tail)
	var dir := Vector3(sin(yaw), 0, cos(yaw))
	_path = PackedVector3Array([_ground_at(at - dir * tail), _ground_at(at)])
	_cum = PackedFloat32Array([0.0, _path[0].distance_to(_path[1])])
	_field = _path[1]
	_face = yaw
	_goal = "column"
	for r in Formation.column_order(_regiments):
		r["s"] = _cum[1] - float(r["off"])
		_set_down(r, "column", _at(r["s"]), yaw)
		r["state"] = "halt"
		_clips(r, "rest")
	for c in _baggage:
		c["s"] = _cum[1] - float(c["off"])
		(c["node"] as Node3D).global_position = _at(c["s"])
		(c["node"] as Node3D).rotation.y = yaw
		_tend(c["carter"], c["node"])  # set down halted: its carter at work from the first


## Half a column's width on the march, at its widest (its regiments' column shapes, formations.json's march template).
func _column_half() -> float:
	var half := 0.0
	for r in _regiments:
		half = maxf(half, float((r["column"] as Dictionary).get("w", 0.0)) * 0.5)
	return half


## A heading for a column standing with its head at `at` whose every regiment stands clear (Mac 2026-11-15: a
## coastal host stood out over the sea, another through a cottage, another into a castle's wall): `yaw` when every
## regiment's whole block is clear, else of field.turns bearings round it the one nearest `yaw` with the most
## regiments clear (_clear_at: each block's full rectangle, ground.gd is_clear; it may stand on a road or a field).
func _dry_yaw(at: Vector3, yaw: float, _tail: float) -> float:
	var turns := int(Data.num("battle", "field.turns", 12))
	var order := Formation.column_order(_regiments)
	var best := yaw
	var most := -1
	for i in turns:
		var a := yaw + TAU * float((i + 1) / 2) / turns * (1.0 if i % 2 == 1 else -1.0)
		var fwd := Vector3(sin(a), 0, cos(a))
		var right := Vector3(cos(a), 0, -sin(a))
		var clear := 0
		for r in order:
			var c: Dictionary = r.get("column", {})
			var w := float(c.get("w", r.get("w", 0.5)))
			var dd := float(c.get("d", r.get("d", 0.5)))
			if _clear_at(at - fwd * float(r["off"]), right, fwd, w, dd, [], false):
				clear += 1
		if clear > most:
			most = clear
			best = a
		if clear == order.size():
			break
	return best


## The way a field host faces: toward where its order sends it, else the way it last marched, else north.
func _bound_yaw(h: Dictionary, at: Vector3) -> float:
	var o: Variant = h.get("order")
	if o is Dictionary and (o as Dictionary).get("x") != null and (o as Dictionary).get("y") != null:
		var to: Vector3 = main.terrain.world_pos(float(o["x"]), float(o["y"]))
		if Vector2(to.x - at.x, to.z - at.z).length() > 0.01:
			return atan2(to.x - at.x, to.z - at.z)
	return _face


## Freeciv moved a host in the field (units.gd sync): its column marches to `to` along the realm's roads (roads.route,
## else over the land), the regiments behind following the head's trail, each by its Mover at the pace that brings
## the head there within the season (as a company's figure keeps it: never seasons behind its company), and halts
## closed up behind it, in column.order.
func march_to(to: Vector3) -> void:
	_stood = []  # on the march: no longer standing where it was told
	_strike_camp()
	if not mustered:
		_pending = to
		return
	var order := Formation.column_order(_regiments)
	_held.clear()  # on the march: where its blocks stood is theirs no longer (their claims go with them, _settle)
	var trail := PackedVector3Array()
	for i in range(_baggage.size() - 1, -1, -1):  # the baggage at the very tail
		trail.append(_ground_at((_baggage[i]["node"] as Node3D).global_position))
	for i in range(order.size() - 1, -1, -1):  # tail to head: the way the column already stands
		trail.append(_ground_at((order[i]["node"] as Node3D).global_position))
	var head: Vector3 = trail[trail.size() - 1]
	to = _outside_walls(to, head)
	_path = trail
	_path.append_array(_onward(head, to))
	_path = _dry(_path, trail.size())
	_cum = PackedFloat32Array([0.0])
	for j in range(1, _path.size()):
		_cum.append(_cum[j - 1] + _path[j].distance_to(_path[j - 1]))
	var ahead := _cum[_cum.size() - 1] - _cum[trail.size() - 1]
	if ahead < 0.05:
		return  # already there
	var slowest := INF
	for r in order:
		slowest = minf(slowest, Data.num("army", "march.speed", 0.16) * float(_unit(String(r["unit"])).get("speed", 1.0)))
	var pace := maxf(slowest, ahead / maxf(2.0, Awareness.season_seconds * 0.9))
	_field = _path[_path.size() - 1]  # where it can stand: `to`, or the shore where the water stops it
	_goal = "column"
	for r in order:
		r["s"] = _along((r["node"] as Node3D).global_position)
		r["speed"] = pace
		_clips(r, "walk")
		_march(r)
	for c in _baggage:
		c["s"] = _along((c["node"] as Node3D).global_position)
		_cart_on(c, pace)
	_scouts_ahead(_heading(_cum[_cum.size() - 1]))


## A host takes ship (units.gd field_hosts: the bridge has it aboard the hulls the crown raised; 08-reinforce, the
## column marching down to the ship, men on the deck): its regiments file to the hulls in column order, one every
## deck.file seconds, each walking down to its hull by its Mover, and once there it stands on the deck as a small
## packed block (the "deck" layout, its length along the hull), a child of the hull so it sails with it. Shared out
## over the hulls in turn, each hull's regiments spaced along its deck (deck.length). Ashore again, units.gd raises the
## host's column afresh where it lands.
func board(hulls: Array) -> void:
	if not mustered:
		_pending_hulls = hulls
		return
	if _aboard or hulls.is_empty():
		return
	_aboard = true
	_strike_camp()
	for sc in _scouts:  # the scouts ride home: the host sails without them
		if is_instance_valid(sc):
			(sc as Node3D).queue_free()
	_scouts.clear()
	for c in _baggage:  # the baggage stays ashore: the carts go back to the seat, out of the picture
		(c["node"] as Node3D).queue_free()
	_baggage.clear()
	var order := Formation.column_order(_regiments)
	var per := ceili(float(order.size()) / hulls.size())
	var length := Data.num("army", "deck.length", 1.1)
	for i in order.size():
		var r: Dictionary = order[i]
		var hull: Node3D = hulls[i % hulls.size()]
		var slot := i / hulls.size()
		var along := (float(slot) - (per - 1) * 0.5) * length / per
		r["state"] = "board"
		var at: Vector3 = (r["node"] as Node3D).global_position
		if not Footing.on_land(at):
			_on_deck(r, hull, along)  # already at sea when first drawn: on the deck at once (g11: a host raised aboard stood under the sea)
			continue
		# Down to the water's edge toward its hull, by its Mover, then aboard (never walking under the sea).
		var edge := at
		for k in 40:
			var p := at.lerp(hull.global_position, (k + 1) / 40.0)
			if not Footing.on_land(p):
				break
			edge = p
		var mo: Node = Mover.of(r["node"]).fights(false)
		mo.speed = Data.num("army", "march.speed", 0.16)
		Later.after(hull, i * Data.num("army", "deck.file", 1.5), func():
			if not is_instance_valid(hull) or not is_instance_valid(r["node"]):
				return
			_clips(r, "walk")
			mo.follow(PackedVector3Array([(r["node"] as Node3D).global_position, edge]), func(): _on_deck(r, hull, along)))


## Gone (ashore, or the host disbanded): its regiments on a hull's deck go with it, since they are the hull's children.
func _exit_tree() -> void:
	for r in _regiments:
		Footing.release(_claim_id(r))
		var n: Variant = r.get("node")
		if n != null and is_instance_valid(n) and not is_ancestor_of(n):
			(n as Node).queue_free()


## A field host's order now (units.gd each sync: /world hosts[].order, null at ease): under one in army.json camp.when
## it pitches its camp once its column has halted (_process); under any other it strikes it.
func order_now(o: Variant) -> void:
	_order_kind = String((o as Dictionary).get("kind", "")) if o is Dictionary else ""
	if not _camps():
		_strike_camp()


## A field host's hunger now (units.gd each sync: /world hosts[].stragglers, bridge hosts.js supply: the share of its
## men out of the line as its supply runs out; The march feeds the battle, Bannerlord's and Total War's attrition): in
## each regiment that share of its men, the rearmost first, trail behind and wide of their places (army.json
## stragglers: back, across, in world units), each always the same man, so a hungry column frays at its tail; and
## while it is hungry (hosts[].hungry) its camp's men huddle at more fires (army_camp.gd, army.json camp.hungry).
var _stragglers := 0.0
var _hunger_was := {}  # the last word on its hunger while it was still being raised (_ready tells it once raised)

func hunger_now(h: Dictionary) -> void:
	if not mustered:
		_hunger_was = h
		return
	if bool(h.get("hungry", false)) != _hungry:
		_hungry = not _hungry
		_strike_camp()  # pitched again for it (_process): a hungry camp huddles at its fires
	var share := clampf(float(h.get("stragglers", 0.0)), 0.0, 0.5)
	if absf(share - _stragglers) < 0.01:
		return
	_stragglers = share
	var k: Dictionary = Data.value("army", "stragglers", {})
	for r in _regiments:
		var at: PackedVector3Array = r["local"]
		var order := range(at.size())
		order.sort_custom(func(a, b): return at[a].z < at[b].z)  # the rearmost first (the front is +z)
		var lag := {}
		var rng := RandomNumberGenerator.new()
		rng.seed = int(r["id"]) * 31 + 7
		for i in int(at.size() * share):
			lag[order[i]] = Vector3(rng.randf_range(-1.0, 1.0) * float(k.get("across", 0.08)), 0.0, -rng.randf_range(0.2, 1.0) * float(k.get("back", 0.6)))
		r["lag"] = lag
		_dress(r)


func _camps() -> bool:
	return (Data.value("army", "camp", {}).get("when", ["hold", ""]) as Array).has(_order_kind)


## Its camp pitched beside its halted column, its right side (army_camp.gd), once.
func _pitch_camp() -> void:
	var scenes: Node = main.get("scenes")
	if scenes == null or _regiments.is_empty():
		return
	var length := Formation.column_length(_regiments)
	var mid_s := _halt_head() - length * 0.5
	_camp = ArmyCamp.new()
	add_child(_camp)
	_camp.pitch(scenes, _at(mid_s), _heading(mid_s), length, 1.0, _regiments[0]["colour"], _regiments[0].get("house", {}), _rng, _hungry)


func _strike_camp() -> void:
	if _camp and is_instance_valid(_camp):
		_camp.queue_free()
	_camp = null


## A host in the field's horsemen out ahead of it (Age of Empires' scout cavalry, Warcraft III's riders ahead of the
## column; casebook War and sieges, The march feeds the battle): army.json scouts: count riders in the house's colour,
## standing ahead of the column's head on its tile; on each march they ride on by their Movers (the realm's
## navigation) to ahead of where it will halt, faster than it, and wait there.
func _raise_scouts(at: Vector3, yaw: float) -> void:
	var k: Dictionary = Data.value("army", "scouts", {})
	var scenes: Node = main.get("scenes")
	if scenes == null or _regiments.is_empty():
		return
	var col: Color = _regiments[0]["colour"]
	for i in int(k.get("count", 2)):
		var horse: Node3D = Horse.new(_rng.randi() % Horse.COATS.size())
		horse.name = "Scout"
		var rider: Node3D = scenes.people.make(_rng, "soldier", col, "adult")
		horse.mount(rider)
		add_child(horse)
		var mo: Node = Mover.of(horse)
		mo.clip = ""  # the horse keeps its own gaits
		mo.turn_rate = 3.0
		_scouts.append(horse)
	_place_scouts(at, yaw, false)


## Each scout's spot ahead of `head` facing `yaw` (army.json scouts.ahead, spread across): put there, or ridden there.
func _place_scouts(head: Vector3, yaw: float, ride: bool) -> void:
	var k: Dictionary = Data.value("army", "scouts", {})
	var fwd := Vector3(sin(yaw), 0, cos(yaw))
	var right := Vector3(cos(yaw), 0, -sin(yaw))
	for i in _scouts.size():
		var h: Node3D = _scouts[i]
		if not is_instance_valid(h):
			continue
		var across := (i - (_scouts.size() - 1) * 0.5) * float(k.get("spread", 0.25))
		var spot := _ground_at(head + fwd * float(k.get("ahead", 0.9)) + right * across)
		if ride:
			var mo: Node = Mover.of(h)
			mo.speed = float(k.get("pace", 0.3))
			mo.go(spot)
		else:
			h.global_position = spot
			h.rotation.y = yaw


func _scouts_ahead(yaw: float) -> void:
	_place_scouts(_at(_halt_head()), yaw, true)


## A host in the field's baggage train (03-army; Age of Empires' and Total War's columns: the carts behind the men):
## army.json baggage: one horse and cart (scenes.cart) for every per_regiments regiments, at most `most`, `gap`
## apart behind the column's tail. They march its trail by their Movers at the column's pace and halt behind it.
## One cart a turn of the frame budget (ViewTier.spend_ok): four in one frame were army.raise.baggage 352 ms.
## False when the host was taken away meanwhile.
func _raise_baggage() -> bool:
	var k: Dictionary = Data.value("army", "baggage", {})
	var scenes: Node = main.get("scenes")
	if scenes == null or not scenes.has_method("cart"):
		return true
	var n := mini(int(k.get("most", 4)), ceili(float(_regiments.size()) / maxf(1.0, float(k.get("per_regiments", 3)))))
	var tail := Formation.column_length(_regiments)
	for i in n:
		if not await _budget():
			return false
		var t0 := Time.get_ticks_usec()
		var col: Color = _regiments[0]["colour"] if not _regiments.is_empty() else Color.GRAY
		var cart: Node3D = scenes.cart(_rng, col)  # its carter in the house's colour
		var flag := Heraldry.standard(_regiments[0].get("house", {}) if not _regiments.is_empty() else {}, col, float(k.get("flag", 0.16)))
		flag.position = Vector3(0.025, 0.03, -0.07)  # at the wagon's tail: the house's pennant over its baggage (WC3's worn colour)
		cart.add_child(flag)
		add_child(cart)
		var mo: Node = Mover.of(cart)  # the realm's navigation, as the regiments
		mo.clip = ""
		mo.turn_rate = 2.0
		_baggage.append({"node": cart, "carter": cart.get_meta("carter"), "off": tail + float(k.get("gap", 0.35)) * (i + 1), "s": 0.0})
		PerfTools.add("army.raise.baggage", Time.get_ticks_usec() - t0)
	return await _budget()


## How far behind the column's head its last cart stands (the column's own length with no baggage).
func _baggage_tail() -> float:
	return float(_baggage.back()["off"]) if not _baggage.is_empty() else Formation.column_length(_regiments)


## A cart marches the column's trail to its place behind the halted column, its carter walking, then stands.
func _cart_on(c: Dictionary, pace: float) -> void:
	var end := _halt_head() - float(c["off"])
	var way := PackedVector3Array()
	for i in _path.size():
		if _cum[i] > float(c["s"]) + 0.01 and _cum[i] < end - 0.01:
			way.append(_path[i])
	way.append(_at(end))
	var people: Node = main.scenes.people
	people.play(c["carter"], "Walk", 1.0)
	var mo: Node = Mover.of(c["node"])
	mo.speed = pace
	mo.follow(way, func():
		c["s"] = end
		_tend(c["carter"], c["node"]))


## A carter at a halt tends his horse and his load (army.json baggage.halt: clips, a turn each every [least, most]
## seconds) while his cart stands. Stood in one pose for good, he was the square's longest statue (motion probe, Mac
## 2026-11-17: 30 s). Ends when his cart moves on (it walks again) or is gone.
func _tend(carter: Variant, cart: Node3D) -> void:
	if not is_instance_valid(carter) or not is_instance_valid(cart) or Mover.of(cart).moving():
		return
	var k: Dictionary = Data.value("army", "baggage.halt", {})
	var clips: Array = k.get("clips", ["Idle"])
	var every: Array = k.get("every", [3.0, 6.0])
	main.scenes.people.play(carter, String(clips[_rng.randi() % clips.size()]), 1.0)
	Later.after(carter, _rng.randf_range(float(every[0]), float(every[1])), func(): _tend(carter, cart))


## A regiment come to its hull: on the deck as a packed block, a child of the hull (it sails with it), at ease.
func _on_deck(r: Dictionary, hull: Node3D, along: float) -> void:
	if not is_instance_valid(hull):
		return
	var node: Node3D = r["node"]
	node.reparent(hull, false)
	# The deck over the hull's base, which units.gd ship_body sinks by map.ship_sink under the holder (the waterline).
	node.position = Vector3(0.0, (Data.num("army", "deck.y_m", 2.2) - Data.num("army", "map.ship_sink", 1.2)) * preload("res://scripts/world_units.gd").M, along)
	node.rotation = Vector3.ZERO  # the hull's length runs along the holder's z, its bow forward (units.gd ship_body)
	_shape(r, "deck")
	r["state"] = "halt"
	_clips(r, "rest")


## Where a host raised for war is in its march (the film's muster step waits on it): forming (its regiments not yet
## raised and placed), formed (in line at its seat), out (marching out along the road), halted (every regiment at
## its place at the road's end; gone march.linger later).
func march_phase() -> String:
	if not mustered:
		return "forming"
	if not _out:
		return "formed"
	return "halted" if _regiments.all(func(r): return r["state"] == "halt") else "out"


# --- The command hooks (the command card calls these; nothing in play does yet) -------------------------

## The host's regiments as the command card shows them: [{id, host, unit, role, glyph, men, strength, colour,
## shape, at, selected, commander}].
func regiments() -> Array:
	var out: Array = []
	for r in _regiments:
		out.append({"id": r["id"], "host": host_id, "unit": r["unit"], "role": r["role"], "glyph": r["glyph"], "men": r["men"],
			"strength": r["strength"], "colour": r["colour"], "shape": r["shape"], "at": (r["node"] as Node3D).global_position,
			"selected": r["selected"], "commander": is_same(r, _commander)})
	return out


## Selects one regiment (its ground rectangle and its banner's glow); the others are let go. False when no
## regiment has that id.
func select(regiment_id: int) -> bool:
	if not _by_id.has(regiment_id):
		return false
	for r in _regiments:
		_mark(r, r["id"] == regiment_id)
	selection_changed.emit([regiment_id])
	return true


## The whole host, as a click on its standard selects it.
func select_all() -> void:
	for r in _regiments:
		_mark(r, true)
	selection_changed.emit(_regiments.map(func(r): return r["id"]))


func deselect() -> void:
	for r in _regiments:
		_mark(r, false)
	selection_changed.emit([])


## The command card's selected host changed (host_command.gd select): this host is marked whole when it is the one,
## let go otherwise ({} for none).
func select_host(h: Dictionary) -> void:
	if not h.is_empty() and int(h.get("id", -1)) == host_id:
		select_all()
	else:
		deselect()


## A regiment's strength (0..1: its men left over its full muster), shown as its banner's pips.
func set_strength(regiment_id: int, share: float) -> void:
	if _by_id.has(regiment_id):
		var r: Dictionary = _by_id[regiment_id]
		r["strength"] = clampf(share, 0.0, 1.0)
		banners.strength(r)


## The shape the game wants: "line" (each regiment marches to its place at the muster and turns into line),
## or "column" (each regiment closes up into column where it stands).
func set_shape(shape: String) -> void:
	_goal = "column" if shape == "column" else "line"
	for r in _regiments:
		if _goal == "line" and r["state"] in ["halt", "rest"] and r["shape"] == "column":
			_deploy(r)
		elif _goal == "column" and r["shape"] == "line" and r["state"] == "rest":
			_reform(r, "column")
		elif r["state"] == "road":
			r["s"] = _along((r["node"] as Node3D).global_position)
			_march(r)  # its end on the road changes with the order


# --- For a battle (army_field.gd gives the regiments their minds; the host draws them) ---------------------

## The regiments themselves (their state is "battle" while the battle has them: the spike leaves them be).
func rows() -> Array:
	return _regiments


func field() -> Vector3:
	return _field


## The whole line stands again at `at`, facing `face` (army_field.gd turns a battle to fit the ground), formed.
func stand_at(at: Vector3, face: float) -> void:
	_field = _ground_at(at)
	_face = face
	_take_field(_extent)
	for r in _regiments:
		_stand_in_line(r)
	banners.place()


## Whether a line of the given width and depth, its middle at `at` facing `face`, stands on ground fit for men
## (the same test as the muster's): the share of a grid of cells over it that do.
func ground_share(at: Vector3, face: float, extent: Vector2) -> float:
	var pitch := Data.num("army", "muster.cell", 2.0)
	var fwd := Vector3(sin(face), 0, cos(face))
	var right := Vector3(cos(face), 0, -sin(face))
	var nx := maxi(1, int(ceil(extent.x / pitch)) + 1)
	var nz := maxi(1, int(ceil(extent.y / pitch)) + 1)
	var ok := 0
	for i in nx:
		for j in nz:
			if _ground(at + right * (float(i) - (nx - 1) * 0.5) * pitch + fwd * (float(j) - (nz - 1) * 0.5) * pitch, pitch * 0.9):
				ok += 1
	return float(ok) / float(nx * nz)


func extent() -> Vector2:
	return _extent


func facing() -> float:
	return _face


## A regiment turned where it stands (an about-turn, a wheel in place): no travel, so no Mover.
func turn(r: Dictionary, yaw: float) -> void:
	r["yaw"] = yaw
	(r["node"] as Node3D).rotation.y = yaw


func dress(r: Dictionary) -> void:
	_dress(r)


## Every man of a regiment plays a role's clip (walk, rest, ready, attack...).
func play(r: Dictionary, role: String) -> void:
	_clips(r, role)


## The host answers the King's order (host_command.gd, the bridge took it; Warcraft III's unit that answers every
## command, every action gets a reaction): each regiment standing at ease raises its battlecry (army.json ack: role,
## for s seconds, a little out of step), then stands at ease again. A marching one keeps marching.
func ack() -> void:
	var k: Dictionary = Data.value("army", "ack", {})
	for r in _regiments:
		if not String(r.get("state", "")) in ["halt", "rest"]:
			continue
		var hold := float(k.get("s", 1.8)) * _rng.randf_range(0.85, 1.15)
		r["fidget"] = hold  # no man fidgets through it
		play(r, String(k.get("role", "cheer")))
		get_tree().create_timer(hold, false).timeout.connect(func():
			if is_instance_valid(self) and String(r.get("state", "")) in ["halt", "rest"]:
				play(r, "idle"))


func track(r: Dictionary, role: String) -> int:
	return _track(r, role)


## Its banner wavers (0 steady .. 1 about to break; army_banner.gdshader's waver).
func waver(r: Dictionary, w: float) -> void:
	banners.waver(r, w)


# --- Raising the host -------------------------------------------------------------------------------------

## The crown's largest host from /world (bridge/hosts.js), a regiment per company: [{id, unit, men, strength}].
## The way a host's order says its line should face (READY.md line 8: the command card's drag to face; /world
## hosts[i].order.face, a yaw like node.rotation.y), or NAN when its order gives none.
static func order_face(h: Dictionary) -> float:
	var o: Variant = h.get("order")
	var f: Variant = (o as Dictionary).get("face") if o is Dictionary else null
	return float(f) if f is float or f is int else NAN


func _from_world() -> Array:
	var hosts: Array = (_store().hosts() if _store() != null else [])
	if hosts.is_empty() and not battle.has("host"):
		return []
	var h: Dictionary = battle["host"] if battle.has("host") else hosts[0]  # a field host its own; else the largest (the bridge sorts them)
	host_id = int(h.get("id", 0))
	_order_face = order_face(h)
	var types := {}
	for u in _rec("units", []):
		types[int(u.get("id", -1))] = u
	var each := float(h.get("men", 0)) / maxf(1.0, float(h.get("companies", 1)))
	var full := Data.num("army", "hpFull", 10.0)
	var out: Array = []
	for uid in h.get("units", []):
		var u: Dictionary = types.get(int(uid), {})
		var unit := _unit_for(String(u.get("type", "")))
		var hp: float = float(u.get("hp", full)) if u.get("hp") != null else full
		out.append({"id": int(uid), "unit": unit, "men": int(clampf(each, 100.0, 200.0)), "strength": clampf(hp / full, 0.05, 1.0)})
	return out


## A made-up host of about `count` men, its regiments shared out among the units by their share (largest
## remainder), with negative ids.
func _made_up(count: int) -> Array:
	var units: Dictionary = Data.value("army", "units", {})
	var mean := 0.0
	var total := 0.0
	for k in units:
		mean += float(units[k].get("share", 0.0)) * float(units[k].get("men", 150))
		total += float(units[k].get("share", 0.0))
	mean = mean / total if total > 0.0 else 150.0
	var n := maxi(1, roundi(count / mean))
	var counts := {}
	var rest: Array = []
	var given := 0
	for k in units:
		var want := n * float(units[k].get("share", 0.0)) / maxf(total, 0.001)
		counts[k] = int(floor(want))
		given += int(counts[k])
		rest.append([want - floor(want), k])
	rest.sort_custom(func(a, b): return a[0] > b[0])
	for i in n - given:
		counts[rest[i % rest.size()][1]] += 1
	var low_high: Array = Data.value("army", "spike.strength", [1.0, 1.0])
	var out: Array = []
	for k in units:
		for i in int(counts[k]):
			out.append({"id": -(out.size() + 1), "unit": String(k), "men": int(units[k].get("men", 150)), "strength": _rng.randf_range(float(low_high[0]), float(low_high[1]))})
	return out


## A regiment's spec for a company of a Freeciv type, of `count` men (army_field.gd sizes a battle's sides).
func spec_for(kind: String, count: int, id: int) -> Dictionary:
	return {"id": id, "unit": _unit_for(kind), "men": count, "strength": 1.0}


## The unit a Freeciv type raises (data/army.json units.<name>.freeciv), else fallbackUnit.
func _unit_for(kind: String) -> String:
	var units: Dictionary = Data.value("army", "units", {})
	for k in units:
		if (units[k].get("freeciv", []) as Array).has(kind):
			return String(k)
	return String(Data.value("army", "fallbackUnit", "men_at_arms"))


## One drawn soldier stands for this many men (data/army.json drawPerMan: 0.1, one figure for ten; Mac: fewer and
## further apart). Every regiment's figures come from here (_regiment); its men, the number the player reads, stay
## its full strength.
## One number everywhere, the map's hosts and the battle's alike (Mac 2026-11-16: "the same stuff everywhere ... no
## hacks"; three a company "doesn't even seem like a battle").
static func ratio() -> float:
	return clampf(Data.num("army", "drawPerMan", 0.1), 0.001, 1.0)


## How many figures a regiment of `men` draws: army.json figureFloor, so every regiment reads as a formed block, and
## one for every 1 / ratio() men above it (drawPerMan, Mac's), so a bigger regiment still looks bigger. The plate and
## the card show its real men.
static func figures(men: int) -> int:
	return int(Data.num("army", "figureFloor", 0.0)) + maxi(1, ceili(men * ratio() - 0.0001))


## crown (every regiment in the crown's colour and arms) or houses (each its house's): data/army.json colours, or
## --army-colours=houses|crown for a per-house shot.
static func colour_mode() -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--army-colours="):
			return a.substr(15)
	return String(Data.value("army", "colours", "crown"))


## A unit's row, with its mesh's fields under it (meshes.<asset>) and its own over them.
## The files a host of `specs` (its regiments: army_field.gd's or made up) is made from: each regiment's baked
## soldier (army_visual.gd uses, by its unit's row), the scouts' ridden horses and the baggage carts' and camp's
## horses, the scouts and camp's sitters (soldiers) and the carters (peasants), and the camp's canvas (camp_kit.gd
## cloth: the props kit's banner). Their moves hold nothing in hand.
const CAMP_CLOTH := "res://assets/props/Banner_1.gltf"
static func uses(specs: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for spec in specs:
		var row := _unit(String((spec as Dictionary).get("unit", "")))
		for p in Visual.uses(String(row["asset"]), row):
			if not out.has(p):
				out.append(p)
	out.append_array(Horse.uses(true))
	out.append_array(preload("res://scripts/people.gd").uses(["soldier", "peasant"]))
	out.append(CAMP_CLOTH)
	return out


static func _unit(name: String) -> Dictionary:
	var row: Dictionary = (Data.value("army", "units", {}) as Dictionary).get(name, {})
	var asset := String(row.get("asset", KNIGHT))  # the baked soldier this kind wears
	var out: Dictionary = ((Data.value("army", "meshes", {}) as Dictionary).get(asset, {}) as Dictionary).duplicate(true)
	for k in row:
		if k == "tracks" and out.has("tracks"):
			(out["tracks"] as Dictionary).merge(row[k], true)
		else:
			out[k] = row[k]
	out["asset"] = asset
	return out


## The figures a regiment of spec's men draws (figures(): one for every 1 / ratio() men). A host of another kind
## answers its own (field_host.gd: a battle's).
func _drawn(spec: Dictionary) -> int:
	return figures(int(spec["men"]))


## A regiment's room (its sf and sr, its unit's spacing, set by _regiment); a host of another kind sets its own.
func _room(_r: Dictionary) -> void:
	pass


## The formation template a regiment stands in on the field (formations.json field.<role>).
func _line_form(r: Dictionary) -> String:
	return Formation.field_form(r["role"])


## The gaps between its regiments in its line (across, between rows; negative: army.json gap and line.rowGap).
func _packed() -> Vector2:
	return Vector2(-1.0, -1.0)


## One regiment: its node (at its middle, on the ground), its men (one VAT draw), its banner, its ground
## rectangle and its far block. Its men keep who they are (turn, size) through every shape.
func _regiment(spec: Dictionary, colour: Color, house: Dictionary = {}) -> Dictionary:
	var row := _unit(String(spec["unit"]))
	var kit := Visual.soldier(String(row["asset"]), row, battle.get("quiet", false))
	if kit.is_empty():
		return {}
	var count := _drawn(spec)
	var node := Node3D.new()
	add_child(node)
	# Its banner's own field, value and hue; in a battle the side's worn tone where two sides would read alike
	# (army_field.gd apart, Mac is colour-blind).
	var worn: Color = spec.get("worn", battle.get("worn", Heraldry.field_colour(house, colour) if not house.is_empty() else colour))  # an allied army on the side: its own house's (army_field.gd)
	var vat: Variant = _troop_draw(node, kit, count, worn, house, row.get("cloth", {}))  # a kind in plain cloth, its house's colour on a band (the levy)
	var blots := _blots(count, kit, node)
	var turn := Data.num("army", "jitter.turn", 0.18)
	var size := Data.num("army", "jitter.size", 0.06)
	var yaws := PackedFloat32Array()
	var sizes := PackedFloat32Array()
	for s in count:
		yaws.append(_rng.randf_range(-turn, turn))
		sizes.append(_rng.randf_range(1.0 - size, 1.0 + size))
	var spacing: Dictionary = row.get("spacing", {})
	var r := {"id": int(spec["id"]), "unit": String(spec["unit"]), "role": String(row.get("role", "melee")), "glyph": String(row.get("glyph", "sword")),
		"men": int(spec["men"]), "figures": count, "strength": float(spec.get("strength", 1.0)), "colour": colour, "node": node, "vat": vat, "blots": blots, "kit": kit,
		"tracks": row.get("tracks", {}) if kit["asset"] == row["asset"] else kit["roles"],
		"sf": float(spacing.get("file", Data.num("army", "spacing.file", 0.1))), "sr": float(spacing.get("rank", Data.num("army", "spacing.rank", 0.12))),
		"speed": Data.num("army", "march.speed", 0.16) * float(row.get("speed", 1.0)),
		"yaws": yaws, "sizes": sizes, "local": PackedVector3Array(), "from": PackedVector3Array(), "to": PackedVector3Array(),
		"shape": "line", "state": "rest", "s": 0.0, "off": 0.0, "slot": Vector3.ZERO, "place": Vector2.ZERO, "t": 0.0,
		"fidget": _rng.randf_range(0.5, 3.0), "backs": [], "selected": false, "w": 1.0, "d": 1.0, "house": house, "worn": worn}
	_room(r)
	# Its shapes (data/formations.json): on the field its role's template, on the road the march's, aboard the deck's.
	r["line"] = Formation.layout(r, _line_form(r), _rng)
	r["column"] = Formation.layout(r, String(Data.value("formations", "march", "column")), _rng)
	r["deck"] = Formation.layout(r, String(Data.value("formations", "aboard", "deck")), _rng)
	_wheels(r)
	banners.banner(r)
	_ground_marks(r)
	return r


## A regiment's men drawn: `count` of `kit`'s soldier on `node`, wearing `worn` (its house's colour), `house`'s arms and
## `dress` (army.json units.<kind>.cloth: its band and undyed cloth). A host in the realm draws each regiment by its own
## VAT draw (the plugin's own advice: the VAT material in the Material Override slot, one per regiment, its colour); a
## battle side draws its troops a draw a kit (field_host.gd). Either answers the same calls (count, set_place,
## place_of, custom_of, shown, casts, the clip and fade calls).
func _troop_draw(node: Node3D, kit: Dictionary, count: int, worn: Color, house: Dictionary, dress: Dictionary) -> Variant:
	var vat: VATMultiMeshInstance3D = VAT.new()
	vat.exported_mesh = kit["mesh"]
	var own := (kit["mat"] as ShaderMaterial).duplicate() as ShaderMaterial
	own.set_shader_parameter("team_color", worn)
	Visual.wear_arms(own, house)
	if not dress.is_empty():
		var band: Array = dress.get("band", [-1.0, 9.0])
		own.set_shader_parameter("team_band", Vector2(float(band[0]), float(band[1])))
		own.set_shader_parameter("undyed", Data.colour(dress.get("undyed"), Color(0.52, 0.45, 0.35)))
	vat.material_override = own
	vat.instance_count = count
	vat.rand_anim_offset = true
	vat.vat_animation_tracks = kit["tracks"]
	vat.lod_bias = Data.num("army", "lod.bias", 1.0)
	node.add_child(vat)
	return vat


## Lays every man of a regiment at its current positions (its `local`), with his own turn and size.
func _dress(r: Dictionary) -> void:
	var vat: Variant = r["vat"]
	var tall: float = float(r["kit"].get("tall", Data.num("army", "man", 0.22))) / float(r["kit"]["height"])  # a body's own height (meshes.<dir>.tall: a horse and rider stand taller than a man)
	var at: PackedVector3Array = r["local"]
	var yaws: PackedFloat32Array = r["yaws"]
	var sizes: PackedFloat32Array = r["sizes"]
	var lag: Dictionary = r.get("lag", {})  # stragglers out of the line (hunger_now)
	# Each man on the land at his own spot (Mac 2026-11-15: men half in the ground; the regiment stands at its middle's
	# height, so on a slope its uphill men sank and its downhill men floated). ground.gd height, the one height.
	var node: Node3D = r["node"]
	var xf := node.global_transform if node.is_inside_tree() else Transform3D.IDENTITY
	var marks := PackedVector3Array()  # each man's place in the block (local, on the land): where he walks to (_follow)
	marks.resize(at.size())
	for s in at.size():
		var p: Vector3 = at[s] + lag.get(s, Vector3.ZERO)
		if node.is_inside_tree():
			p.y = Footing.height(xf * Vector3(p.x, 0.0, p.z)) - xf.origin.y
		marks[s] = p
		if not r.has("men_at"):  # not yet walking his own way: stood on his mark at once
			vat.set_place(s, Transform3D(Basis(Vector3.UP, yaws[s]).scaled(Vector3.ONE * tall * sizes[s]), p))
			_blot(r, s, p, xf)
	r["marks"] = marks
	r.erase("span")  # its men's reach worked out again from the new marks (_span)
	r["men_still"] = false  # a new mark (a turn at ease, a reshape): its men go to it
	r["tall_k"] = tall
	r["dressed_at"] = xf.origin
	if node.is_inside_tree() and not r.get("loose", false):
		_claim(r, xf)


## Takes a regiment's shape at once (its men's places, its banner's pips, its rectangle and block fitted).
func _shape(r: Dictionary, shape: String) -> void:
	var l: Dictionary = r[shape]
	r["shape"] = shape
	r["local"] = (l["at"] as PackedVector3Array).duplicate()
	r["w"] = l["w"]
	r["d"] = l["d"]
	_dress(r)
	_fit(r)
	_bear(r)


## A formed block turns to face its way before it walks (formations.json wheel; 0 A.D.'s MaxTurningAngle): its Mover
## wheels it on the spot and never crabs sideways or backs, and a turn wider than wheel.most about-faces its men.
func _wheels(r: Dictionary) -> void:
	var w: Dictionary = Data.value("formations", "wheel", {})
	var mo: Node = Mover.of(r["node"])
	mo.wheel = float(w.get("rate", 0.9))
	mo.wheel_slide = float(w.get("slide", 0.35))
	mo.wheel_near = float(w.get("near", 0.3))
	mo.wheel_most = float(w.get("most", 2.2))
	mo.about = func(): _about(r)


## Its men about-face where they stand (a turn wider than wheel.most): the regiment's front turns half round and
## every man keeps his ground, the rear rank now the front; its shapes turn with it, so it forms again in place.
func _about(r: Dictionary) -> void:
	var node: Node3D = r["node"]
	node.rotation.y = wrapf(node.rotation.y + PI, -PI, PI)
	r["yaw"] = node.rotation.y
	r["local"] = _half_round(r["local"])
	for shape in ["line", "column", "deck"]:
		if r.has(shape):
			(r[shape] as Dictionary)["at"] = _half_round(r[shape]["at"])
	r["moved"] = true
	_dress(r)
	_bear(r)


static func _half_round(at: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for p in at:
		out.append(Vector3(-p.x, p.y, -p.z))
	return out


## The regiment's standard bearer (Total War: the colours carried by a man in the front rank, not a pole among
## the ranks): its middle man of the front rank holds the banner at his side (banner.bearer: how far to his
## right, in men's heights), so it marches, wheels and stands where he does.
func _bear(r: Dictionary) -> void:
	if not r.has("banner"):
		return
	var at: PackedVector3Array = r["local"]
	if at.is_empty():
		return
	var front := -INF
	for p in at:
		front = maxf(front, p.z)
	var best := 0
	var near := INF
	for i in at.size():
		if at[i].z > front - 0.05 and absf(at[i].x) < near:
			near = absf(at[i].x)
			best = i
	r["bearer"] = best
	var man := Data.num("army", "man", 0.22)
	(r["banner"] as Node3D).position = at[best] + Vector3(man * Data.num("army", "banner.bearer", 0.25), 0, 0)


## Plays a regiment's men a role's clip. walk: the whole regiment on one step, each man a little off it
## (jitter.step). rest: each man his own pick from the rest pool (name: weight), at his own point in it.
func _clips(r: Dictionary, role: String) -> void:
	var vat: Variant = r["vat"]
	var step := Data.num("army", "jitter.step", 0.06)
	var phase := _rng.randf()
	for s in int(vat.count()):
		vat.update_instance_track(s, _track(r, role))
		vat.update_instance_animation_offset(s, fposmod(phase + _rng.randf_range(-step, step), 1.0) if role == "walk" else _rng.randf())
		vat.update_instance_alpha(s, 1.0)
	r["backs"] = []


## A track index for a role on a regiment's mesh: the role's clip name, one of a list, or one of a pool by
## weight (data/army.json meshes.<dir>.tracks); the mesh's first track when it has no such clip.
func _track(r: Dictionary, role: String) -> int:
	var want: Variant = (r["tracks"] as Dictionary).get(role, (r["tracks"] as Dictionary).get("idle", "Idle"))
	var name := ""
	if want is Array and not (want as Array).is_empty():
		name = String(want[_rng.randi() % (want as Array).size()])
	elif want is Dictionary:
		var sum := 0.0
		for k in want:
			sum += float(want[k])
		var roll := _rng.randf() * sum
		for k in want:
			roll -= float(want[k])
			name = String(k)
			if roll <= 0.0:
				break
	else:
		name = String(want)
	return int((r["kit"]["index"] as Dictionary).get(name, 0))


# --- Banner, standard, ground rectangle, far block -------------------------------------------------------

## The host's standard over its commander's regiment (the middle of the front row; army_banners.gd), in its
## house's arms, its strength in men under it from afar.
func _standard_up() -> void:
	var c: Dictionary = _commander if not _commander.is_empty() else _regiments[0]
	_commander = c
	banners.raise_standard(c, battle.get("house", _crown_house()), _men())


## The ground rectangle under a regiment (a decal on the land alone, terrain.gd's GROUND_LAYER, so it never
## paints the men) and the block it shows as from afar.
## A soft shadow under each of a regiment's men (army_blot.gdshader; Warcraft III's unit shadow), drawn by the one
## drawer of repeated things (bulk.gd): the sun's shadows reach only shadows.near, and past it the men looked pasted
## into the grass (Mac 2026-12-03). data/army.json blot. Returns a handle a man, the regiment's node their owner.
static var _blot_quads := {}  # the shared quad for each body height: one batch per kind
static var BLOT_LIFT := Vector3(0.0, preload("res://scripts/data.gd").num("army", "blot.lift", 0.012), 0.0)
func _blots(count: int, kit: Dictionary, node: Node3D) -> PackedInt32Array:
	var tall := float(kit.get("tall", Data.num("army", "man", 0.22)))
	if not _blot_quads.has(tall):
		var mat := ShaderMaterial.new()
		mat.shader = load("res://scripts/army_blot.gdshader")
		mat.set_shader_parameter("strength", Data.num("army", "blot.strength", 0.45))
		mat.set_shader_parameter("soft", Data.num("army", "blot.soft", 0.55))
		var quad := QuadMesh.new()
		quad.orientation = PlaneMesh.FACE_Y
		var across := Data.num("army", "blot.size", 0.8) * tall
		quad.size = Vector2(across, across)
		quad.material = mat
		_blot_quads[tall] = quad
	var out := PackedInt32Array()
	for s in count:
		out.append(Bulk.add(_blot_quads[tall], Transform3D(Basis(), node.global_position if node.is_inside_tree() else node.position), node))
	return out


## Man `s`'s shadow at his feet `p` (the regiment's space, `xf` its node), a hair over the land so it never sinks under it.
func _blot(r: Dictionary, s: int, p: Vector3, xf: Transform3D) -> void:
	var b: PackedInt32Array = r.get("blots", PackedInt32Array())
	if s < b.size():
		Bulk.move(b[s], Transform3D(Basis(), xf * p + BLOT_LIFT))


func _ground_marks(r: Dictionary) -> void:
	var d := Decal.new()
	d.texture_albedo = _rect_texture()
	d.modulate = r["colour"]
	d.cull_mask = Terrain.GROUND_LAYER
	d.upper_fade = 0.0
	d.lower_fade = 0.0
	d.albedo_mix = 1.0
	d.emission_energy = 0.6
	d.texture_emission = d.texture_albedo
	(r["node"] as Node3D).add_child(d)
	r["ring"] = d
	_mark(r, false)


## Fits the rectangle and the block to a regiment's shape.
func _fit(r: Dictionary) -> void:
	var margin := Data.num("army", "select.margin", 0.15)
	var man := Data.num("army", "man", 0.22)
	var d: Decal = r["ring"]
	d.size = Vector3(float(r["w"]) + margin * 2.0, 1.2, float(r["d"]) + margin * 2.0)
	var tall := man * Data.num("army", "banner.height", 2.6)  # its men and its banner, to click (host_command.gd)
	if r.has("pick"):
		HostPick.fit(r["pick"], Vector3(float(r["w"]), tall, float(r["d"])))
	else:
		r["pick"] = HostPick.proxy(r["node"], int(r["id"]), Vector3(float(r["w"]), tall, float(r["d"])), self)
	if banners.rides_with(r):
		banners.place()


static var _rect_tex: ImageTexture
## A rectangle's outline with a faint fill, white (the decal tints it): made once.
static func _rect_texture() -> ImageTexture:
	if _rect_tex:
		return _rect_tex
	var n := 64
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var e := mini(mini(x, y), mini(n - 1 - x, n - 1 - y))
			img.set_pixel(x, y, Color(1, 1, 1, 1.0 if e < 3 else (0.5 if e < 5 else 0.12)))
	_rect_tex = ImageTexture.create_from_image(img)
	return _rect_tex


## A regiment selected or let go: its rectangle shown (select.alpha) or at rest (select.idle), its banner lit.
func _mark(r: Dictionary, on: bool) -> void:
	r["selected"] = on
	var a := Data.num("army", "select.alpha", 0.9) if on else Data.num("army", "select.idle", 0.0)
	var d: Decal = r["ring"]
	var c: Color = r["colour"]
	d.modulate = Color(c.r, c.g, c.b, a)
	d.visible = a > 0.0
	banners.lit(r, on)


# --- The two shapes ---------------------------------------------------------------------------------------

## Where the line stands: every cell of a grid round the seat is asked whether its ground suits men (_ground:
## dry land, no building, road or track, level enough) and how many trees stand on it; then each cell is tried
## as the line's middle, facing away from the seat or half a quarter either side, and scored on the line's
## ground (cells unsuitable, trees to fell) and its way from the seat (muster.missCost, treeCost, nearCost).
## The best is taken; the trees under it are felled (forest.clear, as a town or a battle clears its ground).
func _field_for(town: Vector3, extent: Vector2) -> bool:
	_unclaim()
	var pitch := Data.num("army", "muster.cell", 2.0)
	var clear := Data.num("army", "muster.clear", 4.5)
	var reach := Data.num("army", "muster.reach", 40.0)
	var keep := pitch * Data.num("army", "muster.keepOff", 0.75)
	var tree_cost := Data.num("army", "muster.treeCost", 0.15)
	var miss_cost := Data.num("army", "muster.missCost", 4.0)
	var near_cost := Data.num("army", "muster.nearCost", 0.25)
	var woods = main.terrain.get("forest")
	var span := int(ceil(reach / pitch))
	var ok := {}  # Vector2i cell -> trees on it, for the cells whose ground suits men
	for gx in range(-span, span + 1):
		for gz in range(-span, span + 1):
			var off := Vector2(gx, gz) * pitch
			if off.length() < clear or off.length() > reach:
				continue
			var p := town + Vector3(off.x, 0, off.y)
			if _ground(p, pitch * 0.9):
				ok[Vector2i(gx, gz)] = int(woods.trees_near(p, keep)) if woods and woods.has_method("trees_near") else 0
	if ok.is_empty():
		return false
	var nx := maxi(1, int(ceil(extent.x / pitch)) + 1)
	var nz := maxi(1, int(ceil(extent.y / pitch)) + 1)
	var best_score := INF
	var best_c := Vector2.ZERO
	var best_a := 0.0
	for c in ok:
		var mid := Vector2(c) * pitch
		var base := atan2(mid.x, mid.y)
		var near := Vector2(c).length() * near_cost
		for turn in [0.0, -PI / 4.0, PI / 4.0]:
			var a: float = base + turn
			var fwd := Vector2(sin(a), cos(a))
			var right := Vector2(cos(a), -sin(a))
			var score := near
			for i in nx:
				for j in nz:
					var p := mid + right * (float(i) - (nx - 1) * 0.5) * pitch + fwd * (float(j) - (nz - 1) * 0.5) * pitch
					var cell := Vector2i(roundi(p.x / pitch), roundi(p.y / pitch))
					score += float(ok[cell]) * tree_cost if ok.has(cell) else miss_cost
				if score >= best_score:
					break
			if score < best_score:
				best_score = score
				best_c = mid
				best_a = a
	_face = best_a
	_field = town + Vector3(best_c.x, 0, best_c.y)
	_field.y = main.terrain.height_at(_field.x, _field.z)
	_take_field(extent)
	return true


## The line's ground (at _field, facing _face) cleared of trees, and every regiment's slot on it.
func _take_field(extent: Vector2) -> void:
	var pitch := Data.num("army", "muster.cell", 2.0)
	var keep := pitch * Data.num("army", "muster.keepOff", 0.75)
	var woods = main.terrain.get("forest")
	var nx := maxi(1, int(ceil(extent.x / pitch)) + 1)
	var nz := maxi(1, int(ceil(extent.y / pitch)) + 1)
	var fwd3 := Vector3(sin(_face), 0, cos(_face))
	var right3 := Vector3(cos(_face), 0, -sin(_face))
	for i in nx:
		for j in nz:
			var p := _field + right3 * (float(i) - (nx - 1) * 0.5) * pitch + fwd3 * (float(j) - (nz - 1) * 0.5) * pitch
			if woods and woods.has_method("clear"):
				woods.clear(p, keep)
	for r in _regiments:
		var pl: Vector2 = r["place"]
		var p := _field + right3 * pl.x + fwd3 * pl.y
		r["slot"] = Vector3(p.x, main.terrain.height_at(p.x, p.z), p.z)
	_clear_slots(right3, fwd3)  # a battle's or a storm's side too (g38 siege: the storm host stood through two houses)


## Whether a regiment's ground (its line's rectangle round `mid`, turned to the line, and muster.margin round it)
## is clear: dry land, no building, no farm or field, no road; and no other regiment's ground in `taken`.
## A side in the field (a battle's, a storm's: `strict` false) may stand on a road; never on a hedged field, water,
## a building or another body's ground (Mac 2026-11-15: a storm's block through a hedge into a ploughed field).
## `own`: this host's blocks already set down (rectangles, world XZ): its own claims are then stood on freely, and only
## those rectangles themselves refused (a column's blocks stand nose to tail, closer than muster.margin).
func _clear_at(mid: Vector3, right3: Vector3, fwd3: Vector3, w: float, d: float, taken: Array, strict := true, own: Variant = null) -> bool:
	var m := Data.num("army", "muster.margin", 0.15)
	var step := Data.num("army", "muster.probe", 0.35)
	var gap := Data.num("army", "gap", 0.35) * 0.5
	for t in taken:  # in the line's own frame: rectangles side by side, rows behind rows
		var o: Dictionary = t
		var off: Vector3 = mid - (o["at"] as Vector3)
		if absf(off.dot(right3)) < (w + float(o["w"])) * 0.5 + gap and absf(off.dot(fwd3)) < (d + float(o["d"])) * 0.5 + gap:
			return false
	# The rectangle and its margin, and a body's reach (0.05) round its edge: every cell of the ground owner's map under
	# it, in one ask (a grid of point asks every muster.probe was 7.5 s of a battle's 9 s frame, Mac 2026-11-15).
	var hw := (w + m * 2.0) * 0.5 + 0.05
	var hd := (d + m * 2.0) * 0.5 + 0.05
	var poly := PackedVector2Array()
	for c in [Vector2(-hw, -hd), Vector2(hw, -hd), Vector2(hw, hd), Vector2(-hw, hd)]:
		var q: Vector3 = mid + right3 * (c as Vector2).x + fwd3 * (c as Vector2).y
		poly.append(Vector2(q.x, q.z))
	if own is Array:
		var body := _rect_at(mid, right3, fwd3, w, d)
		for o: PackedVector2Array in own:
			if not Geometry2D.intersect_polygons(body, o).is_empty():
				return false
	if not Footing.area_free(poly, true, null, [_host_kind()] if own is Array else []):
		return false
	var roads = main.get("roads")
	if not (strict and roads and roads.has_method("on_path")):
		return true
	# A muster keeps off the roads too (roads.gd's own answer, asked every muster.probe).
	var nx := maxi(2, int(ceil((w + m * 2.0) / step)) + 1)
	var nz := maxi(2, int(ceil((d + m * 2.0) / step)) + 1)
	for i in nx:
		for j in nz:
			var q := mid + right3 * ((float(i) / (nx - 1) - 0.5) * (w + m * 2.0)) + fwd3 * ((float(j) / (nz - 1) - 0.5) * (d + m * 2.0))
			if roads.on_path(q, 0.05):
				return false
	return true


## Every regiment on clear ground (Total War's deployment never stands men in a house): a regiment whose place in
## the line falls on a building, a farm, a field or a road moves to the nearest clear ground round it, keeping
## its facing, rings of muster.cell outward up to muster.reach; one that finds none keeps its place.
func _clear_slots(right3: Vector3, fwd3: Vector3) -> void:
	var strict := battle.is_empty()  # a muster keeps off roads too; a side in the field may stand on one
	_unclaim()  # the whole line stands anew: its old ground is no one's
	var taken: Array = []
	var moved := 0
	var stuck := 0
	for r in _regiments:
		var w := float(r["line"]["w"])
		var d := float(r["line"]["d"])
		var want: Vector3 = r["slot"]
		var at := _free_near(want, right3, fwd3, w, d, taken, strict, [])  # its own line kept apart by `taken`
		if at == Vector3.INF:
			stuck += 1
			at = want
		elif Vector2(at.x - want.x, at.z - want.z).length() > 0.001:
			moved += 1
		r["slot"] = Vector3(at.x, main.terrain.height_at(at.x, at.z), at.z)
		taken.append({"at": Vector3(at.x, 0, at.z), "w": w, "d": d})
		# Held at once, before its men walk there: a host placed next sees it (Mac 2026-11-15: two hosts in one lump).
		_claim(r, Transform3D(Basis(Vector3.UP, atan2(fwd3.x, fwd3.z)), r["slot"]), w, d)
	if moved + stuck > 0 and not battle.get("quiet", false):
		print("ARMY muster: %d regiments moved to clear ground, %d found none" % [moved, stuck])


## The nearest ground to `at` a block `w` wide and `d` deep, turned to (`right3`, `fwd3`), may stand on (_clear_at:
## ground.gd area_free over its whole rectangle, so no water, town piece, stall, camp or other regiment's claim, and
## clear of the blocks in `taken`): `at` itself, else rings of muster.cell / 2 outward to muster.search, nearest
## first. INF when none is (Total War's deployment never stands men in a house or in another regiment).
func _free_near(at: Vector3, right3: Vector3, fwd3: Vector3, w: float, d: float, taken: Array, strict: bool, own: Variant = null) -> Vector3:
	var pitch := Data.num("army", "muster.cell", 2.0) * 0.5
	# A side in the field keeps its line (Mac 2026-11-16: "the battle is too stretched, think of a leaner battle": a
	# block on rough ground was moved up to muster.search 8 away, the line strewn over the field): within
	# muster.field_search of its place; a muster in a town still looks wide for clear ground.
	var reach := Data.num("army", "muster.search" if strict else "muster.field_search", 8.0)
	at.y = 0.0
	if _clear_at(at, right3, fwd3, w, d, taken, strict, own):
		return at
	var ring := 1
	while ring * pitch <= reach:
		var n := ring * 8
		for k in n:
			var a := TAU * float(k) / n
			var q := at + (right3 * cos(a) + fwd3 * sin(a)) * ring * pitch
			if _clear_at(q, right3, fwd3, w, d, taken, strict, own):
				return q
		ring += 1
	return Vector3.INF


## The one way a regiment is set down where it stands (a muster's line, a field host's column on its tile, a column
## formed on the way out, a column halted at its march's end; Mac 2026-11-15: two hosts drawn through each other at
## Saltkeep's wall, a heap of hosts through a stall in Kingsmere's square): its `shape`'s rectangle at `at` facing
## `yaw`, or the nearest free ground round it (_free_near), its old ground let go first; stood there, shaped and its
## ground claimed in that order, so the claim is where it stands (it was claimed where it last stood, until a later
## frame's _settle). Returns where it stands.
func _set_down(r: Dictionary, shape: String, at: Vector3, yaw: float, strict := false) -> Vector3:
	Footing.release(_claim_id(r))
	_held.erase(r["id"])
	var l: Dictionary = r[shape]
	var right3 := Vector3(cos(yaw), 0, -sin(yaw))
	var fwd3 := Vector3(sin(yaw), 0, cos(yaw))
	var q := _free_near(at, right3, fwd3, float(l["w"]), float(l["d"]), [], strict, _held.values())
	if q == Vector3.INF:
		q = at
	_set_at(r, q, yaw)
	_shape(r, shape)
	_held[r["id"]] = _rect_at(q, right3, fwd3, float(l["w"]), float(l["d"]))
	return _ground_at(q)


## A block's rectangle (world XZ): `w` wide along `right3` and `d` deep along `fwd3`, round `mid`.
static func _rect_at(mid: Vector3, right3: Vector3, fwd3: Vector3, w: float, d: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	for c in [Vector2(-0.5, -0.5), Vector2(0.5, -0.5), Vector2(0.5, 0.5), Vector2(-0.5, 0.5)]:
		var q: Vector3 = mid + right3 * (c as Vector2).x * w + fwd3 * (c as Vector2).y * d
		out.append(Vector2(q.x, q.z))
	return out


## A regiment stands in its place in the line at once, at ease.
func _stand_in_line(r: Dictionary) -> void:
	r["slot"] = _set_down(r, "line", r["slot"], _face, battle.is_empty())
	r["state"] = "rest"
	_clips(r, "rest")


## The road in: from the nearest town with a road to the seat (roads.route, the great roads and the King's
## road), cut where it passes nearest the muster, so the host marches in along it and turns off to its line.
## Its last stretch is kept, long enough for the whole column (lengthened straight back where the road is
## short). With no road, the host comes straight over open land along its line's flank.
func _road_in(town: Vector3) -> void:
	var need := Formation.column_length(_regiments) + Data.num("army", "march.lead", 5.0) + 1.0
	var roads = main.get("roads")
	var way := PackedVector3Array()
	if roads and roads.has_method("route") and not battle.has("field"):
		var others: Array = (_rec("cities", []) as Array).duplicate()
		var seat_xy := Vector2(town.x, town.z)
		var pos := func(c) -> Vector3: return main.terrain.world_pos(float(c["x"]), float(c["y"]))
		others = others.filter(func(c): return Vector2((pos.call(c) as Vector3).x, (pos.call(c) as Vector3).z).distance_to(seat_xy) > 1.0)
		others.sort_custom(func(a, b): return Vector2((pos.call(a) as Vector3).x, (pos.call(a) as Vector3).z).distance_to(seat_xy) < Vector2((pos.call(b) as Vector3).x, (pos.call(b) as Vector3).z).distance_to(seat_xy))
		for c in others.slice(0, int(Data.num("army", "march.roadTries", 6))):
			way = roads.route(pos.call(c), town)
			if way.size() >= 2:
				break
	if way.size() >= 2:
		var k := 1
		for i in way.size():
			if Vector2(way[i].x - _field.x, way[i].z - _field.z).length() < Vector2(way[k].x - _field.x, way[k].z - _field.z).length():
				k = i
		way = way.slice(0, maxi(k, 1) + 1)
	if way.size() < 2:  # in along the line's right flank, clear of the seat behind it
		var side := Vector3(cos(_face), 0, -sin(_face))
		way = PackedVector3Array([_field + side * need, _field + side * 2.0])
	# Its last `need` units, lengthened straight back where it is shorter.
	var total := 0.0
	var i := way.size() - 1
	while i > 0 and total + way[i].distance_to(way[i - 1]) < need:
		total += way[i].distance_to(way[i - 1])
		i -= 1
	var keep := way.slice(i)
	if i > 0:
		var cut := keep[0].lerp(way[i - 1], (need - total) / maxf(keep[0].distance_to(way[i - 1]), 0.001))
		keep.insert(0, cut)
	elif total < need and keep.size() >= 2:
		keep.insert(0, keep[0] + (keep[0] - keep[1]).normalized() * (need - total))
	_path = keep
	_cum = PackedFloat32Array([0.0])
	for j in range(1, _path.size()):
		_cum.append(_cum[j - 1] + _path[j].distance_to(_path[j - 1]))
	var road_w := 0.5
	for j in range(1, _path.size()):
		_fell(_path[j - 1], _path[j], road_w)


## War's muster on its way out (03-army: one column on the open road past the walls, regiments nose to tail): out of
## the town by the main way (towns.gd ways_main) whose stretch past the town's edge is dry land for the whole column
## (Footing.is_clear), the one that best faces `to` among those, and on from there along the realm's road toward `to`
## (roads.route), or straight over the land with none. The host stands on it in column.order, halted, its tail
## muster.gateClear past where the way leaves the town (towns.gd edge_outline, where the wall's gate stands), so it
## marches on along the way it stands on. Group renders g3/g4: in line on a field with no road out; g5: through the
## lanes inside the walls; g6: on the waterside road to Eaglehaven, its blocks over the strait.
func _form_on_way(town: Vector3, to: Vector3, root: Node3D) -> void:
	_unclaim()
	var roads = main.get("roads")
	var aim := Vector2(to.x - town.x, to.z - town.z).normalized()
	var reach := Data.num("army", "muster.wayReach", 16.0)
	var need := Data.num("army", "muster.gateClear", 0.6) + Formation.column_length(_regiments)
	var edge: PackedVector2Array = root.get_meta("edge_outline", PackedVector2Array()) if root else PackedVector2Array()
	var half := 0.0
	for r in _regiments:
		half = maxf(half, float((r["column"] as Dictionary).get("w", 0.0)) * 0.5)
	half += Data.num("army", "muster.roadClear", 0.3)
	# Ground the whole column may stand on: dry land, no building, wall, fence or stall of any town
	# (ground.gd is_clear: the countryside's farms, fields, hedges and cottages too), across each
	# block's half width and muster.roadClear more either side: the ground a muster's line asks for (_clear_at).
	var blocked := func(at: float) -> bool:
		var q := _at(at)
		var h := _heading(at)
		var side := Vector3(cos(h), 0, -sin(h))
		for k in 5:
			var t := q + side * half * (k / 2.0 - 1.0)
			if not Footing.is_clear(t, 0.05):
				return true
		return false
	# Every main way out of the town (towns.gd ways_main: where the realm's roads leave it), carried on straight out
	# over the land muster.wayReach: on each, from where it leaves the town's edge (edge_outline, the wall's gate), the
	# first stretch that holds the whole column clear. The column stands on the way whose clear stretch lies nearest
	# the gate (facing `to` the better on a tie); with none clear for its length, on the longest clear stretch of
	# any. Group renders g7-g16 muster.jpg: one way out searched, its farms and the strait leaving no stretch clear, the
	# blocks among the cottages and hedges outside Kingsmere's gate.
	var ways: Array = []
	for w in (root.get_meta("ways_main", []) if root else []):
		var pw := PackedVector2Array(w)
		if pw.size() >= 2:
			ways.append(pw)
	if ways.is_empty():
		ways.append(PackedVector2Array([Vector2.ZERO, aim * 0.1]))
	var pick := {}
	for pw: PackedVector2Array in ways:
		var dir := (pw[pw.size() - 1] - pw[pw.size() - 2]).normalized()
		var way := PackedVector3Array([town])
		for q in pw:
			way.append(town + Vector3(q.x, 0, q.y))
		# Carried on along the realm's road toward `to` (03-army: the host packed on the road out), muster.wayReach of
		# it; straight on over the land where no road leaves this way (g38 muster: every way ran straight on over the
		# grass, so the column formed on the lawn beside the road).
		var tail := way[way.size() - 1]
		var gone := Vector2(tail.x - town.x, tail.z - town.z).length()
		var left := reach
		for p in _onward(tail, to):
			if left <= 0.0:
				break
			if Vector2(p.x - town.x, p.z - town.z).length() <= gone:
				continue  # never back toward the town
			var last := way[way.size() - 1]
			var step := last.distance_to(p)
			way.append(p if step <= left else last.lerp(p, left / step))
			left -= step
		if left >= reach:
			way.append(tail + Vector3(dir.x, 0, dir.y) * reach)
		_path = way
		_cum = PackedFloat32Array([0.0])
		for j in range(1, _path.size()):
			_cum.append(_cum[j - 1] + _path[j].distance_to(_path[j - 1]))
		var out := 0.0
		if edge.size() >= 3:
			while out < _cum[_cum.size() - 1] and Geometry2D.is_point_in_polygon(Vector2(_at(out).x - town.x, _at(out).z - town.z), edge):
				out += 0.1
		var run_from := out
		var best_from := out
		var best_len := 0.0
		var at_s := out
		while at_s < _cum[_cum.size() - 1]:
			if blocked.call(at_s):
				run_from = at_s + 0.1
			elif at_s - run_from > best_len:
				best_len = at_s - run_from
				best_from = run_from
				if best_len >= need:
					break
			at_s += 0.1
		var fits := best_len >= need
		var score := (1000.0 if fits else best_len) - (best_from if fits else 0.0) + pw[pw.size() - 1].normalized().dot(aim) * 0.5
		if pick.is_empty() or score > float(pick["score"]):
			pick = {"score": score, "way": way, "from": best_from}
	# On toward `to` from the way's end: the realm's road, never back toward the town, else straight on.
	var chosen: PackedVector3Array = pick["way"]
	var from := chosen[chosen.size() - 1]
	var gone := Vector2(from.x - town.x, from.z - town.z).length()
	_path = chosen
	var onward := _onward(from, to)
	for i in onward.size():
		var p := onward[i]
		if Vector2(p.x - town.x, p.z - town.z).length() > gone or i == onward.size() - 1:
			_path.append(p)
	_path = _dry(_path, 1)
	_cum = PackedFloat32Array([0.0])
	for j in range(1, _path.size()):
		_cum.append(_cum[j - 1] + _path[j].distance_to(_path[j - 1]))
	var out: float = pick["from"]
	var order := Formation.column_order(_regiments)
	var head := minf(_cum[_cum.size() - 1], out + Data.num("army", "muster.gateClear", 0.6) + Formation.column_length(_regiments))
	_field = _at(head)
	_face = _heading(head)
	for r in order:
		r["s"] = head - float(r["off"])
		_set_down(r, "column", _at(r["s"]), _heading(r["s"]))
		r["state"] = "halt"
		_clips(r, "rest")


## The way on from `from` to `to`, `from` left out: a host's column's route on the realm's navigation (nav_world.gd
## host map: its whole width kept off what stands, along the roads where they serve), ending at `to`; just `to` while
## that map is still being baked at the first start.
func _onward(from: Vector3, to: Vector3) -> PackedVector3Array:
	var way: PackedVector3Array = main.terrain.paths.land_path(from, to, &"host")
	var out := way.slice(1)
	if out.is_empty() or out[out.size() - 1] != to:
		out.append(to)
	return out


## `way` as far as men can walk it: from point `keep` on, cut where it first runs onto water (sampled every
## march.wetStep world units), ending on the last ground before it where the column's whole width stands dry. A town over the sea, or no land route to
## it (land_path's straight line), halts a host on the shore, never in the sea (g36 muster: the host halted in the
## strait); crossing water is the ships' (board).
func _dry(way: PackedVector3Array, keep: int) -> PackedVector3Array:
	var step := Data.num("army", "march.wetStep", 0.2)
	var out := way.slice(0, maxi(keep, 1))
	for i in range(maxi(keep, 1), way.size()):
		var a := out[out.size() - 1]
		var b := way[i]
		var n := maxi(1, ceili(a.distance_to(b) / step))
		for k in range(1, n + 1):
			var q := a.lerp(b, float(k) / n)
			if not Footing.walkable(q):  # the ground owner: dry land or a ford
				# Back to where the column's whole width stands on land (Mac 2026-11-15: a block's flanks over the river).
				var half := _column_half()
				var j := k - 1
				while j > 0 and not Footing.is_clear(a.lerp(b, float(j) / n), half, false, null, ["host", "field"]):
					j -= 1
				var last := a.lerp(b, float(j) / n)
				if last.distance_to(out[out.size() - 1]) > 0.01:
					out.append(_ground_at(last))
				return out
		out.append(b)
	return out


## The host in column on the road, its head march.lead short of the turn-off, in column.order (by role), each
## regiment marching on its own step.
func _column_up() -> void:
	var head := _cum[_cum.size() - 1] - Data.num("army", "march.lead", 5.0)
	for r in Formation.column_order(_regiments):
		r["s"] = head - float(r["off"])
		_shape(r, "column")
		var p := _at(r["s"])
		_set_at(r, p, _heading(r["s"]))
		_clips(r, "walk")
		_march(r)


## Along the road in at the host's pace (the Mover follows the road's own way, laid by roads.gd); at the turn-off
## out to its place in the line, or, on a column order, halted at its own place in the column.
func _march(r: Dictionary) -> void:
	var end := (_halt_head() - float(r["off"])) if _goal == "column" else _cum[_cum.size() - 1]
	var from := float(r["s"])
	var way := PackedVector3Array()
	for i in _path.size():
		if _cum[i] > from + 0.01 and _cum[i] < end - 0.01:
			way.append(_path[i])
	way.append(_at(end))
	r["state"] = "road"
	var mo: Node = Mover.of(r["node"])
	mo.speed = float(r["speed"])
	mo.follow(way, func():
		r["s"] = end
		if _goal == "column":
			_halt(r)
		else:
			_deploy(r))


## A regiment come to its place in the column halts there, or on the nearest free ground by it (_free_near: another
## host, a stall, a camp already stands there; Mac 2026-11-15, Kingsmere's square), walking the last of the way.
func _halt(r: Dictionary) -> void:
	var n: Node3D = r["node"]
	var yaw := float(r.get("yaw", n.rotation.y))
	var here := n.global_position
	Footing.release(_claim_id(r))
	_held.erase(r["id"])
	var c: Dictionary = r["column"]
	var q := _free_near(here, Vector3(cos(yaw), 0, -sin(yaw)), Vector3(sin(yaw), 0, cos(yaw)), float(c["w"]), float(c["d"]), [], false, _held.values())
	var done := func():
		_set_down(r, "column", n.global_position, yaw)
		r["state"] = "halt"
		_clips(r, "rest")
	if q == Vector3.INF or Vector2(q.x - here.x, q.z - here.z).length() < 0.05:
		done.call()
	else:
		Mover.of(n).go(_ground_at(q), done)


## Where the column's head halts on a column order: the road's end, or back along the road until no regiment's place
## in the column falls on a building (_open_at), so the column halts whole and spaced, not each
## regiment shoved off the building to its nearest open cell (group render g5, host5.jpg: the blocks piled at a cottage).
func _halt_head() -> float:
	var head := _cum[_cum.size() - 1]
	if battle.has("host"):
		return head  # a host on the map: its march's end is Freeciv's tile
	var step := 0.1
	var least := Formation.column_length(_regiments)
	while head - step >= least and not _regiments.all(func(r): return _open_at(_at(head - float(r["off"])))):
		head -= step
	return head


## Whether a man may stand at `p` (world): ground nothing stands on (ground.gd), the held blocks open (only routes
## go round them; mover.gd FIGHT_OPEN).
func _open_at(p: Vector3) -> bool:
	return Footing.is_clear(p, 0.0, true, null, Mover.FIGHT_OPEN)


## A regiment's keep on its ground (mover.gd keep, each step): its block, not only its middle, clear of what the
## ground shuts (a cottage by the road): where one flank's edge falls on a building and the other is open, the block
## steps aside toward the open side, up to half its width, and slides past (Total War's regiments edge round a house
## on the march). The mover's own walk goes on along the road (fe1b86f1), so it comes back once past. Group render
## g6, host5.jpg: three blocks pressed against one cottage's walls.
func _block_keep(r: Dictionary) -> Callable:
	return func(p: Vector3) -> Vector3:
		var yaw := (r["node"] as Node3D).rotation.y
		var right := Vector3(cos(yaw), 0, -sin(yaw))
		var half := float(r.get("w", 0.0)) * 0.5
		var step := 0.05
		for k in int(ceil(half / step)):
			var lo: bool = _open_at(p - right * half)
			var hi: bool = _open_at(p + right * half)
			if lo == hi:
				break
			p += right * (step if lo == false else -step)
		return p


## Off the road to its place in the line by the ground's route: in column until it is formations.json deploy.range
## from its place (0 A.D.'s column for the march, its formation at the end), where it forms its line facing its way;
## the rest in line, its front to its way, and at its place it turns to the line's facing.
func _deploy(r: Dictionary) -> void:
	r["state"] = "deploy"
	_clips(r, "walk")
	var mo: Node = Mover.of(r["node"])
	mo.speed = float(r["speed"])
	var form_up := func(): _reform(r, "line", func(): _in_line_to(r), float((r["node"] as Node3D).rotation.y))
	if r["shape"] != "column":
		_in_line_to(r)
		return
	mo.route_to(r["slot"], func(way: PackedVector3Array):
		var cut := _short_of(way, Data.num("formations", "deploy.range", 3.0))
		if cut.size() < 2:
			form_up.call()  # within reach already: it forms where it stands
		else:
			mo.follow(cut, form_up))


## Formed, the last of the way to its place in line, then turned to the line's facing.
func _in_line_to(r: Dictionary) -> void:
	r["state"] = "deploy"
	_clips(r, "walk")
	var mo: Node = Mover.of(r["node"])
	mo.speed = float(r["speed"])
	mo.go(r["slot"], func(): _reform(r, "line"))


## `way` up to `reach` (world units, along it) short of its end; empty if the whole way is shorter.
static func _short_of(way: PackedVector3Array, reach: float) -> PackedVector3Array:
	var left := reach
	for i in range(way.size() - 1, 0, -1):
		var seg := Vector2(way[i].x - way[i - 1].x, way[i].z - way[i - 1].z).length()
		if seg >= left:
			var out := way.slice(0, i)
			out.append(way[i].lerp(way[i - 1], left / maxf(seg, 0.0001)))
			return out
		left -= seg
	return PackedVector3Array()


## How far along the road in `p` (world) stands: its nearest point on it.
func _along(p: Vector3) -> float:
	var best := 0.0
	var near := INF
	for i in range(1, _path.size()):
		var q := Geometry3D.get_closest_point_to_segment(p, _path[i - 1], _path[i])
		var d := q.distance_to(p)
		if d < near:
			near = d
			best = _cum[i - 1] + q.distance_to(_path[i - 1])
	return best


## A point `s` units along the road in (clamped to its ends), on the ground.
func _at(s: float) -> Vector3:
	if _path.is_empty():
		return _field
	s = clampf(s, 0.0, _cum[_cum.size() - 1])
	var i := _cum.bsearch(s)
	if i <= 0:
		return _ground_at(_path[0])
	var a := _path[i - 1]
	var b := _path[mini(i, _path.size() - 1)]
	var t := (s - _cum[i - 1]) / maxf(_cum[mini(i, _cum.size() - 1)] - _cum[i - 1], 0.0001)
	return _ground_at(a.lerp(b, clampf(t, 0.0, 1.0)))


## The road's heading at `s` (yaw), over a regiment's length so a bend turns it smoothly.
func _heading(s: float) -> float:
	var d := _at(s + 0.6) - _at(s - 0.6)
	return atan2(d.x, d.z) if Vector2(d.x, d.z).length() > 0.001 else _face


func _ground_at(p: Vector3) -> Vector3:
	return Vector3(p.x, main.terrain.height_at(p.x, p.z), p.z)


func _set_at(r: Dictionary, p: Vector3, yaw: float) -> void:
	r["yaw"] = yaw
	(r["node"] as Node3D).global_transform = Transform3D(Basis(Vector3.UP, yaw), _ground_at(p))


## A regiment turns from one shape to the other where it stands: each man walks from his place in the one to
## his nearest free place in the other (Formation.assign, 0 A.D.'s) over line.reform seconds, the regiment turning
## to `face` as it does (NAN: the line's facing into line, its own into column); `then` once it is formed.
func _reform(r: Dictionary, shape: String, then := Callable(), face := NAN) -> void:
	var to_yaw: float = face if not is_nan(face) else (_face if shape == "line" else float(r["yaw"]))
	# Where each man stands now, seen from the regiment as it will face: the nearest place to him there.
	var turn := Basis(Vector3.UP, float(r["yaw"]) - to_yaw)
	var now := PackedVector3Array()
	for p in (r["local"] as PackedVector3Array):
		now.append(turn * p)
	r[shape]["at"] = Formation.assign(now, r[shape]["at"])
	r["from"] = (r["local"] as PackedVector3Array).duplicate()
	r["to"] = r[shape]["at"]
	r["into"] = shape
	r["t"] = 0.0
	r["turn_from"] = r["yaw"]
	r["turn_to"] = to_yaw
	r["then"] = then
	r["state"] = "reform"
	_clips(r, "walk")


# --- Each frame -------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if not PerfTools.probing:
		_process_timed(delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(delta)
	PerfTools.add("army", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(delta: float) -> void:
	if _regiments.is_empty() or banners.standard == null:
		return
	for r in _regiments:
		r["yaw"] = (r["node"] as Node3D).rotation.y  # its Mover turns it as it goes
		_follow(r, delta)
		match String(r["state"]):
			"reform":
				r["t"] = minf(1.0, float(r["t"]) + delta / _LINE_REFORM)
				var e := smoothstep(0.0, 1.0, float(r["t"]))
				var from: PackedVector3Array = r["from"]
				var to: PackedVector3Array = r["to"]
				var local: PackedVector3Array = r["local"]
				for s in local.size():
					local[s] = from[s].lerp(to[s], e)
				r["local"] = local
				_dress(r)
				_set_at(r, (r["node"] as Node3D).global_position, lerp_angle(float(r["turn_from"]), float(r["turn_to"]), e))
				if float(r["t"]) >= 1.0:
					_shape(r, String(r["into"]))
					r["state"] = "rest"
					_clips(r, "rest")
					var then: Callable = r.get("then", Callable())
					r["then"] = Callable()
					if then.is_valid():
						then.call()  # formed on the way: on to its place
					elif _out and r["into"] == "column":  # marching out: in column, on from where it stands
						_march(r)
			"out":
				r["leave"] = float(r["leave"]) - delta
				if float(r["leave"]) <= 0.0:
					_reform(r, "column")
			"halt", "rest":
				_at_ease(r, delta)
	_far_view()
	_settle()
	if _camp == null and not _aboard and battle.has("host") and _camps() and _regiments.all(func(r): return r["state"] == "halt"):
		_pitch_camp()
	if _out and _regiments.all(func(r): return r["state"] == "halt"):
		_gone_in += delta
		if _gone_in > Data.num("army", "march.linger", 40.0):
			queue_free()
	if _want_select != "" and _regiments.all(func(r): return r["state"] in ["rest", "halt"]):
		if _want_select == "all":
			select_all()
		else:
			var i := int(_want_select)
			if i >= 0 and i < _regiments.size():
				select(int(_regiments[i]["id"]))
		_want_select = ""
	if _hold and main.rig:
		var mid := _middle()
		_focus = _focus.lerp(mid, minf(1.0, delta * 1.5))
		var want := _yaw_line if _regiments.any(func(r): return r["state"] in ["deploy", "reform", "rest"]) else _yaw_march
		_yaw = lerp_angle(_yaw, want, minf(1.0, delta * 0.6))
		main.rig.snap(_focus, _dist, _yaw)
		main.rig.tilt = _tilt  # lower than the map view's own pitch: a low oblique, as the art targets
		main.rig.goal_tilt = _tilt
	_report -= delta
	if _report <= 0.0 and not battle.get("quiet", false):
		_report = 2.0
		var states := {}
		for r in _regiments:
			states[r["state"]] = int(states.get(r["state"], 0)) + 1
		print("ARMY men=%d regiments=%d %s fps=%d process=%.1fms draws=%d prims=%dk cam=%.1f" % [_men(), _regiments.size(), str(states),
			Engine.get_frames_per_second(), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
			Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME), int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000.0),
			main.rig.distance if main.rig else 0.0])


## Men at ease shift now and then: every rest.every seconds a few of a regiment's men (rest.men) take another
## clip from the rest pool and turn a little (rest.turn), so no two moments of a standing host look alike.
## A clip that plays once returns its man to the regiment's idle when it ends.
func _at_ease(r: Dictionary, delta: float) -> void:
	var vat: Variant = r["vat"]
	var backs: Array = r["backs"]
	var now := WorldClock.msec() / 1000.0
	for i in range(backs.size() - 1, -1, -1):
		if float(backs[i][1]) <= now:
			var s := int(backs[i][0])
			vat.update_instance_track(s, _track(r, "idle"))
			vat.update_instance_animation_offset(s, _rng.randf())
			backs.remove_at(i)
	r["fidget"] = float(r["fidget"]) - delta
	if float(r["fidget"]) > 0.0:
		return
	var every: Array = Data.value("army", "rest.every", [1.5, 4.0])
	var some: Array = Data.value("army", "rest.men", [3, 9])
	var turn := Data.num("army", "rest.turn", 0.35)
	var most := Data.num("army", "jitter.turn", 0.18) + turn
	r["fidget"] = _rng.randf_range(float(every[0]), float(every[1]))
	var yaws: PackedFloat32Array = r["yaws"]
	var tracks: Array = r["kit"]["tracks"]
	for n in _rng.randi_range(int(some[0]), int(some[1])):
		var s := _rng.randi() % int(r["figures"])
		var t := _track(r, "rest")
		vat.update_instance_track(s, t)
		vat.update_instance_animation_offset(s, _rng.randf())
		yaws[s] = clampf(yaws[s] + _rng.randf_range(-turn, turn), -most, most)
		var clip: VATAnimationTrack = tracks[t]
		if not clip.isLooping:
			backs.append([s, now + float(clip.endFrame - clip.startFrame) / maxf(float(clip.framerate), 1.0)])
	r["yaws"] = yaws
	_dress(r)


## The men drawn at every distance (their lighter detail levels from afar); banners and the standard keep their
## size on screen beyond banner.fixedFrom.
## The ground a regiment holds where it stands (ground.gd claim): its rectangle, turned with it. No other body or
## placement may stand on it, its own host's other regiments neither (Mac 2026-11-15: blocks heaped in one lump); a
## host placed anew lets all its ground go first (_unclaim). Routes go round it (nav_world.gd carves it out).
func _claim(r: Dictionary, xf: Transform3D, w := -1.0, d := -1.0) -> void:
	var hw := (w if w >= 0.0 else float(r.get("w", 0.0))) * 0.5
	var hd := (d if d >= 0.0 else float(r.get("d", 0.0))) * 0.5
	if hw <= 0.0 or hd <= 0.0:
		return
	var poly := PackedVector2Array()
	for c in [Vector3(-hw, 0, -hd), Vector3(hw, 0, -hd), Vector3(hw, 0, hd), Vector3(-hw, 0, hd)]:
		var q: Vector3 = xf * (c as Vector3)
		poly.append(Vector2(q.x, q.z))
	Footing.claim(_claim_id(r), poly, _host_kind())


## A broken regiment's ground let go (army_field.gd _break): its men are loose, the block holds nothing till it rallies.
func let_go(r: Dictionary) -> void:
	r["loose"] = true
	Footing.release(_claim_id(r))
	_held.erase(r["id"])


## A rallied regiment holds its ground again where it stands.
func hold_ground(r: Dictionary) -> void:
	r["loose"] = false
	_dress(r)


func _claim_id(r: Dictionary) -> String:
	return "regiment %d" % (r["node"] as Object).get_instance_id()


## The kind this host's regiments claim their ground under ("host <id>": a fight's grid lays it as it moves).
func _host_kind() -> String:
	return "host %d" % get_instance_id()


## The host's regiments let their ground go: the whole host is about to be placed anew, so where it stood is no one's.
func _unclaim() -> void:
	_held.clear()
	for r in _regiments:
		Footing.release(_claim_id(r))


## Each man keeps his own place in the block (Total War's and 0 A.D.'s formations: the block carries its men as it
## marches and wheels, each man in his slot; Mac 2026-11-16: "the troops move weirdly and unnaturally", then "these guys
## still move in a fucking file": men chasing their marks across the world streamed in diagonal files whenever a block
## turned). So he stands in the block's own frame: the block's walk and turn carry him, never sheared. He walks on
## his own only to a new mark in it (_dress: a reshape, a re-dress), at the regiment's pace times follow.pace (each a
## little quicker or slower, follow.vary), facing his way, then turns to the block's facing (follow.turn). On the move
## he drifts a little about his place (follow.sway at follow.sway_hz, his own phase), so a marching block is men, not
## a stamp. Further than follow.snap from his mark he is set on it. The fallen stay where they fell. A block whose men
## all stand on their marks and that has not moved is not touched.
## army.json follow.* read once (the data files are read once and never change in play): _follow runs per regiment
## per frame, and each Data lookup builds its key string and takes Data's lock (CPU optimization: no lookups by name
## in a per-frame loop).
static var _FOLLOW_PACE: float = Data.num("army", "follow.pace", 1.6)
static var _FOLLOW_VARY: float = Data.num("army", "follow.vary", 0.15)
static var _FOLLOW_SNAP: float = Data.num("army", "follow.snap", 1.5)
static var _FOLLOW_TURN: float = Data.num("army", "follow.turn", 7.0)
static var _FOLLOW_SWAY: Array = Data.value("army", "follow.sway", [0.03, 0.05])
static var _FOLLOW_SWAY_HZ: float = Data.num("army", "follow.sway_hz", 0.35)
static var _LINE_REFORM: float = maxf(Data.num("army", "line.reform", 5.0), 0.1)
func _follow(r: Dictionary, dt: float) -> void:
	var node: Node3D = r["node"]
	var marks: PackedVector3Array = r.get("marks", PackedVector3Array())
	if marks.is_empty() or not node.is_inside_tree():
		return
	var xf := node.global_transform
	var was_xf: Transform3D = r.get("follow_was", xf)
	r["follow_was"] = xf
	var moving := dt > 0.0 and (Vector2(xf.origin.x - was_xf.origin.x, xf.origin.z - was_xf.origin.z).length() / dt > 0.01 \
		or not xf.basis.is_equal_approx(was_xf.basis))
	if r.get("men_still", false) and not moving:
		return
	# Off the screen its men are not walked: each one's place is only ever drawn (men_world, men_at and men_yaw are
	# read by this and field_host.gd alone), and seen again he is set back on his mark (follow.snap). Walked anywhere,
	# every man of every moving regiment in the realm cost a height read, a transform write and a blot move every frame
	# (audit 2026-12-05, M1).
	if not ViewTier.on_screen(xf.origin, _span(r, marks)):
		r["men_still"] = false  # put right the frame it is seen
		return
	var yaws: PackedFloat32Array = r["yaws"]
	var sizes: PackedFloat32Array = r["sizes"]
	var alive: PackedByteArray = r.get("alive", PackedByteArray())
	var at: PackedVector3Array = r.get("men_at", PackedVector3Array())  # each man where he stands in the block (local)
	var face: PackedFloat32Array = r.get("men_yaw", PackedFloat32Array())  # each man's facing in the block (local)
	# Each man runs to his place in the world, not glued to the block (Total War: every soldier his own agent chasing his
	# formation slot; Mac 2026-11-16: "something is causing a lot of rigidness"): where he stood last frame in the
	# world is where he stands now, the block's move or turn only moves his mark, so a block bends on a turn, stretches
	# on a run and its outer files swing wide.
	var world: PackedVector3Array = r.get("men_world", PackedVector3Array())
	var node_yaw := atan2(xf.basis.z.x, xf.basis.z.z)
	var was_yaw := atan2(was_xf.basis.z.x, was_xf.basis.z.z)
	var inv := xf.affine_inverse()
	if at.size() != marks.size():
		at = marks.duplicate()
		face.resize(marks.size())
		for s in marks.size():
			face[s] = yaws[s]
	if world.size() != marks.size():
		world.resize(marks.size())
		for s in marks.size():
			world[s] = was_xf * at[s]
	else:
		for s in marks.size():  # last frame's world place, seen from the block as it stands now
			at[s] = inv * world[s]
			face[s] = wrapf(face[s] + was_yaw - node_yaw, -PI, PI)
	var mo: Node = node.get_node_or_null("Mover")
	var pace := maxf(float(mo.get("speed")) if mo else 0.2, 0.12) * _FOLLOW_PACE
	var vary := _FOLLOW_VARY
	var snap := _FOLLOW_SNAP
	var turn := _FOLLOW_TURN
	var sw: Array = _FOLLOW_SWAY
	var hz := _FOLLOW_SWAY_HZ
	var now := Time.get_ticks_msec() / 1000.0
	var vat: Variant = r["vat"]
	var tall := float(r.get("tall_k", 1.0))
	var still := not moving
	var duel: Dictionary = r.get("duel", {})
	for s in marks.size():
		if not alive.is_empty() and s < alive.size() and alive[s] == 0:
			continue  # the fallen lie where they fell
		var want := marks[s]
		if moving:
			var ph := float((s * 7919) % 101) / 101.0 * TAU
			var own_hz := hz * (0.75 + float((s * 104729) % 17) / 32.0)
			want += Vector3(sin(now * TAU * own_hz + ph) * float(sw[0]), 0.0, sin(now * TAU * own_hz * 0.7 + ph * 1.9) * float(sw[1]))
		var d := Vector2(want.x - at[s].x, want.z - at[s].z)
		var len := d.length()
		var goal_yaw: float = duel.get(s, yaws[s])  # at blows: toward the foe man he fights (army_field.gd _pair)
		if len > snap:
			at[s] = want
		elif len > 0.004:
			var own := pace * (1.0 + vary * (float((s * 7919) % 13) / 6.0 - 1.0))
			var step := minf(len, own * dt)
			at[s] = Vector3(at[s].x + d.x / len * step, want.y, at[s].z + d.y / len * step)
			if len > 0.08:
				goal_yaw = atan2(d.x, d.y)  # re-dressing: he faces the way he walks
			if not moving:
				still = false
		else:
			at[s] = want
		# On the land where he is, not at his mark's height: a man up to follow.snap off his mark on a slope floated or
		# sank by the rise between them (Mac 2026-12-03: "it doesn't respect the up-down of the terrain";
		# tools/follow_ground_probe.gd).
		at[s].y = Footing.height(xf * Vector3(at[s].x, 0.0, at[s].z)) - xf.origin.y
		face[s] = lerp_angle(face[s], goal_yaw, minf(1.0, dt * turn))
		if absf(angle_difference(face[s], goal_yaw)) > 0.02:
			still = false
		vat.set_place(s, Transform3D(Basis(Vector3.UP, face[s]).scaled(Vector3.ONE * tall * sizes[s]), at[s]))
		_blot(r, s, at[s], xf)
		world[s] = xf * at[s]
	r["men_world"] = world
	r["men_at"] = at
	r["men_yaw"] = face
	r["men_still"] = still


## How far a regiment's men stand from its middle (its marks' farthest, kept while its marks are the same), plus a man.
func _span(r: Dictionary, marks: PackedVector3Array) -> float:
	if int(r.get("span_of", -1)) != marks.size() or not r.has("span"):
		var most := 0.0
		for m in marks:
			most = maxf(most, Vector2(m.x, m.z).length())
		r["span"] = most + float(r.get("tall_k", 1.0)) * Data.num("army", "man", 0.22)
		r["span_of"] = marks.size()
	return float(r["span"])


## Men laid again on the land under them once their regiment has moved (each man's own height; _dress), a few
## regiments a frame on the frame budget.
func _settle() -> void:
	for r in _regiments:
		var node: Node3D = r["node"]
		if node.is_inside_tree() and node.global_position.distance_to(r.get("dressed_at", Vector3.INF)) > Data.num("army", "settle", 0.15):
			if not ViewTier.spend_ok(&"army_settle"):
				return
			_dress(r)


func _far_view() -> void:
	_shade_t -= get_process_delta_time()
	if _shade_t <= 0.0:
		_shade_t = 0.5
		Visual.cast_near(_regiments, get_viewport().get_camera_3d())
	banners.view(_regiments, main.rig.distance if main.rig else _dist)


## The host's middle on the ground: where its regiments stand, on average.
func _middle() -> Vector3:
	var sum := Vector3.ZERO
	for r in _regiments:
		sum += (r["node"] as Node3D).global_position
	return sum / _regiments.size()


func _men() -> int:
	var n := 0
	for r in _regiments:
		n += int(r["men"])
	return n


# --- The realm around it ----------------------------------------------------------------------------------

## The host's seat: the town its muster names (battle seat: a city id), else the crown's (/world seatId), or
## Kingsmere by name.
func _seat() -> Dictionary:
	var cities: Array = _rec("cities", [])
	for c in cities if battle.has("seat") else []:
		if int(c.get("id", -2)) == int(battle["seat"]):
			return c
	var want := int(_rec("seatId", -1))
	for c in cities:
		if int(c.get("id", -2)) == want:
			return c
	for c in cities:
		if String(c.get("name", "")) == "Kingsmere":
			return c
	return {}


## The realm's one store (awareness.gd, as every reader asks it: Awareness.store()), or null where none is up (a probe's
## stand-in realm): the army then waits for the realm's towns rather than reading a member its parent lacks.
static func _store() -> Node:
	var st: Node = Awareness.store()
	return st if st != null and st.has_method("rec") else null


static func _rec(key: String, fallback: Variant) -> Variant:
	var st := _store()
	return st.rec(key, fallback) if st != null else fallback


## The crown's house as the view knows it ({} when not yet known).
func _crown_house() -> Dictionary:
	var houses: Variant = main.get("_houses")
	for h in (houses as Dictionary).values() if houses is Dictionary else []:
		if h is Dictionary and h.get("crown", false):
			return h
	return {}


## The colours the regiments wear: the crown's first (colours "crown" takes only it), then the realm's other
## houses as heraldry draws them; the stock six when there are none yet.
func _colours() -> Array:
	var out: Array = []
	_worn = []
	var crown := _crown_house()
	if not crown.is_empty() and crown.has("color"):
		out.append(Heraldry.colour(crown))
		_worn.append(crown)
	var houses: Variant = main.get("_houses")
	for h in (houses as Dictionary).values() if houses is Dictionary else []:
		if h is Dictionary and not h.get("wild", false) and h.has("color"):
			var c: Color = Heraldry.colour(h)
			if not out.has(c):
				out.append(c)
				_worn.append(h)
	if out.size() < 2:
		_worn = []
		return HOUSES
	return out


var _worn: Array = []  # the houses whose colours _colours() gave, in its order ({} for the stock six)


## The lens's heading onto `look`: from `start`, the first of 24 turns either way from which, at the shot's
## distance, no tree crown and no roof stands between the lens and the host (forest.blocking,
## camera_rig.blocked_from); with none clear, the least blocked, and the trees on that line felled, so the
## camera never has to climb over a canopy to see.
func _lens_yaw(look: Vector3, start: float) -> float:
	var rig = main.rig
	var woods = main.terrain.get("forest")
	if rig == null or not rig.has_method("eye_at"):
		return start
	look += Vector3.UP * 0.1
	var best := start
	var least := 1 << 30
	for k in 24:
		var y := start + (TAU / 24.0) * ((k + 1) / 2) * (1 if k % 2 == 0 else -1)
		var eye: Vector3 = rig.eye_at(look, y, _tilt, maxf(_dist, float(rig.min_distance)))
		var n := 0
		if woods and woods.has_method("blocking"):
			n += int(woods.blocking(eye, look))
		if rig.has_method("blocked_from"):
			n += int(rig.blocked_from(eye, look)) * 10
		if n < least:
			least = n
			best = y
		if n == 0:
			break
	if least > 0:
		_fell(look, rig.eye_at(look, best, _tilt, maxf(_dist, float(rig.min_distance))), 1.0)
	return best


## Fells the trees along a line on the ground (a sight line, the road in), `width` either side.
func _fell(a: Vector3, b: Vector3, width: float) -> void:
	var woods = main.terrain.get("forest")
	if not woods or not woods.has_method("clear"):
		return
	var flat := Vector2(b.x - a.x, b.z - a.z)
	var steps := int(ceil(flat.length() / maxf(width, 0.3))) + 1
	for i in steps + 1:
		var p := a.lerp(b, float(i) / steps)
		woods.clear(Vector3(p.x, 0, p.z), width)


## A cell's ground: dry land all over, clear of buildings, roads and tracks, and level enough
## (trees are counted by the muster, and felled where the host stands).
func _ground(p: Vector3, size: float) -> bool:
	var h: float = main.terrain.height_at(p.x, p.z)
	var slope := Data.num("army", "muster.slope", 0.2)
	var keep := size * Data.num("army", "muster.keepOff", 0.75)
	var roads = main.get("roads")
	if roads and roads.has_method("on_path") and roads.on_path(p, keep):
		return false
	# All of its square and a body's reach (0.1) round it, every cell of the ground owner's map, in one ask: a house
	# (0.7 units across) stood between the corners of a regiment 2.5 wide, and the men stood in it.
	var half := size * 0.5 + 0.1
	if not Footing.area_free(PackedVector2Array([Vector2(p.x - half, p.z - half), Vector2(p.x + half, p.z - half), Vector2(p.x + half, p.z + half), Vector2(p.x - half, p.z + half)])):
		return false
	# Level enough: the land's height at every point of a 5 by 5 grid over it.
	for gx in 5:
		for gz in 5:
			var q := Vector3(p.x + (gx / 4.0 - 0.5) * size, 0, p.z + (gz / 4.0 - 0.5) * size)
			if absf(main.terrain.height_at(q.x, q.z) - h) > slope:
				return false
	return true


# --- The baked soldiers -----------------------------------------------------------------------------------

