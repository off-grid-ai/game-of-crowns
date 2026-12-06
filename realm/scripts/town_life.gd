extends RefCounted
const SceneCache := preload("res://scripts/scene_cache.gd")  # every model a town's life sets down, read ahead and held
const Assets := preload("res://scripts/assets.gd")  # the one pipeline: a ticket for the files a Life or a site uses
const ViewTier := preload("res://scripts/view_tier.gd")  # the frame's one staging pot (spend_ok)
const Units := preload("res://scripts/world_units.gd")  # the world's one scale (Units.M)
const Particles := preload("res://scripts/particles.gd")  # smoke and fire on the GPU
## The life director: turns what Freeciv says a town is doing into something you
## can see. Construction rises with its real progress; recruits drill on the
## square while troops train; hunger browns the fields and queues people at the
## keep; celebrations light a bonfire; unrest sets roofs smoking.

const Awareness := preload("res://scripts/awareness.gd")  # the realm's rules as the bridge sends them (season length, bands)
const S := Units.M
const Real = preload("res://scripts/realistic.gd")

var terrain: Node3D
var towns_node: Node3D  # towns.gd, for its baked building meshes

var _person := CapsuleMesh.new()
var _head := SphereMesh.new()
var _pole := CylinderMesh.new()
var _skin := StandardMaterial3D.new()
var _wood := StandardMaterial3D.new()
var _cloth := {}


func _init() -> void:
	_person.radius = 0.028
	_person.height = 0.15
	_head.radius = 0.022
	_head.height = 0.044
	_pole.top_radius = 0.008
	_pole.bottom_radius = 0.008
	_skin.albedo_color = Color(0.82, 0.66, 0.54)
	_wood.albedo_color = Color(0.45, 0.32, 0.2)
	_wood.roughness = 0.9


## The towns whose scene folk (builders, stall keepers and buyers, recruits)
## have a mind on LimboAI (npc_mind.gd): activities made of steps, never one
## move held. Empty: off, and everyone behaves exactly as before. (Town ids.)
const LIMBO_TOWNS: Array[int] = []
var _town_on := false  # this town's scenes run the job machine
var _town_id := -1  # the town being dressed: its people join its scope (awareness.gd)
var _house_col := Color(0.55, 0.16, 0.12)  # its holder's colour: the guards' cloth


## Towns switched on for a film: --limbo=246,250 on the command line.
static func _limbo_args() -> Array[int]:
	var out: Array[int] = []
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--limbo=") and a != "--limbo=all":
			for t in a.substr(8).split(","):
				out.append(int(t))
	return out


## Whether a town's scene people have minds (LimboAI); villagers always do (villagers.gd,
## integration audit #1: the old rules' day is gone). Every town has them by default (2026-11-11,
## after Mac's playtest: Crowford on the old rules was one knot round a cold fire
## while Kingsmere, on minds, read as a town). Minds cost only where townsfolk
## are drawn, near the camera. --limbo=none turns them off everywhere (the old
## rules); --limbo=<ids> keeps them to those towns, for a film or an A/B.
const LIMBO_ALL := true
static func minds_on(town: int) -> bool:
	var args := OS.get_cmdline_user_args()
	if args.has("--limbo=none"):
		return false
	var only := _limbo_args()
	if not only.is_empty():
		return only.has(town) or LIMBO_TOWNS.has(town)
	return LIMBO_ALL or args.has("--limbo=all") or LIMBO_TOWNS.has(town)


## One town's life staged at a time (its town, holder and colour are this staging's members): a second waits for the
## first. Each stage of it draws on the frame's one staging pot (ViewTier.spend_ok), the rest waiting for the next (FPS:
## fps4, a new town's life held 278 ms a frame, up to 1.3 s).
var _staging := false
var _waiting := {}  # town root id -> its newest facts, while another town's staging runs: the latest only is staged
## A standing town's facts settle towns.json life.settle_s before it is looked at again: a burst of reports (a season
## turning, then a birth, then a dear market, one sync after another) is staged once, with the newest (Kingsmere
## 2026-11-17: its square cast three times in 30 s).
var _settling := {}  # town root id -> its newest facts while they settle
func update(root: Node3D, c: Dictionary, house: Dictionary) -> void:
	var lived := root.get_node_or_null("Life")
	if lived and lived.has_meta("sig"):
		var rid := root.get_instance_id()
		var settling := _settling.has(rid)
		_settling[rid] = [c, house]
		if settling:
			return
		await root.get_tree().create_timer(Data.num("towns", "life.settle_s", 3.0)).timeout
		var latest: Array = _settling.get(rid, [c, house])
		_settling.erase(rid)
		if not is_instance_valid(root):
			return
		c = latest[0]
		house = latest[1]
	if _staging:
		var id := root.get_instance_id()
		var queued := _waiting.has(id)
		_waiting[id] = [c, house]  # a later report for the same town replaces the one waiting
		if queued:
			return
		while _staging:
			await PerfTools.next_frame(&"town_life:86")
		var newest: Array = _waiting.get(id, [c, house])
		_waiting.erase(id)
		if not is_instance_valid(root):
			return
		c = newest[0]
		house = newest[1]
	_staging = true
	_step_at = Time.get_ticks_usec()
	await _stage_town(root, c, house)
	_staging = false
	if is_instance_valid(root):
		var t0 := Time.get_ticks_usec()
		preload("res://scripts/team_colour.gd").take(root.get_node_or_null("Life"))  # its life's banners, stalls and sites in its holder's colours: the Life alone, the town's own were taken as it stood
		PerfTools.add("life.team_colour", Time.get_ticks_usec() - t0)  # GOC_PERF_PROBE


## A town's life gone once its town is no longer NEAR (towns.gd _life_near, view_tier.gd): its
## people and scenes freed; its buildings and dressing stay. A staging of it under way stops (life_gone).
## Its growing houses' sites stay (towns.gd _grow: each house waits on its own to stand), in a bare Life.
func unstage(root: Node3D) -> void:
	_waiting.erase(root.get_instance_id())
	_let_go(root.get_instance_id())
	for old in root.get_children():
		if old.has_meta("outgoing"):  # a life a restaging was replacing
			old.free()
	var life := root.get_node_or_null("Life")
	if life == null or not life.has_meta("sig"):
		return
	_bare_life(root, life)
	life.free()


## The town life's ticket (assets.gd): the bodies, horses, beasts, props, arms and the mills' paint every Life (its
## works, the director's scenes, a kept Life made again) is made from (life_uses: the files it uses, not whole groups;
## P12). Held while any town's Life is shown (_shown), let go when the last is unstaged; asked again (at once, if still
## in the store) after. A growing house's site has its own, smaller ticket (site_assets).
var _assets: RefCounted = null
var _shown := {}  # town root instance id -> true: Lives staged and not unstaged

## Every station a Life's people are made as (its works' crews and lines, the director's scenes' `who`, the posted
## guards, the feasts' drinkers: people.gd make reads any other as a peasant) and every cast post they may work.
const LIFE_ROLES := ["peasant", "townsfolk", "soldier", "archer", "noble", "knight", "clergy"]
## Every prop a Life sets out by name (_prop: the stalls' goods, the market's heaps, the armoury's stand and rack, the
## well's candles, the treasury's table, the forge's anvil and trough, the lamps, the benches, the long tables' ware,
## the mill's and granary's sacks, a cart's load and a porter's bag).
const LIFE_PROPS := ["Anvil", "Bag", "Barrel", "Barrel_Apples", "Bench", "Bucket_Metal", "Candle_1", "Chalice", "Chest_Wood",
	"Coin_Pile", "Crate_Wooden", "FarmCrate_Apple", "FarmCrate_Carrot", "FarmCrate_Empty", "Lantern_Wall", "Mug", "Pot_1",
	"Scroll_1", "Shield_Wooden", "Sword_Bronze", "Table_Large", "Table_Plate", "WeaponStand"]
## The arms a Life puts in hand itself (the drill's sword and shield); the director's scenes name theirs
## (town_scenes.json roles' arm.kind).
const LIFE_ARMS := ["sword"]
## A building site's people (_site: three builders at their set moves, no minds): peasants, nothing in hand.
const SITE_ROLES := ["peasant"]


## The files every Life is made from (its ticket): LIFE_ROLES' bodies and outfits with every cast post, the horses
## (paddock, inn rail, carts), the beasts of its yard (works.json yard.kinds) and of the director's scenes
## (town_scenes.json roles' beast), LIFE_PROPS and the market pile's (crowd.json square_agents.pile.props), the arms
## its people hold and every tool a move may put in hand (their minds pick moves as they live), and the mills' paint.
static func life_uses() -> PackedStringArray:
	var D := preload("res://scripts/data.gd")
	var out := People.uses(LIFE_ROLES, People.all_posts())
	out.append_array(preload("res://scripts/horse.gd").uses())
	var scenes := {"beast": [], "arm": [], "who": []}
	_scene_names(D.read("town_scenes"), scenes)
	var kinds: Array = []
	for row in D.value("works", "yard.kinds", [["cow", 3], ["sheep", 4], ["pig", 2]]):
		kinds.append(String(row[0]))
	kinds.append_array(scenes["beast"])
	out.append_array(preload("res://scripts/animals.gd").uses(kinds))
	var W := preload("res://scripts/weapons.gd")
	out.append_array(W.uses(LIFE_ARMS + scenes["arm"], true))
	out.append_array(W.tools())
	var props: Array = LIFE_PROPS.duplicate()
	props.append_array((D.value("crowd", "square_agents.pile", {}) as Dictionary).get("props", ["Bag", "FarmCrate_Apple"]))
	for name in props:
		out.append(PROPS % String(name))
	for paint in (D.value("works", "mill.paint", {}) as Dictionary).values():
		if paint is Dictionary and String(paint.get("texture", "")) != "":
			out.append(String(paint["texture"]))
	return _unique(out)


## The beasts, arms and people the director's scenes name (town_scenes.json, any depth: roles' beast, arm.kind, who).
static func _scene_names(v: Variant, into: Dictionary) -> void:
	if v is Dictionary:
		for k in v:
			var x: Variant = v[k]
			if String(k) == "beast" and x is String:
				into["beast"].append(x)
			elif String(k) == "arm" and x is Dictionary and String((x as Dictionary).get("kind", "")) != "":
				into["arm"].append(String(x["kind"]))
			_scene_names(x, into)
	elif v is Array:
		for x in v:
			_scene_names(x, into)


