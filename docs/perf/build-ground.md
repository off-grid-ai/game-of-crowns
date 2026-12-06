# Build: ground (W2 decals into the land; fields at bake; prebuilt land textures)

Branch `build/ground` from main 99013177, rebased onto f3f6717e. Approved by Mac on 6 Dec 2026 (items 1, 8, 9 of the proposal list).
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

## Items 8, 9 and the regressions checked (second round, 6 Dec)

Rebased onto main f3f6717e. Commits after the rebase: 3ebd5c95 (W2), 5290549c, 588a091d, 230c073a, cfa31bc0,
9054d28d (roadside.gd's `terrain._painted` append and the array gone), 425f17ab (probe: snow per region, plants in
squares), b7e43672 (W3, item 9), 5e113196 (item 8), 76eb7981 (paint levels where the lens looks), 13fee040
(tools/held_world.sh). **Bake: kept version 28, code `e2a1437e169d`** (`md5("v28")[:12]`); rebake on merge.

### One world state for side-by-sides (tools/held_world.sh, new)

Holding the weather on a new film reign each run was not enough: the reign plays out differently each run (a town
burnt in one and not the other, trees in the sacked market in one). No shot tool could load a fixed state
(stills.sh takes no bridge state; autoplay and the bridge's test hooks stage weather and cards, not a whole realm).
`realm/tools/held_world.sh make <dir>` begins a film reign once, runs it until its towns stand, pauses it and keeps the
whole bridge home; `serve <dir> <port> <fc_port>` serves a fresh copy on a private bridge, paused before any window
watches, the weather staged; `stop` ends it. Proof: served twice, 45 s apart: the same turn (38), 30 towns, the
whole /world identical; every shot below reports turn 38 after its 60 s. A stop waits for the bridge to save and quit
Freeciv (killed at once, the newest save was left half written and the next serve resumed turn 0). Every shot's
script holds the GPU lock with `flock -o`, so the bridge it starts never inherits the lock (one orphaned bridge held
it for an hour).

### The two flagged regressions, on the held world

- **Snow (side_winter_d24).** Snow-cover fraction per region (12 regions, luma > 0.42 and bluish; snowfrac.sh),
  main vs this branch on the same world: d24 every region within 0.0005 (largest r0c2 0.0147 vs 0.0151), d9 every
  region within 0.0004; item 1 alone (425f17ab) within 0.0103 at d24, 0.0012 at d9. With the finer levels (76eb7981) no region loses snow: d24 r0c0 0.1274 -> 0.1387 (more), the rest within 0.006; d9 within 0.0007. The earlier loss was the reign's
  weather and haze, not the paint. Kept in ground_paint_probe (each stamp thinned once by the snow; cover per kind).
- **Trees in the square (side_summer_d9).** On the held world, main's own frame has the same trees in Kingsmere's
  market (the town was sacked in winter 305: the reign's state, both builds). Counted from the bakes, headless:
  plants inside every kept town's square, main's v26 bake vs this branch's v28, equal for all 31 towns (Kingsmere
  288 = 288; 133,601 copies scanned). Kept in ground_paint_probe `--baseline`.
- **Found on the held world instead: the market's setts were a blur** in item 1's and W3's frames at d9 (cobbles
  gone, same mean colour). The finest level was placed round the eye; a lens 9 up looks about 6 ahead, so the square
  fell to the middle level, four times coarser. Fixed (76eb7981): each level stands where the lens looks
  (`look_back` 0.15 of its span nearer), and the levels are finer (ground.json `paint.levels` 0.8 and 2.4 of the
  height, least 4 and 10). Zoomed crop: `/tmp/goc-ground/shots/same/zoom2_d9.png` (main | before the fix | after).

### Item 9 (W3): grounds tiled in the paint shader, play draws none

- `terrain.tiled()` (and `tiled_soon` / `tiled_ready`) hands back a **TiledGround** (new tiled_ground.gd: a
  Texture2D holding its art, copies across and along, and edge kind; no pixels). The paint's canvas shader repeats and
  mirrors the art per copy (as `_tiled_image` blitted it), clamps its gradients so a copy is never finer than the old
  image's texels, and draws each edge kind (round, setts, plaza, sides, track, paved) from one kept 512 px RGB noise
  texture (`GroundPaint.edge_noise`, three FastNoiseLite octave sets, as the old edges).
