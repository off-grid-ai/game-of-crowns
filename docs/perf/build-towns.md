# Build: towns (approved 6 Dec 2026, items 6, 7, 11, 12, 13)

Branch `build/towns` from main 99013177, not pushed. Method: game-dev-build (audit the area and its owners, design
note, build, verify). Everything proven headless and by counting; no frame numbers (shared machine).

## Summary

| Item | What | State |
|---|---|---|
| 12 | realm_chunks walks an active list, not every chunk a frame (H6) | built, 51c6e2ba |
| 7 | a town's colliders enter the space a bin at a time on the frame's budget (G13) | built, 01b5022c |
| 11 | a roadside site raised in play is built off the tree and joins whole | built, 46be0c50 |
| 13 | one path for the square (CENTRAL.md P3) | built, 1a312cb3 |
| 6 | townsfolk crowd updated only for the people who moved (M8) | **not built: needs mover.gd, which the battle build owns; design and question below** |

## Design note

### 12. realm_chunks active list (ISSUES H6, G5)
- **Before:** `_process` walked every chunk of a layer every frame (55 for the baked woods) to find the few in flight.
- **Design:** `_active` (cell -> true) holds the chunks with work to do: wanted and not standing, being read, made or
  joined, standing and no longer wanted. A chunk joins when its want changes (`_wanted`, every LOOK_EVERY frames, the
  look that already existed) or when its edits are saved (`_save_due`); it leaves once settled (`_settled`: idle and
  unwanted, standing and wanted, or standing unwanted until its edits are saved). The match body moved unchanged into
  `_step`.
- **Same behaviour:** the active chunks are walked in the layer's own order (`_order`, sorted per frame only when more
  than one is active), so `ViewTier.spend_ok(&"chunks")` hands its budget out exactly as the full walk did. A chunk left
  out of the list is one the full walk would do nothing to (case by case in `_settled`).
- **Owners:** ViewTier (unchanged), Jobs loader (unchanged). No new owner, no number.
- **Risk:** a chunk missing from the list never loads. The probe checks every frame that every chunk the full walk
  would act on is in the list.

### 7. A town's colliders over frames (G13; spikes-towns.md "Left open")
- **Before:** a root read on the frame's budget (`_tick`) was read piece by piece, but `_commit` then filled every
  changed bin in one call, so a whole town's colliders entered the Jolt space in one frame.
- **Design:** `_commit(rec, budgeted)`: on `_tick`'s budgeted read, the first bin always, the rest while
  `ViewTier.spend_ok(&"ground")`; the bins left stay in `rec.refill` and the root stays in `_dirty`, so the next tick
  carries on. An ask over the root (`_fresh`, unbudgeted) commits the rest at once before answering, as it already did
  for a read in progress; the navigation already waits on a root in `_dirty` (`nav_world._ground_busy`), so no chunk
  is rebaked against a half-committed town. Lifted shapes (`_doomed`) are freed only once no root has bins waiting
  (`_commits_waiting`, a counter: scan.py rule 4 stays at main's 160 dictionaries), so a shape still held by a waiting
  bin is never freed under it (the per-shape compound rebuild T22 removed).
- **Owners:** ViewTier's pot, Ground's existing dirty/ask machinery. No new owner.
- **Risk:** an ask between frames must see its area committed. The probe asks over a waiting bin and finds the piece.

### 11. Roadside sites built off the tree (G16; spikes-towns.md "Left open")
- **Before:** `_raise` added the site's node to the sites first, then made its pieces a frame at a time: a hamlet raised
  in play showed cottage by cottage, field by field, and its small props (bulk) popped in one by one.
- **Design:** the site is built under a node outside the tree (`_building`), still a piece at a time on the budget, and
  `_join` puts it under the sites in one frame and draws its small props in bulk from what `_piece` noted in `_did.bulk`
  (the list a read-back site already replays; both now go through one `_bulk`). `Ground.stands` still reads it after it
  joins. A site still building when the roadside is freed goes with it (`NOTIFICATION_PREDELETE`). Applied to every site
  `_raise` builds (hamlets, inns, bridges, fords...), since they share the one path; a read-back site (`_read_site`, the
  normal load) is unchanged.
- **Owners:** ViewTier (`_pace`, unchanged), Bulk (one `_bulk` for raise and read-back).
- **Risk:** something made while building that needs the tree. Checked: `_piece`, `_fade`, `_smoke`, `fire.hearth`,
  `_sign`/`CameraRig.sign_over` (reads local transforms and mesh boxes), `terrain.paint`, `Countryside.sow/mark_field`
  all work on local transforms; the probe's node trees match main's exactly.

### 13. One path for the square (CENTRAL.md P3)
- **Before:** `open_spots` / `cover_people` (and their `_off_lanes`) ran beside `open_spots_off` / `cover_people_off`,
  used by two probes and by the fallbacks in `_open` / `_stops` (an anchor asked before `_anchor_ready` made its spots).
- **Design:** the one-frame forms and `_off_lanes` are gone. `_open` and `_stops` fall back on `_ready_open`, the very
  path `_anchor_ready` takes, so they became coroutines; `_anchor` awaits them, and its one caller `_stage_role` awaits
  `_anchor`. Callers checked: `_stage_role` (the only one in scripts/); `tools/square_probe.gd` calls `_anchor` without
  await for anchors that never wait (passes unchanged); square_open_probe and towns_arrival_probe moved onto the `_off`
  forms (towns_arrival compares them against their own steps run in a row on the main thread, which is what the retired
  forms did).
- **Owners:** Jobs.off and ViewTier.pace, as the `_off` forms already used.

### 6. Crowd updated only for who moved (M8): not built, needs a call
`vat_crowd.flush` reads every crowd member's skeleton transform each frame to find who moved. The approved design is
"the Mover tells the crowd who moved". Two things stop me building it inside my scope:
1. **mover.gd belongs to the battle build** (/tmp/goc-owners/battle.txt: it is adding the crowd mode, B6).
2. **The Mover is not the only writer of a townsman's transform.** Facings are set outside it in npc_mind.gd (including
   a tween, :315), villagers.gd :591, town_life.gd, town_scenes.gd, scenes.gd, castle_folk.gd. A moved-set fed only by
   the Mover would leave those turns undrawn in the crowd, a visible change. Godot's own transform notifications can't
   stand in: they reach only the node's own script (bodies are glTF scenes with none) and arrive after `_process`, a
   frame after `flush` (anim_lod runs at priority 100), so placement would no longer be identical.