static func _unique(ps: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for p in ps:
		if p != "" and not out.has(p):
			out.append(p)
	return out


## The files a building site is made from (raise_site, _site): its builders' bodies, outfits, hair and masks. The
## rising building, its timber, cart and ladder are the catalogue's (realistic.gd: their own tickets).
static func site_uses() -> PackedStringArray:
	return People.uses(SITE_ROLES)


## Whether every file a Life is made from is in now (asks for them if not): a caller that cannot wait
## (town_scenes' bodies) waits a frame on this, never reads.
func assets_ready() -> bool:
	if _assets == null:
		_assets = Assets.want(life_uses())
	return _assets.done()


## A growing house's site's ticket (site_uses: its builders only, never the whole Life's; P12, a town growing behind
## the title held ~166 models for three builders). Asked when the first site is raised; held while any site stands
## (_sites, pruned as sites go) and let go after.
var _site_assets: RefCounted = null
var _sites := {}  # site holder instance id -> true: sites raised and standing


## Waits, frame by frame, until a site's files are in (site_assets). False if the town went meanwhile is the caller's.
func want_site_assets() -> bool:
	_prune_sites()
	if _site_assets == null:
		_site_assets = Assets.want(site_uses())
	var t: RefCounted = _site_assets
	if not t.done():
		await t.ready
	return true


func _prune_sites() -> void:
	for k in _sites.keys():
		if not is_instance_id_valid(int(k)):
			_sites.erase(k)
	if _sites.is_empty() and _site_assets != null and _site_assets.done():
		_site_assets = null  # no site stands: its files go once nothing else holds them (assets.gd IDLE_S)


## Waits, frame by frame, until every file a Life is made from is in (assets_ready). False if let go meanwhile.
func want_assets() -> bool:
	if assets_ready():
		return true
	var t: RefCounted = _assets
	await t.ready
	return _assets != null


## A town's Life no longer shown: the ticket let go with the last (freed roots pruned).
func _let_go(id: int) -> void:
	_shown.erase(id)
	for k in _shown.keys():
		if not is_instance_id_valid(int(k)):
			_shown.erase(k)
	if _shown.is_empty():
		_assets = null


## A bare Life in `old`'s place, with `old`'s growing houses' sites (raise_site's "raising" holders) carried over:
## a house rising season by season is the town's growth, not its life's scenes.
static func _bare_life(root: Node3D, old: Node3D, carry := true) -> Node3D:
	old.name = "LifeGone"
	var life := Node3D.new()
	life.name = "Life"
	life.set_meta("standing", PackedVector2Array())
	root.add_child(life)
	if carry:
		for n in old.get_children():
			if n.has_meta("raising"):
				n.reparent(life, true)
	return life


## Waits for the next frame once the frame's staging pot is spent (ViewTier.spend_ok); each step timed for the
## frame-cost probe (perf_tools.gd, GOC_PERF_PROBE; off in play) as life.<step>.
func _pace(step: String) -> void:
	var now := Time.get_ticks_usec()
	if PerfTools.probing:
		PerfTools.add("life." + step, now - _step_at)
	if not ViewTier.spend_ok(&"town_life"):
		await PerfTools.next_frame(&"town_life:134")
		now = Time.get_ticks_usec()
	_step_at = now


var _step_at := 0
const PerfTools := preload("res://scripts/perf_tools.gd")
const WorldStore := preload("res://scripts/world_store.gd")  # what is built instead of restored, named in one inventory


## The town's states as the bridge decided them (cities[].states, view.js townStates), or an older bridge's flags
## read as those states (Awareness.city_in).
static func _decided(c: Dictionary) -> Array:
	if String(c.get("state", "")) != "" and c.get("states") is Array:
		return c["states"]
	return ["sacked", "riot", "hunger", "plague", "siege", "war", "mourning", "feast", "dread", "prosperous"].filter(func(k): return Awareness.city_in(c, k))


## Whether a staging paused over frames should stop: its town gone or dressed anew meanwhile. Untyped: after an await
## either may already be freed, and a freed node handed to a typed argument is a script error, not a 'gone'.
static func life_gone(root: Variant, life: Variant) -> bool:
	return not is_instance_valid(root) or not is_instance_valid(life) or (root as Node3D).get_node_or_null("Life") != life


func _stage_town(root: Node3D, c: Dictionary, house: Dictionary) -> void:
	_step_at = Time.get_ticks_usec()
	_town_on = minds_on(int(c.get("id", -1)))
	_town_id = int(c.get("id", -1))
	# Its people dressed as its rank and holder dress them (people.gd cloth_pick).
	_people.dress_for(String(root.get_meta("rank", "town")), Color.from_string(String(house.get("color", "")), Color(0, 0, 0, 0)), Awareness.city_in(c, "mourning"))
	# The town's hunger as the bridge decided it (view.js townStates: Freeciv's famine, or the King's siege starving it).
	# An empty food store alone isn't hunger: a town that just grew, or holds steady, sits at zero.
	var hungry := Awareness.city_in(c, "hunger")
	var kind := String(c.get("buildingKind", ""))
	var building := String(c.get("building", ""))
	var progress := float(c.get("progress", 0.0))
	# The town's states as the bridge decided them once (cities[].state/states, view.js townStates), in its order.
	var sig := "%s|%s|%s|%s|%s|%s" % [kind, building, String(c.get("state", "")), ",".join(PackedStringArray(_decided(c))), hungry, c.get("grasping", false)]
	sig += "|%s" % c.get("plague", false)  # a sick town's life changes (town_scenes.json plague)
	# The working buildings' life changes with a levy and a low granary too, and when the town agent lists its buildings.
	var now_states := _states(c)
	# Every state the scenes read, as one sorted list: a town entering any of them (a siege, a dear market, a lord's
	# mood) is staged anew; a list of chosen flags left the later states (siege, sullen, pilgrimage) never restaged.
	var sorted_states := now_states.duplicate()
	sorted_states.sort()
	sig += "|%s|%s|%s|%s|%d|%s" % [c.get("granaryLow", false), ",".join(sorted_states), ",".join(royal_done_of(int(c.get("id", -1)))), _season(), hash(root.get_meta("works", {})), (c.get("ruling") as Dictionary).get("kind", "") if c.get("ruling") is Dictionary else ""]
	# The town dressed in what we own, once (dressing.gd; --dressing=on): gear at the trades' doors,
	# planters by house doors, bushes, flowers and rocks between the houses.
	if Dressing.on() and root.get_node_or_null("Dressing") == null:
		var at := root.position
		var reg: Dictionary = towns_node.get("towns") if towns_node else {}
		var file := String((reg.get(int(c.get("id", -1)), {}) as Dictionary).get("path", ""))
		# A kept town's dressing laid out once and read back after (dressing.gd: by its town file, town_store.gd).
		await Dressing.dress(root, func(q: Vector3) -> float: return _y(at, q), int(c.get("id", 0)), _pace.bind("dressing"), TownStore.kept_name(root, file))
		await _pace("dressing")
		if not is_instance_valid(root):
			return
	# What a Life is built round: the work it stages (its site or drill), the town's working buildings and its ruler.
	# Everything else in the sig (the season, the states, a market day, a mood) is a passing state the standing Life is
	# put right for (_restate), never cast whole again (audit 2026-12-05: a season's turn recast every town on screen,
	# its dressings, works, bodies and minds, 45-100 ms a step).
	var frame := "%s|%s|%d|%s" % [kind, building, hash(root.get_meta("works", {})), (c.get("ruling") as Dictionary).get("kind", "") if c.get("ruling") is Dictionary else ""]
	# Every file its life is made from on its ticket (want_assets), in before anything of it is made: never read here.
	_shown[root.get_instance_id()] = true
	if not await want_assets() or not is_instance_valid(root):
		return
	var life: Node3D = root.get_node_or_null("Life")
	# The town's first staging this run, or its first since it left the view (unstage leaves a bare Life, no sig): the
	# bake's kept Life stands in either way (_world_key). Read as "no Life" only, a town panned back to cast its whole
	# Life live again on every return (audit 2026-12-05: life.work_site 98 ms, life.works 59, town_scenes.* 45-81).
	var opening := life == null or not life.has_meta("sig")
	if life and life.get_meta("sig", "") == sig:
		# Only the work moved on: the site grows where it stands, and the
		# townsfolk carry on, rather than the whole scene being rebuilt.
		var site: Node3D = life.get_node_or_null("Site")
		if site:
			_grow(site, clampf(progress, 0.08, 1.0))
		# A neighbour's plot may have been levelled since: everyone keeps their feet on it.
		_reground(life, root.position)
		if kind == "Building" or kind == "UnitType":
			life.set_meta("doing", doing_line(kind, building, progress))
		return
	if life:
		if PerfTools.probing:  # what made a standing town's life be staged anew in play (FPS: fps4)
			var a := String(life.get_meta("sig", "")).split("|")
			var b := sig.split("|")
			var moved := PackedStringArray()
			for i in maxi(a.size(), b.size()):
				if i >= a.size() or i >= b.size() or a[i] != b[i]:
					moved.append("%d:%s->%s" % [i, a[i] if i < a.size() else "", b[i] if i < b.size() else ""])
			print("LIFE-RESTAGE %s: %s" % [root.get_meta("title", ""), ", ".join(moved)])
		if not Kept.baking and String(life.get_meta("frame", "")) == frame:
			WorldStore.edited("life")
			_fields(root, hungry)
			await _restate(root, life, c, sig)
			return
		# Staged anew out of sight: the town's people stand where they are until the new life stands whole, then the
		# two swap at once (_swap): the square never empties while a new one is cast over seconds.
		var old := life
		life = _bare_life(root, old, false)
		old.set_meta("outgoing", true)
		life.visible = false
	else:
		life = Node3D.new()
		life.name = "Life"
		life.set_meta("standing", PackedVector2Array())
		root.add_child(life)
	life.set_meta("sig", sig)
	life.set_meta("frame", frame)
	var center := root.position
	var color := Color.from_string(String(house.get("color", "#888888")), Color.GRAY)
	_house_col = Color.from_string(String(house.get("color", "#8a2a1e")), Color(0.55, 0.16, 0.12))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(TownStore.at_of(c))  # by its tile, as the bake saw it: a new game numbers its cities afresh
	# The realm's snapshot (people_store.gd; docs/REALM_SNAPSHOT.md, The people): the Life the bake staged for these very
	# facts is read back whole, its people made again from their records and their minds given back their thought,
	# instead of cast anew. The bake itself always stages (and keeps what it staged under this key).
	var reg: Dictionary = towns_node.get("towns") if towns_node else {}
	var town_file := TownStore.kept_name(root, String((reg.get(_town_id, {}) as Dictionary).get("path", "")))
	var world_key := _world_key(c, town_file)
	life.set_meta("kept_key", world_key)  # one key (world_store.gd): the world's facts, the bake's and play's alike
	# A town's first staging restores the bake's Life for its world facts, its passing states put right (_restate: a
	# new reign's story facts, a levy, its favour, what it builds, are never the bake's). Staged again later (the town
	# changed) it is an edit: cast (world_store.gd).
	var kept := PeopleStore.source(world_key) if opening and not Kept.baking and town_file != "" else ""
	if kept != "":
		var read: Node3D = await PeopleStore.read(kept)
		_step_at = Time.get_ticks_usec()  # the read's frames were the loader's, not a step of ours
		if read != null and not People.measured():
			await People.measures_settled()  # its bodies made again with their measures in hand (people.gd warm_measures)
			_step_at = Time.get_ticks_usec()
		if read != null and not life_gone(root, life):
			_fields(root, hungry)
			await PeopleStore.remake(read, root, self, _pace.bind("kept"))
			if life_gone(root, life):
				read.free()
				return
			root.remove_child(life)
			life.free()
			read.name = "Life"
			read.set_meta("kept_from", kept)  # read back, not cast (tools/kept_load_probe.gd)
			read.visible = false  # shown whole (_swap)
			# Into the tree a body at a time on the pot (people_store.gd join), each drawn near only as it joins: the
			# whole Life added in one go entered every body at once (2026-12-04 new chronicle: life.kept 1.03 s a frame).
			await PeopleStore.join(read, root, _pace.bind("kept"), _near_one)
			if life_gone(root, read):
				return
			life = read
			life.set_meta("frame", frame)
			await PeopleStore.live(life, root, self, _pace.bind("kept"))
			if life_gone(root, life):
				return
			if String(life.get_meta("sig", "")) != sig:
				await _restate(root, life, c, sig)  # kept for other passing states: its scenes put right, never cast whole
				if life_gone(root, life):
					return
			await _near_paced(root, life)
			if life_gone(root, life):
				return
			_pin(life, center)
			_swap(root, life)
			await _pace("pin")
			return
		if read != null:
			read.free()
		if life_gone(root, life):
			return

	if opening:  # the town's first staging: its Life should have been restored from the bake
		var built: Array = (c.get("buildings", []) as Array).duplicate() if c.get("buildings") is Array else []
		built.sort()
		if WorldStore.missing("life", "%s: town file '%s', world key %s (owner %s, buildings %s)" % [String(root.get_meta("title", root.name)), town_file, world_key, c.get("owner", -1), built]):
			return  # the bake's Life is missing: none cast in play
	else:
		WorldStore.edited("life")  # staged again because the town changed
	_fields(root, hungry)
	await _pace("fields")
	if life_gone(root, life):
		return
	if kind == "Building" and building != "" and building != "Coinage":
		await _construction(root, life, center, building, progress, rng, int(c["size"]), house if bool(c.get("royal", false)) else {})
	elif kind == "UnitType" and building != "" and not building in Awareness.civilian:  # a soldier's training, not a civilian's (bridge campaigns.js CIVILIAN)
		_drill(root, life, center, progress, color, building)
	await _pace("work_site")
	if life_gone(root, life):
		return
	_royal_done(root, life, center, int(c.get("id", -1)), house)
	await _pace("royal")
	if life_gone(root, life):
		return
	var states := _states(c)  # riot, grasping and a rising's side among them (the store's facts), and its market day
	life.set_meta("states", states)
	life.set_meta("size", int(c.get("size", 1)))
	life.set_meta("town_id", _town_id)
	life.set_meta("house", house)
	life.set_meta("dress", [String(root.get_meta("rank", "town")), Color.from_string(String(house.get("color", "")), Color(0, 0, 0, 0)), Awareness.city_in(c, "mourning")])
	root.set_meta("keepers", {})
	await _dress(root, life, center, c, rng, house)  # each stall and each mood's dressing its own step
	await _pace("dress")  # the town's working life when this frame's share is spent, its scenes after (staged over frames)
	if life_gone(root, life):
		return  # redressed meanwhile
	await _works(root, life, center, c, rng)  # each working building its own step
	await _pace("works")
	if life_gone(root, life):
		return
	# What stands so far is the town's working life (its buildings' people, a site's builders, the drill); the
	# director casts every scene's people, by the rows of realm/data/town_scenes.json.
	for n in life.get_children():
		if n.has_meta("role"):
			n.set_meta("works", true)
	if director:
		await director.stage(root, life, c, states, self)  # its own slices, over frames (town_scenes.gd)
		_step_at = Time.get_ticks_usec()  # the pin step timed from here, not across the casting's frames
		if life_gone(root, life):
			return
	await _near_paced(root, life)
	if life_gone(root, life):
		return
	_pin(life, center)
	_swap(root, life)
	await _pace("pin")
	if Kept.baking and keep_lives and not life_gone(root, life):
		_keep_life(root, life)


## What fixes who a town's Life casts and dresses (its kept key, with size, holder, rank, town file and minds): its
## work site, the moods its stalls, barricades and working buildings are dressed for (famine, war, grief, prosperity,
## grasping, Works.states), the King's finished works, its ruling and its working buildings. The passing states the
## scenes alone read (market day, a fair, the weather, the fields' season, the season's stores) are not in it: a kept
## Life for other passing states is read back and its scenes put right (_restate), never cast whole. Keyed by every
## state, a market day or a shower missed the kept Life and the town was cast anew (2026-11-20: a fresh reign cast
## every near town live, town_scenes.cast and life.works ~0.5 s a second).
func _cast_facts(root: Node3D, c: Dictionary, kind: String, building: String) -> Array:
	var works := Works.states(c, _town_id)
	works.sort()
	var ruling: String = (c.get("ruling") as Dictionary).get("kind", "") if c.get("ruling") is Dictionary else ""
	return [kind, building, Awareness.city_in(c, "hunger"), Awareness.city_in(c, "war"), Awareness.city_in(c, "mourning"),
		Awareness.city_in(c, "prosperous"), bool(c.get("grasping", false)), ",".join(works),
		",".join(royal_done_of(int(c.get("id", -1)))), ruling, hash(root.get_meta("works", {}))]


## What a town's opening Life is kept by in the bake, the world's facts alone (Mac 2026-12-04: "bake all of it, nothing
## built at load"): its tile, its town file (with its edition: town_store.gd kept_name), the buildings it stands with,
## the house holding it, and whether its scenes run minds. Never a reign's story facts (_cast_facts): every new
## chronicle opens on the same world, so every town of it finds its Life kept.
func _world_key(c: Dictionary, town_file: String) -> String:
	var built: Array = (c.get("buildings", []) as Array).duplicate() if c.get("buildings") is Array else []
	built.sort()
	return PeopleStore.key(TownStore.at_of(c), ["world", town_file, ",".join(built.map(func(b: Variant) -> String: return str(b))), int(c.get("owner", -1)), _town_on])


## A kept Life read back for other passing states put right for these (`sig`): each scene row it cast that these
## states no longer meet taken away (its people, by their scene), and the rows they now meet staged by the director
## (it skips the rows already cast: rows_cast). Only those rows are cast, over frames.
func _restate(root: Node3D, life: Node3D, c: Dictionary, sig: String) -> void:
	var t0 := Time.get_ticks_usec()
	var states := _states(c)
	var size := int(c.get("size", 1))
	if director:
		var rows: Dictionary = (life.get_meta("rows_cast", {}) as Dictionary).duplicate()
		var gone := {}
		for row: Dictionary in director._d.get("standing", []):
			var rid := String(row.get("id", ""))
			if rid != "" and rows.has(rid) and not director._meets(row, root, states, size):
				rows.erase(rid)
				gone[rid] = true
		if not gone.is_empty():
			var hit: Array = life.find_children("*", "", true, false).filter(func(n: Node) -> bool: return gone.has(String(n.get_meta("scene", ""))))
			for n: Node in hit:
				var up := n.get_parent()
				var under := false  # one inside another taken away goes with it
				while up != null and up != life:
					if hit.has(up):
						under = true
						break
					up = up.get_parent()
				if not under:
					n.get_parent().remove_child(n)
					n.queue_free()
		life.set_meta("rows_cast", rows)
	life.set_meta("states", states)
	life.set_meta("sig", sig)
	if PerfTools.probing:
		PerfTools.add("life.restate", Time.get_ticks_usec() - t0)
	if director:
		await director.stage(root, life, c, states, self)  # only the rows these states meet that it never cast
		_step_at = Time.get_ticks_usec()  # the casting's frames were the director's (town_scenes.*), not the next step's


## A copy of a cast Life kept under its key in user://kept/lives, a child at a time on the frame's pot, the Life left
## standing: what the bake's _keep_life does without taking it apart. Play never calls it (one key, world_store.gd:
## play restores the bake's Lives and casts an edit); tools/life_frame_probe.gd keeps its cast town with it.
func keep_copy(root: Node3D, life: Node3D) -> void:
	var key := String(life.get_meta("kept_key", ""))
	if key == "":
		return
	var path := PeopleStore.path_of(key)
	if FileAccess.file_exists(path):
		return
	# Copied a child at a time on the frame's pot (the whole Life copied in one step held a frame 66 ms in
	# tools/life_frame_probe.gd); a Life staged anew or gone meanwhile is not kept.
	var flags := Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION
	var copy := Node3D.new()
	copy.name = life.name
	copy.transform = life.transform
	for m in life.get_meta_list():
		copy.set_meta(m, life.get_meta(m))
	for n in life.get_children():
		if not ViewTier.spend_ok(&"town_life"):
			await PerfTools.next_frame(&"town_life.keep_copy")
		if life_gone(root, life) or not is_instance_valid(n) or n.get_parent() != life:
			copy.free()
			return
		var c0 := Time.get_ticks_usec()
		var dup := n.duplicate(flags)
		if dup != null:
			copy.add_child(dup)
		PerfTools.add("life.keep_copy", Time.get_ticks_usec() - c0)
	if not ViewTier.spend_ok(&"town_life"):
		await PerfTools.next_frame(&"town_life.keep_copy")
	if life_gone(root, life):
		copy.free()
		return
	var t0 := Time.get_ticks_usec()
	var why := PeopleStore.save(root, copy, path, self, life)
	copy.free()
	PerfTools.add("life.keep_copy", Time.get_ticks_usec() - t0)
	print_verbose("LIFE kept %s %s in %d ms" % [String(root.get_meta("title", root.name)), "whole" if why == "" else "not: " + why, (Time.get_ticks_usec() - t0) / 1000])


## The bake's (tools/bake.gd --lives): each Life it stages is kept whole for its facts (people_store.gd save, under
## kept_key), so play reads it back instead of casting it (~6 s of the main thread a start). The Life is taken apart to
## be packed, so it stays unused after; the bake's run quits once every town's is kept or named.
static var keep_lives := false
static var lives_kept := 0
static var lives_not := 0


func _keep_life(root: Node3D, life: Node3D) -> void:
	Ground.read_now(root)  # its pieces' outlines, and its dressing's, read whole before the save takes it apart (tools/bake.gd _lives_of)
	var why := PeopleStore.save(root, life, PeopleStore.path_of(String(life.get_meta("kept_key", ""))), self)
	if why == "":
		lives_kept += 1
	else:
		lives_not += 1
	print("BAKE lives: %s %s" % [String(root.get_meta("title", root.name)), "kept" if why == "" else "not kept: " + why])


## The new life stands whole: the one it replaces goes (its growing houses' sites carried over), the new shown.
static func _swap(root: Node3D, life: Node3D) -> void:
	for old in root.get_children():
		if old == life or not old.has_meta("outgoing"):
			continue
		for n in old.get_children():
			if n.has_meta("raising"):
				n.reparent(life, true)
		old.free()
	life.visible = true


const Heraldry := preload("res://scripts/heraldry.gd")
const STANDARD_TALL := 0.45  # a planted standard, about 3.7 m: over every head in the street (scenes.gd PLANTED)


## The watch stand guard with sword and shield in hand (weapons.gd), never empty-handed.
func _watch(g: Node3D) -> void:
	preload("res://scripts/weapons.gd").arm(g, "sword", true)


func _y(center: Vector3, off: Vector3) -> float:
	return terrain.height_at(center.x + off.x, center.z + off.z) - center.y


static var ROOM: float = 0.11 * preload("res://scripts/data.gd").num("people", "readable", 1.0)  # world units between two people standing (about 0.9 m, at their drawn size): shoulders never meet
static var KEEPER_BACK: float = preload("res://scripts/data.gd").num("town_scenes", "life.keeper_back", 0.07)  # a stall keeper stands this far behind the counter's back edge (about half a metre)
static var LANE: float = preload("res://scripts/data.gd").num("town_scenes", "life.lane", 0.06)  # past a road's verge, ground the travellers on it keep: nobody stands there
static var HEART: float = preload("res://scripts/data.gd").num("town_scenes", "life.heart", 0.2)  # about 1.7 m round a town's heart, where every road's travellers come through and wait


## Whether `world` is on a road's lane through the town (roads.gd: a road or
## track, and LANE past its verge) or at the town's heart, where travellers
## from every road meet: no one claims, steps or stands there to be walked through.
static func on_lane(root: Node3D, world: Vector3) -> bool:
	if root == null or not root.is_inside_tree():
		return false
	if Vector2(world.x - root.global_position.x, world.z - root.global_position.z).length() < HEART:
		return true
	var holder := root.get_parent().get_parent() if root.get_parent() else null  # the towns' owner (main.gd), which keeps the roads
	var roads = holder.get("roads") if holder else null
	if roads != null and roads.has_method("in_setts") and roads.in_setts(world):
		return false  # the square's setts are its people's ground; a road's path across them keeps only the heart clear
	return roads != null and roads.has_method("on_path") and roads.on_path(world, LANE)
## The way a camera faces as it comes down into a town (camera_rig.frame_town
## stands it at yaw 35 degrees, looking back at the heart): the half of the
## square it sees first. Dressing that tells the town's news goes there.
const SEEN := Vector3(-0.5736, 0, -0.8192)
static var CLEAR: float = 0.05 * preload("res://scripts/data.gd").num("people", "readable", 1.0)  # how far a person keeps off a wall or a fence


## What the life keeps clear beyond the ground's footprints, town-local: each fire's ring and the step of heat past
## it (the life's "bonfires"). Buildings, stalls, props and the water are the ground's answer (ground.gd).
func _fires(life: Node3D) -> Array:
	var out: Array = []
	for f in life.get_meta("bonfires", []):
		out.append(_rect(Vector3(f[0].x, 0, f[0].y), Vector2(f[1], f[1]) * 2.0, 0.0))
	return out


## True when a person can stand at `p` (town-local): where the ground says a body keeping CLEAR off every wall may
## stand (ground.gd), out of every fire's heat, and a shoulder's width from everyone already placed.
func _open(center: Vector3, p: Vector3, fires: Array, taken: PackedVector2Array) -> bool:
	var q := Vector2(p.x, p.z)
	for t in taken:
		if q.distance_to(t) < ROOM:
			return false
	for fp: PackedVector2Array in fires:
		if Geometry2D.is_point_in_polygon(q, fp):
			return false
	return Ground.is_clear(center + p, CLEAR)


## The nearest open spot to `want` (town-local), searching outward in rings;
## NAN in x when there is none within reach, and that person isn't placed.
func _spot(center: Vector3, want: Vector3, fires: Array, taken: PackedVector2Array, reach := 0.4, lanes: Node3D = null) -> Vector3:
	var r := 0.0
	while r <= reach:
		var n := 1 if r == 0.0 else int(TAU * r / 0.05)
		for i in n:
			var a := TAU * i / n
			var p := want + Vector3(cos(a), 0, sin(a)) * r
			if _open(center, p, fires, taken) and (lanes == null or not on_lane(lanes, center + p)):
				p.y = _y(center, p)
				return p
		r += 0.05
	return Vector3(NAN, 0, 0)


## Places a townsperson at the nearest open spot to `want` and keeps them in
## the life's list of who stands where; null when there's no room.
func _stand(root: Node3D, life: Node3D, center: Vector3, want: Vector3, role: String, anim: String, seed: int, tint := Color.WHITE, reach := 0.4, post := "") -> Node3D:
	var taken: PackedVector2Array = life.get_meta("standing")
	var p := _spot(center, want, _fires(life), taken, reach, root)  # a person: never on a road's lane
	if is_nan(p.x):
		return null
	taken.append(Vector2(p.x, p.z))
	life.set_meta("standing", taken)
	return _townsperson(life, p, role, anim, seed, tint, post)


## Remembers how high each thing stands above the ground under it, so it can
## be set back on the ground if that ground is levelled later.
func _pin(life: Node3D, center: Vector3) -> void:
	for n in life.get_children():
		if n is Node3D:
			n.set_meta("lift", n.position.y - _y(center, n.position))


func _reground(life: Node3D, center: Vector3) -> void:
	for n in life.get_children():
		if n is Node3D and n.has_meta("lift"):
			n.position.y = _y(center, n.position) + float(n.get_meta("lift"))


var _people = preload("res://scripts/people.gd").new()
const People := preload("res://scripts/people.gd")


static func redrill(s: Node3D, _ctx: Dictionary, bow: bool, seed: int) -> void:
	drill_routine(s, bow, seed)


## A drill is a short set, not a loop: each recruit does three or four moves
## (cuts and thrusts, or draw, aim and loose), then stands easy for good, and
## after a season the rank falls out. Nobody blocks (a crouch reads as a fight).
const DRILL_SWORD := ["SS_Slash_1", "SS_Slash_4", "Spear_Thrust", "SS_Attack_4"]  # cuts whose feet hold standing (NPC perf, clip_skate_probe 2026-11-11: Sword_Attack, SS_Attack_3, SS_Slash_2 skid 37-59% and end ~50 cm ahead)
const DRILL_BOW := ["Bow_Draw", "Bow_Aim", "Bow_Shoot"]

func _drill_routine(s: Node3D, bow: bool, seed: int) -> void:
	drill_routine(s, bow, seed)


## A recruit's drill (_drill_routine), kept as its record (people_store.gd): a town's kept Life begins it again on load
## (redrill), his season in the rank counted from then.
static func drill_routine(s: Node3D, bow: bool, seed: int) -> void:
	preload("res://scripts/people_store.gd").redo(s, "res://scripts/town_life.gd", "redrill", [bow, seed])
	var _people := People
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var moves: Array = DRILL_BOW if bow else DRILL_SWORD
	var t := Timer.new()
	t.one_shot = true
	s.add_child(t)
	var left := [3 + rng.randi() % 2]
	var i := [rng.randi() % moves.size()]
	var once := preload("res://scripts/motion.gd")
	var next := func() -> void:
		if not is_instance_valid(s):
			return
		if left[0] <= 0:
			_people.play(s, "Idle")  # stand easy, for good
			return
		left[0] -= 1
		i[0] = (i[0] + 1) % moves.size() if bow else rng.randi() % moves.size()
		var move: String = moves[i[0]]
		if once.is_once(move):
			_people.repeat(s, move)
		else:
			_people.play(s, move)
		t.start(rng.randf_range(2.2, 3.6))
	t.timeout.connect(next)
	t.start(rng.randf_range(0.5, 3.0))
	# After a season the rank falls out.
	var out := Timer.new()
	out.one_shot = true
	s.add_child(out)
	out.timeout.connect(func():
		if is_instance_valid(s):
			s.queue_free())
	out.start(maxf(Awareness.season_seconds, 1.0) + rng.randf_range(0.0, 4.0))  # one season of the realm's, then the recruits fall out


## post: the work they're there for (the cast's smith works the forge: people.gd cast_for_post); age: "child" or
## "elder" when the scene wants one (the children's chase), else the role's own mix.
func _townsperson(parent: Node3D, pos: Vector3, role: String, anim: String, seed: int, tint := Color.WHITE, post := "", age := "", sex := "") -> Node3D:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var cast_body: String = _people.cast_for_post(post)
	var p: Node3D = _people.make_body(rng, cast_body, tint, "adult", "average", role) if cast_body != "" else _people.make(rng, role, tint, age if age != "" else ("adult" if role == "soldier" else ""), "", sex)
	p.set_meta("role", role)  # who they are in the scene (a film can find a drill's soldiers)
	p.position = pos
	parent.add_child(p)
	# A drill is practised over and over: a one-off move (a cut, a draw of the
	# bow) repeats rather than playing once and standing down.
	if preload("res://scripts/motion.gd").is_once(anim):
		_people.repeat(p, anim)
	else:
		_people.play(p, anim)
	return p


## Gives a scene's townsperson a mind (npc_mind.gd, LimboAI) when this town is
## on the switch: activities of their post instead of one move held. Returns
## false (and changes nothing) when the town is off.
func _mind(p: Node3D, post: String, center: Vector3) -> bool:
	if not _town_on or p == null:
		return false
	return preload("res://scripts/npc_mind.gd").give(p, post, func(q: Vector3) -> float: return _y(center, q), int(p.get_instance_id()), [], _town_id)


func _figure(parent: Node3D, pos: Vector3, mat: Material) -> Node3D:
	var n := Node3D.new()
	n.position = pos
	var body := MeshInstance3D.new()
	body.mesh = _person
	body.material_override = mat
	body.position.y = 0.075
	n.add_child(body)
	var head := MeshInstance3D.new()
	head.mesh = _head
	head.material_override = _skin
	head.position.y = 0.17
	n.add_child(head)
	parent.add_child(n)
	return n


func _mat(color: Color) -> StandardMaterial3D:
	var key := color.to_html()
	if not _cloth.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color = color
		_cloth[key] = m
	return _cloth[key]


## Fields ripen or wither with the town's food.
func _fields(root: Node3D, hungry: bool) -> void:
	var fields: Node3D = root.get_node_or_null("Fields")
	if fields == null:
		return
	# A blighted-field texture replaces the crop when the town starves; until
	# that art exists, the crop is tinted the colour of dead earth.
	var dead := "res://assets/ground/field-dead.jpg"
	var blight := ResourceLoader.exists(dead)
	for d in fields.get_children():
		var f := d as Decal
		if f == null:
			continue  # the crops themselves (countryside.gd), not a painted field
		if not f.has_meta("ripe"):
			f.set_meta("ripe", f.modulate)
			f.set_meta("crop", f.texture_albedo)
		if blight:
			var reps: Vector2i = f.get_meta("reps", Vector2i.ONE)
			f.texture_albedo = terrain.tiled(dead, reps.x, reps.y) if hungry else f.get_meta("crop")
		else:
			f.modulate = Color(0.42, 0.33, 0.24) if hungry else f.get_meta("ripe")
		preload("res://scripts/ground_paint.gd").changed(f)  # the land paints it again (W2)


## A building site: the structure rises with real progress under scaffolding,
## with timber stacked beside it and builders at work. The King's own works (`royal`: the crown's house, the bridge's
## royalWorks, /world's royal and progress) rise where the town view sees them, under a crown pennant (Stronghold's and
## Manor Lords' sites, their lord's flag over the scaffold): towns.json royal_works.
func _construction(root: Node3D, life: Node3D, center: Vector3, building: String, progress: float, rng: RandomNumberGenerator, size: int, royal := {}) -> void:
	var kit := site_kit(building)
	# Its models read on the loader's threads first, a frame at a time (Real.ready): Real.make on a model still loading
	# waited for it here, 2.5 s in one frame the first time a town showed a building site (2026-11-20).
	for m in [kit, Real.one("woodpile"), Real.one("cart"), Real.one("ladder")]:
		while m != "" and not Real.ready(m):
			await PerfTools.next_frame(&"town_life:site")
			if life_gone(root, life):
				return
	# Sites go up at the edge of town, on the first flat ground found that no
	# house, wall or fence already stands on (with room round it for the builders).
	var f: Vector2 = Real.footprint(kit)
	var reach := clampf(1.6 + size * 0.32, 2.0, 6.0) + 0.7
	var ang := rng.randf() * TAU
	var rw: Dictionary = Data.value("towns", "royal_works", {})
	var seen := _seen_dir(root, float(rw.get("turn", -0.6))) if not royal.is_empty() else Vector2.ZERO
	if seen != Vector2.ZERO:
		ang = atan2(seen.y, seen.x)  # the side of the town the lens looks across: tried first, then either side of it
	var plot := PackedVector2Array()
	var found := false
	for tries in 36:
		if tries > 0 and tries % 6 == 0:  # the search on the pot, six probes a step (audit 2026-12-05, T3: one step was 98 ms)
			await _pace("site_plot")
			if life_gone(root, life):
				return
		var o := tries % 12
		var a := ang + TAU * ((o + 1) / 2 * (1 if o % 2 == 1 else -1)) / 12.0  # outward from `ang`, either side in turn
		var probe := Vector3(cos(a), 0, sin(a)) * (reach + (tries / 12) * 0.5)
		var wp := center + probe
		if absf(terrain.height_at(wp.x + 0.4, wp.z) - terrain.height_at(wp.x - 0.4, wp.z)) >= 0.3:
			continue
		var rect := _rect(probe, f + Vector2(0.4, 0.4), a + PI)
		var world := PackedVector2Array()
		for v in rect:
			world.append(v + Vector2(center.x, center.z))
		if Ground.area_clear(world):  # on land, over no footprint (ground.gd)
			ang = a
			plot = _rect(probe, f * 1.1, a + PI)
			found = true
			break
	if not found:
		return  # nowhere to build in sight: the work goes on unseen
	await _pace("site_plot")  # the site raised its own step, after the search
	if life_gone(root, life):
		return
	var off := Vector3((plot[0].x + plot[2].x) / 2.0, 0, (plot[0].y + plot[2].y) / 2.0)
	var site := _site(root, life, center, off + Vector3(0, _y(center, off), 0), ang, kit, f, plot, clampf(progress, 0.08, 1.0), rng)
	if site and not royal.is_empty():
		# The crown's pennant over the scaffold, at the poles' top (_site: a pole stands full * 1.05), in the crown's arms.
		var top := maxf(f.x, f.y) * 0.6 * 1.05
		var col := Color.from_string(String(royal.get("color", "#c8a040")), Color(0.78, 0.63, 0.25))
		var pen: Node3D = preload("res://scripts/heraldry.gd").standard(royal, col, float(rw.get("pennant", 0.5)))
		pen.name = "RoyalPennant"
		pen.position = off + Vector3(0, _y(center, off) + top, 0)
		life.add_child(pen)
	# What's being raised shows under the town's name on the map (map_labels.gd).
	life.set_meta("doing", doing_line("Building", building, progress))


## The King's finished works in this town (/world works, rising false; bridge treasury.js worksOf): the crown's
## standard planted at the door of the building that houses each (towns.json trades.list needs: the Freeciv building),
## the same pennant its site flew (Loop's ask: "the King's granary stands here"; Stronghold's and Manor Lords' lord's
## flag over what he built). `house` is the town's holder: works are only ever the crown's own towns.
static func royal_done_of(id: int) -> Array:
	var out: Array = []
	if not Engine.has_meta("awareness"):
		return out
	for w in Engine.get_meta("awareness").rec("works", []):
		if w is Dictionary and int(w.get("city", -1)) == id and not bool(w.get("rising", true)):
			out.append(String(w.get("building", "")))
	out.sort()
	return out


func _royal_done(root: Node3D, life: Node3D, center: Vector3, id: int, house: Dictionary) -> void:
	var done := royal_done_of(id)
	if done.is_empty():
		return
	var rw: Dictionary = Data.value("towns", "royal_works", {})
	var col := Color.from_string(String(house.get("color", "#c8a040")), Color(0.78, 0.63, 0.25))
	var comps := {}
	for tr in (Data.value("towns", "trades", {}) as Dictionary).get("list", []):
		for b in done:
			if b in (tr.get("needs", []) as Array):
				comps[String(tr["component"])] = true
	for t in root.get_meta("trades", []):
		if not comps.has(String(t["component"])):
			continue
		var face: Vector3 = t["face"]
		var f: Vector2 = Real.footprint(String(t["model"]))
		var side := Vector3(-face.z, 0, face.x)
		# Before its front, at the corner beside the door, so the cloth stands clear of the roof and the way in.
		var at: Vector3 = (t["at"] as Vector3) + face * (f.y * 0.5 + float(rw.get("done_out", 0.08))) + side * f.x * 0.4
		var pen: Node3D = preload("res://scripts/heraldry.gd").standard(house, col, float(rw.get("done_pennant", 0.6)))
		pen.name = "RoyalStandard"
		pen.position = at + Vector3(0, _y(center, at), 0)
		life.add_child(pen)
		comps.erase(String(t["component"]))  # one standard a work


## Recruits drilling in ranks on the square while a unit trains.
func _drill(root: Node3D, life: Node3D, center: Vector3, progress: float, color: Color, unit: String) -> void:
	# One rank, side by side a pace and a half apart (0.45), on open ground beside
	# the square and facing its heart: nobody stands at another's back.
	var count := clampi(3 + int(progress * 4), 3, 6)
	var fires: Array = _fires(life)
	var none := PackedVector2Array()
	var bow := unit.contains("Archer") or unit.contains("bow")
	for tries in 32:
		var a := TAU * (tries % 16) / 16.0
		var dist := 0.55 + (tries / 16) * 0.35
		var face := Vector3(-cos(a), 0, -sin(a))  # toward the heart of the square
		var side := Vector3(-face.z, 0, face.x)
		var spots: Array[Vector3] = []
		for i in count:
			var p := -face * dist + side * ((i - (count - 1) * 0.5) * 0.45)
			if not _open(center, p, fires, none):
				break
			spots.append(p)
		if spots.size() < count:
			continue
		var taken: PackedVector2Array = life.get_meta("standing")
		for i in count:
			var p := spots[i]
			p.y = _y(center, p)
			var s := _townsperson(life, p, "soldier", "Idle", hash(unit) + i, color.lerp(Color.WHITE, float(Data.num("crowd", "posted.lighten", 0.0))))  # the house's colour as the posted guards wear it (round 5: lightened 35%, it read pink)
			s.rotation.y = atan2(face.x, face.z)
			if not _mind(s, "bows" if bow else "drill", center):
				_drill_routine(s, bow, hash(unit) + i)
			taken.append(Vector2(p.x, p.z))
		life.set_meta("standing", taken)
		break
	life.set_meta("doing", doing_line("UnitType", unit, progress))


## A turned rectangle, town-local XZ, the way towns.gd records footprints.
static func _rect(at: Vector3, size: Vector2, rot: float) -> PackedVector2Array:
	var b := Basis(Vector3.UP, rot)
	var pts := PackedVector2Array()
	for c in [Vector3(-size.x, 0, -size.y), Vector3(size.x, 0, -size.y), Vector3(size.x, 0, size.y), Vector3(-size.x, 0, size.y)]:
		var w: Vector3 = at + b * (c * 0.5)
		pts.append(Vector2(w.x, w.z))
	return pts


func _bonfire(life: Node3D, center: Vector3) -> void:
	# A fire you'd gather round, burning in the game's own flames (fire.gd's flame shader, as a house burns:
	# tongues born small, swelling, eaten away as they rise). Batch 8b centre-feast-wide: the ring stood unlit,
	# its 0.07-wide added dots too small to read from the town camera. Numbers: moods.json feast.bonfire.
	const Fire := preload("res://scripts/fire.gd")
	var B: Dictionary = Data.value("moods", "feast.bonfire", {})
	var r := fire_reach() - HEAT
	var rise: Array = B.get("rise", [0.1, 0.2])
	var flames := Fire._flames(int(B.get("amount", 26)), 0.9, B.get("size", [0.09, 0.16]), Vector2(float(rise[0]), float(rise[1])), Vector3(r * 0.35, 0.01, r * 0.35), Fire._flame_material(true))
	flames.position = Vector3(_fire_at.x, _y(center, _fire_at) + 0.02, _fire_at.z)
	var fire_at := flames.position
	life.add_child(flames)
	var ring: Node3D = Real.make(Real.one("fire_pit"))  # the stones it burns in
	if ring:
		ring.position = Vector3(_fire_at.x, _y(center, _fire_at) - 0.005, _fire_at.z)
		ring.scale = Vector3.ONE * RING_SCALE
		life.add_child(ring)
	# Nobody stands in the fire: the ring as wide as it really stands, and a
	# step of heat past its stones, is ground nobody claims (_fires reads "bonfires").
	var keep := fire_reach()
	life.set_meta("bonfires", [[Vector2(_fire_at.x, _fire_at.z), keep]])
	life.add_to_group(&"sounding", true)  # heard by sound_v2.gd (SOUNDING): no walk of the scene to find it
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.6, 0.3)
	light.light_energy = float(B.get("light", 1.6))
	light.omni_range = float(B.get("range", 1.4))
	light.position = fire_at + Vector3(0, 0.2, 0)
	life.add_child(light)
	preload("res://scripts/fade.gd").light(light)  # dims out past fade.light_from, then culled (fade.gd)


