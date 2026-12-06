# Central review: one-offs in the spike and median fixes moved onto their owners (2026-12-06)

Branch `review/central` (rebased on main 1e493418), not pushed. Scope: `3a11e2ae..33b0e412` (land, towns, hidden
spikes, heap crash) and `33b0e412..1e493418` (steady/median). Method: game-dev-review. Every fix keeps behaviour and
pixels: the same work runs on the same threads under the same budget and wait names; only who owns the bookkeeping
changes. Proof is headless (bottom).

## What was added to the owners (small extensions, no new owner)

| Owner | Added | Why |
|---|---|---|
| Jobs (jobs.gd) | `Jobs.start(what, work, desc) -> Ticket` (`done()`, `wait()`, `result`); `await Jobs.off(what, work, desc, wait_as)` | Eleven scripts kept a task id and polled `WorkerThreadPool` by hand. A ticket holds its work past the wait (Jobs.HELD), Jobs reaps tickets each frame and waits on all of them at quit. |
| Jobs (jobs.gd) | `_exit_tree` also drains `PerfTools._loose` and `kept.gd _held` | Both statics can hold a lambda; one left at the engine's teardown is the quit crash (CRASH_REPORT.md "Open"). |
| ViewTier | `await ViewTier.pace(who, wait_as)` | The `if not spend_ok: await next_frame` pair was written by hand 44 times. |
| HouseBuilder | `HouseBuilder.ahead_done(path, wait_as)`; `_ahead` holds Jobs tickets | land_use and roads read the private `_ahead` and polled the pool; `_ahead` kept an inline lambda in a static. |
| TownLife | `_gone` made public as `life_gone` | town_scenes called the private one 11 times. |
| terrain | `tiled_ready(path, fx, fy, edge, wait_as, lap)` | land_use and roadside each copied the poll-a-frame loop around `tiled_soon`. |

## Findings

Lines are on main 1e493418 (before the fix).