The way to do it: after the battle build merges, (a) the Mover keeps a moved set (`_put`, `_town_step`, the turns in
`_steer_step`/`_drive`/`_walk`) and (b) the facing writers above set a body's facing through one Mover call (e.g.
`Mover.of(body).face(yaw)`), as CLAUDE.md "one way to move" already asks; then `flush` reads only the moved set, with
its pace window kept per man as now (still a scalar pass, no node reads). Files: mover.gd, vat_crowd.gd, npc_mind.gd,
villagers.gd, town_life.gd, town_scenes.gd, scenes.gd, castle_folk.gd. Proof: a probe comparing the crowd's buffers
from both paths per frame through walks, turns and tweens.
**Question: build M8 that way once build/battle is merged (it touches ~8 scripts, routing facings through the Mover)?**

## What was built

| file:line | Practice | Change | Owner | Commit | Proof |
|---|---|---|---|---|---|
| realm_chunks.gd:45, 222-252, 308, 401, 408 | G5 active list | `_active`, `_in_order`, `_stir`, `_settled`, `_step` | ViewTier (unchanged) | 51c6e2ba | chunks_active_probe |
| ground.gd:871, 1193-1234, 1529 | G13, G1 | `_commit(rec, budgeted)`, `_waiting_commit`, doomed freed once none wait | ViewTier | 01b5022c | ground_commit_probe |
| roadside.gd:429, 466, 503-519, 595, `_piece` | G16 | built off the tree, `_join` whole with its bulk props, one `_bulk` | ViewTier, Bulk | 46be0c50 | roadside_whole_probe |
| town_scenes.gd:428-430, 509, 537, 685, 851, 1092 | one path (rule 2) | one-frame forms gone; fallbacks await `_ready_open` | Jobs, ViewTier | 1a312cb3 | square_one_path_probe, square_open_probe, towns_arrival_probe |

## Proof (headless, counts; before = main 99013177, after = build/towns)

| Probe (new unless noted) | Before | After | Same result |
|---|---|---|---|
| chunks_active_probe (baked woods, lens over 4 stops) | 55 chunks walked a frame (3795 in 69 frames) | 1.4 a frame (97); none with work ever missing from the list; walked in layer order | chunks standing at every stop identical (same md5 per stop) |
| ground_commit_probe (64 pieces, 25 bins, small pot) | 25 bins entered or changed in one frame | at most 2 a frame, over 49 frames; an ask over a waiting bin sees its piece and commits the rest | bins and shapes equal a twin read whole in one ask; signature 4fbc6665... on both |
| roadside_whole_probe (83 planned sites raised, small pot) | 27 sites came into the tree over up to 7 frames; 33 drew bulk props over up to 10 | every site in 1 frame, its props in the same frame | records b8ef9879..., node trees b6dd77f8... (320 nodes), bulk 7ccb5551...: identical, and per site |
| square_one_path_probe | one-frame forms present | none left; the anchors' caller awaits them | open spots, cover, open / covering / stops anchors asked cold: identical lines |
| square_open_probe (moved onto `_off`) | PASS | PASS (14 spots, 23 laid, free stretch 14 m2 of 509, budget 3 gives 3) | |
| towns_arrival_probe (moved onto `_off`) | 9/9 | 9/9, `_off` == its steps in one frame | |
| square_probe (calls `_anchor`) | pass | pass | |