const RING_SCALE := 1.4  # the fire pit's stones, a little larger than the model's own
var _fire_at := Vector3.ZERO  # where the feast's bonfire stands (town-local): the heart, or off a centrepiece standing there


## The square's centrepiece (a fountain at a seat, towns.gd root meta centrepiece): how far from the heart
## its basin reaches (game units), 0 when only the old well stands off the heart.
static func centre_reach(root: Node3D) -> float:
	var kind := String(root.get_meta("centrepiece", ""))
	if kind == "":
		return 0.0
	var foot := Real.footprint(kind)
	return maxf(foot.x, foot.y) * 0.5


## A point pushed out past the square's centrepiece (its basin's rim, plus `clear`), if it fell inside: a
## stall, a dog, a child, the levy's kin, never in the fountain's water (batch 8 review: a canopy over it).
func _off_centre(root: Node3D, p: Vector3, clear: float) -> Vector3:
	var r := centre_reach(root)
	if r <= 0.0:
		return p
	var flat := Vector2(p.x, p.z)
	var keep := r + clear
	if flat.length() >= keep:
		return p
	var dir := flat.normalized() if flat.length() > 0.001 else Vector2(SEEN.x, SEEN.z)
	return Vector3(dir.x * keep, p.y, dir.y * keep)


## Where the feast's bonfire goes: the square's heart, or with a fountain there, on the seen side clear of
## its basin by moods.json centre.fire (the dancers' ring and the tables follow it).
func _fire_spot(root: Node3D) -> Vector3:
	var r := centre_reach(root)
	if r <= 0.0:
		return Vector3.ZERO
	return SEEN * (r + fire_reach() + float(Data.num("moods", "centre.fire", 0.12)))
