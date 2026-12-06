# Land family spikes: audit and fixes (spike/land)

The frames: `land_use`, `land.field` and `land.tex` (and `resume.land_use`) at 207-558 ms in gate run 6 (pan 77, 158,
240 s; battle 88, 158 s); `resume.land3d:layers` about 250 ms while loading (t about 46 s). Gate r6's costs put almost all
of `land.field` in `land.tex` (340 of 344 ms, 558 of 562 ms), with `tiled.build` in the same frames: the strip's ground
texture was drawn pixel by pixel on the main thread.

Method (Mac, 2026-12-06): no GPU measuring. The paired gate runs were cancelled before they took the lock. Proof is
code-level: headless parse checks, `perf_gate.sh --mechanics-only` (`mechanics: 0 failures`, 0 SCRIPT ERROR), and the
headless probe `realm/tools/land_tiled_probe.gd`. **No before/after frame numbers exist for these fixes.**
Checklists: docs/perf/GODOT_PRACTICES.md and docs/perf/GAME_PRACTICES.md (G1-G20).

## Violations

| # | file:line (main 3a11e2ae) | Practice broken | Why it spikes | Fix | Commit | Proof |
|---|---|---|---|---|---|---|
| 1 | terrain.gd:1338-1446 `tiled()` called by land_use.gd:316 | Main-thread work that belongs on a worker; G16, G1 | A town that grows in play lays strips whose length the bake never made. tiled() looked for the nearest kept length (none for short fields: range(1, floor(fy*0.2)+1) is empty below fy 5), then drew the image pixel by pixel (blits, FastNoiseLite edge for every pixel, mipmaps) in one frame. The bake can't hold it because the length depends on the town's growth. | tiled() split into `_tiled_found` (lookup), `static _tiled_image` (pixels and mipmaps, worker-safe, ground.json numbers read on the main thread) and `_tiled_made` (upload). The new `tiled_soon`/`tiled_drawing` start a WorkerThreadPool task and return the texture once it's done. Only `ImageTexture.create_from_image` runs on the main thread. land_use.gd `_ground_of` waits a frame at a time. tiled() is unchanged for other callers and the bake. | 9bfdda38 | Probe: 5 of 5 sizes deferred (null on the first call), `drawn_off=5 drawn_here=0`, pixels byte-identical to tiled() for every edge kind, mipmaps included (G4) |
| 2 | roadside.gd:818 (hamlet fields) | Same as 1; G16 | The same pixel drawing inside `resume.roadside:raise` (gate r6: 145 ms frames; battle 95.8 s at 205 ms) | `tiled_soon`, waiting a frame at a time | f84988fa | Same code path as 1 |
| 3 | land_use.gd:437 `_path_parts` -> house_builder.bake_path | Runtime bake at first sight; cold read on the main thread; G18, G16 | The first tile's `_batch` read the margin cover glTFs and then waited synchronously on meshoptimizer LODs (`_bake_lods` wait_for_task_completion). Gate r6 battle 76.3 s: land.batch 98 ms | `_warm_up` before the first tile: an Assets ticket (Jobs loader threads), `bake_ahead` one model a frame, LOD tasks waited on frame by frame. bake_path then only takes the finished bake. This is the pattern roads.gd uses for its verge bush. | 495094ca | Code path: `_process_timed` returns until `_warm == WARM_DONE` (land_use.gd:186), so no tile reaches `_batch` before its covers are made. |
| 4 | countryside.gd:722 `crop_mesh` `load(kept)` (from land_use `Fields.sow`) | Blocking load in play; G16 | The first field of each crop kind read the kept crop mesh on the main thread (land.sow 45-64 ms in r6's first fields) | Same `_warm_up` ticket reads every kept crop file on Jobs and holds it, so crop_mesh's `load()` finds it in the cache. Kinds with no kept file get `bake_ahead` as in 3. No change to countryside.gd. | 495094ca | As 3 |
| 5 | land_use.gd:122-126 + 441-453 `_take_up` | Bulk free and per-vertex work in one frame; G2, G1, G6 | A town that goes hungry or is sacked re-plans every tile it works in one sync. Each tile's `unpaint_field` walks every ground vertex under its strips, and its hedges, ground stands and node are freed, all in that sync's frame | The record leaves `_tiles` at once (fields_of and drawn stay correct). The node and soil go into `_up` and are cleared one tile at a time under `ViewTier.spend_ok`, all before any tile is laid again, so a strip's new soil is never unpainted (G4: same end state) | 495094ca | Code path: `_process_timed` drains `_up` first (land_use.gd `_take_up_some`). Not covered by a probe |
| 6 | land_use.gd:180 `Data.num("land_use","tiles_a_frame")` | Per-frame lookup | Small (a mutex and a string key every frame while tiles are queued) | `static var _TILES_A_FRAME` | 495094ca | - |
| 7 | land3d.gd:75 `land.assets.set_texture_list(list)` (resume.land3d:layers 246-252 ms) | Likely texture read-backs (render-thread sync); G18 | Probably Terrain3D building its texture arrays from each layer's image (get_image on 20 imported 2K textures). Not verified: Terrain3D's C++ isn't in the tree | **Not fixed.** Only probe laps added: `land3d.layers.take/list/material/drape`, so the next profile names the part. See proposal P1 | 021b9013 | - |
| 8 | land3d.gd:883 `_upload_soil` | Checked; no violation | 0.06-0.2 ms in r6: one deferred `update_maps(TYPE_CONTROL)` a frame for the edited regions only | none | - | - |

## Checked and left alone

- land_use `sync()` is already dirty-flagged by rows and towns (G6). `_lay` already lays a strip at a time on the
  budget (G1).
- `paint_field` / `unpaint_field` per-vertex Terrain3D writes (W12) cost under 1 ms a strip in r6. They stay on the
  main thread because Terrain3D's data is a live object.
- countryside.gd:581 (farmsteads) and town_life.gd:887 still call the synchronous `tiled()`. They aren't in r6's
  spike frames and are outside this family.

## Proposals for Mac (not done: bigger than a targeted fix)

- **P1, land layers (G18, W17):** feed Terrain3D its texture arrays prebuilt, or keep the layer images on the CPU, so
  `set_texture_list` doesn't read 20 textures back. Files: land3d.gd, tools/pack_ground.gd, possibly a Terrain3D
  patch. Risk: a third-party addon change. First confirm it with the new probe laps.
- **P2, fields at bake time (G18):** bake the starting towns' worked fields (decals, soil, hedges) with the land, the
  way town_ground.gd keeps the towns' worn ground. Play would then lay only tiles a town gains. Files: land_use.gd,
  tools/bake.gd, kept.gd. Risk: a new kept piece and its version bump.

## Scope note

None of the commits is a rewrite. The largest is 9bfdda38: terrain.gd's `tiled()` body split into four functions,
with the same pixels and the same callers. It adds two public functions (`tiled_soon`, `tiled_drawing`) to one system.
Mac may want to look at that one.

## Commits (spike/land, not pushed)

9bfdda38, 021b9013, f84988fa, 495094ca, 03d321e2, plus the docs commit.

## Look and play

- The field textures are byte-identical (probe), so a strip looks the same once laid. A strip that needs a new length
  now appears a few frames later: the strip and its soil, crops and hedges wait together, and strips already appeared
  one at a time on the budget. Nothing is drawn half-made.
- Old tiles taken up are cleared over a few frames before any new tile is laid, so old and new never overlap.
- The fields now start only once their cover and crop meshes are read (seconds into a new chronicle, under the loading
  work). No locked-season side-by-side shot was taken: that needs a drawn run, which Mac's rule ruled out. It should
  come with the batched render.

## Left open

- No paired timing exists, by Mac's rule. A drawn run on a quiet machine should confirm `land.tex` falls to the upload
  (expect a few ms) and that `tiled.upload` stays small (an up-to-2048 px RGBA8 texture with mipmaps).
- W17 (P1), and P2.
