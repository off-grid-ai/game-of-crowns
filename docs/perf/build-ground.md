# Build: ground (W2 decals into the land; fields at bake; prebuilt land textures)

Branch `build/ground` from main 99013177. Approved by Mac on 6 Dec 2026 (items 1, 8, 9 of the proposal list).
Method: game-dev-build. Proof is headless counts; drawn runs only for shots, one at a time under
`flock /tmp/goc-gpu.lock`. No frame-time numbers are claimed (shared machine).

## Design note

### What the player sees

Every road stretch and its verge, every town street, square, court and footpath, every field strip (land_use's
worked fields, the farmsteads', the hamlets') is painted ground: a texture laid on the land, following every rise.
Until now each was a Godot `Decal`. The bake's kept scenes alone hold **7,975 ground Decals** (146 scenes: towns,
roads' paintings, hamlets, farms; census below), and land_use lays its fields live on top. Forward+ looks every
decal up per pixel of every frame inside its cluster (GODOT S3), measured at 2-3 ms GPU in towns (MEDIAN.md #1).

### Why not "control and colour maps at bake" (the proposal's words)

The land's maps are one texel per vertex: 0.25 units (`land_per_unit` 4). The paint is far finer: footpaths are
0.14 units wide (towns.gd:2978), tracks 0.34 (towns.gd:2892), and the decal textures carry 50-100 texels a unit
(TILED_MOST 2048 over a strip). The camera comes to 6 units (camera_rig.gd `floor`). A road edge in the control map
would be a 0.25-unit staircase and a footpath would vanish, so "look identical" rules it out. A bake-time colour
texture at the decals' density over the realm (224 x 352 units) would be 14k x 22k texels, gigabytes.

### What was built instead (same owner: the terrain / Land3D paint path)

The studio answer to exactly this (UE's runtime virtual texture, Far Cry's adaptive virtual texture for roads and
decals): the stamps are drawn into a small clipmap round the camera, and the land's own shader reads it.

- **paint_stamp.gd** (new, `extends Decal`): what `terrain.paint()` now makes. It is the same record every caller
  already knows (texture_albedo, modulate, albedo_mix, sorting_offset, size, distance fade, metas), so the 20 call
  sites and every `find_children("*", "Decal")` keep working, but no camera ever draws it (`layers = 0`, which the
  scene cull checks first: renderer_scene_cull.cpp:2930). In the tree it hands itself to the painter.
- **ground_paint.gd** (new, made by land3d.gd with the land's shader): three SubViewports (2048 px each, ground.json
  `paint.levels`) drawing one shared canvas. The finest spans 1.6 x the camera's height over the land (7 to 24 units),
  the middle 6.4 x (28 to 96), the widest 400, in steps of 2^(1/4) so an easing zoom does not redraw every frame: the
  finest level's texels stay about as fine as the screen's pixels at every zoom (250 a unit at the nearest), as the
  decals sampled their own textures. One canvas item a stamp: its own texture, place,
  tint and mix. The canvas shader blends premultiplied in linear colour (use_hdr_2d) and fades each stamp by the
  camera's distance from its centre with Godot's own decal formula (texture_storage.cpp: smoothstep over
  begin/length). Snow thins every stamp's mix by one uniform (`terrain.paint_snow`). A level is drawn again only when
  the camera moves 0.25 units, a stamp changes, or the snow does; a still camera draws nothing. New stamps are drawn
  on the frame budget (`ViewTier.spend_ok(&"ground_paint")`), timed as `ground_paint`.
- **land3d.gd** `PAINT_UNIFORMS`/`PAINT_ALBEDO`: the land reads the finest level that holds the point (each blends
  into the next over its last 8%) and lays it over everything else it drew, `ALBEDO * (1 - a) + rgb`, which is the
  decals' `mix(albedo, rgb, a)` one after another (proved below). It is the last change to ALBEDO, after scars,
  snow, the atlas and the houses' wash, where Godot laid decals (after the material). The steep-ground fade
  (`paint.normal_fade` 0.4) is Godot's `smoothstep(normal_fade, 1, n.y * 0.5 + 0.5)` on the land's own normal, the
  one decals read.
- Callers that change a laid stamp say so: countryside.gd `_ground_season` (the season's field tints) and
  town_life.gd `_fields` (a hungry town's fields). Hide, show, free and move are caught by the stamp itself.
- roads.gd no longer reaches into `terrain._painted` for snow; terrain.gd's per-decal snow walk (`paint_snow`,
  `_snow_one`) is gone.
- kept.json 26 -> 27: the kept towns, roads' paintings, hamlets and farms hold stamps now. Rebaked.

Checklist (game-dev-build): per frame, one distance check; work on change only (G5, G6). Bursts (a town read back:
~1,000 stamps) on the shared budget (G1). No threads: canvas items are RenderingServer work, main thread (G16).
Detail by distance: the clipmap levels, sized by zoom. Rendering: no decals, no transparency pass on the land; three
2048^2 RGBA16F targets (96 MB) redrawn only on movement (G11-G14). Per-stamp data rides the quad's vertices (CUSTOM0/1),
not instance uniforms: 16 global-buffer slots an item overflowed at a town's thousands. Numbers in ground.json `paint` (G19).

## Built

| file:line | owner | what | commit | proof |
|---|---|---|---|---|
| realm/scripts/paint_stamp.gd (new) | terrain paint path | `terrain.paint()` makes a stamp: a Decal record no camera draws (`layers = 0`), handed to the painter on enter/exit/visibility/transform | 4fda23d0 | probe: 600 of 600 stamps layers 0 |
| realm/scripts/ground_paint.gd (new) | Land3D paint path | the painter: three clipmap levels, one canvas item a stamp, Godot's decal fade, snow, frame budget | 4fda23d0, 3657b6dd, 0d29ff46 | probe: painted on budget, hide/show/free/change followed |
| realm/scripts/land3d.gd `PAINT_UNIFORMS`, `PAINT_ALBEDO`, build | Land3D | the land reads the levels last in ALBEDO; makes the painter with the land's height | 4fda23d0, 0d29ff46 | probe: mix equals sequential decals (2,000 random stacks); shader order checked |
| realm/scripts/terrain.gd `paint`, `paint_snow` | terrain | stamps instead of Decals; one snow uniform instead of a walk over every decal | 4fda23d0 | shots (winter) |
| realm/scripts/roads.gd, countryside.gd, town_life.gd | roads / fields | no reach into `terrain._painted`; season and hunger tints say `changed()` | 4fda23d0 | probes: roads_probe, farm_set |
| realm/data/ground.json `paint`, realm/data/kept.json 26 -> 27 | data | levels, zoom steps, step, lead, snap, edge; kept scenes rebaked with stamps | 4fda23d0, 0d29ff46 | bake check passed (734 s) |
| realm/tools/ground_paint_probe.gd (new) | probe | the item's own probe, incl. a census of a bake dir | 7a3aa8c1, 0d29ff46 | `GROUND-PAINT fails=0` |

## Proof

- **Decals drawn, before -> after.** Census of the kept bake by the probe (`--baked=<dir>`: every scene, every node
  that is a Decal and not a stamp): main 99013177's v26 bake **7,975 ground Decals** (146 scenes, 0 stamps); this
  branch's v27 bake **0 Decals, 7,413 stamps** (144 scenes). The 2-scene / 562-stamp gap is between two bakes of a
  live world (towns and roads laid where the run put them), not paint going missing: every `terrain.paint()` call
  makes a stamp. Live-laid fields (land_use, roadside) are stamps too, so the game draws no ground Decal at all.
- **0 SCRIPT ERROR** in every probe and in the mechanics gate. The drawn shot runs print one
  (`towns.gd:520 _raise`, a freed piece) and main's before-shot prints the same one: towns-owned, pre-existing.
- **`perf_gate.sh --mechanics-only`** (at 0d29ff46): `mechanics: 0 failures`, bridge mechanics_test.mjs and stance_morale_test.mjs ok, 0 SCRIPT ERROR.
- **Probes** (headless, at 0d29ff46, 0 SCRIPT ERROR in each that passes): ground_paint `GROUND-PAINT fails=0`
  (incl. the zoom-span checks), land_tiled `LAND-TILED fails=0`, towns_arrival 0 failures, hidden 0 failures,
  square_open PASS, square_crowd PASS, small_fixes 0 failed, data_threads 40 rounds, steady_writes 0 failures,
  roads_probe PASS, farm_set PASS.
  roads_kept, roads_order and roads_read_frame fail the same way on main 99013177 (roads_kept's ProbeLand stub has no
  `tiled_ready`; roads_order aborts 134 on main): not from this branch.
- **rules_check**: only main's two old entries (danger.gd:339, shader_warm.gd:77).
- No frame-time numbers claimed (shared GPU). The cost removed is structural: no clustered decal is looked up per
  pixel; the painter redraws only on movement or change, and new stamps are drawn on `ViewTier`'s budget.

## Shots (locked season, same camera; before = main 99013177 with its bake, after = this branch with its bake)

On the Linux box, /tmp/goc-ground/shots/: `before_{summer,winter}_d{9,24}.png`, `after_...` (full frames, 3024x1964)
and `side_{summer,winter}_d{9,24}.png` (the same crop zoomed, before left, after right). Kingsmere, `--dist=9` (the
market square's setts, stalls) and `--dist=24` (the town's edge: the road out past the windmill, fields, snow lines),
noon, season locked. Taken one at a time through `flock /tmp/goc-gpu.lock`.

Measured on the frames (mean of a patch, 0-255): the d24 road 71.4/72.1/81.9 before vs 71.5/71.8/81.4 after
(summer), 71.2/71.4/81.3 vs 68.4/68.5/77.5 (winter); the grass beside it 30.3 vs 30.4. At d9 the setts patch is
within a few points either way (people and smoke move through it).

## Look differences to judge

- **First after-shots were soft up close**, fixed in 0d29ff46: the finest level was a fixed 24 units at 2048 px (85 a
  unit), coarser than the setts' own texture at the screen's density at d9. The levels now size by the camera's height
  (about 250 texels a unit at the nearest zoom). Re-shot: setts sharp at d9, d24 unchanged.
- **Kept towns' streets thin under snow now.** On main, kept towns' streets were never in `terrain._painted`, so
  `paint_snow` never reached them; now every stamp takes the one snow uniform. That is the rule as written
  (ground.json winter.paint); judge it in side_winter_*.
- **Draw order** is `sorting_offset` (z index), then creation order, not Godot's per-camera sort of decals. Paint
  that relies on order already sets sorting_offset (a verge under its track).
- **No box-depth clipping**: a decal only painted ground inside its box's height; the paint lies on whatever land is
  under its quad. Every caller sizes the box to the ground's rise under it, so this only matters where a bridge or a
  cliff overhangs paint.
- **Live-world variance in the shots**: weather (rain) and what the town is doing are not locked, so people, smoke
  and, in one summer run, a few trees in the square differ between runs. The winter run from the same bake has no
  trees there: not paint.

## Items 8 and 9: not built, and why

Both were scoped against what W2 turned out to need, and both are left for a second round rather than half-built:

- **9, prebuilt land textures, play draws none.** Play asks `terrain.tiled()` / `tiled_soon()` for a texture per
  (art, copies across, copies along, edge). The copies are continuous (snapped to 0.05 between 0.25 and 64) and
  depend on how a town grows, so no finite bake holds every one: the bake already keeps 132 of them (261 MB) and
  W3's own note says "tiling in a shader [is] still the end state". With W2 the stamps are now drawn by a canvas
  shader, which is where that tiling belongs: the source art repeated and mirrored per copy (as `_tiled_image`
  blits it) and only the edge mask prebuilt per edge kind and aspect, read through an Assets ticket. That changes
  how every painted edge is made (FastNoiseLite edges drawn per pixel today), so it needs its own shots; it is a
  follow-on to W2, not a rider on it. Proposal: **build "tiling in the paint shader" (W3) on top of this branch,
  shots first?**
- **8, starting fields baked with the land.** land_use.gd lays every worked tile at first sight (strips, soil
  paint, crops, hedges), outside the bake (W1). The pattern to follow exists twice: roads.gd keeps each road's
  painting as a scene the launch reads back whole (`_kept_painting`, `_read_painted`), and town_ground.gd keeps each
  town's control-map writes and lays them with the land (`lay_control`). The fields need both: a kept scene per
  worked tile (keyed by its sig and the land) and the strips' soil folded into the land's control image the way
  `lay_control` folds the mud. Not started here: W2 changed what a field strip is (a stamp) and needed the rebake
  first, and the item touches land_use.gd, land3d.gd, town_ground.gd and tools/bake.gd. Proposal: **build it next
  on this branch's bake?**

## Left open

- **realm/baked is v27 on this branch's worktree only** (untracked, as on main): merging needs the rebake
  (`tools/bake.sh`; 734 s here).
- **roadside.gd** (towns' file) still appends to `terrain._painted`; the array is kept (empty use) so it works.
  Remove both together when towns next touches roadside.
- **Decal atlas memory**: stamps still set `texture_albedo` on a Decal, so Godot still packs those textures into its
  decal atlas even though no decal draws. Freeing that is a follow-on (a stamp that is not a Decal; touches the 20
  callers' `find_children("*", "Decal")`).
- roads_kept / roads_order / roads_read_frame probes fail on main too.
- Items 8 and 9 above: proposals, not built.