- The art itself (each source image, mipmapped) is made once at bake (`terrain.ground_art`, kept under
  `ground_art/`, read through Assets; `warm_ground_art` asks for them before the towns' ground). `_tiled_image`, its
  jobs and its counters are gone.
- Census of the v28 bake (ground_paint_probe `--baked`): **0 ground Decals, 5,329 stamps, 5,329 tiled in the paint,
  0 as images.** Kept textures: 132 tiled images (261 MB) before; 5 arts and the noise (53 MB) now.
- Shots: `side_now_*` (main | W3 before the level fix) and `side_now2_*` (main | W3 with it), below.

### Item 8: the starting fields baked with the land, none raised in play

- **Bake** (tools/bake.gd, baseline): `land_use.keep_fields()` keeps each worked tile the opening laid whole
  (`Chunks.pack_kept`: its strips' stamps, its crops; its hedges' and clump trees' places and its strips' records as
  metas), keyed by the land, the tile, its plan and its town's edge and ways, and its ploughed soil beside it
  (field_ground.gd: the control-map pixels its strips changed, noted as land3d.paint_field ploughs them). 37 tiles,
  7,762 soil pixels.
- **Launch**: the soil is laid into the control map as the land forms (terrain.gd `FieldGround.lay` with the
  tiles the reign works, land3d.gd's worker after town_ground's mud), as town_ground lays the towns' worn ground.
  Each tile is read back on Jobs (land_use.gd `_read`: loader thread, taken apart on a worker), marked for the
  season, its crops ripened, its hedges and trees given back to Bulk from their places, its ground taken; nothing
  painted, ploughed or sown. A tile the reign works another way, or a town grown since, is laid live as before.
- Two things had to match for that: play had **no worked map until the first autosave** (the bridge served detail
  only from autosaves), so the fields were raised a season in; bridge/server.js `detail()` now reads the resumed save
  until then. And the bake planned six hungry towns' land as fields where play plans it fallow: the bake's opening
  world now carries each town's famine from the save (bridge/tools/baseline-world.mjs `withFamine`;
  world_served.json filled, nothing else changed).
- **Probe** tools/fields_kept_probe.{gd,sh} (new; extends the load gate, private bridge): `37 worked tiles standing,
  37 read back, 0 built in play`; `28 of 28 tiles with soil laid with the land`; land.field, land.plough, land.sow,
  land.batch 0 calls in play; `FIELDS KEPT PASS`, `LOAD BUILDS PASS`, 0 SCRIPT ERROR. Before the two bridge fixes it
  read 0 tiles (no worked map), then 25 of 37 (12 fallow in play, field at the bake).

### Proof (v28 bake, final code)

- Probes, headless, 0 SCRIPT ERROR each: ground_paint `fails=0` (census, W3 checks, snow, plants vs v26 baseline),
  land_tiled `LAND-TILED fails=0`, towns_arrival 0 failures, hidden 0 failures, square_open PASS, square_crowd PASS,
  small_fixes 0 failed, data_threads 40 rounds, steady_writes 0 failures, roads_probe PASS, farm_set PASS, setts
  rc 0, fields_kept PASS. roads_kept (FAIL 4), roads_order (abort 134) and roads_read_frame fail as on main.
- `perf_gate.sh --mechanics-only`: `mechanics: 0 failures`, mechanics_test.mjs ok, stance_morale_test.mjs ok.
- rules_check: only main's danger.gd:339.
- Bake: PASS (505 s). It prints 18 SCRIPT ERRORs from horse.gd:105 / animals.gd:31 (a horse's model not yet asked
  when the lives are baked); not this branch's files.

### Shots (held world, turn 38, Kingsmere, noon, season locked; 3024 x 1964)

`/tmp/goc-ground/shots/same/` on the Linux box: `before_*` (main f3f6717e, v26 bake), `item1_*` (425f17ab, v27),
`now_*` (b7e43672+5e113196, v28), `now2_*` (with 76eb7981); `side_<side>_<season>_d<9|24>.png` crop the middle,
main left. 0 SCRIPT ERROR in all 15 runs.

## Left open

- **realm/baked is v28 on this branch's worktree only** (untracked, as on main): the merge needs the rebake
  (`tools/bake.sh`; 505 s here).
- **Two bakes of the same code differ in their roads**: 53 vs 51 roads' paintings kept, 24 vs 29 roadside sites, so
  the stamp census moves with them (7,305 vs 5,329; the towns' 1,695 stamps identical). Roads are routed live in the
  bake; roads-owned, not chased here.
- **Decal atlas memory**: stamps still set `texture_albedo` on a Decal, so Godot may still pack their textures into its
  decal atlas although no decal draws (a TiledGround holds no pixels now, so W3 leaves only the arts). A stamp that is
  not a Decal is a follow-on (the 20 callers' `find_children("*", "Decal")`).
- roads_kept / roads_order / roads_read_frame fail on main too. The drawn runs and some probes abort (134) at quit,
  after their verdict, on main as here.
- The bake's horse.gd / animals.gd SCRIPT ERRORs (18) are the lives', not the ground's.
