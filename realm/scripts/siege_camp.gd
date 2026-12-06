extends Node3D
## The besiegers' camp and their engines (North Star docs/art/target/04-siege.jpg; Stronghold's and Age of
## Empires II's engines built on the spot and worked by their crews, Total War's camp; research rule 13: three
## rings read at a glance, the town and its wall, a band of open ground with the engines and the assault
## parties, the camp of tents and cook fires behind). scenes.gd pitches it for a siege when the switch is on.
##
## The camp: a palisade of stakes and planking in front of rows of tents in the besieger's colours, cook fires
## with men sat round them, the baggage wagons behind; a ram and a siege tower waiting in the band. The engines
## (Meshy's catapult) rise in a line in the band, ahead of the storm host, where they stand while carpenters hammer, then their crews work them: the arm
## drawn back, a stone loaded, the arm whips over and the stone flies on its arc to the wall, where it brings
## down the stones the town's wear has doomed (walls.gd aim/strike: the wear is the bridge's damage fact; the
## view decides nothing). The walls' archers shoot at the crews (scenes.gd's volleys, marks()).
##
## Made of blocks: Kenney's Castle Kit (CC0: the engines with their own arm nodes, the ram, the tower, the
## palisade), the realistic kit's wagons, barrels, crates and fire pits, fire.gd's flames. The tents are
## Godot's PrismMesh in the house's canvas: no tent model is on disk (Kenney's Survival Kit, CC0, has them).
## Knobs: data/siege.json. Pitched with every siege (scenes.gd _siege).

const Data := preload("res://scripts/data.gd")
const Later := preload("res://scripts/later.gd")
const Real := preload("res://scripts/realistic.gd")
const Particles := preload("res://scripts/particles.gd")
const Pool := preload("res://scripts/pool.gd")  # burst nodes reused, not remade (P6): stones, their trails, dust
const Heraldry := preload("res://scripts/heraldry.gd")  # the besieger's pennants over its tents
const CampKit := preload("res://scripts/camp_kit.gd")  # the canvas and the cook fires, as every camp
const Mover := preload("res://scripts/mover.gd")  # the one way to move (CLAUDE.md): the ram, the tower and their crews
const Works := preload("res://scripts/works.gd")  # the sky's night: a bribed man slips out only after dark

var scenes: Node
var root: Node3D
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand: an engine claims its ground
const Bulk := preload("res://scripts/bulk.gd")  # the one drawer of repeated small things: trench, tents, baggage
const REACH := 1000.0  # the camp's bulk-drawn things stand as far as its nodes did (no draw distance of their own)
var r: RandomNumberGenerator
var at: Vector3  # the town
var base := 0.0  # the camp's middle, as an angle round the town
var camp_r := 0.0  # where the companies stand
var col := Color.DARK_RED
var house := {}  # the besieger's, whose pennants fly over its tents
var engines := []  # {node, arm, kind, crew: [marks], from, built}
var _crews := []  # every crewman as the walls' archers see him: {node, alive, rank, kit}
var _stone_mesh: SphereMesh
var _stone_mat: StandardMaterial3D
var _wood: Material
var _stakes := []  # the palisade's pieces, middle first: [angle off the middle, model, place] (works() raises them)
var _stake_draws: Array = []  # the palisade drawn in bulk (ISSUES M14): a streamed batch a piece of each model (_stakes_drawn)
var _trenches := 0  # trench lines dug so far
var _approach := ""  # how the besieger now means to take the town after a failed storm (bridge siegecraft.js): mine, starve, bribe or ""
var _ways: Node3D  # what that approach has put on the ground; cleared when it changes
var _spoil: MeshInstance3D  # mine: the heap of dug earth by the mine's mouth
var _turncoat := {}  # bribe: {node, home, meet, out}: the man of the town who slips out to the besieger's officer
var _rolling := []  # the ram and the tower on their way to the wall: {node, kind, crew, to, from, t, beat, rolling, at_wall}
var _pieces := 0  # camp pieces holding their ground ("camp <id> <n>" claims, _set_piece), let go with the camp


## The camp pitched for a siege of the town at `town`: `middle` the angle its middle stands at, `line` where
## its companies stand (world units from the town), `colour` the besieger's, `count` the bridge's engines.
## `pace` (the siege's _pace: true while it goes on) is awaited between the palisade's stakes, each claiming its ground;
## the stakes are drawn in bulk, a batch a model's piece (_stakes_drawn), raised season by season (works), so the
## slicing is never seen; what shows at once (tents, fires, wagons, the parked carts and the engines) is still set down
## whole in one step (gate r6: scenes.play.siege 106 ms; ISSUES M14).
func pitch(s: Node, siege: Node3D, town: Vector3, middle: float, line: float, colour: Color, count: int, rng: RandomNumberGenerator, besieger := {}, pace := Callable()) -> void:
	scenes = s
	root = siege
	at = town
	base = middle
	camp_r = line
	col = colour
	house = besieger
	r = rng
	name = "SiegeCamp"
	root.add_child(self)
	if not await _palisade(pace):
		return
	_stakes.sort_custom(func(x, y): return float(x[0]) < float(y[0]))
	_stakes_drawn()
	works(0)
	_tents()
	_fires()
	_wagons()
	_parked()
	var k: Dictionary = Data.value("siege", "engines", {})
	var angles: Array = k.get("angles", [0.0])
	if OS.get_cmdline_user_args().has("--wall-demo"):
		count = angles.size()  # the demo's wall falls within a take: every engine at it
	# A besieging host builds engines on the spot (Stronghold's and Age of Empires II's carpenters in the camp), at
	# least engines.least of them whatever Freeciv's companies hold (g37/g38 siege: one catapult against the wall).
	for e in clampi(maxi(count, int(k.get("least", 1))), 1, angles.size()):
		_engine(float(angles[e]), k)


## Whether pitching goes on after `pace` (none: at once), and this camp is still standing.
func _on(pace: Callable) -> bool:
	if pace.is_valid() and not await pace.call():
		return false
	return is_instance_valid(self) and is_inside_tree()


## The besiegers' works after `seasons` of the siege (siege.json works; Total War's siege works, Age of Empires'
## and Stronghold's camps that dig in): the palisade rises from its middle outward (first: the share standing in the
## first season, all of it by the next), then each season from trench_from on another trench line is dug in front of
## it toward the walls (trench.lines at most), its spoil heaped on the camp side. Only ever grows.
func works(seasons: int) -> void:
	var k: Dictionary = Data.value("siege", "works", {})
	var share := 1.0 if seasons >= 1 else float(k.get("first", 0.4))
	_stakes_shown(ceili(_stakes.size() * share))
	var t: Dictionary = k.get("trench", {})
	var lines: Array = t.get("at", [0.75, 1.2])
	var want := clampi(seasons - int(t.get("from", 2)) + 1, 0, lines.size())
	while _trenches < want:
		_trench(camp_r - float(lines[_trenches]), t)
		_trenches += 1


