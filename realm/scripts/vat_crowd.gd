extends Node
## The crowd on the GPU: every baked townsman past AT (people.json lod.vat) is one instance of his body's batch, his
## clip skinned in the vertex shader from the body's baked bone animation (tools/crowd_vat_bake.gd, crowd_vat.gdshader).
## 2026-12-03, Mac: "the RTX PRO 6000 does the work; crowds must be cheap on the CPU without losing the look", and the
## rule "the main thread never calculates; it only applies finished results". Kingsmere's main thread spent ~60 ms a
## frame in the engine posing hundreds of townsfolk's AnimationTrees and Skeleton3Ds and skinning them.
##
## 2026-12-03, second pass: this is the way a townsman is drawn, and a skeleton only for the few the lens is close to
## (AT, 6 units, both graphics levels) or anyone the game holds whole (People.keep_whole, meta "whole"). The bake is the
## body's full mesh at 30 fps, a change of move crossfades on the GPU (vat.xfade), and what he holds or wears on a bone
## (a tool, a weapon, a shield, the tabard, a belt) is drawn by a batch of its own following that bone's baked track.
##
## What a man in the tier costs the main thread:
##  - each frame, in flush(): his skeleton's place read and, when it moved, written into his batches' buffers; each
##    batch sent whole in one call (Bulk.send). His pace is measured over vat.window from those places (no node asked).
##  - only when his move changes: a move asked of him (People's crowd_hook), his gait changing (still, walk, run), a
##    one-off run out, or a stopped walker's wish due: his state machine (motion.gd) is given the time it is owed and
##    stepped once, and his instance's clip numbers written. Nothing of his is touched on the frames between.
## anim_lod.gd hands him over (enter) and takes him back (release) on its RECHECK looks; it never walks him each frame.

const Loader := preload("res://scripts/jobs.gd")  # resource reads on Jobs' own loader threads (never the pool)
const People := preload("res://scripts/people.gd")
const Data := preload("res://scripts/data.gd")
const Clock := preload("res://scripts/world_clock.gd")
const Gait := preload("res://scripts/gait.gd")
const Weapons := preload("res://scripts/weapons.gd")
const Bulk := preload("res://scripts/bulk.gd")
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's staging pot (spend_ok): entries and steps paced
const SHADER := preload("res://scripts/crowd_vat.gdshader")
const DIR := "res://baked/crowd/"
const STRIDE := 20  # floats a copy: transform 12, colour 4, custom 4 (Bulk.send)
const MARGIN := 0.5  # world units nearer than AT before a body is whole again, so one at the edge never flickers
const OWED_MOST := 2.0  # seconds of catch-up a body is given at most when it comes near
const BOX_EVERY := 2.0  # seconds between a batch's box drawn tight again round its copies (it only grows between)

static var AT: float = Data.num("people", "lod.vat", 6.0)
static var XFADE: float = Data.num("people", "vat.xfade", 0.2)
static var WINDOW: float = Data.num("people", "vat.window", 0.1)
## body -> {state: 0 loading / 1 in / -1 none, mesh, anim, clip_map, table, order, bones, fps, tall, width}, on the one
## cache (cache.gd). A body's bake is let go once no crowd batch or material holds its mesh and textures and none has
## asked in 120 s (it reads back from its files on a worker); a loading body is asked of every frame, so never idle.
static var _baked: RefCounted = preload("res://scripts/cache.gd").make("crowd bakes", 120.0, _bake_parts)
static var _missing := {}  # clips asked of the crowd and not baked: named once each (add them to people.json vat.clips)


## A batch: one mesh's copies (a body, or one mesh of something on a bone), our own copy of its buffer.
class Batch:
	var mmi: MultiMeshInstance3D
	var buf := PackedFloat32Array()
	var slots: Array[int] = []  # person instance id by copy
	var cap := 0
	var dirty := false
	var box := AABB()
	var fresh := true  # no copy placed since it was empty: the next one's place is its box
	var boxed := 0.0  # Clock seconds the box was last drawn tight


## A townsman in the tier.
class Rec:
	var kind := ""
	var bake: Dictionary  # his body's bake (_baked), read every frame without asking the cache (his batch holds it there)
	var body: Node3D
	var g: Gait  # how he moves (gait.gd): his clip, pace and time are read off it, never off a node
	var view: Node  # his picture (motion.gd), when he has one; null for a townsman who is only his record
	var skel: Node3D  # his skeleton, when he has one
	var rig := Transform3D()  # where his skeleton stands in his own frame, for one with none (people.gd meta "rig")
	var parts: Array = []  # [Batch, copy index]: his body first, then each mesh on his bones
	var atts: Array[int] = []  # the bone attachments those meshes came from (instance ids), to see when they change
	var xf := Transform3D()  # where his skeleton stood when last written
	var dye := 0.0  # packed sRGB bytes
	var dye_a := 0.0
	var clip := ""
	var st := ""
	var cur := 0  # clip index
	var start := 0.0  # Clock seconds his clip began
	var rate := 0.0  # frames a second (negative: once)
	var prev := 0
	var pstart := 0.0
	var prate := 0.0
	var blend := -1000.0  # Clock seconds the blend from prev began
	var synced := 0.0  # Clock seconds his state machine was last given its time
	var ends := INF  # a one-off runs out (his machine goes back to rest)
	var due := INF  # a look at his machine after he stops (a wished move comes back after motion.SETTLE)
	var asked := ""
	var w_pos := Vector3.ZERO  # where the pace window began
	var w_t := 0.0
	var vel := Vector3.ZERO
	var gait := 0  # 0 still, 1 walking, 2 running
	var walk := 1.0
	var run := 2.0


