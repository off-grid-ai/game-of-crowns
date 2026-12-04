extends SceneTree
## Bakes every cast body's moves for the far crowd (vat_crowd.gd): a bone animation texture played on the GPU.
## 2026-12-03, Mac: "the RTX PRO 6000 does the work; crowds must be cheap on the CPU without losing the look." A townsman
## past people.json lod.vat is drawn from these: one MultiMesh draw per body, his clip skinned in the vertex shader
## (crowd_vat.gdshader), never a skeleton posed on the CPU.
##
## 2026-12-03, second pass (Mac: 144 fps on Finest with top quality; nobody may tell the far crowd from the near): the
## first bake stored every vertex's position per frame (godot_vat's layout), which at a body's full detail and 30 fps
## is hundreds of MB a body, so it was cut to ~1,800 triangles at 12 fps and read as a different, jerkier man. Now the
## texture holds each skin bind's matrix per frame (the GPU crowds' standard "baked bone animation", as Unity's
## Animation Instancing): the body keeps every triangle of its own mesh, the clips play at people.json vat.fps (30),
## and the texture is a few hundred texels wide whatever the mesh. The held tools and worn dress ride the same texture:
## each bone an attachment can sit on has its matrix there (vat_crowd.gd draws them as MultiMeshes of their own).
## It is baked here, in Godot, not in Blender like the soldiers (tools/vat_bake.py), because the townsfolk's moves are
## made in Godot: the shared library retargeted, unturned, planted and taken in place (people.gd library()).
##
## For each body (people.gd make_body, as the town makes it): its skinned meshes whole, each vertex's four strongest
## binds in CUSTOM0 (bind slot) and CUSTOM1 (weight); every clip in vat.clips (or the census) sampled at vat.fps.
## Writes res://baked/crowd/<body>/: mesh.res (an ArrayMesh), anim.res (an RGBAH Image: a row per frame, three texels
## a matrix, wrapped into blocks of at most MAX_ROWS rows) and clips.json (each clip's first frame, frames, looping,
## length; the layout; each bone's column and bind for the attachments).
## Headless, offline:
##   cd realm && godot --headless --path . -s res://tools/crowd_vat_bake.gd [-- --bodies=cast_boy,cast_girl]

const People := preload("res://scripts/people.gd")
const Motion := preload("res://scripts/motion.gd")
const Data := preload("res://scripts/data.gd")
const OUT := "res://baked/crowd/"
const MAX_ROWS := 16384  # the tallest texture the GPU takes; more frames wrap into a further block of columns
## The ring's clips (perf.log census, Kingsmere 2026-12-03), and every idle, talk and gait people.gd hands out. A clip
## the library lacks is skipped; people.json vat.clips replaces the census.
const CENSUS := ["Idle", "Walk", "Weight_Shift", "Sword_Idle", "PickUp_Table", "Pointing_Forward", "Looking_Around",
	"Happy_Gesture", "Nodding", "Talking", "SS_Block_Idle", "Spear_Thrust", "Talking_2", "SS_Idle_2", "Yelling", "Sitting_Idle",
	"Breathing_Idle", "Arguing", "Idle_Talking", "Laughing", "Standing_Idle", "Fixing_Kneeling", "SS_Slash_4", "Standing_Idle_2",
	"Carrying", "Pushing", "Bow_Idle", "Running", "SS_Walk", "Hammer_Swing", "Interact", "SS_Slash_1", "Sitting_Talking",
	"Bow_Aim", "Cocky", "Watering", "Dance", "Bow_Draw", "Wheelbarrow", "Telling_Secret", "Sitting_Ground", "Cheering",
	"Bow_Shoot", "Sarcastic_Nod", "Arm_Stretching", "Bored", "Battlecry", "Axe_Down", "Clapping", "Pointing_Arm_Bent",
	"Box_Walk", "Telling_A_Secret", "Wiping_Sweat", "Defeated", "Whispering", "Axe_Horizontal", "Annoyed", "Death01"]


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var only: Array = []
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--bodies="):
			only = Array(a.substr(9).split(","))
	var clips: Array = Data.value("people", "vat.clips", [])
	if clips.is_empty():
		clips = CENSUS + People.IDLES + People.TALKS + People.WALKS
	var seen := {}
	var list: Array[String] = []
	for c in clips:
		if not seen.has(String(c)):
			seen[String(c)] = true
			list.append(String(c))
	var maker = People.new()
	var made := 0
	for body in People.cast_members():
		if not only.is_empty() and not String(body) in only:
			continue
		var t0 := Time.get_ticks_msec()
		var ok := _bake(maker, String(body), list)
		print("CROWD_VAT %s %s in %.1f s" % [body, "baked" if ok else "FAILED", (Time.get_ticks_msec() - t0) / 1000.0])
		made += int(ok)
	print("CROWD_VAT %d bodies into %s" % [made, OUT])
	quit(0 if made > 0 else 1)


