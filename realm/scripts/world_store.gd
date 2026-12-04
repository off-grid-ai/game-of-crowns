extends RefCounted
## The one owner of the world a chronicle opens on (docs/perf/WORLD_LOAD_DESIGN.md, Mac 2026-12-04: "solve this
## uniformly everywhere"). The bake builds every world piece once (tools/bake.gd, Kept.baking); a chronicle restores
## them and never builds, re-derives or re-checks them. What changes later is an edit: one town, one road, one chunk,
## built because the realm changed (the bridge said so), never because a piece looked different from its bake.
##
## Every world piece follows one contract:
##   build    the bake only (Kept.baking), on workers, from the bake's one plan
##   restore  play: read on a loader thread, applied on the frame budget (ViewTier.spend_ok); far pieces stream in
##            later, still restores
##   edit     play: a change the realm made (awareness.gd record_changed, a road laid, a held line), built on a worker
##
## The piece itself knows which it is doing, so it says so: missing() when the bake lacks what it should restore,
## edited() when the realm changed it. missing() names every gap loudly (the load probe fails on it,
## tools/load_builds_probe.gd); a gap is fixed in the bake (tools/bake.gd), and the list of known gaps is
## docs/perf/MISSING_FROM_BAKE.md.
## There is no clock deciding when the opening ends: far towns stream in long after the loading card.

const Kept := preload("res://scripts/kept.gd")
const PerfTools := preload("res://scripts/perf_tools.gd")

static var builds := {}  # piece -> [count, the first few reasons]: built instead of restored
static var edits := {}  # piece -> count built because the realm changed
static var played := {}  # piece -> count rebuilt for the reign's passing state (a host at rest, a banner at its favour)
static var _lock := Mutex.new()  # built() and edited() are called from workers too
static var _checked := false


## The bake's stamp, checked once when a chronicle's world starts laying (main.gd): a stale or missing bake is said at
## once, loudly, never found later as live building. Never in the bake.
static func check_bake() -> bool:
	if Kept.baking or _checked:
		return true
	_checked = true
	var got := FileAccess.get_file_as_string(Kept.STAMP).strip_edges() if FileAccess.file_exists(Kept.STAMP) else ""
	if got == Kept.code():
		return true
	push_error("WORLD: res://baked is %s, the code wants %s: run tools/bake.sh (every world piece would build at load)" % [got if got != "" else "empty", Kept.code()])
	return false


## A world piece built in play where it should have been restored from the bake. Any thread. `root`: the node it
## stood under, for the load inventory (PerfTools). Named once per piece, loudly.
static func built(piece: String, why := "", root: Node = null) -> void:
	PerfTools.built(piece, root)
	if Kept.baking:
		return
	_lock.lock()
	var b: Array = builds.get(piece, [0, []])
	b[0] += 1
	if (b[1] as Array).size() < 4 and why != "":
		(b[1] as Array).append(why)
	builds[piece] = b
	var first: bool = b[0] == 1
	_lock.unlock()
	if first:
		push_error("WORLD: %s built in play at %.1f s (%s): it should be restored from the bake" % [piece, Time.get_ticks_msec() / 1000.0, why])


## The gate before building a world piece the bake should hold. In the bake: false, and the caller builds it (the bake
## is the one builder). In play: the gap named loudly (built: the load probe fails on it, and every gap is listed in
## docs/perf/MISSING_FROM_BAKE.md to be baked), and still false, so the piece stands: until play can tell a reign's edit
## from a gap in the bake, refusing it left holes in the world (the 2026-12-05 playthrough). Any thread.
static func missing(piece: String, why := "", root: Node = null) -> bool:
	if Kept.baking:
		PerfTools.built(piece, root)
		return false
	built(piece, why, root)
	return false  # still made (Mac 2026-12-05 playthrough: refused, reign edits stood as dark holes; docs/perf/MISSING_FROM_BAKE.md)


## A piece about to be made: `restoring` (its first appearance: the bake should have had it) is missing() (true in play:
## stand nothing), later (the realm changed it) edited() and made. The one call for a piece that can be either.
static func made(piece: String, restoring: bool, why := "", root: Node = null) -> bool:
	if restoring:
		return missing(piece, why, root)
	edited(piece)
	return false


## A piece rebuilt for the reign's passing state, never the world itself, so the bake has none of it: a host at rest
## carved out of the maps (Godot's rule for what stays put: nav_world.gd _hold), what a reign sets on a restored town or
## Life (its banners at the house's favour, a tool taken up, a sound: nodes the file did not bring, owner null). Any
## thread.
static func played_on(piece: String) -> void:
	if Kept.baking:
		return
	_lock.lock()
	played[piece] = int(played.get(piece, 0)) + 1
	_lock.unlock()


## A world piece built again because the realm changed it (a town grew, a road was laid). Any thread.
static func edited(piece: String) -> void:
	if Kept.baking:
		return
	_lock.lock()
	edits[piece] = int(edits.get(piece, 0)) + 1
	_lock.unlock()