var cast_shadow := false
var _shadow := false
var _batches := {}  # key -> Batch: "body" or "body|mesh signature"
var _rec := {}  # person instance id -> Rec
var _due := {}  # person instance id -> true: his machine looked at at the end of this frame
var _left := {}  # person instance id -> owed time of one who left while hidden, for release()
## Person instance id -> [body, state machine, Clock seconds he began waiting]: past the ring while his body's bake is
## still loading or the frame's pot is spent. His skeleton is hidden and nothing of his is posed; flush() takes him in.
var _waiting := {}


func _enter_tree() -> void:
	People.crowd_hook = _asked


func _exit_tree() -> void:
	if People.crowd_hook == Callable(self, "_asked"):
		People.crowd_hook = Callable()


## anim_lod.gd use_graphics: the tier's distance under the graphics level (people.json lod.vat / lod_rich.vat).
static func use_graphics(key: String) -> void:
	AT = Data.num("people", key + ".vat", Data.num("people", "lod.vat", 6.0))


func has(body: Node3D) -> bool:
	return body != null and (_rec.has(body.get_instance_id()) or _waiting.has(body.get_instance_id()))


## Drawn now (taken in, not waiting for his bake or the pot).
func drawn(body: Node3D) -> bool:
	return body != null and _rec.has(body.get_instance_id())


## He is about to be made only his record (People.hollow): drawn from his place and his rig from now on, his picture
## and skeleton let go without letting him go. What he holds and wears on his bones (a weapon, a shield, the tabard, a
## belt, the tool of his move) stays drawn as it is, each its own batch on its bone's baked track: those are data now.
func hollowed(body: Node3D) -> void:
	var id := body.get_instance_id()
	var r: Rec = _rec.get(id)
	if r == null:
		return
	if is_instance_valid(r.view) and r.view.tree_exiting.is_connected(_gone.bind(id)):
		r.view.tree_exiting.disconnect(_gone.bind(id))
	if is_instance_valid(r.skel):
		r.rig = preload("res://scripts/people.gd")._local_xf(body, r.skel)
	r.view = null
	r.skel = null


## Every body's bake asked of the loader at once (anim_lod.gd, as it enters the tree at boot): by the time a town's
## people arrive their bakes are in, and none of them is posed whole while his loads.
static func warm() -> void:
	for kind in DirAccess.get_directories_at(DIR):
		_ready_for(kind)


## Whether `body` (a person with a gait) is drawn by the crowd at this distance from the lens.
func takes(body: Node3D, cam: Camera3D) -> bool:
	if People.gait(body) == null or body.has_meta("whole") or not body.has_meta("body") or not body.is_visible_in_tree():
		return false
	var at := AT - (MARGIN if has(body) else 0.0)
	if body.global_position.distance_squared_to(cam.global_position) < at * at:
		return false
	_ready_for(String(body.get_meta("body")))
	return int((_baked.get_or(String(body.get_meta("body")), {}) as Dictionary).get("state", -1)) >= 0  # in, or on its way