## How the besieger means to take the town now its storm has failed (bridge /world sieges approach and dug,
## siegecraft.js; casebook, War and sieges: A siege is a season; Stronghold's tunnellers, Total War's starving out,
## Medieval II's bribed gate). siege.json approach: mine, a timbered mine mouth dug in the band toward the wall, its
## spoil heaped higher each season dug, sappers digging and carrying at it; starve, picket posts with their fires
## closing the town all round, no way in or out; bribe, after dark a man of the town slips out of the gate to the
## besieger's officer waiting halfway, whispers, and goes back in. Called each season; a new approach clears the old.
func approach(kind: String, dug: int) -> void:
	if kind == _approach:
		if kind == "mine":
			_heap(dug)
		return
	_approach = kind
	if is_instance_valid(_ways):
		_ways.queue_free()
	_spoil = null
	_turncoat = {}
	_ways = Node3D.new()
	root.add_child(_ways)
	var k: Dictionary = (Data.value("siege", "approach", {}) as Dictionary).get(kind, {})
	if has_method("_way_" + kind):
		call("_way_" + kind, k, dug)


## The mine: a mouth of timber in the band toward the wall, a dark hole under its lintel, the spoil heaped beside it,
## sappers digging and carrying the earth out.
func _way_mine(k: Dictionary, dug: int) -> void:
	var a := r.randf_range(-0.25, 0.25)
	var p := _arc(a, camp_r - float(k.get("in", 1.5)))
	var mouth := Node3D.new()
	mouth.position = p
	mouth.rotation.y = _x_to_town(p) + PI  # its open side to the camp, the tunnel running on under the wall
	_ways.add_child(mouth)
	var w := float(k.get("width", 0.16))
	var h := float(k.get("height", 0.16))
	var hole := StandardMaterial3D.new()
	hole.albedo_color = Color(0.05, 0.04, 0.03)
	hole.roughness = 1.0
	for part in [[Vector3(0.03, h, 0.03), Vector3(0, h * 0.5, -w * 0.5), _timber()], [Vector3(0.03, h, 0.03), Vector3(0, h * 0.5, w * 0.5), _timber()],
			[Vector3(0.04, 0.03, w + 0.06), Vector3(0, h, 0), _timber()], [Vector3(0.01, h * 0.92, w * 0.95), Vector3(0.02, h * 0.46, 0), hole]]:
		var m := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = part[0]
		m.mesh = box
		m.position = part[1]
		m.material_override = part[2]
		mouth.add_child(m)
	var side := Vector3(cos(base + a + PI * 0.5), 0, sin(base + a + PI * 0.5))
	_spoil = MeshInstance3D.new()
	var heap := SphereMesh.new()
	heap.radius = 1.0
	heap.height = 2.0
	heap.radial_segments = 12
	heap.rings = 6
	_spoil.mesh = heap
	var earth := StandardMaterial3D.new()
	earth.albedo_color = Color(0.36, 0.28, 0.2)
	earth.roughness = 1.0
	_spoil.material_override = earth
	_spoil.position = scenes.ground(p + side * float(k.get("heap_off", 0.32)))
	_ways.add_child(_spoil)
	_heap(dug)
	var clips: Array = k.get("clips", ["Digging"])
	for i in int(k.get("sappers", 3)):
		var q := p + side * r.randf_range(-0.3, 0.3) + Vector3(cos(base + a), 0, sin(base + a)) * r.randf_range(0.1, 0.3)
		var m: Dictionary = _crewman(q, [clips[i % clips.size()]])
		(m["node"] as Node3D).reparent(_ways)


## The spoil heap's size after `dug` seasons of digging (siege.json approach.mine heap: its radius at the start and
## added each season, flattened to its rise).
func _heap(dug: int) -> void:
	if not is_instance_valid(_spoil):
		return
	var k: Dictionary = (Data.value("siege", "approach", {}) as Dictionary).get("mine", {})
	var rad := float(k.get("heap", 0.08)) + float(k.get("heap_per", 0.06)) * dug
	_spoil.scale = Vector3(rad, rad * float(k.get("heap_rise", 0.45)), rad)


## The starving ring: picket posts all round the town, out of the camp's own arc, each a fire and its watch.
func _way_starve(k: Dictionary, _dug: int) -> void:
	var n := int(k.get("posts", 10))
	var skip := float(k.get("skip", 0.9))
	var clips: Array = k.get("clips", ["Idle"])
	for i in n:
		var a := wrapf(TAU * i / float(n) + r.randf_range(-0.05, 0.05), -PI, PI)
		if absf(a) < skip:
			continue  # the camp itself closes that side
		var p := _arc(a, camp_r + float(k.get("out", 0.0)))
		if not scenes._footing(p):
			continue
		CampKit.fire(scenes, _ways, p, col, int(k.get("sitters", 1)), r)
		for j in int(k.get("watch", 2)):
			var q := p + Vector3(cos(base + a), 0, sin(base + a)) * -0.18 + Vector3(r.randf_range(-0.12, 0.12), 0, r.randf_range(-0.12, 0.12))
			var m: Dictionary = _crewman(q, [clips[r.randi() % clips.size()]])
			(m["node"] as Node3D).reparent(_ways)


## The bribed gate: the besieger's officer waits halfway between the camp and the gate nearest it; after dark the
## man inside slips out to him and back (_turn_coat).
func _way_bribe(k: Dictionary, _dug: int) -> void:
	var g := _gate(middle(), float(k.get("reach", 4.0)))
	if g.is_empty():
		return  # no gate on the camp's side: the bargain is struck out of sight
	var gate: Vector3 = g[0]
	var meet := gate.lerp(middle(), float(k.get("meet", 0.45)))
	var officer: Node3D = scenes.people.make(r, "soldier", col, "adult")
	officer.position = scenes.stand(meet)
	officer.rotation.y = atan2(gate.x - meet.x, gate.z - meet.z)
	_ways.add_child(officer)
	scenes.people.play(officer, "Idle", 1.0)
	var man: Node3D = scenes.people.make(r, "townsfolk", Color.WHITE, "adult", "", "male")
	man.position = scenes.stand(gate)
	man.visible = false
	_ways.add_child(man)
	var mv := Mover.of(man)
	mv.clip = String(k.get("clip", "Sneak"))
	mv.speed = float(k.get("pace", 0.12))
	_turncoat = {"node": man, "home": gate, "meet": meet + (gate - meet).normalized() * 0.14, "out": false, "officer": officer}