| file:line | One-off pattern | Owner it should use | Fixed (commit) or proposal |
|---|---|---|---|
| town_scenes.gd:674 `_on_worker` (6 callers) | Private worker helper: PerfTools.task, then polls `is_task_completed` a frame at a time | Jobs | Fixed: `Jobs.off`, results returned, not `out` arrays (03798179) |
| town_scenes.gd:659 `_off_lanes_paced` | Hand-written `spend_ok`/`next_frame` pair | ViewTier | Fixed: `ViewTier.pace` (03798179) |
| town_scenes.gd:640-670 `_off_lanes` / `_off_lanes_paced` | Sync and paced twins each copy the lane test | One core | Fixed: shared `_on_lane` (03798179) |
| town_scenes.gd:1112 `_stage_role` | SRP: grew a warm-up step; the anchor spec looked up three times in one function | Split | Fixed: `_anchor_ready`, spec read once (03798179) |
| town_scenes.gd:153, 166, 169 (+8 older) `TownLife()._gone` | Private reach across classes | TownLife public API | Fixed: `TownLife.life_gone` (03798179) |
| town_scenes.gd:530 / 704 `cover_people` / `open_spots` beside their `_off` forms | Two entry points for one job (they share every step; the one-frame form is used by two probes and a fallback in `_anchor`/`_stops`) | One path | Proposal P3 |
| nav_ground.gd:107 `warm` | Task id kept and polled by hand | Jobs | Fixed: `Jobs.off` (e1c2d4e3) |
| nav_ground.gd:61-100 `warm` | `spend_ok`/`next_frame` pair | ViewTier | Fixed: `ViewTier.pace` (e1c2d4e3) |
| nav_ground.gd:42 and :82 | `outlines()` and `warm()` each spell out when the kept town part holds | One test | Fixed: `_town_kept` (e1c2d4e3) |
| terrain.gd:1529 `_tiled_jobs`, :1579 `_exit_tree` | Private task tracking: `[task, out]` pairs, polled, waited, own exit wait | Jobs | Fixed: Jobs ticket; terrain's `_exit_tree` gone (70ac375d) |
| land_use.gd:371 `_ground_of`, roadside.gd:823 | Two copies of the poll-a-frame loop around `tiled_soon` | terrain (the tiled ground's owner) | Fixed: `terrain.tiled_ready` (70ac375d) |
| terrain.gd:1349, 1534, 1570 | The copy snapping `snappedf(clampf(f, 0.25, 64), 0.05)` written three times | One function | Fixed: `_tiled_snap` (70ac375d) |
| terrain.gd:263 `_uniform_names` | Ad-hoc dictionary cache, holding each Shader for good | Cache | Fixed: Cache "shader uniforms", keyed by instance id, `gone_id` (ec86231b) |
| terrain.gd:285 `_snow_towns`; roadside.gd:344 `_pace`; towns.gd:2756 `_pace_alone` | Hand-written pacing pairs | ViewTier | Fixed: `ViewTier.pace` (16bcfbc6) |
| land_use.gd:254, roads.gd:743 `HouseBuilder._ahead` | Private reach plus a pool poll | HouseBuilder / Jobs | Fixed: `HouseBuilder.ahead_done` (6557e041) |
| house_builder.gd:419-428 `_ahead` | An inline lambda kept in a static dict until its bake is taken (quit-crash class) | Jobs | Fixed: Jobs ticket with a bound named function (6557e041) |
| army_near.gd:39, gold_mines.gd:56, realm_chunks.gd:205, spacing.gd:49 | The same "time it when probing" branch copied into four `_process` bodies | PerfTools.timed | Fixed (a92a1f68) |
| perf_tools.gd:307 `_loose`; kept.gd:117 `_held[path] = make` | Lambdas held in statics until reaped; nothing reaped them at quit | Jobs (quit drain) | Fixed: drained in `Jobs._exit_tree` (d77377d3). Both still hold lambdas while in flight; that is safe now. |
| perf_tools.gd:276-289 `_ran` / `ran` | Two near-identical helpers | PerfTools | Left: they differ in the worker column's name (component vs tag); merging needs a signature change across Jobs. Low value. |
| fps_meter.gd:152 `_Count.STEP := 128` | Number in code | Data? | Left: it is the slice between budget checks, not a tuning knob; the budget itself is ViewTier's. |
| siege_camp.gd:90 `_on(pace)`, towns.gd `relight(root, pace)`, people_store.gd `remake(.., pace)` | Pacing passed in as a callable | (owner's own pace) | Fine: the caller's pace is ViewTier-backed; the callee doesn't invent its own. |
| army_field.gd:1286-1291 and `_ARROWS_MOST`, field_host.gd `_FOLLOW_TURN` (median) | "Read once" Data values hoisted into per-file statics (217 in 56 files) | Data | Settled, not a defect: see "Mac's questions" 1. Rule 7 added for the real risk (two fallbacks). |
| field_host.gd:42 `written`, army_field.gd:1455 `redressed`, forest.gd:636 `turn_writes`, terrain.gd:1531 `tiled_drawn_off/here` | Probe counters living in game scripts (43 such fields in ~20 files) | PerfTools (missing facility) | Proposal P1; rule 8 added (count may only fall). |
| 16 more scripts (roads, land3d, rivers, countryside, battle, town_store, realistic, people_store, ...) | The same task-id poll loop, older than these merges | Jobs.start/off | Proposal P2 (listed in rules_known.txt, pool-by-hand) |
| 21 scripts | The same hand-written pacing pair, older | ViewTier.pace | Proposal P2 (rules_known.txt, pace-by-hand) |

The median merge (field_host write-on-change, army_field redress-on-change, arrows through `Bulk.room`/`Bulk.send`,
vat_crowd onto `Bulk.room`) is otherwise clean: Bulk owns the room and the send, and the skips compare against what
was last written.

## Mac's questions, settled

1. **Hoisted `static var _X = Data.num(...)`: should Data own a cached read?** Data already caches: every
   `Data.num` is found once and kept (`_found`). What a hot loop still pays per call is building the key string and
   taking Data's lock, which is why the median fix hoisted them. A static read once is the cached read at zero cost,
   the same thing an engine `const` is, and Data stays the one source of the value. So no new owner. The real SSOT
   hole is different: the same key read in two places with two fallbacks (10 keys today, e.g. `people.seen_to` 18 vs
   22, `siege.band` 6 vs 8, `ground.beach.top` 0.02 vs 0.035). The moment the data file lacks the key, the two
   places disagree. scan.py rule 7 now fails if that count grows; P4 is to put those 10 keys in their data files and
   give each one read.
2. **Probe counters in game scripts: through PerfTools?** Yes, but it is a cross-system API change (43 fields, ~20
   scripts, their probes), so it's proposal P1. scan.py rule 8 stops new ones meanwhile.
3. **land_use reading `HouseBuilder._ahead`:** fixed (6557e041), roads.gd too.
4. **Private worker helpers vs Jobs:** fixed for every one in these merges (town_scenes, terrain, nav_ground,
   house_builder). The 16 older copies are P2.

## New mechanical rules

realm/tools/rules_check.sh (per-file known list `tools/rules_known.txt`, which only shrinks):

- **pool-by-hand:** no `WorkerThreadPool.add_task / add_group_task / is_task_completed / wait_for_task_completion /
  *group_task*` outside jobs.gd and perf_tools.gd. Use `Jobs.start` / `Jobs.off` (or Jobs.run/latest/group).
- **pace-by-hand:** no `if not ...spend_ok(..)` followed by `next_frame(..)` outside view_tier.gd. Use
  `await ViewTier.pace(who, wait_as)`.
- **private-reach:** no `Class._private` or `Class()._private` read or call across scripts (comments and Godot
  virtuals aside). Add a public function on the owner.
- **static-lambda:** no `static var` made from an inline `func(`. Use a named static function (Cache.held_none,
  gone_id, gone_first_id). One limit: a lambda on a continuation line isn't seen; the mechanics `quit` scenario still
  catches those at run time.

docs/review/system-map/scan.py (counts that may only fall):

- **rule 7, data_fallbacks (10):** a data key read with two different fallbacks.
- **rule 8, probe_counters (43):** an int a game script declares and bumps that a tools/ script reads.

`fps_meter.gd:walk-in-frame` came off rules_known.txt (H2 fixed it). rules_check still reports `danger.gd:339`
(cross-mind-write) and `shader_warm.gd:77` (one-drawer), both on main before these merges and untouched here.
scan.py rule 4 reads 160 global dictionaries against a known 158; that is main's count too (this branch adds none).

## Proposals for Mac (not done: each moves several systems onto an API)

- **P1, counters through PerfTools.** What: `PerfTools.counter(name) -> id` made once into a static, `bump(id, n)`
  an array add (as cheap as today's `+= 1`), `counted(name)` for probes. Moves: the 43 fields in rule 8 and the
  probes that read them (steady_writes, hidden, land_tiled, nav_quiet, roads_kept, fire_opening, anim_lod...).
  Risk: low, but it touches ~20 game scripts and ~15 probes; a probe reading the wrong name passes silently unless
  `counted` rejects unknown names. Verify: every probe passes unchanged in output. Do it?
- **P2, the older pool and pacing copies onto Jobs.start/off and ViewTier.pace.** 16 scripts poll the pool by hand
  (roads 359, land3d 166, rivers 56/70, countryside 381, battle 181, town_store 147/332, roadside 555, realistic,
  people_store, field_work, folk_tip, land_bake, mover, nav_world, realm_chunks, kept) and 21 pace by hand. Each is
  mechanical, same tags and wait names. Risk: mover.gd, nav_world.gd and realm_chunks.gd poll every frame from
  `_process`; their move goes onto `Ticket.done()` rather than `off`. Verify: mechanics, every probe, rules list
  shrinks to zero. Do it, in one sweep per owner?
- **P3, one path for open spots and coverage.** Drop the one-frame `open_spots` / `cover_people`; move
  square_open_probe, square_crowd_probe and the fallbacks in `_anchor` / `_stops` onto the `_off` forms. Risk: `_stops`
  is synchronous today and would become a coroutine. Do it?
- **P4, one fallback per data key.** Put the 10 keys in rule 7 into their data files (the value play uses now) and
  read each in one place. Risk: where the file lacks the key today, one of the two places changes behaviour; each
  needs Mac's pick (e.g. `people.seen_to` 18 or 22). Do it?
- **P5, the Jobs/PerfTools split.** Two owners hand out pool tasks today (Jobs.run/start/off and PerfTools.task/loose/
  group_task). PerfTools should only time; Jobs should own every task. Moves every PerfTools.task caller (~40).
  Bigger; worth it once P2 is in. Do it later?

## Checks (headless only, on the rebased branch)

- Every changed script parses: 0 SCRIPT ERROR (`--check-only` on each).
- `perf_gate.sh --mechanics-only` (GATE_OUT /tmp/goc-review/suite/gate): exit 0, `mechanics: 0 failures`, 0 SCRIPT
  ERROR, no abort; the `quit` scenario passes (23 caches from 17 scripts, terrain's new one among them); both bridge
  tests ok.
- Probes, all exit 0 with 0 SCRIPT ERROR: towns_arrival_probe 9/9 ok (its worker check now goes through Jobs.off,
  34d61b21; it called the removed private helper), land_tiled_probe `fails=0` (drawn_off 5, drawn_here 0, pixels
  identical, now on Jobs tickets), hidden_probe 0 failures, square_open_probe PASS, square_crowd_probe PASS,
  small_fixes_probe all ok, data_threads_probe 40 rounds done, steady_writes_probe 0 failures.
- rules_check.sh: only main's two older breaches (danger.gd:339, shader_warm.gd:77). scan.py: rules 7 and 8 at their
  known counts; rule 4 at 160 as on main.
- No drawn runs, no frame numbers (shared machine). Nothing here can change pixels: the same work, threads, budget
  names and wait names; the one timing difference is that a play-time field texture is now waited on by Jobs' reap or
  the next tiled_soon ask, whichever comes first, instead of only the ask.

## Commits (review/central, not pushed)

d77377d3 Jobs start/off + quit drains; e0ecc88a ViewTier.pace; 03798179 town_scenes; e1c2d4e3 nav_ground;
70ac375d terrain tiled tickets + tiled_ready; ec86231b terrain uniforms on Cache; 16bcfbc6 pacing onto ViewTier.pace;
6557e041 HouseBuilder tickets + ahead_done; a92a1f68 PerfTools.timed wrappers; b8c020d8 rules; 34d61b21 probe; plus
this doc.
