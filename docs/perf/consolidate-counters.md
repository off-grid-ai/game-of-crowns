# Consolidation: counters (P1) and one fallback per data key (P4), 2026-12-06

Branch `build/counters` from main 99013177, not pushed. Proposals P1 and P4 of docs/review/CENTRAL.md. The rule for
every change: behaviour identical. Six agents ran at once. Files a build agent claimed in /tmp/goc-owners/*.txt were
skipped; the list was read before each edit and each commit, and it grew while this ran.

## In short

- **P4 is partly in** (`build/counters`, d4403589): 3 of the 10 keys have one fallback now. The other 7 sit in files
  the ground, battle and tooling builds claimed. They're listed below with the value to keep.
- **P1 is built and checked, but held on a side branch** (`wip/counters-p1`, 23b818c5, on top of d4403589).
  perf_tools.gd, the owner it extends, was claimed by the tooling and ground builds after the work started, and so
  were anim_lod, countryside, roads, terrain, town_life and tools/bake.gd. It moves 28 of the 43 fields. Once those
  builds merge it needs a rebase, not a rewrite.

## What moved

### P4, one fallback per data key (build/counters)

Every one of the ten keys except `ground.macro.slope` is already in its data file, so play has always used the file's
value and the code fallbacks never applied. The value kept is the file's value, which is also what the owning system
reads. So none of these changes alters play.

| key | value kept | other value dropped | where each was read (main 99013177) | status |
|---|---|---|---|---|
| people.seen_to | 22 (people.json) | 18 | people.gd:36 `SEEN_TO` (fallback 18); autoplay.gd:559 (fallback 22) | **Done** d4403589: people.gd reads it (fallback 22), autoplay reads `People.SEEN_TO` |
| battle.field.play.kinds | `[["Pikemen","Archers"],["Pikemen","Knights"]]` (battle.json) | `[["Pikemen"],["Pikemen"]]` | scene_kinds/battle.gd:47 and :92 | **Done** d4403589: one read, `battle.gd _play_kinds()` |
| siege.band | 8 (siege.json) | 6 | siege_camp.gd:450, :634 (8); scene_kinds/siege.gd:105 (6) | **One fallback** d4403589 (siege.gd 6 -> 8). The single read goes through siege_camp.gd (battle build): after the builds |
| ground.beach.top | 0.04 (ground.json) | 0.02, 0.035 | land3d.gd:213 `_beach_top` (0.02); vegetation.gd:21 `SHORE` (0.035) | After the builds (land3d.gd, ground.json: ground) |
| ground.macro.scale | 0.05 (ground.json) | 0.04 (and a `null` presence test) | land3d.gd:119-120 | After the builds (ground) |
| ground.macro.fine | 0.5 (ground.json) | 0.076 (and a `null` test) | land3d.gd:124-125 | After the builds (ground) |
| ground.macro.slope | 0.333: not in the file, so play draws with Terrain3D's own uniform default, 0.333 | the `null` test (set only when present) | land3d.gd:126-127 | After the builds (ground): add `"slope": 0.333` to ground.json and set it always. That's the same pixels, because the drape shader is Terrain3D's own code and its `macro_variation_slope` defaults to 0.333 |
| ground.winter.snow | `[0.74, 0.78, 0.86]` (ground.json) | `[]` (land3d), `[0.66, 0.7, 0.79]` | land3d.gd:134 (`[]`, set if 3 long); terrain.gd:255, weather_fx.gd:256 (`[0.66, 0.7, 0.79]`) | After the builds (land3d, terrain: ground; weather_fx: tooling). Plan: land3d owns it as one static colour, and terrain and weather_fx read that |
| army.spacing.file | 0.12 (army.json) | 0.1, 0.18 | army.gd:1103 (0.1); scene_kinds/siege.gd:298 (0.18) | After the builds (army.gd, army.json: battle). Plan: army.gd reads it once, and siege.gd uses that |
| army.spacing.rank | 0.16 (army.json) | 0.12, 0.26 | army.gd:1103 (0.12); scene_kinds/siege.gd:299 (0.26) | After the builds (battle), same as file |

### P1, probe counters through PerfTools (wip/counters-p1)

API (perf_tools.gd, beside `add`/`tally`):

- `COUNTERS`, the one list of counter names (`"<file>.<field>"`).
- `counter(name) -> int`, taken once into a static (`static var _COUNT_BAKED := PerfTools.counter("nav_world.baked")`).
- `bump(id, n := 1)`, an add into a `PackedInt64Array` slot that never moves. Like the old `+= 1`, it takes no lock.
- `counted(name)` and `zero(name)`, the probes' read and reset. A name that isn't in the list is a `push_error` and
  reads -1, so it's never a silent 0.

One design note. The first version kept the names in a static array behind a Mutex. It broke at load: a script's
statics can be made while perf_tools.gd is still loading (its `Main` preload cycles through main.gd), before
perf_tools' own statics exist (`Cannot call method 'lock' on a null value`). The list is a const for that reason.

| file (fields) | owner | commit | claimed now by |
|---|---|---|---|
| anim_lod.gd (passes, skipped, moved, thought) | PerfTools | 23b818c5 | battle |
| camera_rig.gd (sign_looks, signs_cast) | PerfTools | 23b818c5 | |
| countryside.gd (mesh_made) | PerfTools | 23b818c5 | ground |
| decisions_world.gd (reads) | PerfTools | 23b818c5 | |
| fire.gd (looked, painted_on_main) | PerfTools | 23b818c5 | |
| forest.gd (turn_writes) | PerfTools | 23b818c5 | |
| happen.gd (to_danger) | PerfTools | 23b818c5 | |
| hearths.gd (sets: no probe reads it; scan matched the string "square_fronts.sets") | PerfTools | 23b818c5 | |
| map_labels.gd (layouts, laid_out, refreshed) | PerfTools | 23b818c5 | |
| nav_world.gd (landings, baked, judged, gathered, read_back; `stop()` zeroes them) | PerfTools | 23b818c5 | |
| roads.gd (painted_read, painted_live) | PerfTools | 23b818c5 | ground |
| team_colour.gd (town_lookups) | PerfTools | 23b818c5 | |
| terrain.gd (tiled_drawn_here, tiled_drawn_off) | PerfTools | 23b818c5 | ground |
| town_life.gd (lives_kept, lives_not) | PerfTools | 23b818c5 | ground |
| perf_tools.gd (the API) | PerfTools | 23b818c5 | tooling, ground |

Probes and tools moved onto `counted`/`zero` (same messages and checks): sign_sight, mechanics/scenarios,
roads_kept, roads_read_frame, bake.gd, nav_settle, load_builds, mover, nav_churn, nav, nav_quiet, siege_activity,
team_take, hidden, farm_mesh, fire_incremental, fire_opening, land_tiled, anim_lod_still, mind, map_labels,
decisions_incremental.

The per-instance fields (camera_rig, team_colour, fire.looked, map_labels, decisions_world, countryside, terrain)
are now one count per name. Every probe that reads them makes one instance in its process. farm_mesh's second
instance is made in a fresh process it starts, so its checks are unchanged. No game code ever read these fields; only
the owning script bumped them (and nav_world zeroed its own in `stop()`).

**Not moved (rule 8 matched them, but they aren't probe counters, so moving them would change behaviour):**
camera_rig `yaw`, `goal_yaw`, army_melee `clock` and sound_v2 `now_s` are floats (`0.0`); the rule's `0\b` matched
them, and the scan now skips floats (wip/counters-p1). ground.gd `shapes_rev` is the revision the navigation reads,
field_cells `n` is its tick clock, political_overlay `marks_gen` is part of a paint signature, and cache.gd
`evicted`/`lru_evicted` are Cache's own per-cache report (Cache.report). These stay in rule 8's known count.

## Proof (headless only, shared machine)

The worktree had no import cache, untracked assets or bake, so those were copied from goc-review (also at 99013177).
None of them are tracked: `git diff --stat 99013177 -- realm/assets` is empty on both branches. Every probe below
ran twice from this worktree, once checked out at main 99013177 and once with these changes (P4 + P1). The
result lines were then compared with timings masked.

| check | result |
|---|---|
| Parse (`--check-only` on all 44 changed scripts and probes) | 0 SCRIPT ERROR, 0 Parse Error |
| `perf_gate.sh --mechanics-only` | exit 0, `mechanics: 0 failures`, both bridge tests ok; the PASS lines are identical to main's (the `happen` checks now read `happen.to_danger` through PerfTools) |
| `rules_check.sh` (zsh) | only main's two older breaches (danger.gd:339 cross-mind-write, shader_warm.gd:77 one-drawer). The `asset-exists` lines are untracked third-party art that isn't in a fresh worktree, the same as on main |
| Probes, same result lines as main | sign_sight, team_take, hidden, farm_mesh, fire_incremental, fire_opening, anim_lod_still, mind, map_labels, decisions_incremental, nav_quiet, roads_read_frame, load_builds, autoplay_reads, steady_writes, cache, mover, nav_churn, nav, siege_activity (same checks and verdicts; its volley and arrow counts and the order engines are listed in vary run to run) |
| Probes that differ only in run-to-run noise | land_tiled (`polls=` is frames waited; drawn_off=5 drawn_here=0, fails=0 in both); nav_settle (`baked -11184 ms` vs `-11800 ms`, a time); roads_kept (a kept file's name hashes the probe's land key, which holds the launch time); scene_kinds siege (12, 16, 5 and 4 things staged across four runs of main and this branch: it's sampled while the camp is still staging) |

Probes already failing on main, failing the same way here (left alone; outside this scope):
- roads_kept: the probe's `ProbeLand` has no `tiled_ready`.
- nav_settle, nav, mover, nav_churn, siege_activity: the probes' stand-in terrains have no `vertex_spacing`
  (nav_world.gd:1072), so no chunk bakes.
- anim_lod_still: one clip check needs art that isn't on this machine.
- mind: 57 groups fail on main too.
- scene_kinds: the Store stub has no `siege_of`.
- load_builds, mind, cache, roads_read_frame sometimes abort at exit with the known "double free or corruption".

Rule counts (scan.py, `SCAN_COUNTS=1 --check`):

| count | main 99013177 | build/counters | wip/counters-p1 |
|---|---|---|---|
| rule 7 data_fallbacks | 10 | 7 | 7 |
| rule 8 probe_counters | 43 | 43 | 11 (28 moved; 4 floats no longer matched) |
| rule 4 static_dicts | 160 | 160 | 160 (the API adds none: the names are a const, the counts a packed array) |
| rule 5 direct_reads / rule 6 own_threads | 74 / 2 | 74 / 2 | 74 / 2 |

The known counts in scan.py were lowered to match (rule 7: 10 -> 7 on build/counters; rule 8: 43 -> 11 on
wip/counters-p1). Rule 4 reads 160 against a known 158 on main already (CENTRAL.md says so); nothing here changes it.

## Commits

- `build/counters`: d4403589 P4 (people.seen_to, battle.field.play.kinds, siege.band); this doc.
- `wip/counters-p1` 23b818c5 (on top of d4403589, held): P1, PerfTools counters, 28 fields, 22 probes and tools, and
  scan.py rule 8.

## After the builds

P1, all of it (wip/counters-p1). Rebase it on main once the tooling and ground builds merge, since perf_tools.gd is
theirs. Then run its probes again.
- Claimed by ground: countryside.gd, roads.gd, terrain.gd, town_life.gd, tools/bake.gd. These fields are already moved
  on the branch and only need the rebase.
- Claimed by battle: anim_lod.gd. Already moved; rebase.
- Not yet moved:
  - roadside.gd `life_looks`, `sites_seen`, `sites_raised`, `sites_read` (ground and towns), with
    roadside_life_probe and the two `Roadside.` reads in roads_kept_probe.
  - army_field.gd `redressed` and field_host.gd `written` (battle), with steady_writes_probe.
  Each needs a name in `COUNTERS`, a `counter`/`bump` in the script, and `counted`/`zero` in the probe.

P4, the other seven keys:
- ground.beach.top: land3d.gd owns it as `BEACH_TOP`, with fallback 0.04, and vegetation's `SHORE` reads it (ground).
- ground.macro.scale, fine and slope: land3d sets each always, from one read, with fallbacks 0.05, 0.5 and 0.333.
  ground.json gets `"slope": 0.333` (ground).
- ground.winter.snow: one read in land3d with fallback `[0.74, 0.78, 0.86]`; terrain.gd and weather_fx.gd read land3d's
  (ground, tooling).
- army.spacing.file and rank: army.gd reads them once, with fallbacks 0.12 and 0.16, and scene_kinds/siege.gd uses
  army.gd's (battle).
- siege.band: siege_camp.gd keeps the one read, and scene_kinds/siege.gd uses it (battle).

## Left open

- Rule 8 still counts seven fields that are game state, not probe counters: ground.gd shapes_rev, field_cells n,
  political_overlay marks_gen, cache.gd evicted and lru_evicted (with roadside and the two battle counters, 11). Keep
  them, or narrow the rule to fields nothing else in the game reads? A yes/no for Mac.
- The broken probes listed above fail on main. They're outside this scope.