func _bake(maker: Object, body: String, clips: Array[String]) -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	# A body with no roles of its own (the smith, the miller, the crier: cast.json roles [], posts ["smith"]) is made
	# for its post, as play makes it; with role "" people.gd reads roles[0] and the body failed to bake (2026-12-03).
	var member: Dictionary = (Data.value("cast", "members", {}) as Dictionary).get(body, {})
	var roles: Array = member.get("roles", [])
	var role := "" if not roles.is_empty() else String((member.get("posts", [""]) as Array).front())
	var person: Node3D = maker.make_body(rng, body, Color.WHITE, "adult", "average", role)
	if person == null:
		return false
	root.add_child(person)
	var mo := person.get_node_or_null("Motion")
	if mo:
		mo.free()  # the player alone poses him here
	var anim: AnimationPlayer = person.get_node_or_null("Anim")
	var skel: Skeleton3D = person.find_child("GeneralSkeleton", true, false)
	if anim == null or skel == null:
		person.free()
		return false
	var fps := Data.num("people", "vat.fps", 30.0)
	# Bind slots: each (bone, bind pose) the body's skins use, once; a vertex names its slot, the texture holds the
	# slot's matrix (the bone's pose times its bind) per frame.
	var slots: Array = []  # [bone, bind]
	var slot_of := {}  # "bone|bind" -> slot
	var parts: Array = []  # [mi, surface, arrays, bind index -> slot]
	for mi in skel.get_children():
		if not mi is MeshInstance3D or (mi as MeshInstance3D).mesh == null:
			continue
		var sk: Skin = (mi as MeshInstance3D).skin
		var map := PackedInt32Array()
		var count := sk.get_bind_count() if sk else skel.get_bone_count()
		for i in count:
			var bone := i
			var pose := skel.get_bone_global_rest(i).affine_inverse()
			if sk:
				bone = sk.get_bind_bone(i)
				if bone < 0:
					bone = skel.find_bone(sk.get_bind_name(i))
				pose = sk.get_bind_pose(i)
			var key := "%d|%s" % [bone, var_to_str(pose)]
			if not slot_of.has(key):
				slot_of[key] = slots.size()
				slots.append([bone, pose])
			map.append(int(slot_of[key]))
		var mesh: Mesh = (mi as MeshInstance3D).mesh
		for s in mesh.get_surface_count():
			var arrays := mesh.surface_get_arrays(s)
			if arrays[Mesh.ARRAY_BONES] == null or arrays[Mesh.ARRAY_WEIGHTS] == null:
				continue
			parts.append([mi, s, arrays, map])
	if parts.is_empty():
		person.free()
		return false
	# Bones an attachment may sit on (a tool in either hand, a shield on the forearm, a quiver or tabard on the chest,
	# a belt at the hips): each found through a slot of its own bone (its pose is the slot's matrix times the bind's
	# inverse, folded into the attachment's own transform at play), else given columns of its raw pose.
	var bones := {}  # bone name -> [column, bind (12 floats; identity for a raw pose)]
	var raw: Array[int] = []
	for s in slots.size():
		var name := skel.get_bone_name(int(slots[s][0])) if int(slots[s][0]) >= 0 else ""
		if name != "" and not bones.has(name):
			bones[name] = [s * 3, _floats(slots[s][1])]
	for b in skel.get_bone_count():
		if not bones.has(skel.get_bone_name(b)):
			bones[skel.get_bone_name(b)] = [(slots.size() + raw.size()) * 3, _floats(Transform3D.IDENTITY)]
			raw.append(b)
	var width := (slots.size() + raw.size()) * 3
	# Frames: each clip end to end. A loop's last sample is a step before its start (the shader wraps to the start); a
	# one-off's is its end.
	var table := {}
	var order: Array[String] = []
	var frames := 0
	for c in clips:
		if not anim.has_animation(c):
			continue
		var length := anim.get_animation(c).length
		var loop := not Motion.is_once(c)
		var n := maxi(1, roundi(length * fps)) if loop else ceili(length * fps) + 1
		table[c] = [frames, n, loop, length, order.size()]
		order.append(c)
		frames += n
	var tall := mini(frames, MAX_ROWS)
	var blocks := ceili(float(frames) / tall)
	if width * blocks > MAX_ROWS:
		push_error("CROWD_VAT %s: %d columns x %d blocks passes %d; lower vat.fps or vat.clips" % [body, width, blocks, MAX_ROWS])
		person.free()
		return false
	var data := PackedFloat32Array()
	data.resize(width * blocks * tall * 4)
	var full := width * blocks
	for c in order:
		var row: Array = table[c]
		anim.play(c)
		for f in int(row[1]):
			anim.seek(minf(f / fps, float(row[3])), true)
			var frame := int(row[0]) + f
			var y := frame % tall
			var x0 := (frame / tall) * width
			for s in slots.size():
				var bone := int(slots[s][0])
				var m: Transform3D = (skel.get_bone_global_pose(bone) if bone >= 0 else Transform3D.IDENTITY) * (slots[s][1] as Transform3D)
				_put(data, (y * full + x0 + s * 3) * 4, m)
			for k in raw.size():
				_put(data, (y * full + x0 + (slots.size() + k) * 3) * 4, skel.get_bone_global_pose(raw[k]))
	# The mesh: each part a surface, whole, its vertices as bound, its four strongest binds in CUSTOM0/CUSTOM1.
	var am := ArrayMesh.new()
	var names := PackedStringArray()
	var verts := 0
	var tris := 0
	var flags := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	for part in parts:
		var arrays: Array = part[2]
		var map: PackedInt32Array = part[3]
		var vx: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var bi: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
		var bw: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
		var per := bi.size() / vx.size()
		var c0 := PackedFloat32Array()
		var c1 := PackedFloat32Array()
		c0.resize(vx.size() * 4)
		c1.resize(vx.size() * 4)
		for v in vx.size():
			# The four strongest of its binds (a body with eight weights loses only its faintest), summed back to one.
			var pairs: Array = []
			for k in per:
				if bw[v * per + k] > 0.0:
					pairs.append([bw[v * per + k], bi[v * per + k]])
			pairs.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
			var sum := 0.0
			for k in mini(4, pairs.size()):
				sum += float(pairs[k][0])
			for k in 4:
				var w := float(pairs[k][0]) / sum if k < pairs.size() and sum > 0.0 else 0.0
				var b := int(pairs[k][1]) if k < pairs.size() else 0
				c0[v * 4 + k] = float(map[b]) if b < map.size() else 0.0
				c1[v * 4 + k] = w
		var out := []
		out.resize(Mesh.ARRAY_MAX)
		out[Mesh.ARRAY_VERTEX] = vx
		out[Mesh.ARRAY_NORMAL] = arrays[Mesh.ARRAY_NORMAL]
		out[Mesh.ARRAY_TANGENT] = arrays[Mesh.ARRAY_TANGENT]
		out[Mesh.ARRAY_TEX_UV] = arrays[Mesh.ARRAY_TEX_UV]
		out[Mesh.ARRAY_INDEX] = arrays[Mesh.ARRAY_INDEX]
		out[Mesh.ARRAY_CUSTOM0] = c0
		out[Mesh.ARRAY_CUSTOM1] = c1
		var name := "%s:%d" % [(part[0] as Node).name, part[1]]
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, out, [], {}, flags)
		am.surface_set_name(am.get_surface_count() - 1, name)
		names.append(name)
		verts += vx.size()
		tris += ((arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() if arrays[Mesh.ARRAY_INDEX] != null else vx.size()) / 3
	var dir_path := OUT + body + "/"
	DirAccess.make_dir_recursive_absolute(dir_path)
	for old in ["pos.res", "nrm.res"]:
		DirAccess.remove_absolute(dir_path + old)  # the per-vertex bake's textures, replaced by anim.res
	var img := Image.create_from_data(full, tall, false, Image.FORMAT_RGBAF, data.to_byte_array())
	img.convert(Image.FORMAT_RGBAH)
	var ok := ResourceSaver.save(am, dir_path + "mesh.res", ResourceSaver.FLAG_COMPRESS) == OK
	ok = ok and ResourceSaver.save(img, dir_path + "anim.res", ResourceSaver.FLAG_COMPRESS) == OK
	var f := FileAccess.open(dir_path + "clips.json", FileAccess.WRITE)
	if f == null:
		ok = false
	else:
		f.store_string(JSON.stringify({"fps": fps, "width": width, "tall": tall, "blocks": blocks, "slots": slots.size(),
			"verts": verts, "tris": tris, "surfaces": names, "clips": table, "order": order, "bones": bones}, "\t"))
		f.close()
	print("CROWD_VAT %s: %d verts, %d tris, %d binds, %d clips, %d frames at %d fps, texture %dx%d" % [body, verts, tris, slots.size(), order.size(), frames, fps, full, tall])
	person.free()
	return ok


## A matrix as three texels, its rows (basis row and origin), so the shader takes dot(row, vec4(v, 1)).
static func _put(data: PackedFloat32Array, o: int, m: Transform3D) -> void:
	var b := m.basis
	data[o] = b.x.x
	data[o + 1] = b.y.x
	data[o + 2] = b.z.x
	data[o + 3] = m.origin.x
	data[o + 4] = b.x.y
	data[o + 5] = b.y.y
	data[o + 6] = b.z.y
	data[o + 7] = m.origin.y
	data[o + 8] = b.x.z
	data[o + 9] = b.y.z
	data[o + 10] = b.z.z
	data[o + 11] = m.origin.z


static func _floats(m: Transform3D) -> Array:
	var b := m.basis
	return [b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z, m.origin.x, m.origin.y, m.origin.z]