## The bribed man's night: out of the gate once it is dark, to the officer; a whisper (siege.json approach.bribe
## talk_s) and a purse; back in, unseen by day.
func _turn_coat() -> void:
	var t := _turncoat
	var man: Node3D = t.get("node")
	if not is_instance_valid(man) or bool(t["out"]) or not Works.dark():
		return
	t["out"] = true
	man.visible = true
	var k: Dictionary = (Data.value("siege", "approach", {}) as Dictionary).get("bribe", {})
	Mover.of(man).go(t["meet"], func():
		if not is_instance_valid(man):
			return
		scenes.people.play(man, "Telling_Secret", 1.0)
		if is_instance_valid(t["officer"]):
			scenes.people.play(t["officer"], "Nod_Yes", 1.0)
		Later.after(man, float(k.get("talk_s", 6.0)), func():
			if not is_instance_valid(man):
				return
			if is_instance_valid(t["officer"]):
				scenes.people.play(t["officer"], "Idle", 1.0)
			Mover.of(man).go(t["home"], func():
				if not is_instance_valid(man):
					return
				man.visible = false
				get_tree().create_timer(float(k.get("again_s", 40.0)), false).timeout.connect(func(): t["out"] = false))))


## One trench line along the arc at `rad` from the town: dark dug earth in segments, a low bank of spoil behind it.
func _trench(rad: float, t: Dictionary) -> void:
	var span := float(t.get("span", 0.9))
	var w := float(t.get("width", 0.07))
	var dug := StandardMaterial3D.new()
	dug.albedo_color = Color(0.24, 0.19, 0.14)
	dug.roughness = 1.0
	var spoil := StandardMaterial3D.new()
	spoil.albedo_color = Color(0.4, 0.32, 0.23)
	spoil.roughness = 1.0
	var seg := float(t.get("segment", 0.18))
	# One box a part, every segment a copy of it drawn in bulk (bulk.gd: a trench was a node a segment).
	var parts := []
	for part in [[dug, w, 0.004, 0.0], [spoil, w * 0.7, 0.018, w * 0.9]]:
		var box := BoxMesh.new()
		box.size = Vector3(seg * 1.02, float(part[2]), float(part[1]))
		box.material = part[0]
		parts.append([box, float(part[2]), float(part[3])])
	var a := -span
	while a < span:
		var mid := a + seg / rad * 0.5
		var p := _arc(mid, rad)
		if scenes._footing(p):
			var yaw := -(base + mid) + PI * 0.5  # along the arc
			var out := Vector3(cos(base + mid), 0, sin(base + mid))  # away from the town: the camp side
			for part: Array in parts:
				Bulk.add(part[0], Transform3D(Basis(Vector3.UP, yaw), scenes.ground(p + out * float(part[2])) + Vector3(0, float(part[1]) * 0.5, 0)), root, REACH, true)
		a += seg / rad


## The camp's middle among its tents (world), for framing it.
func middle() -> Vector3:
	return _arc(0.0, camp_r + 0.6)


## The crews, for the walls' archers to shoot at (scenes.gd _arrows' marks).
func marks() -> Array:
	return _crews.filter(func(m): return m["alive"] and is_instance_valid(m["node"]))


func _arc(a: float, rad: float) -> Vector3:
	return scenes.ground(at + Vector3(cos(base + a), 0, sin(base + a)) * rad)


## Facing the town from `p`: the yaw that turns a model's +X toward it.
func _x_to_town(p: Vector3) -> float:
	var d := at - p
	return atan2(-d.z, d.x)


# --- the camp ------------------------------------------------------------------

## Stakes and planking in front of the tents, along the camp line, with gaps where the companies go out.
func _palisade(pace := Callable()) -> bool:
	var k: Dictionary = Data.value("siege", "palisade", {})
	var rad := camp_r + float(k.get("at", 0.35))
	var w := float(k.get("width", 0.22))
	var span := float(k.get("span", 0.95))
	var gaps: Array = k.get("gaps", [])
	var half := float(k.get("gap_half", 0.09))
	var models: Array = Real.variants("palisade")
	var step := w / rad
	var a := -span
	var i := 0
	while a <= span:
		if not gaps.any(func(g): return absf(a - float(g)) < half):
			if not await _on(pace):
				return false
			var p := _arc(a, rad)
			var t := Vector3(-sin(base + a), 0, cos(base + a))  # along the line
			if scenes._footing(p) and _set_piece(p, Vector2(w * 0.5, float(k.get("depth", 0.06)) * 0.5), atan2(-t.z, t.x)):
				# A length of the model where its scene stood (at p, turned along the line, the stake's width), drawn in
				# bulk with the rest (_stakes_drawn) and raised season by season (works).
				var yaw := atan2(-t.z, t.x) + r.randf_range(-0.05, 0.05)
				var place := Transform3D(Basis.from_euler(Vector3(0.0, yaw, 0.0)).scaled_local(Vector3.ONE * w), p)
				_stakes.append([absf(a), i % maxi(models.size(), 1), place])
		a += step
		i += 1
	return true


## Rows of tents in the house's canvas behind the palisade, each turned along its row.
func _tents() -> void:
	var k: Dictionary = Data.value("siege", "tents", {})
	var sz: Array = k.get("size", [0.26, 0.2, 0.36])
	var span := float(k.get("span", 0.85))
	# Woven canvas (the props kit's banner cloth, laid on in triplanar): the house's own colour, only a little
	# toward linen (half toward cream read as salmon pink beside a red house, batch 8b), and plain linen.
	var canvas := CampKit.cloth(col.lerp(Color(0.9, 0.85, 0.72), float(k.get("canvas", 0.15))))
	var plain := CampKit.cloth(Color(0.82, 0.76, 0.62))
	var tents := []  # the house's canvas and plain linen, each one prism every tent of it copies (bulk.gd)
	for cloth in [canvas, plain]:
		var mesh := PrismMesh.new()
		mesh.size = Vector3(float(sz[0]), float(sz[1]), float(sz[2]))
		mesh.material = cloth
		tents.append(mesh)
	for row in k.get("rows", [0.75]):
		var rad := camp_r + float(row)
		var step := float(k.get("every", 0.38)) / rad
		var a := -span + r.randf_range(0.0, step * 0.5)
		var n := 0
		while a <= span:
			var p := _arc(a + r.randf_range(-0.02, 0.02), rad + r.randf_range(-0.06, 0.06))
			var turn := -(base + a) + r.randf_range(-0.15, 0.15)
			if scenes._footing(p) and _set_piece(p, Vector2(float(sz[0]), float(sz[2])) * 0.5, turn):
				var place := Transform3D(Basis(Vector3.UP, turn), p + Vector3(0, float(sz[1]) * 0.5, 0))  # ridge along the row
				Bulk.add(tents[0] if n % 3 != 2 else tents[1], place, root, REACH, true)  # the house's canvas, now and then plain
				if n % int(k.get("pennant_every", 3)) == 0:  # the house's pennant on the ridge's end (WC3's worn colour)
					var flag := Heraldry.standard(house, col, float(k.get("pennant", 0.14)))
					flag.transform = place * Transform3D(Basis.IDENTITY, Vector3(0, float(sz[1]) * 0.5, float(sz[2]) * 0.45))
					root.add_child(flag)
			a += step
			n += 1


