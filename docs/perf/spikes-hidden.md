# Spikes no one owned (family "hidden"), 2026-12-06

Branch `spike/hidden` (from main 3a11e2ae), not pushed. ISSUES rows H1-H7 (docs/perf/ISSUES.md).

**How this was done.** Gate r6 (`/tmp/goc-gate-r6`) showed where the time sat: the "after" phase (last node `_process`
to the draw call), the render thread's first draw after the loading card, fps_meter, and nodes_ms. A probe run of my
own was queued and then cancelled before it started (owner call 2026-12-06: no GPU or drawn runs on this shared
machine). The causes below come from reading the game code and the Godot 4.7.2 source it runs on
(`~/wednesday/goc-crash-godot/src`), and the proof is code-level plus a headless probe (`realm/tools/hidden_probe.gd`).
**There are no before/after frame numbers.** No drawn run was made, so no spike number has been re-measured.

## Violations

| file:line | practice broken | why it spiked | fix | commit | proof |
|---|---|---|---|---|---|
| realm/project.godot [threading] `low_priority_thread_ratio=1.0`; nav_world.gd:911 `most = max(nav.at_once, cores)` in play | GODOT_PRACTICES threads (S8, S23); G1, G8, G16 | Our tasks could fill every worker (Godot caps them at threads-1), and play kept 32 nav bakes out. Navigation's own region and map builds are high-priority (nav_map_3d.cpp:396, nav_region_3d.cpp:275). With no idle worker, `_notify_threads` round 2 hands a new task to a waiting thread, and the render pump waits in `WorkerThreadPool::yield` (rendering_server_default.cpp `_thread_loop`). `RenderingServer.sync` (main.cpp:5077) then waits for that task: unnamed "after" time (pan t=253 1,104 ms, battle roads.sync t=160 361 ms, ten more frames of 60-210 ms) | ratio 0.75 (on 2-4 threads the cap is unchanged); nav bakes in play capped at max(nav.at_once, cores/2) | 1c2c6d28 | probe: 32 threads, our tasks may use 24 and 7 stay free for engine tasks (was 31 and 0); nav bakes out 16 (was 32). The perf probe names any pool task the render thread runs (`rt.task:<tag>`) and splits the after phase (36c081d6) |
| fps_meter.gd `_drawn` (was :140-172) | G1, G5; RULES 5 | Every town root, every `people` node (tens of thousands in a battle) and every wood batch was tested in one frame every 2 s. This is the fps_meter=111/248 ms cost (both frames were in battles) | `_Count` walks the lists a slice at a time on `ViewTier.spend_ok(&"fps_meter")`; the line updates when the count ends | 87addac7 | probe: 30,000 people counted over 5 frames, with the same in-view count as a one-pass loop (23,669 = 23,669; G4) |
| world_cover.gd:26 + intro.gd `_is_ready` | G2, G15; first sight in play | `disable_3d` held for the whole build under the card, so the realm's first full draw (pipelines, shadow maps, first uploads) landed on the first play frame: rt_draw 492 ms (pan) and 567 ms (battle) at t=72.8, draws 10 to 1,845. The card's "steady" check also timed frames that drew nothing | Once the realm stands, `world_cover.draw_behind(true)` lets the opaque loading card (full-screen ColorRect) draw the realm behind itself, so the first draw happens behind the card and "steady" is judged on drawn frames. Turned off in `_end` | 6611c660 | code path: `_set_3d` keeps 3D off under every other cover. Not measured; see open items |
| terrain.gd set_season :193-206 (3 tweens per leaf material); forest.gd set_turn | G3, G6; S2 (tween/node churn) | On a season change every leaf material got three tweens, each stepped every frame of the settle. Each step regenerated both 4x4 turn textures (a GradientTexture2D image built on the CPU and replaced on the render thread through a deferred call) and rewrote colour and cut-out even when they didn't change | One tween drives every leaf and writes only the parts that change this season. `set_turn` regenerates a texture only when its 8-bit texel changes (GradientTexture2D rounds and clamps through `Color.get_r8`, the same as the comparison) | a427cd59 | probe: 601 settle steps, 154 texture regenerations (was 1,202), same final texel |
| terrain.gd set_season :173 `for node in towns: _snow_on(...)` | G3; RULES 5 | On the first snowfall every town's whole tree was walked (`find_children`) in one frame | `_snow_towns`: town by town on `spend_ok(&"terrain.snow")` + `PerfTools.next_frame`, and a newer call supersedes an older one. The snow fades in from 0, so a town reached a frame later looks the same | a427cd59 | code path |
| terrain.gd :211 `get_shader_uniform_list()` per impostor material per season | G6 (cache) | The list was allocated for every material on every season change | read once per shader (`_uniforms_of`) | a427cd59 | code path |
| main.gd:1325 `terrain.set_season` untimed | G19 | Season work was booked as unnamed | `PerfTools.timed("season", ...)`, `terrain.snow` | a427cd59 | code path |
| jobs.gd `_process` (result applies, loads, asset pump, reaps); realm_chunks.gd:195, army_near.gd:29, spacing.gd:39, gold_mines.gd:46 | G19 | Their time sat in nodes_ms with no name | `jobs.then:<tag>`, `jobs.loads`, `assets.pump`, `jobs.reap`, and each node's own name (probe only) | 36c081d6, 2d2b9181 | code path |
| the after phase and the render thread (probe) | G19 | Deferred calls, timers, tweens, the delete queue, navigation and `RenderingServer.sync` had no name | perf_after.gd: `after.deferred/timers/free/rs_sync/nav`, `gap.rt_draw`, `rt.task:<tag>`, and pipeline compiles and nodes freed in the census column | 36c081d6 | code path; it names things on the next drawn run |