## The body's bake, asked of Godot's loader on a worker the first time; true once it is in.
## Left on Jobs, not the pipeline (assets.gd): the bake is held by its own cache ("crowd bakes", _bake_parts: the
## mesh held once by the entry). Held in the pipeline's store too, each cache would see the other's hold and neither
## would ever let it go (cache.gd _unheld). Moves over once assets.gd can hand a read to one owner (see report).
static func _ready_for(kind: String) -> bool:
	var b: Dictionary = _baked.get_or(kind, {})
	if b.is_empty():
		b = {"state": -1}
		_baked.put(kind, b)
		var j: Variant = JSON.parse_string(FileAccess.get_file_as_string(DIR + kind + "/clips.json"))
		if not j is Dictionary or not FileAccess.file_exists(DIR + kind + "/anim.res"):
			return false
		var d := j as Dictionary
		b["state"] = 0
		b["table"] = d.get("clips", {})
		b["order"] = d.get("order", [])
		b["bones"] = d.get("bones", {})
		b["fps"] = float(d.get("fps", 30.0))
		b["tall"] = int(d.get("tall", 1))
		b["width"] = int(d.get("width", 3))
		b["surfaces"] = d.get("surfaces", [])
		for part in ["mesh", "anim"]:
			Loader.request(DIR + kind + "/" + part + ".res")
	if int(b["state"]) != 0:
		return int(b["state"]) == 1
	for part in ["mesh", "anim"]:
		var path: String = DIR + kind + "/" + part + ".res"
		var st := Loader.status(path)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return false
		if st != ResourceLoader.THREAD_LOAD_LOADED:
			push_error("CROWD_VAT %s: %s did not load" % [kind, path])
			b["state"] = -1
			return false
	b["mesh"] = Loader.take(DIR + kind + "/mesh.res")
	b["anim"] = ImageTexture.create_from_image(Loader.take(DIR + kind + "/anim.res"))
	# Each clip's first frame and frames by index, for the shader (an instance names its clip by index).
	var order: Array = b["order"]
	var cf := PackedFloat32Array()
	for c in order:
		var row: Array = (b["table"] as Dictionary)[c]
		cf.append(float(row[0]))
		cf.append(float(row[1]))
	b["clip_map"] = ImageTexture.create_from_image(Image.create_from_data(maxi(1, order.size()), 1, false, Image.FORMAT_RGF, cf.to_byte_array()))
	b["state"] = 1
	return true


## What a body's bake is made of, for the cache's rule: its mesh and its two textures, each held once by the entry.
static func _bake_parts(b: Dictionary) -> Array:
	return [[b.get("mesh"), 1], [b.get("anim"), 1], [b.get("clip_map"), 1]]


## Into the tier (anim_lod's look found him past AT): his skeleton hidden, with what is on its bones, a copy in his
## body's batch and in one for each mesh on his bones. False when he can't be (no skeleton, no bake). While his bake
## loads, or once the frame's pot is spent (a town's people arriving at once), he waits hidden (_waiting) and is taken
## in on a later frame: never posed whole meanwhile.
func enter(body: Node3D) -> bool:
	var id := body.get_instance_id()
	if _rec.has(id) or _waiting.has(id):
		return true
	var kind := String(body.get_meta("body"))
	var skel: Skeleton3D = body.find_child("GeneralSkeleton", true, false)
	if skel == null and not body.has_meta(&"rig"):
		return false
	if not _ready_for(kind) or not ViewTier.spend_ok(&"crowd.enter"):
		if int((_baked.get_or(kind, {}) as Dictionary).get("state", -1)) < 0:
			return false
		_waiting[id] = [body, body.get_node_or_null("Motion"), Clock.seconds()]
		if skel:
			skel.visible = false
		return true
	return _enter_now(body, kind, skel)


func _enter_now(body: Node3D, kind: String, skel: Skeleton3D) -> bool:
	var id := body.get_instance_id()
	var g := People.gait(body)
	var k := _body_batch(kind, skel)
	if k == null or g == null:
		return false
	var r := Rec.new()
	r.kind = kind
	r.bake = _baked.get_or(kind)
	r.body = body
	r.g = g
	r.view = body.get_node_or_null("Motion")
	r.skel = skel
	r.rig = body.get_meta(&"rig", Transform3D()) if skel == null else Transform3D()
	var dyed: Variant = body.get_meta(&"dye") if body.has_meta(&"dye") else null  # a townsman with no skeleton keeps his on him
	if dyed is Color:
		var c: Color = dyed
		r.dye = float((c.r8 << 16) | (c.g8 << 8) | c.b8)
		r.dye_a = c.a
	for mi in (skel.get_children() if skel else []):
		if mi is GeometryInstance3D:
			# The dye as people.gd _mask_dye laid it, from its meta: get_instance_shader_parameter is a RenderingServer
			# getter, the main thread waiting on the render thread once for every man entering the tier.
			var v: Variant = mi.get_meta(&"dye") if mi.has_meta(&"dye") else null  # a null default is an error, not a default
			if v is Color:
				var c: Color = v
				r.dye = float((c.r8 << 16) | (c.g8 << 8) | c.b8)
				r.dye_a = c.a
				break
	var now := Clock.seconds()
	r.xf = _xf(r)
	r.w_pos = r.xf.origin
	r.w_t = now
	r.synced = now
	r.walk = g._leg_pace("walk")
	r.run = g._leg_pace("run")
	r.gait = _gait(r, g._pace)
	r.parts.append([k, _add(k, id)])
	_rec[id] = r
	_read(r, now, true)
	_attachments(r)
	_write_all(r)
	if skel:
		skel.visible = false
	for n in ([body, r.view] if r.view else [body]):
		if not (n as Node).tree_exiting.is_connected(_gone.bind(id)):
			(n as Node).tree_exiting.connect(_gone.bind(id), CONNECT_ONE_SHOT)
	if not body.visibility_changed.is_connected(_hidden.bind(id)):
		body.visibility_changed.connect(_hidden.bind(id))
	return true