## A camp piece (a stake length, a tent, a wagon and its barrels) set down at `p`, `half` its half size along its own
## x and z, turned `yaw`: only where ground.gd says that whole ground is free (no regiment, engine, town piece or
## water), and then it holds it ("camp" claim, as an engine does), so a host set down after keeps off it (Mac
## 2026-11-15, Sunspire: tents and the stake row drawn through regiment blocks). False where it isn't free.
func _set_piece(p: Vector3, half: Vector2, yaw: float) -> bool:
	var poly := PackedVector2Array()
	for c in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
		var q: Vector3 = Transform3D(Basis(Vector3.UP, yaw), p) * Vector3((c as Vector2).x, 0, (c as Vector2).y)
		poly.append(Vector2(q.x, q.z))
	if not Ground.area_free(poly):
		return false
	Ground.claim("camp %d %d" % [get_instance_id(), _pieces], poly, "camp")
	_pieces += 1
	return true


func _exit_tree() -> void:
	for i in _pieces:
		Ground.release("camp %d %d" % [get_instance_id(), i])
	_pieces = 0
	for d: Dictionary in _stake_draws:
		Bulk.unstream(d["mmi"])
	_stake_draws = []


## The palisade's stakes drawn in bulk (ISSUES M14; was a scene a stake, each of its meshes a node): each piece of each
## palisade model (Real.variants, its scene read once) is one streamed batch (Bulk.stream) holding that piece of every
## stake of the model in the stakes' order (middle first), its room from Bulk.room, sent whole by Bulk.send. Each piece
## stands where the scene put it (the stake's place, then the piece's own place in the scene), in the timber, casting
## shadows as the scene's meshes did. None drawn until works() raises them.
func _stakes_drawn() -> void:
	var pieces := {}  # model -> [[mesh, its place in the model's scene], ...]
	for st: Array in _stakes:
		if not pieces.has(int(st[1])):
			pieces[int(st[1])] = _model_pieces(Real.path_of("palisade", int(st[1])))
	var whole := root.global_transform
	for m: int in pieces:
		var of := PackedInt32Array()  # the stakes (by their order) this model's batches draw
		for i in _stakes.size():
			if int(_stakes[i][1]) == m:
				of.append(i)
		for piece: Array in pieces[m]:
			var mesh: Mesh = piece[0]
			var cap := Bulk.room(0, of.size())
			var buf := PackedFloat32Array()
			buf.resize(cap * Bulk.STREAM_FLOATS)
			var box := AABB()
			for c in of.size():
				var xf: Transform3D = whole * (_stakes[of[c]][2] as Transform3D) * (piece[1] as Transform3D)
				Bulk.pack(buf, c, xf, Color.WHITE, Color(0, 0, 0, 0))
				box = xf * mesh.get_aabb() if c == 0 else box.merge(xf * mesh.get_aabb())
			var mmi := Bulk.stream(mesh, self, true)
			mmi.name = "Palisade"
			mmi.material_override = _timber()  # the kit's palette read as flat salmon (batch 8b)
			_stake_draws.append({"mmi": mmi, "buf": buf, "cap": cap, "box": box, "of": of})


## The first `shown` stakes (middle first) drawn, the rest not yet raised: each batch draws its copies among them.
func _stakes_shown(shown: int) -> void:
	for d: Dictionary in _stake_draws:
		var of: PackedInt32Array = d["of"]
		var used := 0
		while used < of.size() and of[used] < shown:
			used += 1
		Bulk.send(d["mmi"], d["buf"], int(d["cap"]), used, d["box"])


## Each mesh of a model's scene with its place in the scene (the scene read once a model and freed again).
static func _model_pieces(path: String) -> Array:
	var out: Array = []
	var scene: Node3D = (load(path) as PackedScene).instantiate()
	for mi in scene.find_children("*", "MeshInstance3D", true, false):
		if (mi as MeshInstance3D).mesh == null:
			continue
		var xf := Transform3D.IDENTITY
		var n: Node = mi
		while n != null and n != scene:
			xf = (n as Node3D).transform * xf
			n = n.get_parent()
		out.append([(mi as MeshInstance3D).mesh, xf])
	scene.free()
	return out


## The village kit's timber (its fence's wood), laid on in triplanar: the palisade's stakes and planks.
func _timber() -> Material:
	if _wood == null:
		_wood = Real.dyed(null, {"like": "Prop_WoodenFence_Single", "triplanar": 0.9})
	return _wood


## Cook fires among the tents, flames and a pit, men sat round them.
func _fires() -> void:
	var k: Dictionary = Data.value("siege", "fires", {})
	var n := int(k.get("count", 4))
	for i in n:
		var a := lerpf(-0.7, 0.7, (i + 0.5) / float(n)) + r.randf_range(-0.05, 0.05)
		var p := _arc(a, camp_r + float(k.get("at", 0.95)))
		if not scenes._footing(p):
			continue
		CampKit.fire(scenes, root, p, col, int(k.get("sitters", 2)), r)


## The baggage behind the tents: wagons and carts, barrels and crates by them.
func _wagons() -> void:
	var k: Dictionary = Data.value("siege", "wagons", {})
	var n := int(k.get("count", 3))
	for i in n:
		var a := lerpf(-0.6, 0.6, (i + 0.5) / float(n)) + r.randf_range(-0.08, 0.08)
		var p := _arc(a, camp_r + float(k.get("at", 1.55)))
		var props := float(k.get("props_reach", 0.3))  # the barrels and crates stand round it within this
		if not scenes._footing(p) or not _set_piece(p, Vector2(props, props), 0.0):
			continue
		var w: Node3D = Real.make(Real.one("wagon" if i % 2 == 0 else "cart"))
		if w:
			w.position = p
			w.rotation.y = r.randf() * TAU
			root.add_child(w)
		for j in int(k.get("props", 4)) / n + 1:  # barrels and crates by it, drawn in bulk (bulk.gd)
			var parts := Real.parts(Real.one(["barrel", "crate"][r.randi() % 2]))
			var place := Transform3D(Basis.IDENTITY, scenes.ground(p + Vector3(r.randf_range(-props, props) * 0.8, 0, r.randf_range(-props, props) * 0.8)))
			place.basis = Basis(Vector3.UP, r.randf() * TAU)
			for pt: Array in parts:
				Bulk.add(pt[0], place * (pt[1] as Transform3D), root, REACH, true)


