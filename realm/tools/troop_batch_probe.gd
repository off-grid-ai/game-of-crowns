extends SceneTree
## Proves a battle side's troops drawn a draw a kit (army_visual.gd Batch and Slice, ISSUES B9, build-battle item 4)
## wear exactly what each troop's own VAT draw wore: troops of several kits and houses, plain and banded cloth, are made
## both ways, a realm host's (army.gd _troop_draw: a VAT draw and a material each) and a battle side's (field_host.gd
## _troop_draw: rows of one draw a kit), and each troop's row of the side's dye is read against its own material:
##   - its house colour and its undyed cloth as the renderer takes the material's source colours (to linear), bit for bit;
##   - its band, and whether it wears arms; the arms it wears are its house's worn painting (Heraldry.worn_image);
##   - every man's dye row and his index in his troop (his variation, as INSTANCE_ID in his troop's own draw);
##   - a man placed in his troop is placed in the world where his troop's node puts him, and again when it moves;
##   - drawn and casting are the troop's own (army_near, cast_near), the rest of the side untouched;
##   - draws: one a kit for the side, against one a troop.
## Headless, no realm: godot --headless --path realm -s res://tools/troop_batch_probe.gd

const Visual := preload("res://scripts/army_visual.gd")
const Heraldry := preload("res://scripts/heraldry.gd")
const Data := preload("res://scripts/data.gd")
const ArmyS := preload("res://scripts/army.gd")
const HostS := preload("res://scripts/field_host.gd")
const UNITS := ["men_at_arms", "levy", "archers", "men_at_arms", "levy", "knights"]  # two troops of two kits, a banded kit among them
const HOUSES := ["Ashby", "Blackbrook", "Brightwell", "Ashcombe"]  # a kit worn by two houses: two layers of its arms
const MEN := 6

var fail := 0


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self, 120.0)
	_run.call_deferred()


func _check(ok: bool, text: String) -> void:
	print("BATCH %s %s" % ["ok  " if ok else "FAIL", text])
	if not ok:
		fail += 1