static var HEAT: float = preload("res://scripts/data.gd").num("town_scenes", "life.heat", 0.06)  # past the stones, a step nobody takes: half a metre


## How far from a bonfire's middle the ground is the fire's: its ring of
## stones as wide as it stands (the model's real footprint, scaled), and HEAT.
static func fire_reach() -> float:
	var foot := Real.footprint(Real.one("fire_pit"))
	return maxf(foot.x, foot.y) * RING_SCALE * 0.5 + HEAT if foot != Vector2.ZERO else 0.23


## A kept stall's stock beside it (crowd.json square_agents.pile; the routines spec: Stronghold's one load, one drop
## on a pile that grows; a sale takes one off): sacks and crates on the ground at the stall's end, the stall's
## pile in root meta piles by stall index. Only with the square's agents on.
func _pile(root: Node3D, life: Node3D, center: Vector3, si: int, m: Vector3, out: Vector3, width: float) -> void:
	if not square_agents_on():
		return
	var K: Dictionary = Data.value("crowd", "square_agents.pile", {})
	var kinds: Array = K.get("props", ["Bag", "FarmCrate_Apple"])
	var most := int(K.get("most", 4))
	if kinds.is_empty() or most <= 0:
		return
	var along := Vector3(-out.z, 0, out.x)
	var base := m + along * (width * 0.5 + float(K.get("aside", 0.06))) - out * 0.02
	var nodes: Array = []
	# As full as the town is faring (moods.json pile_full): bare in hunger, piled high on market day; the rest laid
	# but hidden, room for a porter's load (pile +1).
	var full := roundi(most * _mood_num(life.get_meta("states", []), "pile_full", float(K.get("full", 0.7))))
	for i in most:
		var at := base + along * float(i % 2) * 0.05 - out * float(i / 2) * 0.05
		var n := _prop(life, center, String(kinds[i % kinds.size()]), at, atan2(out.x, out.z) + float(i) * 0.4, float(K.get("size", 1.0)))
		if n:
			n.visible = i < full
			nodes.append(n)
	var piles: Dictionary = root.get_meta("piles", {})
	piles[si] = nodes
	root.set_meta("piles", piles)


## Takes one off stall `si`'s pile (`n` -1, a sale) or puts one back (`n` +1, a porter's load). False when there's
## none to take or no room.
static func pile(root: Node3D, si: int, n: int) -> bool:
	if not is_instance_valid(root):
		return false
	var nodes: Array = (root.get_meta("piles", {}) as Dictionary).get(si, [])
	nodes = nodes.filter(func(x): return is_instance_valid(x))
	if n < 0:
		for i in range(nodes.size() - 1, -1, -1):
			if (nodes[i] as Node3D).visible:
				(nodes[i] as Node3D).visible = false
				return true
		return false
	for x in nodes:
		if not (x as Node3D).visible:
			(x as Node3D).visible = true
			return true
	return false


## The crown's seat's market knobs (data/towns.json market.crown), {} elsewhere.
func _market_knobs(root: Node3D) -> Dictionary:
	if not bool(root.get_meta("crown_seat", false)):
		return {}
	return crown_market()


## The crown's market's numbers (towns.json market.crown), the one reading of them (town_life and
## villagers): with --crowd=off, the square as it was before the crowd work (crowd.json off: fewer buyers,
## porters and carts, a square that holds fewer), so the switch shows the whole difference (batch 8b
## #15: crowd on and off barely differed).
static func crown_market() -> Dictionary:
	var m: Dictionary = (preload("res://scripts/data.gd").value("towns", "market", {}) as Dictionary).get("crown", {})
	if OS.get_cmdline_user_args().has("--crowd=off") or not bool(preload("res://scripts/data.gd").value("crowd", "on", true)):
		m = m.duplicate()
		m.merge(preload("res://scripts/data.gd").value("crowd", "off", {}), true)
	return m


## The town's life is street-level detail: drawn only within a short walk of the camera.
static func _near_only(life: Node) -> void:
	for g in life.find_children("*", "GeometryInstance3D", true, false):
		_near_only_one(g as GeometryInstance3D)


static func _near_only_one(g: GeometryInstance3D) -> void:
	if g.visibility_range_end == 0.0:
		g.visibility_range_end = 30.0
		g.visibility_range_end_margin = 4.0
		g.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED


## _near_only over a Life a child at a time on the frame's pot: walked whole, a big town's every mesh was set in one
## step (2026-12-04 new chronicle: life.pin 2.76 s in one frame, with the restaging's frames counted into it).
func _near_paced(root: Node3D, life: Node3D) -> void:
	for n in life.get_children():
		await _pace("near")
		if life_gone(root, life):
			return
		if is_instance_valid(n):
			_near_one(n)


## _near_only for one of a Life's children: it (when drawn itself) and everything under it.
static func _near_one(n: Node) -> void:
	if n is GeometryInstance3D:
		_near_only_one(n as GeometryInstance3D)
	_near_only(n)


## What a town is busy with, as its people would say it: "Raising settlers for
## a new town", "Building a granary", not the engine's "Training Settlers".
static func doing_line(kind: String, name: String, progress: float) -> String:
	const UNITS := {"Settlers": "Raising settlers for a new town", "Migrants": "Gathering families to move", "Workers": "Training labourers", "Engineers": "Training engineers", "Explorer": "Sending out scouts", "Caravan": "Fitting out a caravan", "Diplomat": "Choosing envoys"}
	const BUILDINGS := {"City Walls": "Raising the walls", "Coinage": "Filling the coffers", "Palace": "Building a palace", "Colosseum": "Building a tiltyard", "Marketplace": "Building a market", "Bank": "Building a counting house"}
	var what: String
	if kind == "UnitType":
		what = String(UNITS.get(name, "Raising %s" % name.to_lower()))
	else:
		var low := name.to_lower()
		what = String(BUILDINGS.get(name, "Building %s %s" % ["an" if "aeiou".contains(low.left(1)) else "a", low]))
	return "%s · %d%%" % [what, int(progress * 100)]


## What rises for a building: the kit's own building for it.
static func site_kit(building: String) -> String:
	match building:
		"Temple", "Cathedral", "Amphitheater", "Colosseum", "Courthouse", "Library", "University":
			return Real.one("church")
		"Barracks", "Barracks II", "Palace":
			return Real.one("hall")
		"Granary", "Marketplace", "Harbor":
			return Real.one("barn")
		"City Walls", "Great Wall":
			return Real.one("fence")
	return Real.one("house_poor")


## Which way out from the square the town view looks across (camera_rig.town_view: the lens on the near side, so the
## far side is what it sees), turned `turn` radians toward the frame's right (negative: its left). ZERO without a rig.
func _seen_dir(root: Node3D, turn: float) -> Vector2:
	var rig: Node = towns_node.get_parent().get("rig") if towns_node and towns_node.get_parent() else null
	if rig == null or not rig.has_method("town_view"):
		return Vector2.ZERO
	var yaw: float = float(rig.town_view(root)[1])
	var away := -Vector2(sin(yaw), cos(yaw))  # from the square away from the camera
	var right := Vector2(-away.y, away.x)
	return away * cos(turn) + right * sin(turn)


## A building site (the royal works and any new building use the same): the
## building rising to `grow` of its height, scaffold poles, timber, a cart, a
## ladder, and three builders at work with minds. Returns the rising building.
func _site(root: Node3D, life: Node3D, center: Vector3, base: Vector3, ang: float, kit: String, f: Vector2, plot: PackedVector2Array, grow: float, rng: RandomNumberGenerator) -> Node3D:
	var site: Node3D = Real.make(kit)
	if site == null:
		return null
	_grow(site, grow)
	site.name = "Site"
	site.position = base
	site.rotation.y = ang + PI
	life.add_child(site)
	var hx := f.x * 0.55
	var hz := f.y * 0.55
	var full := maxf(f.x, f.y) * 0.6
	_pole.height = full * 1.05
	for p in [Vector3(hx, 0, hz), Vector3(-hx, 0, hz), Vector3(hx, 0, -hz), Vector3(-hx, 0, -hz), Vector3(0, 0, hz), Vector3(0, 0, -hz)]:
		var pole := MeshInstance3D.new()
		pole.mesh = _pole
		pole.material_override = _wood
		pole.position = base + p.rotated(Vector3.UP, ang) + Vector3(0, full * 0.52, 0)
		life.add_child(pole)
	# Timber stacked beside it, a cart that brought it, a ladder up the side.
	var props := [[Real.one("woodpile"), Vector3(hx + 0.2, 0, 0), ang], [Real.one("cart"), Vector3(hx + 0.25, 0, hz + 0.35), ang + 0.4],
		[Real.one("ladder"), Vector3(-hx - 0.04, 0, 0), ang + PI / 2]]  # by component (realm/data/assets.json)
	for pr in props:
		var prop: Node3D = Real.make(pr[0])
		if prop == null:
			continue
		var at: Vector3 = base + Vector3(pr[1]).rotated(Vector3.UP, ang)
		if not Ground.is_clear(center + at):  # on land, in no building (ground.gd)
			prop.free()
			continue
		prop.position = Vector3(at.x, _y(center, at), at.z)
		prop.rotation.y = pr[2]
		life.add_child(prop)
	# Builders at work along its front, each at a task done standing or
	# kneeling where they are (carrying and barrowing are walks: not on the spot).
	for i in 3:
		var bp := base + Vector3(rng.randf_range(-hx, hx), 0, hz + 0.16).rotated(Vector3.UP, ang)
		var b := _stand(root, life, center, bp, "peasant", ["Fixing_Kneeling", "PickUp_Table", "Interact"][i], rng.randi())
		if b:
			b.rotation.y = atan2(base.x - b.position.x, base.z - b.position.z)  # facing the work
			_mind(b, "build", center)
	return site