## A ram and a siege tower waiting in the band, their men by them: the ram before the gate nearest the camp when
## the town has one on that side (then it batters the gate), the tower to the wall.
func _parked() -> void:
	var k: Dictionary = Data.value("siege", "parked", {})
	var kinds := ["siege_ram", "siege_tower"]
	var angles: Array = k.get("angles", [])
	var wall_r: float = camp_r - Data.num("siege", "band", 8.0)
	for i in mini(angles.size(), kinds.size()):
		var p := _arc(float(angles[i]), wall_r + float(k.get("from_wall", 1.1)))  # in the band, as the engines
		var yaw := _x_to_town(p)
		var out := float(k.get("ram_out" if kinds[i] == "siege_ram" else "tower_out", 0.15))
		var to := Vector3.INF
		if kinds[i] == "siege_ram":  # the ram waits in front of the gate nearest the camp, if one is in reach
			var g := _gate(_arc(0.0, wall_r), float(k.get("gate_reach", 3.5)))
			if not g.is_empty():
				var n: Vector3 = g[1]
				p = scenes.ground(g[0] + n * float(k.get("from_wall", 1.1)))
				to = scenes.ground(g[0] + n * float(k.get("gate_out", 0.45)))
				out = float(k.get("gate_out", 0.45))
				yaw = atan2(n.z, -n.x)  # its +X (the ram's head) toward the gate
		var m: Node3D = load(Real.path_of(kinds[i])).instantiate()
		scenes._fit(m, float(k.get("height", 0.5)) * (1.6 if kinds[i] == "siege_tower" else 1.0))
		var size := _ground_size(m)
		if not scenes._footing(p, maxf(size.x, size.y)):  # its whole body on clear, level ground
			m.free()
			continue
		root.add_child(m)
		scenes._weather(m)
		m.position = p
		m.rotation.y = yaw
		_hold(m, size)
		var crew := []
		var men := int(k.get("ram_crew", 8)) if kinds[i] == "siege_ram" else int(k.get("crew", 2))
		for j in men:
			crew.append(_crewman(p + Vector3(r.randf_range(-0.2, 0.2), 0, r.randf_range(-0.2, 0.2)), ["Idle", "Looking_Around", "Weight_Shift"]))
		# Then pushed up to the wall (04-siege: the ram at the wall, the tower against it): after roll_after_s,
		# its crew behind it at pace, the ram to batter the wall's face, the tower to stand against it.
		if to == Vector3.INF:
			to = _wall_face(p, out)
		if to != Vector3.INF:
			var go := {"node": m, "kind": kinds[i], "size": size, "crew": crew, "from": p, "to": to, "out": out, "t": -float(k.get("roll_after_s", 10.0)) - i * 4.0, "beat": 0.0}
			_rolling.append(go)


## The ways the ram and the tower come at the wall (research note step 9, the siege's lanes): where each will stand
## against it (world), for the garrison's defender blocks opposite them.
func lanes() -> Array:
	return _rolling.map(func(g): return g["to"])


## Where the rolling tower stands against the wall once it has docked (its bridge down), else INF.
func tower_at_wall() -> Vector3:
	for g in _rolling:
		if g["kind"] == "siege_tower" and g.get("at_wall", false) and is_instance_valid(g["node"]):
			return (g["node"] as Node3D).global_position
	return Vector3.INF


## The wall's outer face in front of `p`, `out` metres off it, on the ground (world), or INF (no wall).
func _wall_face(p: Vector3, out: float) -> Vector3:
	var walls: Node = Engine.get_meta("stone_walls") if Engine.has_meta("stone_walls") else null
	if walls == null or not walls.has_method("face_toward"):
		return Vector3.INF
	var f: Vector3 = walls.face_toward(p, out)
	return scenes.ground(f) if f != Vector3.INF else f


## The gate nearest `from` within `reach`: [the gate's middle on the ground, its way out], or [] (an unwalled town,
## the demo wall, or no gate on the camp's side).
func _gate(from: Vector3, reach: float) -> Array:
	var walls: Node = Engine.get_meta("stone_walls") if Engine.has_meta("stone_walls") else null
	if walls == null or not walls.has_method("gate_toward"):
		return []
	return walls.gate_toward(from, reach, 0.0)


## The ram and the tower on their way: each goes to the wall by its Mover at the crew's pace (its route from the
## realm's navigation, its turning left to the camp's aim: the model faces the town on its x), its crew pushing
## behind by theirs; then the ram swings at the wall every blow_s, a blow and a burst of dust (walls.gd strike: a
## doomed stone falls to it), its crew heaving.
func _roll(dt: float) -> void:
	var k: Dictionary = Data.value("siege", "parked", {})
	for g in _rolling:
		var m: Node3D = g["node"]
		if not is_instance_valid(m):
			continue
		var t0 := float(g["t"])
		g["t"] = t0 + dt
		if float(g["t"]) < 0.0:
			continue
		var dir: Vector3 = (g["to"] - g["from"]).normalized()
		if g.get("rolling", false) and m.global_position.distance_to(g.get("stamped", Vector3.INF)) > 0.05:
			g["stamped"] = m.global_position
			_stamp(m, g["size"])
		if not g.get("at_wall", false):
			var pace := float(k.get("pace", 0.12))
			if not g.get("rolling", false):
				g["rolling"] = true
				# It keeps its ground as it rolls (the claim goes with it, _stamp), by the engines' map (nav_world.gd: kept
				# its half-width off what stands, every regiment's block carved out; Mac 2026-11-15, Sunspire: a tower through
				# a regiment), and the fight's men step round its claim (army_melee.gd: held ground in their crowd); a
				# regiment of its own side in its way opens a lane (army_field.gd _make_way reads way_to and half).
				m.set_meta("way_to", g["to"])
				m.set_meta("half", maxf(g["size"].x, g["size"].y))
				var mv: Node = Mover.of(m)
				mv.nav = &"engine"  # kept its own half-width off every block and wall (nav_world.gd bodies.engine)
				mv.speed = pace
				mv.clip = ""  # an engine: nothing to play
				mv.turn_rate = 0.0  # it keeps the camp's aim at the wall
				Mover.of(m).go(g["to"], func():
					g["at_wall"] = true
					m.remove_meta("way_to"))
				for c in g["crew"]:
					if c["alive"] and is_instance_valid(c["node"]):
						Mover.of(c["node"]).clip = "Pushing"
			_mind_the_way(g, m, pace, dt, k)
			var j := 0
			for c in g["crew"]:
				if c["alive"] and is_instance_valid(c["node"]):
					Mover.of(c["node"]).toward(m.global_position + _crew_spot(g, j, dir, k), pace * 1.1, dir)
				j += 1
			if not g.get("at_wall", false):
				continue
		if not g.get("crew_still", false):  # at the wall: the crew stop pushing where they are
			g["crew_still"] = true
			for c in g["crew"]:
				if c["alive"] and is_instance_valid(c["node"]):
					Mover.of(c["node"]).stop()
		if g["kind"] != "siege_ram":
			if not g.get("there", false):
				g["there"] = true
				for c in g["crew"]:
					if c["alive"] and is_instance_valid(c["node"]):
						scenes.people.play(c["node"], "Cheering", 1.0)
			continue
		# The ram at the wall: drawn back and driven in, a blow at the end of each swing.
		g["beat"] = float(g["beat"]) + dt
		var blow := float(k.get("blow_s", 1.8))
		var b := fmod(float(g["beat"]), blow) / blow
		var back := float(k.get("swing", 0.08))
		var off := -back * smoothstep(0.0, 0.7, b) if b < 0.7 else -back * (1.0 - smoothstep(0.7, 0.8, b))
		m.global_position = scenes.ground(g["to"]) + dir * off
		var hit_now: bool = b >= 0.8 and not g.get("struck", false)
		if b < 0.8:
			g["struck"] = false
		if hit_now:
			g["struck"] = true
			var walls: Node = Engine.get_meta("stone_walls") if Engine.has_meta("stone_walls") else null
			var face: Vector3 = g["to"] + dir * float(g["out"]) + Vector3(0, 0.12, 0)
			if walls and is_instance_valid(walls):
				walls.strike(face, dir)
			_puff(face, Color(0.55, 0.5, 0.42, 0.3), 1.0)
			for c in g["crew"]:
				if c["alive"] and is_instance_valid(c["node"]):
					scenes.people.play(c["node"], "Pushing", 1.2)