## Out of the tier (near again, out of sight, stopped): his skeleton shown, his copies given to the last of each batch.
## The time his state machine is still owed (at most OWED_MOST), for anim_lod to give it; 0 when he wasn't in the tier.
func release(body: Node3D) -> float:
	if body == null:
		return 0.0
	var id := body.get_instance_id()
	if _waiting.has(id):
		var w: Array = _waiting[id]
		_waiting.erase(id)
		_show(body, w[1])
		return minf(_since(float(w[2])), OWED_MOST)
	if not _rec.has(id):
		var was := float(_left.get(id, 0.0))
		_left.erase(id)
		return minf(was, OWED_MOST)
	var owed := _since((_rec[id] as Rec).synced)
	_free(id)
	for n in [body, body.get_node_or_null("Motion")]:
		if n and (n as Node).tree_exiting.is_connected(_gone.bind(id)):
			(n as Node).tree_exiting.disconnect(_gone.bind(id))
	if body.visibility_changed.is_connected(_hidden.bind(id)):
		body.visibility_changed.disconnect(_hidden.bind(id))
	return minf(owed, OWED_MOST)


## A waiting man's skeleton shown again, unless he was never posed (anim_lod shows him at his first pose).
static func _show(body: Node3D, mo: Variant) -> void:
	if is_instance_valid(mo) and (mo as Node).has_meta(&"unposed"):
		return
	var skel := body.find_child("GeneralSkeleton", true, false) as Node3D
	if skel:
		skel.visible = true


## The men waiting to come in (enter): taken in on this frame's pot, in the order they came; one whose bake failed
## goes back to anim_lod (whole, shown) on its next look.
func _take_in() -> void:
	for id in _waiting.keys():
		var w: Array = _waiting[id]
		var body: Variant = w[0]
		if not is_instance_valid(body) or not (body as Node3D).is_inside_tree() or People.gait(body) == null:
			_waiting.erase(id)
			continue
		if not (body as Node3D).is_visible_in_tree():
			_waiting.erase(id)  # gone indoors meanwhile: whole again, as _hidden leaves one from the crowd
			_show(body, w[1])
			continue
		var kind := String((body as Node3D).get_meta("body"))
		if not _ready_for(kind):
			if int((_baked.get_or(kind, {}) as Dictionary).get("state", -1)) < 0:
				_waiting.erase(id)
				_show(body, w[1])
			continue
		if not ViewTier.spend_ok(&"crowd.enter"):
			return
		_waiting.erase(id)
		var skel := (body as Node3D).find_child("GeneralSkeleton", true, false) as Skeleton3D
		if (skel == null and not (body as Node3D).has_meta(&"rig")) or not _enter_now(body, kind, skel):
			_show(body, w[1])
			continue
		var r: Rec = _rec[id]
		r.synced = float(w[2])  # his machine is owed the time he waited


func _gone(id: int) -> void:
	if _rec.has(id):
		_free(id)  # a body kept and put back (people_store.gd) comes back whole


## Hidden (into a house, a town put away): nothing drawn for him; the time he is owed kept for when he is whole again.
func _hidden(id: int) -> void:
	var r: Rec = _rec.get(id)
	if r != null and is_instance_valid(r.body) and not r.body.is_visible_in_tree():
		_left[id] = _since(r.synced)
		_free(id)


func _free(id: int) -> void:
	var r: Rec = _rec[id]
	_rec.erase(id)
	_due.erase(id)
	if is_instance_valid(r.skel) and not (is_instance_valid(r.view) and r.view.has_meta(&"unposed")):
		r.skel.visible = true  # one never posed stays hidden until anim_lod poses him (its add, posed)
	r.g._last = Vector3.INF  # his legs read the ground afresh, not the whole way since he was last stepped
	for p in r.parts:
		_take(p[0], p[1])


## The move asked of a person (People.play, once, repeat, die): his machine looked at this frame when the move is new
## to it. A walker's gait asked every frame by his mover is the same move: nothing done.
func _asked(person: Node3D, anim_name: String, rate: float, always: bool) -> void:
	var r: Rec = _rec.get(person.get_instance_id())
	if r == null:
		return
	var key := anim_name if anim_name in People.WALKS else "%s@%.2f" % [anim_name, rate]
	var again := Gait.is_once(anim_name) and not (r.st.begins_with("once") or r.st.begins_with("hold"))
	if key == r.asked and not again and not always:
		return
	r.asked = key
	_due[person.get_instance_id()] = true