## How far a site's building has risen (0..1, its height). Below SITE_SHOWS it is not shown at
## all: the plot, its scaffold poles, the timber and the builders are the site. A model squashed to
## a sliver read as grey slabs on the grass (Kingsmere's tiltyard at 0%, km-cap).
static var SITE_SHOWS: float = preload("res://scripts/data.gd").num("town_scenes", "life.site_shows", 0.35)
static func _grow(site: Node3D, g: float) -> void:
	site.scale.y = g
	site.visible = g >= SITE_SHOWS


## A new building rising in a town, for towns.gd (builder 2): the same site as
## the royal works, at `plot` (town-local), one step higher each season of the
## realm (awareness.gd's season_turned, so it waits while the realm waits), and
## gone when done, `on_done` called so the finished building can stand. `kit_of`: the model that rises (a growing
## town's new house as itself, towns.gd _grow), else site_kit's for `building`.
func raise_site(town_node: Node3D, plot: Transform3D, building: String, seasons: int, on_done := Callable(), kit_of := "") -> Node3D:
	var life: Node3D = town_node.get_node_or_null("Life")
	if life == null:
		life = Node3D.new()
		life.name = "Life"
		life.set_meta("standing", PackedVector2Array())
		town_node.add_child(life)
	var kit := kit_of if kit_of != "" and Real.footprint(kit_of) != Vector2.ZERO else site_kit(building)  # a house rising as itself
	var f: Vector2 = Real.footprint(kit)
	var ang := plot.basis.get_euler().y - PI
	var base := plot.origin
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(building) + int(base.x * 100.0)
	var holder := Node3D.new()  # the whole site, freed at once when it's done
	holder.name = "Raising"
	holder.set_meta("raising", true)  # kept when the town's life is staged anew or freed (_bare_life)
	holder.set_meta("standing", (life.get_meta("standing", PackedVector2Array()) as PackedVector2Array).duplicate())  # its builders stand clear of whoever stands in the town (_stand)
	life.add_child(holder)
	# Its builders' files are held by the sites' ticket while it stands (want_site_assets, which its caller waited on).
	var holder_id := holder.get_instance_id()
	_sites[holder_id] = true
	holder.tree_exiting.connect(func():
		if holder.is_queued_for_deletion():
			_sites.erase(holder_id)
		_prune_sites.call_deferred())
	# Its builders keep their set moves: _mind would join them to whichever town was dressed last.
	var was_on := _town_on
	_town_on = false
	var site := _site(town_node, holder, town_node.position, base, ang, kit, f, _rect(base, f * 1.1, ang + PI), 0.08, rng)
	_town_on = was_on
	if site == null:
		holder.free()
		return null
	var left := [maxi(1, seasons)]
	var step := 0.92 / float(left[0])
	var aw = Engine.get_meta("awareness") if Engine.has_meta("awareness") else null
	if aw == null:
		return site
	# Held weakly: a site raised on a town not yet in the tree never leaves it, so its handler outlived the nodes it
	# held (g36: "Lambda capture at index 0/3 was freed"); it lets go of the season once they're gone.
	var site_ref: WeakRef = weakref(site)
	var holder_ref: WeakRef = weakref(holder)
	var me := [Callable()]
	var grow_on := func(_turn: int) -> void:
		var s: Node3D = site_ref.get_ref()
		var h: Node = holder_ref.get_ref()
		if s == null or h == null or s.is_queued_for_deletion():
			if aw.season_turned.is_connected(me[0]):
				aw.season_turned.disconnect(me[0])
			return
		left[0] -= 1
		s.create_tween().tween_method(func(g: float): _grow(s, g), s.scale.y, minf(1.0, s.scale.y + step), 1.5)
		if left[0] <= 0:
			h.queue_free()
			if on_done.is_valid():
				on_done.call()
	me[0] = grow_on
	aw.season_turned.connect(grow_on)
	holder.tree_exiting.connect(func():
		if aw.season_turned.is_connected(grow_on):
			aw.season_turned.disconnect(grow_on))
	return site


## The town's state, read from the place even if nobody moved (the judge, from
## Frostpunk and Banished): what stands in the square, from the props the kits
## already hold. The state comes from the bridge (townStates); the people's
## behaviour is their minds' (npc_mind.gd); this is only what's set out.
const PROPS := "res://assets/props/%s.gltf"
const PROP_SCALE := Units.M  # the props kit is in metres; a person here stands about 0.2


## What people sit on, eat at and work at (people.json furniture: benches, tables and what's on them, the
## anvil) is drawn at the people's own size (readable), so a drinker sits on the bench and not proud of it.
## --furniture=off draws it life size, as before.
static var FURN: float = _furn_scale()
static var FURN_NAMES: Array = preload("res://scripts/data.gd").value("people", "furniture.props", []) if FURN != 1.0 else []


static func _furn_scale() -> float:
	var D := preload("res://scripts/data.gd")
	if OS.get_cmdline_user_args().has("--furniture=off") or not bool(D.value("people", "furniture.on", true)):
		return 1.0
	return float(D.num("people", "readable", 1.0))


func _prop(life: Node3D, center: Vector3, name: String, at: Vector3, yaw := 0.0, scale := 1.0, lift := 0.0) -> Node3D:
	var scene := SceneCache.of(PROPS % name) as PackedScene  # read ahead and held (scene_cache.gd: assets/props)
	if scene == null:
		return null
	var n: Node3D = scene.instantiate()
	if name in FURN_NAMES:
		scale *= FURN
	n.scale = Vector3.ONE * PROP_SCALE * scale
	n.position = Vector3(at.x, _y(center, at) + lift, at.z)
	n.rotation.y = yaw
	life.add_child(n)
	return n


func _dress(root: Node3D, life: Node3D, center: Vector3, c: Dictionary, rng: RandomNumberGenerator, house := {}) -> void:
	var stalls: Array = root.get_meta("stalls", [])
	var places: Dictionary = root.get_meta("places", {})
	var well: Vector3 = places.get("well", Vector3(0.4, 0, 0.4))
	# At every stall's front: what it has to sell, or that it has nothing.
	var goods: Array = []
	# The stall goods ladder off the bridge's one decision (view.js townStates; Awareness.city_in): plenty in good times
	# (or the King's relief), shut or sold out in hunger, war or mourning.
	if Awareness.city_in(c, "prosperous") or ("relief" in Works.states(c, _town_id) and bool(Data.value("moods", "relief.goods", false))):
		goods = ["FarmCrate_Apple", "FarmCrate_Carrot", "Barrel_Apples", "Coin_Pile"]
	elif Awareness.city_in(c, "hunger") or Awareness.city_in(c, "war") or Awareness.city_in(c, "mourning"):
		goods = ["FarmCrate_Empty", "Crate_Wooden"]  # shut or sold out
	for st in stalls:
		await _pace("dress")  # each stall's goods their own step
		if life_gone(root, life):
			return
		var m: Vector3 = st[0]
		var out := preload("res://scripts/town_plots.gd").stall_out(st)
		var along := Vector3(-out.z, 0, out.x)
		for i in goods.size():
			_prop(life, center, goods[i], m - out * (float(st[1]) * 0.5 + 0.06) + along * ((i - (goods.size() - 1) * 0.5) * 0.07), atan2(out.x, out.z), 1.0, 0.0)
	# Where the eye lands: inside the square, between its heart and the far side
	# from the well (the judge: dressing at the edge is dressing nobody sees),
	# on the half of the square a camera coming down into the town looks across.
	var edge := Vector3(-well.z, 0, well.x).normalized() * 0.55  # across the square from the well-to-market line, clear of the stalls
	if edge.dot(SEEN) < 0.0:
		edge = -edge
	var side := Vector3(-edge.z, 0, edge.x).normalized()
	life.set_meta("anchors", {"barricade": {"at": edge * 0.95, "dir": edge}, "lute": {"at": well + side * 0.18, "dir": SEEN},
		"tax": {"at": edge * 0.6, "dir": edge, "side": side}, "tax_queue": {"at": edge * 0.6, "dir": -edge.normalized()}})
	await _pace("dress")
	if life_gone(root, life):
		return
	if Awareness.city_in(c, "war"):
		# A barricade cart across the road in, weapons stacked, and more of the watch.
		var cart: Node3D = Real.make(Real.one("cart"))
		var cart_at := _spot(center, edge * 1.2, _fires(life), life.get_meta("standing"), 0.3)  # the nearest open ground to the way in
		if cart and not is_nan(cart_at.x):
			cart.position = Vector3(cart_at.x, _y(center, cart_at), cart_at.z)
			cart.rotation.y = atan2(side.x, side.z) + 0.35  # slewed across the way, not parked
			cart.set_meta("dress", "barricade")
			life.add_child(cart)
		elif cart:
			cart.free()  # no room on that road: no cart across it
		# Crates and casks heaped against it: a barricade, not a cart parked.
		for k in 4:
			var heap := edge * (1.2 + (0.06 if k % 2 else -0.06)) + side * (0.24 + k * 0.07) * (1.0 if k < 2 else -1.0)
			_prop(life, center, ["Crate_Wooden", "Barrel", "FarmCrate_Empty", "Crate_Wooden"][k], heap, rng.randf() * TAU, 1.0, 0.0)
		# The lord's standard planted either side of the way, high over the heads: seen from any street.
		var col := Color.from_string(String(house.get("color", "#8a2a1e")), Color(0.55, 0.16, 0.12))
		for k in [-1.0, 1.0]:
			var at: Vector3 = edge * 1.1 + side * 0.28 * k  # close enough together that a street camera has both
			var flag := Heraldry.standard(house, col, STANDARD_TALL)
			flag.position = Vector3(at.x, _y(center, at), at.z)
			flag.rotation.y = atan2(-edge.x, -edge.z)
			flag.set_meta("dress", "standard")
			life.add_child(flag)
		_prop(life, center, "WeaponStand", edge * 1.05 + side * 0.2, atan2(-edge.x, -edge.z), 1.0, 0.0)
		_prop(life, center, "Shield_Wooden", edge * 1.05 - side * 0.2, atan2(-edge.x, -edge.z))
	await _pace("dress")
	if life_gone(root, life):
		return
	if Awareness.city_in(c, "mourning"):
		# Mourners gathered at the well, candles set down; at a fountain, round its rim, outside the basin
		# (moods.json centre.mourners, centre.candles: past its real radius).
		var basin := centre_reach(root)
		var set_down := basin + float(Data.num("moods", "centre.candles", 0.04)) if basin > 0.0 else 0.19
		for i in 3:
			_prop(life, center, "Candle_1", well + Vector3(cos(i * 2.1), 0, sin(i * 2.1)) * set_down)  # round the well's curb (its winch reaches 0.16 out) or the basin's rim, not in it
	await _pace("dress")
	if life_gone(root, life):
		return
	if Awareness.city_in(c, "prosperous"):
		# One more stall in good times, by the well, heaped with produce.
		var extra := _off_centre(root, well + side * 0.38, float(Data.num("moods", "centre.stall", 0.2)))  # the canopy clear of a fountain's rim
		var stall: Node3D = Real.make(Real.one("market_stall"))  # the market's own stall (assets.json market_stall), as towns.gd's
		if stall:
			stall.position = Vector3(extra.x, _y(center, extra), extra.z)
			stall.rotation.y = atan2(-extra.x, -extra.z)
			life.add_child(stall)
			for i in 3:
				_prop(life, center, ["FarmCrate_Apple", "FarmCrate_Carrot", "Barrel_Apples"][i], extra + Vector3(-extra.z, 0, extra.x).normalized() * (i - 1) * 0.06 - extra.normalized() * 0.08, atan2(-extra.x, -extra.z))
	await _pace("dress")
	if life_gone(root, life):
		return
	if c.get("grasping", false):
		# The tax collector's table in the square, coin and ledger on it, a guard by him, a queue muttering.
		var at := edge * 0.6
		_prop(life, center, "Table_Large", at, atan2(side.x, side.z), 1.0, 0.0)
		var TABLE_TOP := 0.098 * FURN  # the table's height (0.815 m at PROP_SCALE, drawn at the people's size): coin and ledger lie on it
		_prop(life, center, "Coin_Pile", at + side * 0.04, 0.0, 1.0, TABLE_TOP)
		_prop(life, center, "Scroll_1", at - side * 0.04, 0.0, 1.0, TABLE_TOP)
		_prop(life, center, "Chest_Wood", at + edge.normalized() * 0.2, atan2(side.x, side.z), 1.0, 0.0)


# --- the working buildings (works.gd, realm/data/works.json) --------------------

const Works := preload("res://scripts/works.gd")
const Dressing := preload("res://scripts/dressing.gd")
const TownStore := preload("res://scripts/town_store.gd")  # a kept town's file: what is made once for it is kept by it
const PeopleStore := preload("res://scripts/people_store.gd")  # a town's Life kept in the realm's snapshot
const Kept := preload("res://scripts/kept.gd")
const Horse := preload("res://scripts/horse.gd")
const Data := preload("res://scripts/data.gd")
const Ground := preload("res://scripts/ground.gd")  # the one answer to where a body may stand