## Where crewman `j` pushes from, off the engine's middle (world, flat): the ram's crew in two files along its flanks,
## the ram rolling inside them (research note step 8: Total War's ram under its crew; parked.ram_crew men, ram_gap
## off its sides, ram_file apart along it), the tower's behind it (parked.behind) as before.
func _crew_spot(g: Dictionary, j: int, dir: Vector3, k: Dictionary) -> Vector3:
	var across := Vector3(-dir.z, 0, dir.x)
	if g["kind"] != "siege_ram":
		return -dir * float(k.get("behind", 0.35)) + across * (0.12 * (j - 0.5))
	var size: Vector2 = g["size"]  # its half length (its +x, along its way) and half width
	var per := maxi(1, int(ceil(float((g["crew"] as Array).size()) / 2.0)))
	var along := (float(j / 2) - (per - 1) * 0.5) * float(k.get("ram_file", 0.12))
	var off := size.y + float(k.get("ram_gap", 0.06))
	return dir * along + across * (off if j % 2 == 0 else -off)


func _crewman(p: Vector3, idle: Array) -> Dictionary:
	var f: Node3D = scenes.people.make(r, "soldier", col, "adult")
	f.position = scenes.stand(p)
	f.rotation.y = atan2(at.x - p.x, at.z - p.z) + r.randf_range(-0.8, 0.8)
	root.add_child(f)
	scenes.people.play(f, idle[r.randi() % idle.size()], r.randf_range(0.9, 1.1))
	var m := {"node": f, "alive": true, "rank": 1, "kit": "", "engaged": false}
	_crews.append(m)
	return m


# --- the engines ---------------------------------------------------------------

## An engine raised where it will stand while carpenters hammer, then worked by its crew.
func _engine(a: float, k: Dictionary) -> void:
	# In its own lane behind the storm host (research note step 8; Mac 2026-11-15: a catapult and its crew among the
	# blocks): engines.behind_host out past the host's middle (storm_host.from_wall from the wall's foot); where its own
	# angle's ground isn't level, the nearest level ground a few steps along the arc or further out (near), never in
	# toward the host, never dropped (group test 1: of three engines one stood in frame).
	var rad := camp_r - Data.num("siege", "band", 8.0) + Data.num("siege", "storm_host.from_wall", 3.6) + float(k.get("behind_host", 2.6))
	var node: Node3D = load(Real.path_of("catapult")).instantiate()  # Meshy's catapult (data/meshy.json replaces the catapult)
	scenes._fit(node, float(k.get("height", 0.7)))
	var size := _ground_size(node)
	var p := _level_near(a, rad, k.get("near", [0.06, 0.25, 8]), maxf(size.x, size.y), true)  # its whole body on clear, level ground
	if p == Vector3.INF:
		node.free()
		return
	root.add_child(node)
	scenes._weather(node)
	node.position = p
	node.rotation.y = _x_to_town(p)
	_hold(node, size)
	node.add_to_group("siege_engines")
	# Its arm, split out by the Meshy import: its own angles and tip (siege.json engines.kinds.catapult).
	var kk: Dictionary = (k.get("kinds", {}) as Dictionary).get("catapult", {})
	var arm: Node3D = node.find_child(String(kk.get("arm", "arm")), true, false)
	var e := {"node": node, "arm": arm, "kind": "catapult", "k": kk, "crew": [], "built": false}
	engines.append(e)
	var away: Vector3 = (p - at).normalized()
	away.y = 0.0
	var side := Vector3(-away.z, 0, away.x)
	for i in int(k.get("crew", 3)):
		e["crew"].append(_crewman(p + away * 0.22 + side * (i - 1) * 0.14, ["Hammer_Swing"]))
	# Rising where it stands (Age of Empires' building site), with dust as the timbers go up.
	var full := node.scale
	node.scale = Vector3(full.x, full.y * 0.05, full.z)
	var build := float(k.get("build_s", 12.0)) * r.randf_range(0.85, 1.15)
	var tw := node.create_tween()
	tw.tween_property(node, "scale", full, build).set_trans(Tween.TRANS_SINE)
	tw.tween_callback(func():
		e["built"] = true
		for m in e["crew"]:
			if m["alive"] and is_instance_valid(m["node"]):
				scenes.people.play(m["node"], "Cheering", 1.0)
		_cycle(e))
	var dust := Timer.new()
	dust.wait_time = 1.5
	dust.autostart = true
	node.add_child(dust)
	dust.timeout.connect(func():
		if e["built"]:
			dust.queue_free()
		else:
			_puff(p + Vector3(0, 0.05, 0), Color(0.55, 0.48, 0.38, 0.2)))


## An engine's half length and half width on the ground (world units, its own x and z, as fitted).
func _ground_size(n: Node3D) -> Vector2:
	var box := AABB()
	var first := true
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var b: AABB = (mi as MeshInstance3D).get_aabb()
		box = b if first else box.merge(b)
		first = false
	return Vector2(box.size.x * n.scale.x, box.size.z * n.scale.z) * 0.5 if not first else Vector2(0.2, 0.2)


## The ground an engine stands on is held while it stands (ground.gd claim, as a regiment's block): no host, camp or
## crew is set down through it (Mac 2026-11-15: a catapult inside a regiment). Let go when it goes.
func _hold(n: Node3D, size: Vector2) -> void:
	_stamp(n, size)
	var id := _hold_id(n)
	n.tree_exiting.connect(func(): Ground.release(id))