## Once a frame, after the bodies are placed: each man's place written where it changed, his pace measured, the men
## whose move changed looked at, and every changed batch sent whole.
func flush() -> void:
	if not _waiting.is_empty():
		_take_in()
	var now := Clock.seconds()
	for id in _rec:
		var r: Rec = _rec[id]
		var xf := _xf(r)
		if xf != r.xf:
			r.xf = xf
			for p in r.parts:
				_put_xf(p[0], p[1], xf)
		var span := now - r.w_t
		if span >= WINDOW:
			var o := xf.origin
			r.vel = Vector3(o.x - r.w_pos.x, 0.0, o.z - r.w_pos.z) / span
			r.w_pos = o
			r.w_t = now
			var pace := r.vel.length()
			var g := _gait(r, pace)
			if g != r.gait:
				r.gait = g
				_due[id] = true
				if g == 0:
					r.due = now + Gait.SETTLE + WINDOW  # a move wished while he walked comes back once he has stood
			elif g > 0 and r.st == "rest":
				_cadence(r, pace, now)
		if now >= r.ends or now >= r.due:
			_due[id] = true
	# A step poses his machine on the main thread (his first builds its caches): a few a frame on the staging pot; the
	# rest are stepped next frame, first (a town's scene changing asks a new move of all its people at once).
	for id in _due.keys():
		var r: Rec = _rec.get(id)
		if r != null and is_instance_valid(r.body):
			if not ViewTier.spend_ok(&"crowd.step"):
				break
			_step(r, now)
		_due.erase(id)
	if _shadow != cast_shadow:
		_shadow = cast_shadow
		for key in _batches:
			if not "|" in String(key):  # what is on the bones casts none, as near (weapons.gd _hold)
				(_batches[key] as Batch).mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for key in _batches:
		var k: Batch = _batches[key]
		if not k.dirty:
			continue
		k.dirty = false
		if now - k.boxed > BOX_EVERY:
			_tighten(k, now)
		Bulk.send(k.mmi, k.buf, k.cap, k.slots.size(), k.box.grow(1.5))


## Where his skeleton stands in the world: his own, or his place times where it would stand in him (one with none).
static func _xf(r: Rec) -> Transform3D:
	return r.skel.global_transform if is_instance_valid(r.skel) else r.body.global_transform * r.rig


## Still, walking or running, as gait.gd current() picks the legs' clip.
static func _gait(r: Rec, pace: float) -> int:
	if pace <= Gait.MOVING:
		return 0
	return 1 if pace <= (r.walk + r.run) * 0.5 else 2


## The legs' cadence at this pace, as motion.gd track sets `speed` in the rest state: the same frame kept, played at
## the new rate, when it changes by a tenth or more.
func _cadence(r: Rec, pace: float, now: float) -> void:
	var speed := maxf(1.0, pace / maxf(r.run, 0.001))
	if pace > r.walk * 0.12 and pace < r.walk * Gait.STEP_CEIL:
		speed = maxf(Gait.STEP_FLOOR, pace / maxf(r.walk, 0.001))
	elif pace >= r.walk * Gait.STEP_CEIL and pace < r.run:
		speed = maxf(Gait.STEP_FLOOR, pace / maxf(r.run, 0.001))
	var fps := float(r.bake["fps"])
	var want := fps * speed
	if r.rate <= 0.0 or absf(want - r.rate) < r.rate * 0.1:
		return
	r.start = now - (now - r.start) * r.rate / want
	r.rate = want
	_write_all(r)


## His state machine given the time it is owed and stepped once (on the main thread: it moves only here, when his move
## changes), then his clip read off it.
func _step(r: Rec, now: float) -> void:
	var owed := maxf(_since(r.synced), 0.001)
	r.synced = now
	if r.due <= now:
		r.due = INF
	# His legs read the pace measured here, not the whole way since he was last stepped. Only his gait is stepped: a
	# picture he has is not posed while he is in the crowd (it is given the time it is owed when he is near again).
	r.g._last = r.body.global_position - r.vel * owed
	r.g.track(owed)
	r.walk = r.g._leg_pace("walk")
	r.run = r.g._leg_pace("run")
	_read(r, now, false)
	_attachments(r)
	_write_all(r)


## His clip from his state machine as near (motion.gd held_clip: a load carried over walking legs, else the move),
## how fast, and from where; a new move crossfades from the last over XFADE.
func _read(r: Rec, now: float, first: bool) -> void:
	var b: Dictionary = r.bake
	var table: Dictionary = b["table"]
	var st := r.g._now()
	var clip := r.g.held_clip()
	if not table.has(clip):
		clip = r.g.current()
	if not table.has(clip):
		var instead := "Walk" if r.gait > 0 else "Idle"
		if not _missing.has(clip):
			_missing[clip] = true
			print("CROWD_VAT clip %s is not baked: the crowd plays %s (people.json vat.clips)" % [clip, instead])
		clip = instead
		if not table.has(clip):
			return
	var row: Array = table[clip]
	var fps := float(b["fps"])
	var speed := maxf(r.g.speed, 0.01)
	var once := st.begins_with("once") or st.begins_with("hold") or st == "dead"
	var rate := -fps * speed if once else fps * speed
	if first or clip != r.clip or st != r.st:
		# A new move: a one-off from where the machine has it, a standing loop where his machine stands in it, the legs'
		# loop at his own point (each townsman out of step with his neighbours, as motion.gd's phase).
		var into := 0.0
		if st == "rest":
			into = fposmod(float(r.body.get_instance_id()) * 0.6180339, 1.0) * float(row[3])
		else:
			into = r.g.position()
		if not first:
			r.prev = r.cur
			r.pstart = r.start
			r.prate = r.rate
			r.blend = now
		r.cur = int(row[4])
		r.start = now - into / speed
		r.rate = rate
		if first:
			r.prev = r.cur
			r.pstart = r.start
			r.prate = r.rate
			r.blend = now - XFADE * 2.0
		r.clip = clip
		r.st = st
	elif absf(rate - r.rate) > absf(r.rate) * 0.1:
		r.start = now - (now - r.start) * absf(r.rate) / absf(rate)  # the same frame now, at the new rate
		r.rate = rate
	r.ends = r.start + float(row[3]) / speed + 0.02 if st.begins_with("once") else INF