Writes, nodes, colliders: the roadside tree ends with the same 320 nodes; the ground ends with the same 25 bins and
shapes; the realm the same chunks. Nothing new runs per frame; per-frame work only fell (the chunk walk) or was spread
(collider commits, a site's arrival).

Checks:
- Every changed script and probe parses: 0 SCRIPT ERROR (`--check-only` each).
- `perf_gate.sh --mechanics-only` (GATE_OUT /tmp/goc-towns/gate2): exit 0, `mechanics: 0 failures`, 0 SCRIPT ERROR,
  both bridge tests ok.
- Related existing probes, 16 of them, run on main (a worktree at 99013177) and on this branch (logs in
  /tmp/goc-towns/suite_main, suite_branch, tg):
  - **Pass on both:** ground_layers, ground_truth, nav_quiet, land_tiled, roadside_life, square_crowd, town_nodes,
    hidden, small_fixes, steady_writes and data_threads.
  - **Fail on both, the same way (pre-existing on main):**
    - occupancy_probe: the same 5 checks fail, with the same counts (872/20000, 90/1000, 368/8000) plus two timings.
    - ground_jobs_probe: one timing check fails, "main thread's share of the read" (76% on main, 94% here, on a busy
      machine).
    - town_steps_probe: "no frame over 20 ms" fails (worst 222 ms on main, 243 ms here), then the probe aborts at quit.
    - roadside_probe: the plan is called off the tree in `_init` (PerfTools.next_frame on a null tree,
      roadside_plan.gd:34), so it raises no sites. The output lines are the same on both.
    - town_ground_probe: run drawn as its header asks (`flock /tmp/goc-gpu.lock`, DISPLAY=:99). All 38 TOWN GROUND
      lines are the same on both trees except timings, including the same texel differences in every case (554, 507,
      7, 398); both exit 134 at quit. Run headless, main crashes after its first case.
  - The probe-local SCRIPT ERRORs in ground_truth (1) and nav_quiet (102, nav_world `_water_of`/`_split`) are on main
    too, in the same counts.
- `rules_check.sh` (zsh): only main's danger.gd:339 and shader_warm.gd:77, plus asset-exists lines for
  assets/armies/knight.bak, a stray untracked folder in other worktrees, not in this one. `scan.py --check`: rule 4 at
  160 global dictionaries, as on main (its known list says 158 on both).

## Shots

None taken. Nothing here changes a settled frame: the same chunks stand, the same colliders (invisible), the same
square spots, and every roadside site ends with the same nodes, transforms and bulk props (signatures above). The one
visible difference is while a site is being raised in play (a road laid in the reign; the normal load reads sites back
whole and is unchanged): it now appears whole instead of piece by piece, which is the change Mac approved. A town shot
summer and winter before and after would be the same picture, so I left the GPU to the supervisor's batched render
(CLAUDE.md "build everything, then render everything once"); a site-arrival film would be the only shot that differs.

## Found along the way (not mine, pre-existing on main)

- **The full realm's headless build crashes on main.** `tools/roads_order_probe.gd` aborts (signal 11) after "roads
  laid", with `ERROR: /root: The caller thread can't call the function propagate_notification()`: a worker thread
  touching the scene tree during the countryside/roadside standing. So roads_order_probe does not pass on main today;
  roadside_whole_probe uses a stand-in land for that reason.
- **chunks_active_probe exits 134 at quit, on main and on this branch alike,** after its verdict ("0 failures"):
  headless, chunks made on workers log `Initializing already initialized RID` / `Attempting to initialize the wrong
  RID` (the dummy renderer's RID owners raced by realm_chunks `_make` instantiating on several workers at once), and the
  teardown aborts. Worth a look by whoever owns the crash list: in play the same `_make` runs on workers too.

- **Probes failing on main today** (see Checks): occupancy, ground_jobs, town_steps, roadside_probe (it calls the plan
  from `_init`, off the tree) and town_ground (texels differ in every case). None of these comes from this branch.

## Left open

- Item 6 (M8): the question above.
- Probes reading private state: the new probes read `_active`, `Ground._roots` and `Bulk._owned` (tools only, as the
  existing probes do).