## A rolling engine never runs into a regiment: a moving block is not baked into the engines' map (nav_world.gd: only
## held ground that stands is; men step round a moving one by avoidance, and a tower can't), so it looks its own length
## plus parked.block_look ahead along its way and holds (its Mover at no pace) while a host's block lies there; held
## parked.block_reroute seconds, it asks its way afresh (a block that stopped is carved out by then: it goes round; a
## route asked before the block was carved is what ran the tower through it).
## (siege_activity_probe: a guard tower through regiment 6, once moving blocks went out of the maps.)
func _mind_the_way(g: Dictionary, m: Node3D, pace: float, dt: float, k: Dictionary) -> void:
	var mv: Node = Mover.of(m)
	var next: Vector3 = mv.heading_to()
	var blocked := false
	if next != Vector3.INF:
		var flat := Vector2(next.x - m.global_position.x, next.z - m.global_position.z)
		if flat.length() > 0.001:
			var size: Vector2 = g["size"]
			var ahead := flat.normalized() * float(k.get("block_look", 0.1))
			var xf := Transform3D(Basis(Vector3.UP, m.global_rotation.y), m.global_position)
			var poly := PackedVector2Array()
			for c in [Vector3(-size.x, 0, -size.y), Vector3(size.x, 0, -size.y), Vector3(size.x, 0, size.y), Vector3(-size.x, 0, size.y)]:
				var w: Vector3 = xf * (c as Vector3)
				poly.append(Vector2(w.x, w.z) + ahead)
			var box := Rect2(poly[0], Vector2.ZERO)
			for q in poly:
				box = box.expand(q)
			var now := PackedVector2Array()
			for q in poly:
				now.append(q - ahead)
			var hosts: Dictionary = Ground.claims_in(box, ["host"])
			for id in hosts:
				var block: PackedVector2Array = hosts[id][1]
				# Ahead only: a block that has walked onto where it stands already is the block's to leave.
				if not Geometry2D.intersect_polygons(poly, block).is_empty() and Geometry2D.intersect_polygons(now, block).is_empty():
					blocked = true
					break
	if not blocked:
		g["held"] = 0.0
		mv.speed = pace
		return
	mv.speed = 0.0
	g["held"] = float(g.get("held", 0.0)) + dt
	if float(g["held"]) >= float(k.get("block_reroute", 2.0)):
		g["held"] = 0.0
		mv.go(g["to"], func():
			g["at_wall"] = true
			m.remove_meta("way_to"))


## Its ground claimed where it stands now (a new claim by the same id replaces the last: a rolling engine's goes with it).
func _stamp(n: Node3D, size: Vector2) -> void:
	var xf := Transform3D(Basis(Vector3.UP, n.global_rotation.y), n.global_position)
	var poly := PackedVector2Array()
	for c in [Vector3(-size.x, 0, -size.y), Vector3(size.x, 0, -size.y), Vector3(size.x, 0, size.y), Vector3(-size.x, 0, size.y)]:
		var w: Vector3 = xf * (c as Vector3)
		poly.append(Vector2(w.x, w.z))
	Ground.claim(_hold_id(n), poly, "engine")



func _hold_id(n: Node3D) -> String:
	return "engine %d" % n.get_instance_id()


## Level ground for an engine at angle `a`, radius `rad` from the town, or the nearest of the steps round it
## (near: [radians along the arc, units out or in, steps]): first along the arc either way, then out and in (out
## only: never in toward the town, an engine's lane behind the host). INF when none of them is level ground.
func _level_near(a: float, rad: float, near: Array, body := 0.0, out_only := false) -> Vector3:
	var da := float(near[0]) if near.size() > 0 else 0.06
	var dr := float(near[1]) if near.size() > 1 else 0.25
	var n := int(near[2]) if near.size() > 2 else 8
	for i in n + 1:
		for sa in ([0] if i == 0 else [1, -1]):
			var p := _arc(a + da * i * sa, rad)
			if scenes._footing(p, body):
				return p
	for i in range(1, n + 1):
		for sr in ([1] if out_only else [1, -1]):
			for j in n + 1:
				for sa in ([0] if j == 0 else [1, -1]):
					var p := _arc(a + da * j * sa, rad + dr * i * sr)
					if scenes._footing(p, body):
						return p
	return Vector3.INF


## One throw, then the next after every_s: wind, load, throw (the stone lets go partway through the swing),
## settle. A crew all fallen stops the engine until men come back from the camp.
func _cycle(e: Dictionary) -> void:
	var k: Dictionary = Data.value("siege", "engines", {})
	var node: Node3D = e["node"]
	if not is_instance_valid(node):
		return
	var crew: Array = e["crew"].filter(func(m): return m["alive"] and is_instance_valid(m["node"]))
	if crew.is_empty():
		_recrew(e, k)
		return
	var kk: Dictionary = e["k"]
	var arm: Node3D = e["arm"]
	var rest := float(kk.get("rest", 0.0))
	var wind := float(kk.get("wind", 0.5))
	var throw_to := float(kk.get("throw", -2.0))
	var throw_s := float(k.get("throw_s", 0.45))
	var stone := _stone()
	var tw := node.create_tween()
	# Wind: the arm drawn back, the crew at the winch.
	tw.tween_callback(func():
		for m in crew:
			if m["alive"] and is_instance_valid(m["node"]):
				scenes.people.play(m["node"], "Pushing", r.randf_range(0.9, 1.1)))
	if arm:
		tw.tween_property(arm, "rotation:z", wind, float(k.get("wind_s", 2.6))).set_trans(Tween.TRANS_SINE)
	else:
		tw.tween_interval(float(k.get("wind_s", 2.6)))
	# Load: a stone set in the sling or bucket.
	tw.tween_callback(func():
		if crew[0]["alive"] and is_instance_valid(crew[0]["node"]):
			scenes.people.play(crew[0]["node"], "PickUp_Table", 1.0)
		stone.visible = true
		_hold_stone(e, stone))
	tw.tween_interval(float(k.get("load_s", 1.2)))
	# Throw: the arm whips over; partway the stone lets go.
	if arm:
		tw.tween_property(arm, "rotation:z", throw_to, throw_s * float(kk.get("release", 0.7))).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_callback(func(): _loose(e, stone))
	if arm:
		tw.tween_property(arm, "rotation:z", throw_to * 1.06, throw_s * (1.0 - float(kk.get("release", 0.7))))
		tw.tween_property(arm, "rotation:z", rest, float(k.get("settle_s", 1.6))).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_callback(func():
		for m in crew:
			if m["alive"] and is_instance_valid(m["node"]):
				scenes.people.play(m["node"], ["Idle", "Looking_Around", "Pointing_Forward"][r.randi() % 3], 1.0))
	var every: Array = k.get("every_s", [6.0, 9.0])
	tw.tween_interval(r.randf_range(float(every[0]), float(every[1])))
	tw.tween_callback(_cycle.bind(e))