## What he holds or wears on his bones (weapons.gd's tools and arms, people.gd's tabard and belt): a copy of each of
## their meshes in a batch of its own, following its bone's baked track. Looked at only when his move changes (a tool
## comes and goes with the move: Weapons.hold_for, called as his machine steps).
func _attachments(r: Rec) -> void:
	if r.skel == null:
		return
	var ats: Array[int] = []
	var nodes: Array[BoneAttachment3D] = []
	for c in r.skel.get_children():
		if c is BoneAttachment3D and (c as Node3D).visible and (c as Node).get_child_count() > 0:
			ats.append(c.get_instance_id())
			nodes.append(c)
	if ats == r.atts:
		return
	r.atts = ats
	var id := r.body.get_instance_id()
	while r.parts.size() > 1:
		var p: Array = r.parts.pop_back()
		_take(p[0], p[1])
	var bones: Dictionary = r.bake["bones"]
	for at in nodes:
		if not bones.has(String(at.bone_name)):
			continue
		var row: Array = bones[String(at.bone_name)]
		var f: Array = row[1]
		var bind := Transform3D(Basis(Vector3(f[0], f[1], f[2]), Vector3(f[3], f[4], f[5]), Vector3(f[6], f[7], f[8])), Vector3(f[9], f[10], f[11]))
		for g in at.find_children("*", "MeshInstance3D", true, false):
			var mi := g as MeshInstance3D
			if mi.mesh == null or not _shown_under(mi, at):
				continue
			# Its place in its bone's bind space: the bone's pose is the baked matrix times the bind's inverse.
			var rigid := bind.affine_inverse() * _under(mi, at)
			var mats := []
			for s in mi.mesh.get_surface_count():
				var m := mi.get_active_material(s)
				mats.append(m.get_instance_id() if m else 0)
			# A made shape (each soldier's tabard quad, each merchant's belt) is its own mesh per man but the same shape on
			# the same body: keyed by its shape, so they share one batch rather than a batch and a draw each.
			var shape := hash(var_to_str(mi.mesh)) if mi.mesh is PrimitiveMesh else mi.mesh.get_instance_id()
			var key := "%s|%d|%d|%d|%d" % [r.kind, int(row[0]), shape, hash(mats), hash(_snapped(rigid))]
			var k: Batch = _batches.get(key)
			if k == null:
				k = _held_batch(key, r.kind, mi, int(row[0]), rigid)
			r.parts.append([k, _add(k, id)])


## Whether `mi` is shown under `at` (the skeleton above is hidden while he is in the tier).
static func _shown_under(mi: Node3D, at: Node3D) -> bool:
	var n: Node = mi
	while n and n != at:
		if n is Node3D and not (n as Node3D).visible:
			return false
		n = n.get_parent()
	return true