func _run() -> void:
	# A realm with no land yet: each host waits for it (army.gd _ready) and raises nothing of its own.
	var realm := GDScript.new()
	realm.source_code = "extends Node\nvar terrain := {\"width\": 0, \"built\": false}\n"
	realm.reload()
	var main := Node.new()
	main.set_script(realm)
	var old_host: Node3D = ArmyS.new(main, 0, {"side": 0, "colour": Color.GRAY})
	var new_host: Node3D = HostS.new(main, 0, {"side": 0, "colour": Color.GRAY})
	root.add_child(old_host)
	root.add_child(new_host)
	var units: Dictionary = Data.value("army", "units", {})
	var troops: Array = []  # [old draw, new slice, worn, house, dress, node]
	for i in UNITS.size():
		var row: Dictionary = units[UNITS[i]]
		var kit := Visual.soldier(String(row["asset"]), row, true)
		var house := Heraldry.family(HOUSES[i % HOUSES.size()])
		var worn := Color.from_hsv(float(i) / UNITS.size(), 0.6, 0.7)
		var dress: Dictionary = row.get("cloth", {})
		var a := Node3D.new()
		old_host.add_child(a)
		var b := Node3D.new()
		new_host.add_child(b)
		b.position = Vector3(i * 3.0, 0.5, -i)
		b.rotation.y = 0.3 * i
		var old: VATMultiMeshInstance3D = old_host.call("_troop_draw", a, kit, MEN, worn, house, dress)
		var new: Visual.Slice = new_host.call("_troop_draw", b, kit, MEN, worn, house, dress)
		troops.append([old, new, worn, house, dress, b])
	await process_frame
	for t in troops:
		var old: VATMultiMeshInstance3D = t[0]
		var sl: Visual.Slice = t[1]
		var mat := old.material_override as ShaderMaterial
		var bt: Visual.Batch = sl.batch
		var c0 := bt.dye.get_pixel(0, sl.row)
		var c1 := bt.dye.get_pixel(1, sl.row)
		var c2 := bt.dye.get_pixel(2, sl.row)
		var team: Color = mat.get_shader_parameter("team_color")
		var und: Variant = mat.get_shader_parameter("undyed")
		var undyed: Color = und if und is Color else Color(0.52, 0.45, 0.35, 1.0)  # army_vat.gdshader's default undyed
		var bd: Variant = mat.get_shader_parameter("team_band")
		var band: Vector2 = bd if bd is Vector2 else Vector2(-1.0, 9.0)  # its default team_band
		var tl := team.srgb_to_linear()
		var ul := undyed.srgb_to_linear()
		var name := "%s of %s" % [sl.batch.vat.exported_mesh.resource_name if sl.batch.vat.exported_mesh else "?", String(t[3].get("name", ""))]
		_check(c0.r == tl.r and c0.g == tl.g and c0.b == tl.b, "troop %d (%s): house colour %s = its material's %s, as the renderer takes it" % [sl.row, name, str(c0), str(tl)])
		_check(c1.r == ul.r and c1.g == ul.g and c1.b == ul.b, "troop %d: undyed cloth %s = its material's %s" % [sl.row, str(c1), str(ul)])
		_check(Vector2(c2.r, c2.g) == band, "troop %d: band %s = its material's %s" % [sl.row, str(Vector2(c2.r, c2.g)), str(band)])
		var on := bool(mat.get_shader_parameter("emblem_on"))
		_check((c2.a > 0.5) == on, "troop %d: wears arms %s, as its material (%s)" % [sl.row, str(c2.a > 0.5), str(on)])
		if on:
			var key := Heraldry.slug(t[3])
			var layer_im: Image = bt.arms[int(c2.b)]
			var worn_im := Heraldry.worn_image(key)
			_check(mat.get_shader_parameter("emblem_texture") == Heraldry.arms(t[3]) and layer_im.get_data() == worn_im.get_data(),
				"troop %d: its arms layer %d is %s's worn painting, the texture its material wore" % [sl.row, int(c2.b), key])
		var rows_ok := true
		for s in MEN:
			var col := bt.vat.color_of(sl.base + s)
			if col.b != float(sl.row) or col.a != float(s):
				rows_ok = false
		_check(rows_ok, "troop %d: each man's dye row and his index in his troop (his variation as in his own draw)" % sl.row)
		_check(c0.a == 1.0 and c1.a == 1.0, "troop %d: drawn and casting when made" % sl.row)
	# Places: in the troop's space, written in the world's; again when the troop moves.
	var sl0: Visual.Slice = troops[1][1]
	var node0: Node3D = troops[1][5]
	sl0.keep_up()
	var local := Transform3D(Basis(Vector3.UP, 0.4).scaled(Vector3.ONE * 0.09), Vector3(0.3, 0.0, -0.2))
	sl0.set_place(2, local)
	_check(sl0.batch.xfs[sl0.base + 2] == node0.global_transform * local and sl0.place_of(2) == local, "a man placed in his troop stands where his troop's node puts him in the world")
	node0.position += Vector3(1.0, 0.0, 2.0)
	sl0.keep_up()
	_check(sl0.batch.xfs[sl0.base + 2] == node0.global_transform * local, "and where it puts him once it has moved")
	_check(sl0.batch.box.has_point((node0.global_transform * local).origin), "the side's draw's box holds him")
	# Drawn and casting by troop.
	sl0.shown(false)
	sl0.casts(false)
	var others_on := true
	for t in troops:
		var s2: Visual.Slice = t[1]
		if s2 != sl0 and (s2.batch.dye.get_pixel(0, s2.row).a < 0.5 or s2.batch.dye.get_pixel(1, s2.row).a < 0.5):
			others_on = false
	_check(sl0.batch.dye.get_pixel(0, sl0.row).a == 0.0 and sl0.batch.dye.get_pixel(1, sl0.row).a == 0.0 and others_on, "a troop hidden and not casting is that troop alone")
	sl0.shown(true)
	sl0.casts(true)
	_check(sl0.batch.dye.get_pixel(0, sl0.row).a == 1.0 and sl0.batch.dye.get_pixel(1, sl0.row).a == 1.0, "and drawn and casting again")
	# Clip calls reach his row of the side's draw.
	sl0.update_instance_alpha(3, 0.25)
	_check(sl0.custom_of(3).a == 0.25 and sl0.batch.vat.custom_of(sl0.base + 3).a == 0.25, "a man's clip and fade are his row's")
	# Draws.
	var old_draws := old_host.find_children("*", "MultiMeshInstance3D", true, false).size()
	var new_draws := new_host.find_children("*", "MultiMeshInstance3D", true, false).size()
	var kits := {}
	for u in UNITS:
		kits[String(units[u]["asset"])] = true
	_check(old_draws == UNITS.size() and new_draws == kits.size(), "draws: %d troops in %d kits, %d draws a draw a troop, %d a draw a kit" % [UNITS.size(), kits.size(), old_draws, new_draws])
	print("BATCH %d failures" % fail)
	old_host.queue_free()
	new_host.queue_free()
	await process_frame
	main.free()
	quit(1 if fail > 0 else 0)