roads.sync itself (roads.gd `sync`) already has a dirty signature, per-edge incremental lays and paced painting. Its
own cost in the 401 ms frame was 0.15 ms, and the rest was the after phase (H1). I found no violation in roads.sync.

## Proposals (not done; they need Mac's call)

- **H6 realm_chunks active list** (G5): `realm_chunks.gd _process` walks every chunk every frame to find the few in
  flight. An active list (chunks enter on want, leave at IDLE/DONE) changes the module's state handling. Files:
  realm_chunks.gd. Risk: a chunk missing from the list would never load. Needs a probe comparing it with the full walk.
- **H7 shader warm-up for season passes** (G15): shader_warm.gd draws flag sets but not snow as a `material_overlay`
  on vegetation batches (terrain.gd :221), snow_leaf as a `next_pass` (terrain.gd `_leaf_snow`), or the imported models'
  texture-feature variants. Files: shader_warm.gd. Risk: low, but proving it needs a drawn run with a cleared cache.
- **Leaf turn as a shader uniform**: the turn now writes only changed texels. Moving it to an instance or global uniform
  would remove the textures altogether, but that means replacing the StandardMaterial3D detail layer (a material
  rewrite). Not done.

## Open

- **No numbers.** None of the fixes has been measured (no drawn runs). Paired before/after gate runs (main 3a11e2ae vs
  this branch) are still owed, and so is a locked-season side-by-side shot for H3 and H4, which could in principle
  change pixels. By construction they should not: the card is opaque, the leaf values and texels match (probe), and
  the snow fades in from zero.
- **H1 trade-off.** In play, at most half the cores bake navigation at once, so on big machines nav chunks land
  somewhat later while a realm streams in. On machines with 8 or more threads, our pool tasks get 75% of the workers.
- **H3 trade-off.** The first full draw still happens, now behind the card, so it can still be one slow frame (the
  gate counts every frame). The card may also stay up longer if the drawn frames are not steady (capped by
  loading.most_s, 90 s).
- I committed nothing that I'd call a big rewrite. H2's `_Count` replaces one fps_meter function, and H4 changes how
  set_season drives its tweens without touching anything else's API.