## Men from the camp take the fallen crew's places after crew_back_s, and the engine works again.
func _recrew(e: Dictionary, k: Dictionary) -> void:
	var t := get_tree().create_timer(float(k.get("crew_back_s", 20.0)), false)
	t.timeout.connect(func():
		if not is_instance_valid(e["node"]):
			return
		var p: Vector3 = e["node"].position
		var away: Vector3 = (p - at).normalized()
		away.y = 0.0
		var side := Vector3(-away.z, 0, away.x)
		e["crew"] = []
		for i in int(k.get("crew", 3)):
			e["crew"].append(_crewman(p + away * 0.22 + side * (i - 1) * 0.14, ["Idle"]))
		_cycle(e))


## The stone sits at the arm's tip until it lets go.
func _hold_stone(e: Dictionary, stone: MeshInstance3D) -> void:
	var arm: Node3D = e["arm"]
	if arm == null:
		stone.global_position = e["node"].global_position + Vector3(0, 0.35, 0)
		return
	var tip: Array = e["k"].get("tip", [-1.0, 0.0, 0.0])
	var held := Node3D.new()
	held.position = Vector3(float(tip[0]), float(tip[1]), float(tip[2]))
	arm.add_child(held)
	stone.set_meta("held", held)
	stone.global_position = held.global_position
	stone.set_process(true)


## Let go: the stone flies on its arc from where the arm let it go to a doomed stone of the wall (walls.gd),
## or into the town; it lands on the wall as a blow, or in a puff of dust.
func _loose(e: Dictionary, stone: MeshInstance3D) -> void:
	var k: Dictionary = Data.value("siege", "engines", {})
	var from := stone.global_position
	if stone.has_meta("held"):
		var held: Node3D = stone.get_meta("held")
		if is_instance_valid(held):
			from = held.global_position
			held.queue_free()
		stone.remove_meta("held")
	var walls: Node = Engine.get_meta("stone_walls") if Engine.has_meta("stone_walls") else null
	var on_wall: Vector3 = walls.aim(from) if walls else Vector3.INF
	if on_wall == Vector3.INF and walls and walls.has_method("face_toward"):
		# Nothing doomed (the wall holds: the bridge reports no damage there): it still comes down on the wall's face and
		# glances off in dust (walls.gd strike brings down only what the wear doomed), so every throw is seen to land.
		var face: Vector3 = walls.face_toward(from, 0.0)
		if face != Vector3.INF:
			on_wall = face + Vector3(0, float(k.get("glance_h", 0.25)), 0)
	var spread := float(k.get("spread", 0.8))
	var land: Vector3 = on_wall if on_wall != Vector3.INF else scenes.ground(at + Vector3(r.randf_range(-spread, spread), 0, r.randf_range(-spread, spread)))
	var top := maxf(from.y, land.y) + from.distance_to(land) * float(k.get("arc", 0.45))
	var flight := float(k.get("flight_s", 1.6)) * clampf(from.distance_to(land) / 2.5, 0.7, 1.6)
	# Its trail: a thin smear of dust behind it, so the arc reads from the camera (04-siege's flying stones).
	var tg: GPUParticles3D = Pool.take(&"siege_trail", func():
		var g: GPUParticles3D = scenes.puffs(Color(0.62, 0.58, 0.52, float(k.get("trail_alpha", 0.28))), int(k.get("trail", 24)), 0.9, 0.025, 0.06)
		g.local_coords = false
		Particles.fit(g, 3.0)  # left behind in the world as the stone flies: its box reaches back along the arc (2026-12-03)
		return g)
	stone.add_child(tg)
	tg.restart()  # a reused trail starts clean, nothing left from its last stone
	var tw := Pool.tween(stone)
	tw.tween_method(func(t: float):
		var q := from.lerp(land, t)
		q.y = lerpf(from.y, land.y, t) + (top - maxf(from.y, land.y)) * 4.0 * t * (1.0 - t)
		stone.global_position = q, 0.0, 1.0, flight)
	tw.tween_callback(func():
		# The stone gone, its trail let fade where it is.
		if is_instance_valid(tg):
			var at_end := tg.global_transform
			stone.remove_child(tg)
			root.add_child(tg)
			tg.global_transform = at_end
			tg.emitting = false
			Later.after(tg, 1.5, func(): Pool.give(tg))  # on the trail's own tween: never called once it is freed
		Pool.give(stone)
		if on_wall != Vector3.INF and walls and is_instance_valid(walls):
			walls.strike(land, (land - from).normalized())  # its own dust and falling stones
			for m in e["crew"]:
				if m["alive"] and is_instance_valid(m["node"]) and r.randf() < 0.5:
					scenes.people.play(m["node"], "Cheering", 1.0)
		else:
			_puff(land + Vector3(0, 0.05, 0), Color(0.5, 0.45, 0.38, 0.3), float(k.get("impact", 2.5))))  # a burst of earth where it lands


func _stone() -> MeshInstance3D:
	if _stone_mesh == null:
		_stone_mesh = SphereMesh.new()
		_stone_mesh.radius = 0.035
		_stone_mesh.height = 0.07
		_stone_mat = StandardMaterial3D.new()
		_stone_mat.albedo_color = Color(0.36, 0.34, 0.31)
	var s: MeshInstance3D = Pool.take(&"siege_stone", func():
		var m := MeshInstance3D.new()
		m.mesh = _stone_mesh
		m.material_override = _stone_mat
		return m)
	s.visible = false
	add_child(s)
	return s


## A held stone follows the arm's tip as it swings; the ram and the tower roll.
func _process(_delta: float) -> void:
	if not preload("res://scripts/perf_tools.gd").probing:
		_process_timed(_delta)
		return
	var t0 := Time.get_ticks_usec()
	_process_timed(_delta)
	preload("res://scripts/perf_tools.gd").add("siege_camp", Time.get_ticks_usec() - t0)  # its share of the frame (GOC_PERF_PROBE)


func _process_timed(_delta: float) -> void:
	_roll(_delta)
	if not _turncoat.is_empty():
		_turn_coat()
	for s in get_children():
		if s is MeshInstance3D and s.has_meta("held"):
			var held: Node3D = s.get_meta("held")
			if is_instance_valid(held):
				(s as MeshInstance3D).global_position = held.global_position


func _puff(p: Vector3, c: Color, big := 1.0) -> void:
	# One kind a look (colour and size): a puff's look is baked into its emitter, so like is reused for like (P6).
	var g: GPUParticles3D = Pool.take(StringName("siege_puff_%s_%.1f" % [c.to_html(), big]), func():
		var made: GPUParticles3D = scenes.puffs(c, int(6 * big * 2.0), 1.0 + 0.4 * big, 0.04 * big, 0.1 * big)
		made.one_shot = true
		made.explosiveness = 0.9
		return made)
	g.position = p
	root.add_child(g)
	g.restart()
	Later.after(g, 3.0, func(): Pool.give(g))