## The life at the town's working buildings, from the town agent's list of
## them (works.gd): the smith at the anvil with the forge's glow and sparks,
## arms stacking on the armoury's rack and the levy lining up for them, horses
## in the paddock, the miller at the turning mill, the granary's sacks as full
## as Freeciv says and a queue at its door when it runs low, the tanner at his
## vats, the inn's benches by day and lit windows by night, a crier in the
## square when there's news. Who works and how many follow the town's state
## (works.json counts); the people's choices are their minds' (npc_mind.gd).
func _works(root: Node3D, life: Node3D, center: Vector3, c: Dictionary, rng: RandomNumberGenerator) -> void:
	if not Works.on():
		return
	var all := Works.anchors(root)
	if all.is_empty():
		return
	var active := Works.states(c, _town_id)
	var size := int(c.get("size", 1))
	var tick := Works.Tick.new()
	tick.name = "Works"
	tick.root = root
	tick.life = life
	tick.ground = func(q: Vector3) -> float: return _y(center, q)
	tick.hot = "war" in active or "levy" in active
	tick.make_prop = func(name: String, at: Vector3, yaw: float, lift: float) -> Node3D: return _work_prop(life, center, name, at, yaw, lift)
	life.add_child(tick)
	var n := func(what: String) -> int: return Works.count(what, active, size)
	if not People.measured():  # its bodies' measures still on Jobs (people.gd warm_measures): wait, never measure here (its files are on the ticket, _stage_town)
		await People.measures_settled()
	await _pace("works")
	if life_gone(root, life):
		return
	if all.has("forge"):
		await _forge(root, life, center, all["forge"], tick, n.call("smiths"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	if all.has("armoury"):
		_armoury(root, life, center, all["armoury"], tick, n.call("levy_queue"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	var pad := Works.find(root, "paddock")
	if not pad.is_empty():
		_paddock(root, life, center, pad, tick, n.call("horses"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	if all.has("barn"):
		_yard(root, life, center, all["barn"], n.call("beasts"), n.call("yardhands"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	for kind in ["windmill", "watermill"]:
		if all.has(kind):
			await _pace("works")
			if life_gone(root, life):
				return
			_mill(root, life, center, all[kind], kind, tick, n.call("millers"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	if all.has("granary"):
		_granary(root, life, center, all["granary"], c, tick, n.call("granary_queue"), rng)
	await _pace("works")
	if life_gone(root, life):
		return
	_crews(root, life, center, all, n, rng)
	await _pace("works")
	if life_gone(root, life):
		return
	if all.has("inn"):
		_inn(root, life, center, all["inn"], tick, n, rng)
	await _pace("works")
	if life_gone(root, life):
		return
	_door_lamps(root, life, center, tick, rng)


## Lanterns by the doors of the houses round the square, lit at night (works.json night.lamps: the most, the share of
## the nearest homes, within this many square radii; the light's colour, energy and range): Foundation's and Manor
## Lords' towns by night, the square ringed with warm doors while the folk are indoors (villagers.gd). Each a wall
## lantern (props Lantern_Wall) beside the door and a small warm light the works tick shows in the lit hours (Works
## lit, dark), as the inn's windows.
## The works' tick as its lists (a kept Life keeps it so, people_store.gd: the tick is a class inside works.gd, which a
## packed scene can't hold): every list and switch it keeps, not its town, its callables or its own dice.
func tick_of(tick: Node) -> Dictionary:
	var out := {}
	for p in tick.get_property_list():
		var n := String(p["name"])
		if int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE and not n.begins_with("_") and not n in ["root", "life", "ground", "make_prop"]:
			out[n] = tick.get(n)
	return out


## The works' tick made again on a kept Life's load from its lists (tick_of), as _works makes it.
func retick(root: Node3D, life: Node3D, lists: Dictionary) -> void:
	var center := root.position
	var tick := Works.Tick.new()
	tick.name = "Works"
	tick.root = root
	tick.life = life
	tick.ground = func(q: Vector3) -> float: return _y(center, q)
	tick.make_prop = func(name: String, at: Vector3, yaw: float, lift: float) -> Node3D: return _work_prop(life, center, name, at, yaw, lift)
	for k in lists:
		tick.set(k, lists[k])
	life.add_child(tick)


func _door_lamps(root: Node3D, life: Node3D, center: Vector3, tick: Works.Tick, rng: RandomNumberGenerator) -> void:
	var L: Dictionary = Data.value("works", "night.lamps", {})
	var most := int(L.get("most", 0))
	if most <= 0:
		return
	var within := float(root.get_meta("square_r", 1.0)) * float(L.get("within", 2.5))
	var homes: Array = (root.get_meta("homes", []) as Array).filter(func(h): return Vector2(h[0].x, h[0].z).length() < within)
	homes.sort_custom(func(a, b): return Vector2(a[0].x, a[0].z).length() < Vector2(b[0].x, b[0].z).length())
	var lit := 0
	for h in homes:
		if lit >= most:
			break
		if rng.randf() > float(L.get("share", 0.6)):
			continue
		var step: Vector3 = h[0]
		var face: Vector3 = h[1]
		var side := Vector3(-face.z, 0, face.x) * float(L.get("side", 0.07))
		var at := step - face * float(L.get("in", 0.1)) + side
		var lamp := _prop(life, center, "Lantern_Wall", at, atan2(face.x, face.z), float(L.get("scale", 1.0)), float(L.get("lift", 0.2)))
		if lamp == null:
			continue
		var light := OmniLight3D.new()
		light.light_color = Data.colour(L.get("color"), Color(1.0, 0.7, 0.38))
		light.light_energy = float(L.get("energy", 0.6))
		light.omni_range = float(L.get("range", 0.5))
		light.position = Vector3(at.x, _y(center, at) + float(L.get("lift", 0.2)), at.z) + face * 0.04
		light.visible = false
		life.add_child(light)
		preload("res://scripts/fade.gd").light(light)  # dims out past fade.light_from, then culled (fade.gd)
		tick.lights.append(light)
		lit += 1


## Each trade's crew at its work front, as works.json crews lists them (the tanner and the dyer at the vats, the
## brewer at the alehouse's barrels, the stable hand at the heap; casebook, Living towns: "A world with its own
## clock"): set down at the building's spot facing it, each with their post's day (npc_mind post_activities).
func _crews(root: Node3D, life: Node3D, center: Vector3, all: Dictionary, n: Callable, rng: RandomNumberGenerator) -> void:
	var crews: Dictionary = Data.value("works", "crews", {})
	for trade in crews:
		if not all.has(trade):
			continue
		var b: Dictionary = all[trade]
		var sp: Dictionary = b["spots"]
		for row: Dictionary in crews[trade]:
			var spot: Variant = null
			for k in row["spot"]:
				if sp.has(String(k)):
					spot = sp[String(k)]
					break
			if spot == null:
				continue  # none of its spots: nowhere to work at this building
			for i in int(n.call(String(row["n"]))):
				var t := _stand(root, life, center, spot, String(row["who"]), String(row["clip"]), rng.randi(), Color.WHITE, 0.2)
				if t:
					t.set_meta("crew", trade)
					_face(t, b["at"])
					_mind(t, String(row["post"]), center)


func _face(p: Node3D, at: Vector3) -> void:
	var flat := Vector2(at.x - p.position.x, at.z - p.position.z)
	if flat.length() > 0.001:
		p.rotation.y = atan2(flat.x, flat.y)


## A thing set out on a stack while the town is lived in (works.Tick): seen near only.
func _work_prop(life: Node3D, center: Vector3, name: String, at: Vector3, yaw: float, lift: float) -> Node3D:
	if not is_instance_valid(life):
		return null
	var p := _prop(life, center, name, at, yaw, 1.0, lift)
	if p:
		_near_only(p)
	return p


## A line of people from `start` out along `out` (town-local), facing back up it.
func _line(root: Node3D, life: Node3D, center: Vector3, start: Vector3, out: Vector3, count: int, station: String, anim: String, post: String, rng: RandomNumberGenerator) -> void:
	for i in count:
		var p := _stand(root, life, center, start + out * (ROOM * 1.15 * i), station, anim, rng.randi(), Color.WHITE, 0.12)
		if p:
			_face(p, p.position - out)
			_mind(p, post, center)


func _front(b: Dictionary) -> Vector3:
	return Basis(Vector3.UP, float(b["yaw"])) * Vector3(0, 0, 1)


func _forge(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, tick: Works.Tick, smiths: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var anvil: Vector3 = sp.get("anvil", b["at"] + _front(b) * 0.25)
	var hearth: Vector3 = sp.get("hearth", b["at"])
	if b["dress"]:
		_prop(life, center, "Anvil", anvil, float(b["yaw"]), 1.0, 0.0)
		if sp.has("trough"):
			_prop(life, center, "Bucket_Metal", sp["trough"], 0.0, 1.0, 0.0)
	# The smith at the anvil, the second at the bellows by the hearth (batch 9: both stood out by the door, the
	# building's own footprint keeping them off its yard): they work inside it, on its working floor, which the forge
	# says is open floor (ground.gd open_floor), so the ground's one answer lets them stand there.
	var bellows: Vector3 = sp.get("bellows", sp.get("second", hearth + _front(b) * 0.1))
	var posts: Array = [sp.get("smith", anvil + _front(b) * 0.08), bellows]
	var floor_half := float(Data.num("towns", "forge.floor_half", 0.09))
	for i in mini(smiths, posts.size()):
		await _pace("works")  # a body per look at the pot
		if life_gone(root, life):
			return
		var at: Vector3 = posts[i]
		Ground.open_floor(root, _rect(at, Vector2(floor_half, floor_half) * 2.0, 0.0))
		var s := _stand(root, life, center, posts[i], "townsfolk", "Hammer_Swing" if i == 0 else "Pushing", rng.randi(), Color.WHITE, 0.12, "smith" if i == 0 else "")
		if s:
			_face(s, anvil if i == 0 else hearth)
			if i == 0 and sp.has("trough"):
				s.set_meta("spot_quench", sp["trough"])  # the quench: to the trough and back (npc_mind spot_step)
			if i == 1:
				s.set_meta("spot_coal", sp.get("store", hearth))  # the bellows boy fetches coal from the store
			_mind(s, "smith" if i == 0 else "bellows", center)
			tick.smiths.append(s)
	# The forge's glow, brighter in war, banked at night (works.Tick sets it each second).
	var g: Dictionary = Data.value("works", "forge.glow", {})
	var glow := OmniLight3D.new()
	glow.light_color = Data.colour(g.get("color"), Color(1.0, 0.52, 0.22))
	glow.light_energy = float(g.get("day", 1.1))
	glow.omni_range = float(g.get("range", 0.9))
	# Inside the hearth, not out at its mouth: set back toward the building's middle (forge.glow.inset), so it
	# lights the doorway warmly from within and never stands as a bright ball on the ground.
	var inward: Vector3 = b["at"] - hearth
	inward.y = 0.0
	var inside: Vector3 = hearth + (inward.normalized() * float(g.get("inset", 0.12)) if inward.length() > 0.001 else Vector3.ZERO)
	glow.position = Vector3(inside.x, _y(center, hearth) + float(g.get("height", 0.12)), inside.z)
	glow.shadow_enabled = false
	life.add_child(glow)
	preload("res://scripts/fade.gd").light(glow)  # dims out past fade.light_from, then culled (fade.gd)
	tick.glow = glow
	# The hearth's fire, seen through the open front (01-town: a bright orange forge): the game's own flames (fire.gd,
	# as a house burns and the feast's bonfire), small, in the hearth (works.json forge.fire).
	var fk: Dictionary = Data.value("works", "forge.fire", {})
	if int(fk.get("amount", 0)) > 0:
		const Fire := preload("res://scripts/fire.gd")
		var fr: Array = fk.get("rise", [0.06, 0.12])
		var reach := float(fk.get("reach", 0.05))
		var flames := Fire._flames(int(fk["amount"]), 0.8, fk.get("size", [0.04, 0.08]), Vector2(float(fr[0]), float(fr[1])), Vector3(reach, 0.01, reach), Fire._flame_material(true))
		flames.position = Vector3(inside.x, _y(center, hearth) + float(fk.get("height", 0.04)), inside.z)
		life.add_child(flames)
	# Sparks off the anvil's face as the hammer strikes: a burst each stroke (works.Tick restarts it), never a
	# steady stream. Drawn at their real size in the quad itself: the GPU copy (Particles.to_gpu) loses a CPU
	# effect's scale, so 0.25-wide additive quads stacked into a white ball at the smith's feet (batch 7).
	# Made straight on the GPU (2026-12-03: it was a CPU effect, converted).
	var k: Dictionary = Data.value("works", "forge.sparks", {})
	var size: Array = k.get("size", [0.008, 0.016])
	var q := QuadMesh.new()
	q.size = Vector2.ONE * (float(size[0]) + float(size[1])) * 0.5
	var m := StandardMaterial3D.new()
	m.albedo_texture = preload("res://scripts/towns.gd").soft_dot()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	q.material = m
	var gpu := Particles.make(int(float(k.get("amount", 14)) * (float(k.get("war", 2.0)) if tick.hot else 1.0)), float(k.get("life", 0.45)), q, 25.0)
	gpu.one_shot = true
	gpu.explosiveness = 0.85
	var pm := Particles.pm(gpu)
	pm.direction = Vector3.UP
	pm.spread = 70
	pm.gravity = Vector3(0, -0.9, 0)
	var speed: Array = k.get("speed", [0.25, 0.6])
	pm.initial_velocity_min = float(speed[0])
	pm.initial_velocity_max = float(speed[1])
	pm.color_ramp = Particles.fade(Color(1.0, 0.68, 0.28, float(k.get("bright", 0.8))), Color(0.9, 0.25, 0.05, 0.0))  # orange, never white: added, it blooms
	Particles.fit(gpu)
	gpu.emitting = false
	gpu.position = Vector3(anvil.x, _y(center, anvil) + float(k.get("height", 0.1)), anvil.z)
	life.add_child(gpu)
	tick.sparks = gpu


func _armoury(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, tick: Works.Tick, levy: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var rack: Vector3 = sp.get("rack", b["at"] + _front(b) * 0.25)
	if b["dress"]:
		_prop(life, center, "WeaponStand", rack, float(b["yaw"]), 1.0, 0.0)
	# The arms on the rack: the apprentice's deliveries, the levy's takings (works.gd stock).
	tick.stacks.append({"what": "rack", "at": rack + _front(b) * 0.06, "yaw": float(b["yaw"]), "prop": "Sword_Bronze", "nodes": [], "gap": 0.05, "lift": 0.0})
	_line(root, life, center, sp.get("queue", rack + _front(b) * 0.2), _front(b), levy, "peasant", "Weight_Shift", "levy", rng)


func _paddock(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, tick: Works.Tick, count: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var middle: Vector3 = sp.get("middle", b["at"])
	var roam: float = float(b["radius"]) if float(b["radius"]) > 0.0 else Data.num("works", "paddock.roam", 3.5) * Works.S
	var list: Array = []
	var gap := Data.num("works", "paddock.gap", 0.45)
	for i in count:
		var h: Node3D = Horse.new(rng.randi() % Horse.COATS.size())
		var at := middle
		for t in 10:  # each its own patch of grass, a horse's length and more from the rest (round 5: they stood in each other)
			var a := rng.randf() * TAU
			var r := sqrt(rng.randf()) * roam * 0.8
			at = middle + Vector3(cos(a) * r, 0, sin(a) * r)
			if list.all(func(o: Node3D) -> bool: return Vector2(o.position.x - at.x, o.position.z - at.z).length() >= gap):
				break
		h.position = Vector3(at.x, _y(center, at), at.z)
		h.rotation.y = rng.randf() * TAU
		h.set_meta("rest", rng.randf_range(0.0, 8.0))
		life.add_child(h)
		h.live_idle(rng)  # grazing between strolls (animals.gd)
		list.append(h)
	root.set_meta("horses", list)
	tick.paddock = middle
	tick.roam = roam


## The barn's yard: the town's beasts in a loose pen before it (works.json yard:
## which kinds and how many, by the town's state), each living its own idle life
## (animals.gd: a cow grazes, a pig roots), and a hand at them: milking, feeding,
## filling the trough, mucking out (npc_mind post yardhand).
func _yard(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, beasts: int, hands: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var pen: Vector3 = sp.get("yard", b["at"] + _front(b) * 0.4)
	var roam := Data.num("works", "yard.roam", 2.2) * Works.S
	# Never on the square (g28 street: Lionreach's barn stood by its square and the cows grazed among the tavern's
	# drinkers): the beasts keep works.json yard.off_square past its edge; a pen that falls on it goes behind the barn,
	# and if that's on it too, straight out past the edge, toward the fields.
	var keep := float(root.get_meta("square_r", 0.0)) + Data.num("works", "yard.off_square", 0.4)
	if Vector2(pen.x, pen.z).length() < keep + roam:
		pen = b["at"] - _front(b) * 0.4
	if Vector2(pen.x, pen.z).length() < keep + roam:
		var out := Vector2(pen.x, pen.z).normalized() if Vector2(pen.x, pen.z).length() > 0.01 else Vector2(1, 0)
		pen = Vector3(out.x * (keep + roam), pen.y, out.y * (keep + roam))
	var kinds: Array = Data.value("works", "yard.kinds", [["cow", 3], ["sheep", 4], ["pig", 2]])
	var taken: PackedVector2Array = life.get_meta("standing")
	var placed := 0
	var tries := 0
	var first_cow: Node3D = null
	var gap := maxf(Data.num("works", "yard.gap", 1.3) * Works.S, ROOM)
	while placed < beasts and tries < beasts * 12:
		tries += 1
		var kind := _weighed(kinds, rng)
		var a := rng.randf() * TAU
		var at := pen + Vector3(cos(a), 0, sin(a)) * sqrt(rng.randf()) * roam
		if Vector2(at.x, at.z).length() < keep:
			continue
		if Array(taken).any(func(q: Vector2) -> bool: return q.distance_to(Vector2(at.x, at.z)) < gap):
			continue
		var beast := _beast(kind, rng)
		if beast == null:
			continue
		beast.position = Vector3(at.x, _y(center, at), at.z)
		beast.rotation.y = rng.randf() * TAU
		life.add_child(beast)
		taken.append(Vector2(at.x, at.z))
		placed += 1
		if kind == "cow" and first_cow == null:
			first_cow = beast
	life.set_meta("standing", taken)
	for i in hands:
		var near: Vector3 = first_cow.position + Basis(Vector3.UP, first_cow.rotation.y) * Vector3(0.09, 0, 0) if first_cow and i == 0 else sp.get("trough", pen)
		var h := _stand(root, life, center, near, "peasant", "Milking" if first_cow and i == 0 else "PickUp_Table", rng.randi(), Color.WHITE, 0.15)
		if h:
			_face(h, first_cow.position if first_cow and i == 0 else pen)
			_mind(h, "yardhand", center)


## A name from [[name, weight], ...], picked by weight.
static func _weighed(rows: Array, rng: RandomNumberGenerator) -> String:
	var total := 0.0
	for r in rows:
		total += float(r[1])
	var roll := rng.randf() * total
	for r in rows:
		roll -= float(r[1])
		if roll <= 0.0:
			return String(r[0])
	return String(rows[-1][0]) if not rows.is_empty() else ""


## A farm beast living its idle life (animals.gd make, the one place a beast is made).
func _beast(kind: String, rng: RandomNumberGenerator) -> Node3D:
	return preload("res://scripts/animals.gd").make(kind, rng)


func _mill(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, kind: String, tick: Works.Tick, millers: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var door: Vector3 = sp.get("door", b["at"] + _front(b) * 0.25)
	for i in millers:
		var m := _stand(root, life, center, door, "peasant", "PickUp_Table", rng.randi(), Color.WHITE, 0.2, "miller" if i == 0 else "")
		if m:
			_face(m, b["at"])
			_mind(m, "miller", center)
	tick.stacks.append({"what": "mill", "at": sp.get("sacks", door), "yaw": float(b["yaw"]), "prop": "Bag", "nodes": [], "gap": 0.07, "lift": 0.04})
	var turner := _spinner(root, b, kind)
	if turner:
		_dress_rotor(root, b, turner, kind)
		var ax: Vector3 = Works.v3(Data.value("works", "mill.axis." + kind, [0, 0, 1]))
		tick.mills.append({"node": turner, "axis": ax.normalized(), "rpm": Data.num("works", "mill.rpm." + kind, 7.0), "speed": 0.0, "needs_grain": true})


## A mill's turning part made to read and to fit (batch7-review #6, #12): repainted in our own kit's
## textures (the Kenney rotor is one palette surface, flat salmon at town scale: canvas for sails,
## timber for a wheel; works.json mill.paint) and, where its sweep would cut a neighbour's roof, made
## smaller until it clears every other building's footprint (works.json mill.clear: how near, the
## least it shrinks to). Once a rotor, whatever rebuilds the town's life.
func _dress_rotor(root: Node3D, b: Dictionary, turner: Node3D, kind: String) -> void:
	if turner.has_meta("dressed"):
		return
	turner.set_meta("dressed", true)
	var paint: Dictionary = Data.value("works", "mill.paint." + kind, {})
	var tex_path := String(paint.get("texture", ""))
	if tex_path != "" and ResourceLoader.exists(tex_path):
		var m := StandardMaterial3D.new()
		m.albedo_texture = SceneCache.of(tex_path) as Texture2D
		m.albedo_color = Data.colour(paint.get("tint"), Color.WHITE)
		m.uv1_triplanar = true
		m.uv1_world_triplanar = false
		m.uv1_scale = Vector3.ONE * float(paint.get("scale", 1.0))
		m.roughness = 0.9
		m.cull_mode = BaseMaterial3D.CULL_DISABLED  # a sail is one sheet: seen from behind too
		for g in turner.find_children("*", "GeometryInstance3D", true, false):
			(g as GeometryInstance3D).material_override = m
	# The sweep: the rotor's reach from its hub, against every footprint but the mill's own.
	var C: Dictionary = Data.value("works", "mill.clear", {})
	var hub := root.to_local(turner.global_position)
	var reach := 0.0
	for g in turner.find_children("*", "VisualInstance3D", true, false):
		var box: AABB = (g as VisualInstance3D).get_aabb()
		var xf := root.global_transform.affine_inverse() * (g as Node3D).global_transform
		for i in 8:
			reach = maxf(reach, Vector2((xf * box.get_endpoint(i)).x - hub.x, (xf * box.get_endpoint(i)).z - hub.z).length())
	if reach <= 0.0:
		return
	var own := Vector2(float(b["at"].x), float(b["at"].z))
	var nearest := INF
	for fp in root.get_meta("footprints", []):
		var poly := PackedVector2Array(fp)
		if poly.size() < 3 or Geometry2D.is_point_in_polygon(own, poly):
			continue
		var q := Vector2(hub.x, hub.z)
		if q.distance_to(poly[0]) > reach + 2.0:
			continue
		for i in poly.size():
			nearest = minf(nearest, q.distance_to(Geometry2D.get_closest_point_to_segment(q, poly[i], poly[(i + 1) % poly.size()])))
	var room := nearest - float(C.get("gap", 0.04))
	if room < reach:
		var k := clampf(room / reach, float(C.get("least", 0.55)), 1.0)
		turner.scale *= k


## The part of a mill's model that turns (its sails, its wheel), found by name
## (works.json mill.spin_names) in the building the town agent placed; null when
## the model is one piece and nothing can turn.
func _spinner(root: Node3D, b: Dictionary, kind: String) -> Node3D:
	var names: Array = Data.value("works", "mill.spin_names", [])
	var bodies: Array = []
	if is_instance_valid(b.get("node")) and b["node"] is Node3D:  # valid first: 'is' on a freed one is a script error (live53)
		bodies.append(b["node"])
	else:
		for ch in root.get_children():
			if ch is Node3D and ch.name != "Life" and Vector2(ch.position.x - b["at"].x, ch.position.z - b["at"].z).length() < 0.6:
				bodies.append(ch)
	for body: Node3D in bodies:
		for n in body.find_children("*", "Node3D", true, false):
			var low := String(n.name).to_lower()
			if names.any(func(w): return low.contains(String(w))):
				return n
	return null


func _granary(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, c: Dictionary, tick: Works.Tick, queue: int, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var door: Vector3 = sp.get("door", b["at"] + _front(b) * 0.25)
	# Its sacks as full as Freeciv says the granary is.
	var most := int(Data.num("works", "stock.granary_most", 8))
	var share := clampf(float(c.get("food", 0)) / float(c.get("granary", 1)), 0.0, 1.0) if c.get("food") != null and float(c.get("granary", 0)) > 0.0 else 0.5
	tick.stacks.append({"what": "granary", "fixed": roundi(share * most), "at": sp.get("sacks", door), "yaw": float(b["yaw"]), "prop": "Bag", "nodes": [], "gap": 0.07, "lift": 0.04})
	_line(root, life, center, sp.get("queue", door + _front(b) * 0.1), _front(b), queue, "peasant", "Weight_Shift", "queue", rng)


func _inn(root: Node3D, life: Node3D, center: Vector3, b: Dictionary, tick: Works.Tick, n: Callable, rng: RandomNumberGenerator) -> void:
	var sp: Dictionary = b["spots"]
	var yaw := float(b["yaw"])
	var along := Basis(Vector3.UP, yaw) * Vector3(1, 0, 0)
	# Benches by the door; drinkers on them by day (they go in at night: works.Tick).
	var seats: Array = []
	for key in ["bench_a", "bench_b"]:
		if not sp.has(key):
			continue
		var at: Vector3 = sp[key]
		if b["dress"]:
			_prop(life, center, "Bench", at, yaw, 1.0, 0.0)
		seats += [at - along * 0.04 * FURN, at + along * 0.04 * FURN]
	var taken: PackedVector2Array = life.get_meta("standing")
	# In war or a levy the crown's men take the benches first (works.json counts.inn_soldiers).
	var soldiers := mini(int(n.call("inn_soldiers")), seats.size())
	for i in mini(int(n.call("drinkers")) + soldiers, seats.size()):
		var at: Vector3 = seats[i]
		var d := _townsperson(life, Vector3(at.x, _y(center, at), at.z), "soldier" if i < soldiers else "townsfolk", "Sitting_Drinking", rng.randi())
		d.rotation.y = yaw  # facing out to the street
		d.set_meta("bench", true)
		taken.append(Vector2(at.x, at.z))
		_mind(d, "drinker", center)
		tick.by_day.append(d)
	life.set_meta("standing", taken)
	# A long table in the yard by day, drinkers at it (works.json inn.tables; the crown's men among them in war).
	var yard: Vector3 = sp.get("yard", b["at"] + _front(b) * 0.4)
	var tables := int(Data.num("works", "inn.tables", 1))
	for k in tables:
		var at := _spot(center, yard + along * (k - (tables - 1) * 0.5) * 0.36, _fires(life), life.get_meta("standing"), 0.25)
		if is_nan(at.x):
			continue
		for p in _long_table(life, center, at, _front(b), int(Data.num("works", "inn.seats", 2)), k, rng, "soldier" if int(n.call("inn_soldiers")) > 0 and k == 0 else ""):
			p.set_meta("bench", true)
			_mind(p, "drinker", center)
			tick.by_day.append(p)
	# A feast fills the yard.
	for i in n.call("revellers"):
		var r := _stand(root, life, center, yard, "townsfolk", "Cheering", rng.randi(), Color.WHITE, 0.3)
		if r:
			_face(r, b["at"])
			_mind(r, "revel", center)
	# Travellers in off the road, each with a horse tied at the rail.
	var hitch: Vector3 = sp.get("hitch", b["at"] + _front(b) * 0.3)
	for i in n.call("travellers"):
		var h: Node3D = Horse.new(rng.randi() % Horse.COATS.size())
		var hp: Vector3 = hitch + along * (0.22 * i)
		h.position = Vector3(hp.x, _y(center, hp), hp.z)
		h.rotation.y = yaw + PI  # nose to the rail
		life.add_child(h)
		h.live_idle(rng)  # head down at the rail now and then (animals.gd)
		var t := _stand(root, life, center, hp + _front(b) * 0.14, "townsfolk", "PickUp_Table", rng.randi(), Color.WHITE, 0.2)
		if t:
			_face(t, hp)
			_mind(t, "traveller", center)
	# The windows lit at night.
	var l: Dictionary = Data.value("works", "inn.light", {})
	for key in sp:
		if not String(key).begins_with("window"):
			continue
		var w: Vector3 = sp[key]
		var light := OmniLight3D.new()
		light.light_color = Data.colour(l.get("color"), Color(1.0, 0.68, 0.36))
		light.light_energy = float(l.get("energy", 0.8))
		light.omni_range = float(l.get("range", 0.7))
		light.position = Vector3(w.x, _y(center, w) + w.y, w.z)
		light.visible = false
		life.add_child(light)
		preload("res://scripts/fade.gd").light(light)  # dims out past fade.light_from, then culled (fade.gd)
		tick.lights.append(light)


## A mood's number for a town in these states (moods.json): the least over its states that set it (the shut-most
## market, the slowest...), or with `most`, the greatest; `fallback` when none does.
func _mood_num(states: Array, key: String, fallback: float, most := false) -> float:
	var out := fallback
	var any := false
	for st in states:
		var row: Variant = Data.value("moods", st, {})
		if row is Dictionary and (row as Dictionary).has(key) and (row[key] is float or row[key] is int):
			out = float(row[key]) if not any else (maxf(out, float(row[key])) if most else minf(out, float(row[key])))
			any = true
	return out


## Lines of pennants from a tall pole by the well out to poles round the seen
## half of the square (moods.json feast.bunting), each line sagging between its
## poles, the flags in turn of `colours`. One mesh for every line.
func _bunting(root: Node3D, life: Node3D, center: Vector3, well: Vector3, b: Dictionary, colours: Array, rng: RandomNumberGenerator) -> void:
	var lines := int(b.get("lines", 5))
	if lines <= 0:
		return
	var fires := _fires(life)
	var taken: PackedVector2Array = life.get_meta("standing")
	# Its tall pole by the well, toward the heart; with a fountain at the heart, clear of its basin on the
	# seen side (moods.json centre.bunting), never in the water.
	var basin := centre_reach(root)
	# (On the far side of a fountain from the camera's side: the lines then cross the square toward the seen half
	# and no bare pole stands in the foreground; batch 8b goldrock-fountain.)
	var hub_want: Vector3 = (-SEEN * (basin + float(Data.num("moods", "centre.bunting", 0.1)))) if basin > 0.0 else (well + (Vector3.ZERO - well).normalized() * 0.14)
	var hub_at := _spot(center, hub_want, fires, taken, 0.2)
	if is_nan(hub_at.x):
		return
	var top := float(b.get("height", 3.8)) * S
	var low := float(b.get("edge_height", 2.8)) * S
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.42, 0.3, 0.2)
	var pole := func(at: Vector3, h: float) -> Vector3:
		var m := MeshInstance3D.new()
		var c := CylinderMesh.new()
		c.top_radius = 0.005
		c.bottom_radius = 0.007
		c.height = h
		c.material = wood
		m.mesh = c
		var y := _y(center, at)
		m.position = Vector3(at.x, y + h * 0.5, at.z)
		life.add_child(m)
		return Vector3(at.x, y + h, at.z)
	var hub: Vector3 = pole.call(hub_at, top)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var flags := int(b.get("flags", 12))
	var sag := float(b.get("sag", 0.45)) * S
	var face := atan2(SEEN.x, SEEN.z)
	var ring := float(b.get("ring", 0.62))
	var n := 0
	for i in lines:
		var a := face + (i - (lines - 1) * 0.5) * (2.6 / maxf(lines - 1, 1))
		var end_at := _spot(center, Vector3(sin(a), 0, cos(a)) * ring, fires, taken, 0.15)
		if is_nan(end_at.x):
			continue
		var end: Vector3 = pole.call(end_at, low)
		var dir := (end - hub)
		var along := Vector3(dir.x, 0, dir.z).normalized()
		var w := maxf(dir.length() / (flags * 2.2), float(b.get("flag_m", 0.35)) * S * 0.5)  # a pennant you can see from roof height (it was about 18 cm)
		for k in flags:
			var t := (k + 0.5) / flags
			var at := hub.lerp(end, t) - Vector3.UP * sag * 4.0 * t * (1.0 - t)
			st.set_color(colours[(k + i) % colours.size()])
			st.add_vertex(at - along * w)
			st.add_vertex(at + along * w)
			st.add_vertex(at - Vector3.UP * w * 1.6)
			n += 1
	if n == 0:
		return
	st.generate_normals()
	var mesh := MeshInstance3D.new()
	mesh.mesh = st.commit()
	mesh.name = "Bunting"
	var cloth := StandardMaterial3D.new()
	cloth.vertex_color_use_as_albedo = true
	cloth.cull_mode = BaseMaterial3D.CULL_DISABLED
	cloth.roughness = 0.9
	mesh.material_override = cloth
	mesh.set_meta("dress", "bunting")
	life.add_child(mesh)


static var _wagon_mesh: Mesh


## A sack slung on `p`'s right shoulder (`on`), or taken off (a porter's load: npc_mind Sack).
static func shoulder_sack(p: Node3D, on: bool) -> void:
	var skel := p.find_child("GeneralSkeleton", true, false) as Skeleton3D
	if skel == null:
		return
	var had := skel.get_node_or_null("ShoulderSack")
	if not on:
		if had:
			had.queue_free()
		return
	if had or skel.find_bone("RightShoulder") < 0 or not ResourceLoader.exists(PROPS % "Bag"):
		return
	var S2: Array = Data.value("crowd", "errands.sack", [0.16, -0.04, 0.9])
	var at := BoneAttachment3D.new()
	at.name = "ShoulderSack"
	at.bone_name = "RightShoulder"
	skel.add_child(at)
	var bag: Node3D = (SceneCache.of(PROPS % "Bag") as PackedScene).instantiate()
	bag.position = Vector3(0, float(S2[0]), float(S2[1]))
	bag.scale = Vector3.ONE * float(S2[2])
	bag.rotation.z = 0.5
	at.add_child(bag)


## A horse and cart in one piece (scenes.gd's road cart, facing +z as the town's people do): the wagon, the
## horse between its shafts and the carter at the horse's head.
## carter false: the cart without its carter, who is set on it after (cart_carter), so a staging makes the horse and the
## man on two looks at the frame's pot (town_scenes.gd _cart); he is the last made either way, so both give the same cart.
static func horse_cart(people: Object, rng: RandomNumberGenerator, load_key := "cart.load", carter := true) -> Node3D:
	var was := [rng.seed, rng.state, (people.get("_recent") as Array).duplicate() if people.get("_recent") != null else []]
	var holder := _horse_cart(people, rng, load_key)
	if holder != null:
		if carter:
			cart_carter(holder, people, rng)
		# The record it was made by (people_store.gd): a kept Life makes it again from it, horse, carter, load and all.
		var metas := PackedStringArray(["carter"])  # set with him, now or after: made again with the cart
		for m in holder.get_meta_list():
			if m != &"carter":
				metas.append(String(m))
		holder.set_meta("made", {"by": "res://scripts/town_life.gd", "args": [load_key], "seed": was[0], "state": was[1], "recent": was[2],
			"dress": [People._town_rank, People._town_house, People._town_mourning], "metas": metas})
		for c in holder.get_children():
			c.set_meta("_made_in", true)
	return holder


## A horse and cart made again from its record (horse_cart), by the town's own maker of people.
static func again(rec: Dictionary, tl: Object) -> Node3D:
	var people: Object = tl.get("_people") if tl != null else People.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = int(rec.get("seed", 0))
	rng.state = int(rec.get("state", 0))
	(people.get("_recent") as Array).assign(rec.get("recent", []))
	var d: Array = rec.get("dress", ["town", Color(0, 0, 0, 0), false])
	People.dress_for(String(d[0]), d[1], bool(d[2]))
	return horse_cart(people, rng, String((rec.get("args", ["cart.load"]) as Array)[0]))


static func _horse_cart(people: Object, rng: RandomNumberGenerator, load_key: String) -> Node3D:
	if _wagon_mesh == null:
		_wagon_mesh = preload("res://scripts/house_builder.gd").new().piece_mesh("Prop_Wagon")
	if _wagon_mesh == null:
		return null
	var holder := Node3D.new()
	holder.name = "HorseCart"
	var rig := Node3D.new()
	rig.name = "Rig"  # named, so a link to its carter reads the same on the cart made again (people_store.gd)
	rig.rotation.y = PI  # the road cart's forward is -z
	holder.add_child(rig)
	var wagon := MeshInstance3D.new()
	wagon.mesh = _wagon_mesh
	var big := float(Data.num("people", "readable", 1.0))
	wagon.scale = Vector3.ONE * 0.1 * big
	wagon.rotation.y = PI
	rig.add_child(wagon)
	var hitch := Marker3D.new()
	hitch.position = Vector3(0, 0, -0.08 * big)
	rig.add_child(hitch)
	var Horse := preload("res://scripts/horse.gd")
	var horse: Node3D = Horse.new(rng.randi() % Horse.COATS.size())
	horse.rotation.y = PI
	hitch.add_child(horse)
	# Its load: sacks in the bed (crowd.json cart.load: how many, how high the bed stands, how far it runs back; another
	# load_key, its own: the plague's dead cart, the bundles drawn out long and lying along the bed, wrapped in shrouds).
	var L: Dictionary = Data.value("crowd", load_key, {})
	var shroud: StandardMaterial3D = null
	if L.has("tint"):
		shroud = StandardMaterial3D.new()
		shroud.albedo_color = Data.colour(L["tint"], Color.WHITE)
		shroud.roughness = 1.0
	if ResourceLoader.exists(PROPS % "Bag"):
		var bag_scene := SceneCache.of(PROPS % "Bag") as PackedScene
		var nb := int(L.get("sacks", 3))
		for i in nb:
			var bag: Node3D = bag_scene.instantiate()
			bag.scale = Vector3.ONE * PROP_SCALE * big * float(L.get("size", 1.0))
			bag.position = Vector3(rng.randf_range(-0.02, 0.02), float(L.get("bed", 0.1)), float(L.get("from", 0.02)) + float(L.get("run", 0.08)) * i / maxf(nb - 1, 1)) * big
			bag.rotation.y = rng.randf() * TAU
			if L.has("stretch"):
				var st: Array = L["stretch"]
				bag.scale *= Vector3(float(st[0]), float(st[1]), float(st[2]))
				bag.rotation.y = rng.randf_range(-0.1, 0.1)  # laid along the bed
			if shroud != null:
				for mi in bag.find_children("*", "MeshInstance3D", true, false):
					(mi as MeshInstance3D).material_override = shroud
			rig.add_child(bag)
	return holder


## The carter on his cart's seat (horse_cart), the last of it made.
static func cart_carter(holder: Node3D, people: Object, rng: RandomNumberGenerator) -> void:
	var rig := holder.get_node_or_null("Rig") as Node3D
	if rig == null:
		return
	var carter: Node3D = people.make(rng, "peasant", Color.WHITE, "adult", "", "male")
	carter.position = Vector3(0.09, 0, -0.16) * float(Data.num("people", "readable", 1.0))
	carter.rotation.y = PI
	carter.name = "Carter"
	rig.add_child(carter)
	holder.set_meta("carter", carter)


## Whether the square's people are agents on errands (villagers.gd _slot, npc_mind's shopper, water carrier and
## porter; crowd.json square_agents) rather than posted in place: --square-agents=on|off, else crowd.json.
static func square_agents_on() -> bool:
	var args := OS.get_cmdline_user_args()
	if args.has("--square-agents=off"):
		return false
	return args.has("--square-agents=on") or bool(preload("res://scripts/data.gd").value("crowd", "square_agents.on", false))


## A long table at `at` (town-local), its length across `out`, set with mugs and plates, a bench
## either side and `seats` a side sat drinking, facing across it (a feast's, the inn yard's). Returns
## who sits there; their minds are the caller's to give.
func _long_table(life: Node3D, center: Vector3, at: Vector3, out: Vector3, seats: int, n: int, rng: RandomNumberGenerator, role := "", people := true) -> Array:
	var along := Vector3(-out.z, 0, out.x)
	var yaw := atan2(along.x, along.z)
	if _prop(life, center, "Table_Large", at, yaw, 1.0, 0.0) == null:
		return []
	var TOP := 0.098 * FURN  # the table's height (0.815 m at PROP_SCALE, drawn at the people's size)
	var ware := ["Mug", "Table_Plate", "Chalice", "Mug", "Pot_1", "Table_Plate", "Mug"]
	for i in 5:
		_prop(life, center, ware[(n * 3 + i) % ware.size()], at + (along * (i - 2) * 0.04 + out * rng.randf_range(-0.015, 0.015)) * FURN, rng.randf() * TAU, 1.0, TOP)
	var taken: PackedVector2Array = life.get_meta("standing")
	var sat: Array = []
	for sgn in [-1.0, 1.0]:
		var bench: Vector3 = at + out * sgn * 0.1 * FURN  # clear of the table's edge at its drawn size
		_prop(life, center, "Bench", bench, yaw, 1.0, 0.0)
		for i in seats:
			var seat: Vector3 = bench + along * (i - (seats - 1) * 0.5) * 0.08 * FURN
			if not people:
				taken.append(Vector2(seat.x, seat.z))
				sat.append({"at": Vector3(seat.x, _y(center, seat), seat.z), "dir": -out * sgn})  # a seat for the director's feaster, facing across
				continue
			var who := role if role != "" else ("townsfolk" if rng.randf() < 0.6 else "peasant")
			var p := _townsperson(life, Vector3(seat.x, _y(center, seat), seat.z), who, "Sitting_Drinking", rng.randi())
			p.rotation.y = atan2(-out.x * sgn, -out.z * sgn)  # facing across the table
			taken.append(Vector2(seat.x, seat.z))
			sat.append(p)
	life.set_meta("standing", taken)
	return sat


# --- what the director asks of the town (town_scenes.gd: it casts every scene's people) -------------

var director: Node  # town_scenes.gd, the one director (main.gd sets it): it stages each town's scenes as it is dressed


## The states the town's life is dressed for: the store's (Works.states), "market" on its market day (the
## director's week, town_scenes.gd market_day), and "fields" in sowing and harvest (fields_season).
func _states(c: Dictionary) -> Array:
	var s := Works.states(c, _town_id)
	if director and director.market_day(_town_id):
		s.append("market")
		if "prosperity" in s and not "feast" in s:
			s.append("fair")  # a glad town's market day is a fair (town_scenes.json fair)
	if fields_season():
		s.append("fields")
	if wet():
		s.append("wet")
	var by_season: Variant = (Data.value("towns", "season_states", {}) as Dictionary).get(_season(), [])
	for st in (by_season if by_season is Array else [by_season]):
		if String(st) != "":
			s.append(String(st))  # autumn's stores laid in at the granary, winter's rations drawn from it and its firewood
	return s


## The realm's season, as the store has it (bridge date), "" before the first look.
static func _season() -> String:
	return String(Engine.get_meta("awareness").realm.get_var(&"season", "", false)) if Engine.has_meta("awareness") else ""


## Whether the realm's weather (the store's, bridge weather.js) drives folk indoors (towns.json wet.weather: rain and
## storm): the square thins, the children go in, those out hurry (villagers.gd), as in Foundation's and Banished's rain.
static func wet() -> bool:
	if not Engine.has_meta("awareness"):
		return false
	var w := String(Engine.get_meta("awareness").realm.get_var(&"weather", "", false))
	return w in (Data.value("towns", "wet.weather", []) as Array)


## Whether the realm's season (the store's, bridge date) is one that takes the town to its fields (towns.json
## fieldwork.seasons: sowing and harvest): the square thins as its folk go out to help (the casebook, Living towns:
## at planting time people leave their jobs for the fields).
static func fields_season() -> bool:
	return _season() in (Data.value("towns", "fieldwork.seasons", []) as Array)


## The nearest open spot to `want` (town-local) within `reach`, kept as taken; NAN in x when there's none.
func place(root: Node3D, want: Vector3, reach: float) -> Vector3:
	var life: Node3D = root.get_node_or_null("Life")
	if life == null:
		return Vector3(NAN, 0, 0)
	var taken: PackedVector2Array = life.get_meta("standing", PackedVector2Array())
	var p := _spot(root.position, want, _fires(life), taken, reach, root)
	if not is_nan(p.x):
		taken.append(Vector2(p.x, p.z))
		life.set_meta("standing", taken)
	return p


## The ground's height at a town-local point, town-local.
func ground_at(root: Node3D, p: Vector3) -> float:
	return _y(root.position, p)


## Whether a town-local point is open cobble: in no building's, stall's, plinth's or fire's outline, and nobody
## standing there.
func open_ground(root: Node3D, p: Vector3) -> bool:
	var life: Node3D = root.get_node_or_null("Life")
	if life == null:
		return false
	var q := Vector2(p.x, p.z)
	for t in life.get_meta("standing", PackedVector2Array()):
		if (t as Vector2).distance_to(q) < ROOM:
			return false  # someone stands there
	for fp in _fires(life):
		if Geometry2D.is_point_in_polygon(q, fp):
			return false
	return Ground.is_clear(root.position + p)


## One of a scene's people, set down under the town's Life at `pos` (town-local), dressed as this town dresses its
## people (its rank, its holder's colour, its grief). cast_post: the work they're there for (people.gd cast_for_post).
func cast(root: Node3D, pos: Vector3, who: String, clip: String, seed: int, tint := Color.WHITE, cast_post := "", age := "", sex := "") -> Node3D:
	var life: Node3D = root.get_node_or_null("Life")
	if life == null:
		return null
	var d: Array = life.get_meta("dress", [])
	if d.size() >= 3:
		_people.dress_for(String(d[0]), d[1], bool(d[2]))
	if age == "child" and who == "townsfolk":
		who = "peasant"
	return _townsperson(life, pos, who, clip, seed, tint, cast_post, age, sex)


## A scene person's mind (npc_mind.gd, LimboAI) for their post, when the town's people have minds (minds_on).
## opening: tasks done once first (a brawling pair's blows, in step).
func mind(p: Node3D, post: String, root: Node3D, opening: Array = []) -> bool:
	var life: Node3D = root.get_node_or_null("Life")
	var town := int(life.get_meta("town_id", -1)) if life else -1
	if p == null or not minds_on(town):
		return false
	var center := root.position
	return preload("res://scripts/npc_mind.gd").give(p, post, func(q: Vector3) -> float: return _y(center, q), int(p.get_instance_id()), opening, town)


## The watch stand guard armed (scenes' guards, the patrol).
func watch(g: Node3D) -> void:
	_watch(g)


## The town's holder's colour as its posted guards wear it (crowd.json posted.lighten toward white).
func house_colour(root: Node3D) -> Color:
	var life: Node3D = root.get_node_or_null("Life")
	var col: Color = (life.get_meta("dress", [null, _house_col])[1]) if life else _house_col
	if col.a <= 0.0:
		col = _house_col
	return col.lerp(Color.WHITE, float(Data.num("crowd", "posted.lighten", 0.0)))


func off_centre(root: Node3D, p: Vector3, clear: float) -> Vector3:
	return _off_centre(root, p, clear)


## A town beast for a scene (a town dog: the wolf shrunk, tinted a hound's colour by turn), set down at `pos`.
func beast(root: Node3D, kind: String, pos: Vector3, tints: Array, i: int, rng: RandomNumberGenerator) -> Node3D:
	var life: Node3D = root.get_node_or_null("Life")
	var b := preload("res://scripts/animals.gd").make(kind, rng)
	if b == null or life == null:
		return null
	if not tints.is_empty():
		var col := Data.colour(tints[i % tints.size()], Color.WHITE)
		for mi in b.find_children("*", "MeshInstance3D", true, false):
			var m := (mi as MeshInstance3D).get_active_material(0)
			if m is StandardMaterial3D:
				var copy: StandardMaterial3D = m.duplicate()
				copy.albedo_color = col
				(mi as MeshInstance3D).material_override = copy
	b.position = pos
	b.rotation.y = rng.randf() * TAU
	life.add_child(b)
	return b


# --- the scenes' props (town_scenes.json standing rows name them: dress) ------------------------------
# Each lays what a scene needs standing in the town and says where its people go (anchors, town-local).

## The nearest spot to `want` (town-local) a prop `half` across each way fits on: its middle and its four sides on
## open ground (_open: no building, stall or plinth, nobody standing) and off the road's lanes, on rings widening out
## to half the square; NAN if none.
func _room_for(center: Vector3, want: Vector3, half: float, fires: Array, root: Node3D) -> Vector3:
	var taken: PackedVector2Array = PackedVector2Array()
	var reach := float(root.get_meta("square_r", 1.0)) * 0.5
	var r := 0.0
	while r <= reach:
		var n := 1 if r == 0.0 else int(TAU * r / 0.05)
		for i in n:
			var p := want + Vector3(cos(TAU * i / n), 0, sin(TAU * i / n)) * r
			var fits := not on_lane(root, center + p)
			for o in [Vector3.ZERO, Vector3(half, 0, 0), Vector3(-half, 0, 0), Vector3(0, 0, half), Vector3(0, 0, -half)]:
				if fits and not _open(center, p + o, fires, taken):
					fits = false
			if fits:
				return p
		r += 0.05
	return Vector3(NAN, 0, 0)