## `mi`'s transform under `at`, without asking the scene for global transforms.
static func _under(mi: Node3D, at: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var n: Node = mi
	while n and n != at:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf


## His copy in batch `k`: a slot at its end.
func _add(k: Batch, id: int) -> int:
	var slot := k.slots.size()
	if slot == 0:
		k.fresh = true
	if slot + 1 > k.cap:
		var cap := Bulk.room(k.cap, slot + 1)
		k.buf.resize(cap * STRIDE)
		k.cap = cap
	k.slots.append(id)
	k.dirty = true
	return slot


## His copy out of batch `k`: the last copy moves into its place.
func _take(k: Batch, slot: int) -> void:
	var last := k.slots.size() - 1
	if slot < last:
		var moved := k.slots[last]
		k.slots[slot] = moved
		for i in STRIDE:
			k.buf[slot * STRIDE + i] = k.buf[last * STRIDE + i]
		var mr: Rec = _rec.get(moved)
		if mr:
			for p in mr.parts:
				if p[0] == k and int(p[1]) == last:
					p[1] = slot
					break
	k.slots.pop_back()
	k.dirty = true


func _put_xf(k: Batch, slot: int, xf: Transform3D) -> void:
	var o := slot * STRIDE
	var bs := xf.basis
	k.buf[o] = bs.x.x
	k.buf[o + 1] = bs.y.x
	k.buf[o + 2] = bs.z.x
	k.buf[o + 3] = xf.origin.x
	k.buf[o + 4] = bs.x.y
	k.buf[o + 5] = bs.y.y
	k.buf[o + 6] = bs.z.y
	k.buf[o + 7] = xf.origin.y
	k.buf[o + 8] = bs.x.z
	k.buf[o + 9] = bs.y.z
	k.buf[o + 10] = bs.z.z
	k.buf[o + 11] = xf.origin.z
	if k.fresh:
		k.fresh = false
		k.box = AABB(xf.origin, Vector3.ZERO)
	elif not k.box.has_point(xf.origin):
		k.box = k.box.expand(xf.origin)
	k.dirty = true


## His place and his clip's numbers (crowd_vat.gdshader's instance layout) in every one of his batches.
func _write_all(r: Rec) -> void:
	var roll := Clock._rollover
	for p in r.parts:
		var k: Batch = p[0]
		_put_xf(k, p[1], r.xf)
		var o := int(p[1]) * STRIDE + 12
		k.buf[o] = float(r.cur + r.prev * 256)
		k.buf[o + 1] = fposmod(r.blend, roll)
		k.buf[o + 2] = r.dye
		k.buf[o + 3] = r.dye_a
		k.buf[o + 4] = fposmod(r.start, roll)
		k.buf[o + 5] = r.rate
		k.buf[o + 6] = fposmod(r.pstart, roll)
		k.buf[o + 7] = r.prate


## The batch's box drawn tight round its copies again (between, it only grows as they walk out of it).
func _tighten(k: Batch, now: float) -> void:
	k.boxed = now
	if k.slots.is_empty():
		return
	var lo := Vector3(k.buf[3], k.buf[7], k.buf[11])
	var hi := lo
	for s in k.slots.size():
		var p := Vector3(k.buf[s * STRIDE + 3], k.buf[s * STRIDE + 7], k.buf[s * STRIDE + 11])
		lo = lo.min(p)
		hi = hi.max(p)
	k.box = AABB(lo, hi - lo)


static func _since(t: float) -> float:
	return maxf(Clock.seconds() - t, 0.0)


## A body's batch, made the first time one of its people comes into the tier: the baked mesh with a material per
## surface copied from what that person wears (cloth_dye.gdshader's numbers, or his StandardMaterial3D's).
func _body_batch(kind: String, skel: Skeleton3D) -> Batch:
	if _batches.has(kind):
		return _batches[kind]
	var b: Dictionary = _baked.get_or(kind)
	var src_mesh: Mesh = b["mesh"]
	if src_mesh == null:
		return null
	var mesh := src_mesh  # loaded for the crowd alone: its surfaces take the crowd's materials
	var names: Array = b["surfaces"]
	for s in mesh.get_surface_count():
		var src: Material = null
		var name: String = names[s] if s < names.size() else ""
		var mi := skel.get_node_or_null(NodePath(name.get_slice(":", 0))) as MeshInstance3D if skel else null
		if mi and mi.mesh:
			src = mi.get_active_material(int(name.get_slice(":", 1)))
		mesh.surface_set_material(s, _material(kind, src, -1, Transform3D.IDENTITY, 0.0))
	return _new_batch(kind, mesh, self, cast_shadow)


## A batch for one mesh on a bone (a tool, a shield, the tabard): its materials made the crowd's, on bone column `col`
## at `rigid` in its bind space, drawn as near as the mesh itself is (weapons.gd: a hand's tool to held_seen_to).
func _held_batch(key: String, kind: String, mi: MeshInstance3D, col: int, rigid: Transform3D) -> Batch:
	var mesh := ArrayMesh.new()
	var src: Mesh = mi.mesh
	for s in src.get_surface_count():
		# Its CPU copy (mesh_cpu.gd), read back once per mesh, never per batch: surface_get_arrays waits on the render thread,
		# 1.26 s in one frame while a town's file was being read (town pan 2026-12-05, anim_lod 1264 ms).
		var arrays: Array = preload("res://scripts/mesh_cpu.gd").arrays(src, s).duplicate()
		if arrays.is_empty() or (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).is_empty():
			continue  # an empty surface: nothing to draw, and no surface to give a material
		arrays[Mesh.ARRAY_BONES] = null
		arrays[Mesh.ARRAY_WEIGHTS] = null
		# The source's custom channels keep their formats: given without them, a surface with custom arrays was refused
		# ("Invalid array format for surface", vat_crowd.gd _held_batch) and the material then set on a surface not there.
		var flags: int = (src as ArrayMesh).surface_get_format(s) & CUSTOM_FORMATS if src is ArrayMesh else 0
		mesh.add_surface_from_arrays(src.surface_get_primitive_type(s) if src is ArrayMesh else Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)  # a tabard's quad, a belt's torus
		mesh.surface_set_material(mesh.get_surface_count() - 1, _material(kind, mi.get_active_material(s), col, rigid, mi.visibility_range_end))
	return _new_batch(key, mesh, self, false)


## The four custom channels' format bits of a surface's format (Mesh.ARRAY_FORMAT_CUSTOM_BASE, CUSTOM_BITS each).
const CUSTOM_FORMATS := ((1 << (Mesh.ARRAY_FORMAT_CUSTOM_BITS * 4)) - 1) << Mesh.ARRAY_FORMAT_CUSTOM_BASE


## A held mesh's place in its bone's bind space to a millimetre's thousandth of a unit: the same tool on the same bone of
## the same body kind is one batch. Hashed to the float, each man's own rounding made his own batch and materials, never
## freed (audit 2026-12-05).
static func _snapped(t: Transform3D) -> String:
	var q := 0.001
	return var_to_str(Transform3D(Basis(t.basis.x.snapped(Vector3.ONE * q), t.basis.y.snapped(Vector3.ONE * q), t.basis.z.snapped(Vector3.ONE * q)), t.origin.snapped(Vector3.ONE * q)))


func _new_batch(key: String, mesh: Mesh, owner: Variant, shadows: bool) -> Batch:
	var k := Batch.new()
	k.mmi = Bulk.stream(mesh, owner, shadows)
	k.mmi.name = "Crowd_" + key.replace("|", "_")
	_batches[key] = k
	return k


## The crowd's material for a surface: the body's bake, and the look of `src` (cloth_dye.gdshader's uniforms copied by
## name, or a StandardMaterial3D's albedo, roughness, metal and normal map).
func _material(kind: String, src: Material, col: int, rigid: Transform3D, seen_to: float) -> ShaderMaterial:
	var b: Dictionary = _baked.get_or(kind)
	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	mat.set_shader_parameter("texture_albedo", _white())
	if src is ShaderMaterial:
		for u in SHADER.get_shader_uniform_list():
			var v: Variant = (src as ShaderMaterial).get_shader_parameter(u["name"])
			if v != null:
				mat.set_shader_parameter(u["name"], v)
		if (src as ShaderMaterial).get_shader_parameter("texture_mask") == null:
			mat.set_shader_parameter("texture_mask", _white())  # cloth_dye's mask defaults white: the dye on all of it
		mat.set_shader_parameter("use_normal", (src as ShaderMaterial).get_shader_parameter("texture_normal") != null)
	elif src is StandardMaterial3D:
		var sm := src as StandardMaterial3D
		mat.set_shader_parameter("albedo", sm.albedo_color)
		if sm.albedo_texture:
			mat.set_shader_parameter("texture_albedo", sm.albedo_texture)
		mat.set_shader_parameter("roughness", sm.roughness)
		mat.set_shader_parameter("metallic", sm.metallic)
		mat.set_shader_parameter("specular", sm.metallic_specular)
		if sm.roughness_texture:
			mat.set_shader_parameter("texture_roughness", sm.roughness_texture)
			mat.set_shader_parameter("roughness_channel", _channel(sm.roughness_texture_channel))
		if sm.metallic_texture:
			mat.set_shader_parameter("texture_metallic", sm.metallic_texture)
			mat.set_shader_parameter("metallic_channel", _channel(sm.metallic_texture_channel))
		if sm.normal_enabled and sm.normal_texture:
			mat.set_shader_parameter("texture_normal", sm.normal_texture)
			mat.set_shader_parameter("normal_scale", sm.normal_scale)
			mat.set_shader_parameter("use_normal", true)
		mat.set_shader_parameter("uv1_scale", sm.uv1_scale)
		mat.set_shader_parameter("uv1_offset", sm.uv1_offset)
		if sm.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			mat.set_shader_parameter("alpha_cut", sm.alpha_scissor_threshold if sm.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR else 0.5)
	mat.set_shader_parameter("anim_map", b["anim"])
	mat.set_shader_parameter("clip_map", b["clip_map"])
	mat.set_shader_parameter("tall", int(b["tall"]))
	mat.set_shader_parameter("width", int(b["width"]))
	mat.set_shader_parameter("bone_col", col)
	mat.set_shader_parameter("rigid", Projection(rigid))
	mat.set_shader_parameter("xfade", XFADE)
	mat.set_shader_parameter("seen_to", seen_to)
	mat.set_shader_parameter("rollover", Clock._rollover)
	return mat


static func _channel(c: int) -> Vector4:
	var v := Vector4.ZERO
	v[clampi(c, 0, 3)] = 1.0
	return v


static var _white_tex: Texture2D
static func _white() -> Texture2D:
	if _white_tex == null:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(Color.WHITE)
		_white_tex = ImageTexture.create_from_image(img)
	return _white_tex
