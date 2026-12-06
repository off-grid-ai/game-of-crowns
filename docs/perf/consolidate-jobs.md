# Consolidation: the worker pool and pacing moved onto Jobs and ViewTier (CENTRAL.md P2, P5), 2026-12-06

This is branch `build/jobs`, rebased onto main b48e95dd (the towns merge). It is not pushed. main has since moved on
to f70d944a (the tooling merge), so rebase again before merging. The scope is docs/review/CENTRAL.md P2 (the older
hand-written pool and pacing copies) and P5 (Jobs hands out every pool task, PerfTools only times them).

The rule was "behaviour identical": the same work on the same threads, the same budget names, wait names, task tags
and descriptions, in the same order. I skipped files the build agents had claimed in /tmp/goc-owners/*.txt. Some were
claimed after I had already edited them: ground's list grew to countryside, kept, land3d, land_use, roads, terrain,
town_life and towns, and looks claimed forest. I took those edits back out of the branch and kept them as patches
(see "After the builds").

## Commits

| Commit | Proposal | Owner | What |
|---|---|---|---|
| e331b001 | P2, pacing | ViewTier | 13 scripts' hand-written `spend_ok` / `next_frame` pairs moved onto `ViewTier.pace`. pace now returns whether it waited, and takes `again` for the `while` form |
| a4e9c944 | P2, pool | Jobs | 9 scripts' poll loops on a task id moved onto `Jobs.off` (coroutines) or a `Jobs.start` ticket (pollers). `Jobs.start_group` added for group tasks |
| d4914e96 | P5 | Jobs | Jobs hands out its own pool tasks (no more `_PT.task` / `_PT.group_task`). nav_world's four `PerfTools.loose` calls became `Jobs.start` tickets that are dropped. New rule `pool-via-perftools` |
| 2c921c0e | P2, P5 | Jobs, ViewTier | realm_chunks and town_scenes, freed by the towns merge: MAKING polls a ticket's `done()`; the pacing pairs and `_paced` moved onto `pace` |
| 40c829dd | P2 | | forest.gd back to main's version: the looks build claimed it after the pacing sweep |

## What was added to the owners (small and commented, no new owner)

| Owner | Added | Why |
|---|---|---|
| ViewTier.pace | Returns `bool` (whether it waited) and takes `again := false` | **The return value:** many pairs ran a check only after a wait (`if not spend_ok: await ..; if gone: return`), and `if await ViewTier.pace(..):` keeps that exactly. **`again`:** several pairs were `while not spend_ok: await`, which asks the pot again on the frame it resumes, so that frame's turn starts at the resume. `again` keeps that; a plain pace would have started the turn one step later. Existing callers are unchanged (the return value is ignored) |
| Jobs.start_group | `start_group(what, work_each, count, tasks, desc) -> Ticket`. A Ticket now knows whether its id is a group's | Group tasks (land_bake's rows, and roads' routing once ground is done) are polled as one ticket |
| Jobs (P5) | `start` and `start_group` hand tasks to `WorkerThreadPool` themselves. Their worker time goes to `PerfTools.ran(what)` | Only Jobs hands the pool tasks now. For every name in use, `ran(what)` is the same tally as PerfTools' `_ran(what)`: `component_of` maps none of them to another name |

## What moved

Line numbers are on main 99013177.

| file:line | Before | Now | Commit |
|---|---|---|---|
| view_tier.gd:159 | `pace(who, wait_as) -> void` | `pace(who, wait_as, again := false) -> bool` | e331b001 |
| castle_life.gd:293, decisions_world.gd:291, main.gd:1262, roadside_plan.gd:33 | `if not spend_ok` pair | `await ViewTier.pace(..)` | e331b001 |
| fire.gd:775; scene_kinds/battle.gd:248, 262, 281; scene_kinds/siege.gd:340 | `while not spend_ok` | `await ViewTier.pace(.., true)` | e331b001 |
| rivers.gd:77 | pair | `await ViewTier.pace(&"rivers", &"rivers")` | e331b001 |
| scene_kinds/convoy.gd:79, villagers.gd:396 | pair, then a check after the wait | `if await ViewTier.pace(..):` + the check | e331b001 |
| scene_kinds/refugees.gd:42 | `if i > 0 and not spend_ok` + check | `if i > 0 and await ViewTier.pace(..):` (short-circuits as before; checked headless) | e331b001 |
| scenes.gd:130 | `while not assets_in() or not _kind_ready() or not spend_ok` | The same order: files and class first (a plain wait), then `pace`; after a pace wait the loop checks everything again | e331b001 |
| town_scenes.gd:152, 165 (b48e95dd) | pair + `life_gone` check | `if await ViewTier.pace(..):` + check | 2c921c0e |
| town_scenes.gd `_paced` | `if spend_ok: return true; await next_frame(at); return not gone` | `if not await ViewTier.pace(&"town_scenes", at): return true; return not gone` | 2c921c0e |
| rivers.gd:53-58, 67-72 | `PerfTools.task`, then a poll, then a wait | `await Jobs.off("rivers", .., &"rivers")` | a4e9c944 |
| scene_kinds/battle.gd:179-183 | raw `WorkerThreadPool.add_task` + poll | `await Jobs.off("battle", .., "battle field plan", &"battle:plan")` | a4e9c944 |
| town_store.gd:145-149 | task, then a poll on `tree.process_frame` | `await Jobs.off("town_store", ..)`; a pack that fails still gives FAILED | a4e9c944 |
| town_store.gd:330-334, 346; people_store.gd:287-289, 303 | task id kept in `_making`, polled | ticket kept in `_making`, `done()`; the ticket holds the scene past the wait | a4e9c944 |
| realistic.gd:511-514, 533-534, 578, 658, 672-673 | `"task"` id, -1 for none | a ticket, or null; `done()` / `wait()` | a4e9c944 |
| field_work.gd:81-83, 231, 262; folk_tip.gd:71-73, 188, 227 | `_task` id polled in `_process`, waited on in `_exit_tree` | a ticket: `done()`, and `wait()` at exit | a4e9c944 |
| land_bake.gd:86-138 | a task, a group task and a write task, each polled; `idle()` | three tickets (`start_group` for the rows) | a4e9c944 |
| nav_world.gd:881-895 | `_reign_writing` id: checked, never waited on | a ticket: `done()` waits on it, and Jobs reaps it | a4e9c944 |
| realm_chunks.gd MAKING, `_exit_tree` (b48e95dd :187, 277-283) | `PerfTools.task` id polled from `_process`; `ch["scene"]` held past the wait | a `Jobs.start` ticket, `done()` / `wait()`. The ticket holds the scene past the wait, so `ch["scene"]` goes | 2c921c0e |
| jobs.gd `start` / `start_group` | went through `PerfTools.task` / `group_task` | call `WorkerThreadPool` directly, timed through `PerfTools.ran` | d4914e96 |
| nav_world.gd:201, 221, 965, 1199 | `PerfTools.loose` | `Jobs.start(..)` with the ticket dropped. Jobs reaps it once done, at the same point in the frame as `reap_loose`, and at quit | d4914e96 |
| tools/rules_check.sh | | New rule `pool-via-perftools`: no `PerfTools.task / loose / group_task` outside perf_tools.gd | d4914e96 |

What changes, all of it outside play:
- **battle's field plan:** it was a raw `add_task`. Its worker time is now tallied as "battle" in the probe's worker
  column (the description is unchanged).
- **town_store's pack:** it waited on `tree.process_frame` and now waits through `PerfTools.next_frame`. In play this
  is the same wait. When probing, its resumes are named `town_store.worker`.
- **nav_world's reign pack:** its task is now waited on (the pool's rule: every task is waited on). Before, it was
  checked but never freed.
- **Quit:** Jobs waits on every moved task as the game quits (`Jobs._exit_tree`).

## Proof

All of it is headless. It ran in two scratch copies with the shared art and import cache linked
(tools/link_assets.sh): main b48e95dd and the branch. Both copies lack `native/goc_native.gdextension` and the bridge
checkout, and the shared bake is older than both, so some probes build pieces in play or fail the same way on both
sides.

| Check | main b48e95dd | build/jobs |
|---|---|---|
| Parse (`--check-only`, every changed script) | | 22 of 22 ok, 0 SCRIPT ERROR |
| `perf_gate.sh --mechanics-only` | rc 0, `mechanics: 0 failures`, 0 SCRIPT ERROR | rc 0, `mechanics: 0 failures`, 0 SCRIPT ERROR; quit scenario PASS (23 caches from 17 scripts) |
| rules_check.sh | danger.gd:339, shader_warm.gd:77 (older) | the same two, nothing new |
| All 179 tools/*_probe.gd, one run each | exit 0: 103, 1: 49, 124: 8, 134: 14, 2: 5 | exit 0: 103, 1: 54, 124: 7, 134: 10, 2: 5 |
| chunks_active_probe | 134 (aborts at quit) | 134, same output |
| ground_commit_probe | 0 | 0 |
| jobs_probe, land_tiled_probe | | PASS; `fails=0` |

**Exit codes.** Every probe whose exit code changed has the same verdict lines on both sides. On main, fieldwork,
river_surface, roads_read_frame, town_steps and town_build exited 134: the heap abort at quit (`double free or
corruption`, 7 probes on main, 5 on the branch, and the branch's 5 are a subset of main's). On the branch they exit 1
with the same FAILs. anim_lod_arrival and land_use passed on both; main aborted or timed out after printing the pass.

**Crashes.** flag_pole, kept_load and load_builds crashed on the branch with signal 11, right after
"BUILT forest", when a worker calls `propagate_notification` on /root. This is the open ISSUES T18. main crashed the
same way at the same point in town_build_probe. To check that the rate hadn't risen, I ran those five probes three
times on each side:
- flag_pole and town_build ran the same on both sides (no crash);
- kept_load and load_builds timed out on both;
- presence_cost aborted at quit 2 of 3 times on main and 0 of 3 on the branch;
- the T18 crash didn't come back in any of the 30 runs.

**Noise.** occupancy (timing checks on a loaded machine), dressing (which props were turned away) and scene_kinds
(main's famine and siege staged too few; the branch passed) differ from run to run.

**Pixels.** No drawn runs. Nothing here can change pixels: the same work runs on the same threads, under the same
budget and wait names.

## Rule counts

| Count | main | build/jobs |
|---|---|---|
| rules_known.txt pool-by-hand | 16 | 6 (countryside, kept, land3d, mover, roads, roadside: all owned by builds) |
| rules_known.txt pace-by-hand | 21 | 8 (army_field, countryside, forest, land_use, roads, terrain, town_life, towns: all owned) |
| rules_known.txt pool-via-perftools (new rule) | (calls in 7 files) | 6 (the same six owned files as pool-by-hand) |
| scan.py rule 6, own threads/pool tasks outside jobs.gd and perf_tools.gd | 2 | 1 |
| scan.py rules 4, 5, 7, 8 | 160, 74, 7, 43 | 160, 74, 7, 43 |

In the worktree, rules_check also lists asset-exists for every art file. The worktree has no art: the art is
untracked and lives in the shared tree. The linked scratch copy doesn't report it.

## After the builds (skipped because the build agents own these files)

Patches for the moves I had already made in files claimed during the work are in /tmp/goc-jobs-t/after-builds/:
- p2-pace-owned.patch and p2-pool-owned.patch, against 99013177;
- forest-pace.patch, against b48e95dd.

The moves are mechanical. Expect small conflicts after the builds merge.

| File (owner) | Still needs |
|---|---|
| army_field.gd:483 (battle) | `await ViewTier.pace(&"battle", &"battle:cells", true)` |
| mover.gd:234-245 (battle) | `_batch_task` is polled from `_process`. It becomes a `Jobs.start("mover", .., "routes")` ticket, polled with `done()` |
| forest.gd:377, 818 (looks) | `await ViewTier.pace(&"woods", &"woods")` and `await ViewTier.pace(&"lanes", &"forest:lanes")` |
| roadside.gd:553-556 (ground) | `await Jobs.off("roadside", .., "roadside " + file, <its wait name>)` |
| countryside.gd:380-383, 495, 1057, 1116 (ground) | `Jobs.off` for the farms read; three pace moves |
| kept.gd:82, 110, 116, 192, 206-207 (ground) | `_writing` holds tickets. `_held` can go: the ticket holds the file, or make(), past its wait |
| land3d.gd:165-168 (ground) | `control = await Jobs.off("land3d", .., "", &"land3d:140")` |
| land_use.gd:294 (ground) | `if i > 0 and await ViewTier.pace(&"land_use", &"land_use"):` |
| roads.gd:358-361, 535-545, and pacing at 384-710 (ground) | `Jobs.off` for the painting; `Jobs.start_group` for the routing (`_routing` becomes a ticket); eight pace moves |
| terrain.gd:1144, 1148 (ground) | two `await ViewTier.pace(&"woods", &"terrain:woods")` |
| town_life.gd:293, 602, 612 (ground) | `if await ViewTier.pace(..): now = ..`, and two plain pace calls |
| towns.gd:323, 510, 2750 (ground) | two `if await ViewTier.pace(..):` with their checks, and one plain call |
| perf_tools.gd (ground; tooling has merged) | P5's last step, once the callers above are on Jobs. **First,** delete `task`, `loose`, `group_task`, `_loose` (and `_ran` if nothing uses it). **Second,** its perf.log writer (`_flush_log`) is its own pool task: move it onto a `Jobs.start` ticket so PerfTools hands out none. **Then** `reap_loose` has nothing to reap, Jobs' `_process` and `_exit_tree` stop calling it, and rules_check's pool-by-hand exemption drops perf_tools.gd |

Once those land, rules_known.txt loses every pool-by-hand, pace-by-hand and pool-via-perftools line.

## Open

- **T18 (ISSUES):** a worker calls `propagate_notification` on /root during the woods' build when the bake is stale.
  It crashes probes at random on main and on this branch. It is outside this scope, but it is the one crash the
  probe runs hit.
- **Heap abort at quit:** 7 probes on main exit 134 with `double free or corruption` after their last line (5 on the
  branch, a subset of main's). The mechanics quit scenario passes on both, so whatever still frees at quit there is
  not a cache lambda. It is worth a crash trace (game-dev-debug).
- **Rebase:** main moved to f70d944a (the tooling merge) after this branch was rebased. Rebase once more before the
  merge.
