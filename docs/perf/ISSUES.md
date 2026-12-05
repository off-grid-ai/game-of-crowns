# Performance issues: the full list

FPS is a consequence; this is the list of causes. Each issue is checked against eight questions (Mac 2026-12-05):

- **A** built in play when the bake could make it
- **B** main thread when it could be a worker's
- **C** one thing taking a whole frame
- **D** CPU work that belongs on the GPU
- **E** drawing what isn't in frame
- **F** over-computation (every frame for what rarely changes, no cache, polling)
- **G** computing for what isn't in frame
- **H** a bug that wastes work

Built from five read-only code audits on 2026-12-05 (world and rendering; towns and town life; minds, armies and
animation; UI, main loop, sound and bridge; the measured costs of /tmp/goc-gpu2), each finding with its file:line.
Status: **fixed** (with its commit), **in work**, **open**. "Already solved" lists what the audits found done.

## Towns and their life (the biggest group: most of the 30-180 ms steps in play)

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| T1 | A town panned back into view cast its whole Life live: unstage leaves a bare Life, so `opening` was false and the bake's kept Life was never read | town_life.gd unstage, `opening` | A H F | fixed 3e405c5b |
| T2 | Any change to a town's sig (the season's turn, a market day, a mood) recast its whole Life: dressings, works, every body and mind | town_life.gd sig, restage | A F | fixed 3e405c5b: passing states go through `_restate`; only a new frame (work, works, ruler) casts |
| T3 | A building site found and built in one step: 36 plot probes, model, poles, props, builders | town_life.gd `_construction` | A C | in work: plot search paced 3e405c5b (98 ms to 0-8); site plots still found in play, not baked |
| T4 | Spot finding: 8 rings x ~50 points, each against every placed person, `on_lane`, `_fires` | town_life.gd `_spot`; town_scenes.gd `_stops` | F C | open: spatial hash; baked lane mask |
| T5 | Square spots worked out in play; `open_spots` hashes every footprint per ask; `cover_people` uncached flood fill | town_scenes.gd 378-591 | A F | in work: key made stable b2424aad (roads' content, not their revision), pays off at the next bake; still 60-76 ms the first time in play |
| T6 | A whole read-back town added to the tree in one frame (63 ms) | towns.gd 466-472 | C | fixed 670cf0b1: children added a piece at a time on the frame budget |
| T7 | Towns missing from the bake or growing are laid out live (`real_lots`, `layout.grow`, one step) | towns.gd 450-633, 2831 | A B C | open: bake growth stages; layout on a worker |
| T8 | Passing scenes: every 2 s every staged town starts up to 4 scenes in one frame, unpaced | town_scenes.gd 76-100, 1567-1791 | C F | in work (this round): each start on the frame's staging pot; the rest go on next frame |
| T9 | Bridge scenes (siege, sack, feast, refugees, handover) staged whole in one `play()`, even off screen (178 ms) | scenes.gd 95-117; scene_kinds/* | C G | fixed: refugees none for a far place and paced df9f246b; a sack's torches one a frame and a siege off screen held until seen 49bdfd93 (scenes:stage 364 to 18 ms; sack and siege 176/169 to 0) |
| T10 | Restoring a kept Life: two unpaced whole-tree walks; `_restate`'s `hit.has` quadratic | people_store.gd 310-346; town_life.gd `_restate` | B C | open |
| T11 | One mind's behaviour tree built per step can be long (81 ms) | town_scenes.gd 998-1012 | C | open: share trees per post; warm at load |
| T12 | `_shell` frees a town's detail in one frame; revive re-reads it from disk | towns.gd 213-249 | C H | fixed: frees paced on the frame budget (pan-nowarm: 36 frees, 111 ms in all, ~3 ms each, 0 errors) |
| T13 | Villager crowds freed past the view and made again on return; re-heighted every second | villagers.gd 194-390 | A H F C | open: pool and hide |
| T14 | Every castle dressed live, seen or not, a mesh each | castle_life.gd; house_builder.gd 188-197 | A G H | open: bake castle dressing; share meshes |
| T15 | Mill wheels turned on the CPU every frame | works.gd 405-450 | D F | open: shader |
| T16 | Roadside life: up to `most_sites` sites' bodies and minds in one unpaced call (140 ms); a sig string every frame | roadside.gd 762-830, 118 | C A F | fixed: peopling paced 670cf0b1; a road or town in the reign re-lays only the sites that changed, not every site (this round, roadside.watch 156-196 ms) |
| T17 | Visibility ranges set on every Life child in play | town_life.gd 1021-1029 | F A | open: in the kept Life |
| T18 | A worker thread called `propagate_notification()` on /root while a town was raised; the engine crashed (signal 11) a moment later | towns.gd 487 `_raise` | bug | open: seen once in ten runs (headless, 2026-12-05 rc-2); find which call leaves the main thread |

## Minds, armies, crowds and animation

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| M1 | Field battles: every man of every moving regiment written to the GPU one call at a time every frame, plus a height read and a blot move; no visibility gating | army.gd 2168-2200, 1266 | D F G | in work: on-screen gate 10e85e43, now in battles too (B2); one buffer write still open |
| M2 | Near battle: up to 240 skinned soldiers built in one frame; reads transforms back from the RenderingServer every frame; no hysteresis | army_near.gd 43-96 | A C H | fixed 7c98761e (as B1) |
| M3 | Whole townsfolk made on the main thread at the 6-unit ring; flip whole/hollow as the camera moves | anim_lod.gd 367-378; people.gd whole | A C H | open: pool bodies; wider hysteresis |
| M4 | Held-item crowd batches keyed by each man's float transform: a batch and materials per man, never freed; custom-channel surfaces refused ("Invalid array format") | vat_crowd.gd 556-557, 709-719 | H A | fixed ec3054ad: key snapped to 0.001; custom formats kept; empty surfaces skipped |
| M5 | `_think` visits every mind every frame though ~1/30 are due; one update can blow the budget | anim_lod.gd 471-508 | F B C | in work: a decision is budgeted but one long one still blows it (64 ms); `give` measured cheap (3.9 ms max); slow trees now named under the probe |
| M6 | FindPartner scans every mind in the realm; the room grid rebuilt from all people whenever asked | npc_mind.gd 232-249, 1273; awareness.gd 536 | F H | open: per-town lists; incremental grid |
| M7 | Battle runners steer every frame off screen (the UNSEEN_S rule never applies to steering) | army_field.gd 908-917; mover.gd 1113 | B G |in work (this round): a steering fighter out of sight steps four times a second, carrying what he is owed (people.json lod.steer_unseen_s) |
| M8 | Crowd flush reads every member's transform every frame; one batch per body kind per town, culled whole | vat_crowd.gd 382-388; bulk.gd 311-318 | D E F | open: dirty list; batches by cell |
| M9 | A regiment raised in one frame: materials, blots, three layouts, banner, decal, dress | army.gd 1039-1092 | A C | fixed earlier (stale): raised a regiment a frame on the budget, 1-3 ms each (2026-12-05 runs) |
| M10 | Blot boxes only grow along a march, so never culled | bulk.gd 142-150 | E H |fixed: a moving batch's box fitted again to its copies once they have each moved about twice |
| M11 | A `_process` per walker; carts scan all people every 0.1 s | mover.gd 852-870, 1081 | F | fixed: standing_on reads the people and bodies groups once a frame for every asker and tests a body's place against the way's box before is_visible_in_tree. Drawn A/B /tmp/goc-small-3base vs -2: movers.drive 0.120 to 0.080 ms/call |
| M12 | Per-man state machines built from JSON and updated every frame anywhere | army_mind.gd; army_assault.gd 183 | A F G | open |
| M13 | VAT addon: an empty `_process` per regiment; one fade tween per man | addons/godot_vat 107; army_field.gd | H F | fixed: the VAT regiment's empty _process gone; its fades are stepped together in one _process that runs only while a fade does (no Tween per man); tools/small_fixes_probe.gd: 2000 men fade fully, the regiment stops processing after, main-thread process 18.9 to 14.0 ms a frame while fading, 5.3 to 3.0 ms to ask the fades |
| M14 | Siege camp stakes: a scene and a synchronous load each, in one call | siege_camp.gd 301-327 | A C E | open |
| M15 | Horses and beasts processed every frame off screen; CPU skeletons | horse.gd 338-360; animals.gd 153 | G D | fixed: a horse off the lens (AnimLOD.every 0, its anim already still) works out its gait every 0.5 s with the time owed. Beasts: stale, their anim is AnimLOD's and their idle life a Timer every few seconds. Drawn A/B /tmp/goc-small-3base vs -2 (a town tour, horses mostly in view): horse 0.0071 to 0.0068 ms/call |
| M16 | `Weigh` loads on each enter; team colours walk every roof while one eases | npc_mind.gd 1003; team_colour.gd 241 | F | fixed: Weigh loads town_scenes once (static), keeps which activities are playable, skips plan_bend with no plan; team colours walk only the roofs still easing between syncs. Drawn A/B /tmp/goc-small-3base vs -2: minds 0.178 to 0.123 ms/call, team_colour 0.0265 to 0.0135 |
| M17 | `_give_way`: every villager of every town x travellers every 0.25 s | villagers.gd 462-468 | F G | fixed: each town's standing folk are tested only against the travellers inside their own box (grown by SPACE); a town with none is passed by. Drawn A/B /tmp/goc-small-3base vs -2: villagers 0.159 to 0.120 ms/call |

## Battles (audit 2026-12-05: a field battle is ~200 figures, yet each man goes through five layers every frame)

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| B1 | Near skinned soldiers: up to 240 made in one frame, by distance only (behind the lens too), positions read back from the GPU every frame (wrong half under MetalFX), no hysteresis | army_near.gd | B C D E H | fixed (this round): in view and near with room either side; made a few a frame from a pool of put-by men; placed from the host's own arrays |
| B2 | The on-screen gate never reached battles: FieldHost overrides `_follow` and wrote every man every frame, plus a copy of the marks | field_host.gd | E F G | fixed (this round): gated; marks shared, not copied |
| B3 | Five height and ground asks per man per frame (goal, Mover put, dress, follow) | army_field.gd 1002; mover.gd `_put`; army.gd 1110 | F | open: one cell grid with its heights |
| B4 | Every regiment re-dressed every frame (runners moved), a height read a man | army_field.gd `_keep_up`/`_keep_dead` | F | in work (this round): off screen it waits until seen; on screen still every frame |
| B5 | `field_cells.tick` whole field every 0.26 s: men x foes nearest search, shooters x foes x own | field_cells.gd 265-437 | C F B | open: ring search on the cells; or the tick on a worker |
| B6 | A runner Node3D + Mover per man, made in one frame; `toward()` per man per frame though goals change per tick | army_field.gd 900-922; mover.gd | A C F | open: per-man interpolation in packed arrays |
| B7 | The battle runs on for a whole season after the day: minds, runners, figure writes, skinned men | army_field.gd `_aftermath` | H G | fixed (this round): minds stopped and runners freed at once; hosts and near men stopped once the living fade |
| B8 | Field blots never move with the men | army.gd 1112; field_host.gd | H | open |
| B9 | ~100 draws: a MultiMesh, VAT material, banner, bar and decal per 8-man troop | army.gd 1039-1092; army_banners.gd | D F | open: one MultiMesh per side and kit |
| B10 | Siege arrows a node + tween each; blood a new GPUParticles3D + material per blow | scenes.gd 450-475; blood.gd | A F D H | blood fixed: a parent's finished emitters are reused (one process material each, the drop quad shared per scale), no node made and freed per blow; tools/small_fixes_probe.gd: 12 blows after a burst keep 12 emitters, 172 us against 367 us the old way; the siege arrows' _fly pool still open |
| B11 | `Data.num` split its path on every call, inside per-man loops | data.gd | F | fixed 49bdfd93: every file and path found once |
| B12 | The storm host ticks every frame all siege long, wherever the lens is | army_field.gd 1420-1446 | G F | in work (this round): off screen 4 Hz; a siege's camp, garrison and assault raised a piece a frame (siege.gd `_pace`) |
| B13 | Two field searches; the synchronous one still used by the test aid and shot harness | battle.gd 150-209 | C H | open |
| B14 | Banner scale set every frame; all 2048 arrow slots uploaded every frame; lists that only grow | army_banners.gd 108; army_field.gd 1373 | F H | in work: banner view skipped when nothing changed; arrows not written or sent while their box is off the lens; growing lists: stale (army_field's _queue and _open_grid live with one battle's node, freed after its aftermath; army_banners keeps none) |
| B15 | Three or more armies on one field (two sides, several houses): the bridge merged only the first two, allies drawn in the leader's colours, presses checked against the wrong side | bridge/battles.js `merge`; army_field.gd `_raise_in_play`; field_cells.gd | I | in work (this round): every house kept on its side with its own colours and kit; awaiting the on-camera run |
| B16 | Every field battle is over in 4-14 s (every run since play1: a few 8-figure troops a side, one figure a blow, "fight to the death"): too short to watch, and an autoplay camera arrives after it | battle.json field.play, field.cells | quality | for Mac: pace is a design call (longer fight: fewer losses a blow, or more troops) |
| B17 | The game froze 13-40 s mid-play after a battle (nothing named; engine work tiny; the freeze watch between anim_lod and the field's walk), in drawn and headless runs | army_field.gd `_process_timed` | bug | in work (this round): each battle step now named to find which one waits |
| P1 | People in a town under siege, storm, sack or fire stood calm in the square | awareness.gd; npc_mind.gd; town_scenes | quality | in work (this round): war reaches twice as far; everyone near runs from it, then cowers and looks back (npc_mind `Flee`) |

Too many owners for one fact: five ways to move a man, three fight systems at a siege, three judges of clear ground,
five of "seen", three arrow systems. The open items above are where they collapse into one.

## World, ground and rendering

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| W1 | Land use rebuilt on every launch (fields, soil paint, crops, hedges, fellings) outside the bake and outside `WorldStore.missing` | land_use.gd 211-317; land3d.gd 847-870 | A C H | in work: the strip's ground texture is the cost (pan run 2026-12-05: land.tex 548 of land.field 559 ms over 6 strips; one tiled.build, so the rest is the nearest-kept lookup's loads); next: time tiled.near/tiled.missing, then serve fields from a few kept sizes |
| W2 | Ground paint as ~1000 Decals a town plus road and wear decals drawn out to 175-210 units | terrain.gd 1152; roads.gd 1119; wear.gd 222 | E D | open: into Terrain3D maps / a ground shader |
| W3 | A texture per size for every field, road and square (132 files, 261 MB); new ones drawn per pixel on the main thread | terrain.gd 1240-1310; kept_texture.gd | A C E | in work (this round): in play a length the bake never made takes the nearest kept one (a road stretch trimmed at a town held a frame ~1 s, battle and siege runs at 125 s); tiling in a shader still the end state |
| W4 | Rain and winter add a second pass over every building (material_overlay) and every leaf (next_pass) | weather_fx.gd 241-277; terrain.gd 229-246 | E G F | open: read the wet/snow globals in the shaders |
| W5 | Wear: walks all people every 0.25 s; uploads decal textures every 3 s | wear.gd 67, 109, 222 | G F H E | fixed: the people group read every 2 s, not on every stamp; a changed patch's Image made on the Jobs worker, only the upload on the main thread (only dirty patches were already sent). Drawn A/B /tmp/goc-small-3base vs -2: wear 0.081 to 0.049 ms/call |
| W6 | Showing/hiding a town's Life re-keys every nav chunk round it, though Life is never carved | ground.gd 1020-1033; nav_world.gd 1317 | H F | fixed 0ac0aa0d: only town bins whose space flips re-key |
| W7 | Chunk trees re-settled on each load though the bake settled them | realm_chunks.gd 361-375 | A F | open |
| W8 | `Bulk.lighter` reads meshes back from the GPU on the main thread | bulk.gd 222-257 | C H | open |
| W9 | SDFGI (4 cascades) + SSIL + SSAO + volumetric fog + glow; SSIL largely repeats SDFGI | project.godot 47-56 | E G | open: measure, then drop SSIL |
| W10 | A terrain occluder per chunk under a top-down camera | realm_chunks.gd 135, 302 | D E | open: measure |
| W11 | FADE_SELF bands draw two tiers transparent at once | fade.gd; forest.gd 155 | E | open |
| W12 | Grading and mud per-vertex loops on the main thread | terrain.gd 276-330; land3d.gd 805-845 | B C | open |
| W13 | Polling: roadside sig string every frame; `_sync_towns` every frame; field_work task every 0.5 s with the camera still | roadside.gd 118; ground.gd 595; field_work.gd 72 | F | fixed: roadside looks at its roads and towns every 0.25 s, not every frame; ground reads the towns when towns.gd's registry changes (gen) or every 30 frames; field_work searches for fields again only when the camera moved, the season changed, or 4 s passed. Drawn A/B /tmp/goc-small-3base vs -2: roadside.watch 0.0272 to 0.0051 ms/call, field_work 0.0337 to 0.0220 |
| W14 | Far woods' impostor atlases baked opaque (the dark squares) and with the albedo as normal/ORM | impostor_bake.gd; photostudio.gd | H | fixed 3f3fdb79 |

## UI, main loop, sound and the bridge

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| U1 | Royal works' progress read off the clock in /world: the towns record changed every poll, so towns, land use, units, scenes and the map's labels re-synced every second | bridge/view.js 70 | H F C | fixed d69bc18c: twentieths |
| U2 | Borders painted per tile on the CPU, main thread, vassal search over every tile on any change (66 ms) | political_overlay.gd 123-310 | A B C D | small now: under 1 ms in play, 41 ms worst (2026-12-05 runs) |
| U3 | The owner grid parsed three times (borders, minimap, overview), the minimap per pixel | minimap.gd 136; realm_map.gd 253 | H A D | open |
| U4 | Houses table rebuilt whole every turn though its drawer is closed (22 ms) | houses_panel.gd 108-150 | C F G | fixed 72ce9572: closed drawer fills only the grant popup |
| U5 | One heavy sync step takes a whole frame (67 ms) | main.gd 1223 | C | open |
| U6 | The perf probe's census runs when the card is off under GOC_PERF_PROBE, inflating measurements | fps_meter.gd 43-99 | E F | solved for players; open for measuring |
| U7 | ~99 KB /world every second, never "unchanged"; a new HTTPRequest per call | bridge/server.js 457; bridge.gd 45-73 | B F | open: generation number / 304 |
| U8 | Minimap redrawn every frame (rings always present); processes while hidden | minimap.gd 182-272 | D F G | in work (this round): not drawn while hidden; steady rings redrawn 15 times a second, bursts and the view marker as ever |
| U9 | Map marks redraw every frame | map_marks.gd 41 | F E | fixed 72ce9572: redrawn only while shown |
| U10 | Portraits decoded on the main thread and fetched twice | likeness.gd 31-89; main.gd 508 | B H | fixed: a portrait already had is not fetched again (load_all runs twice), a repaint fetches anew; its JPEG/PNG decoded on a Jobs worker, only the texture upload on the main thread; tools/small_fixes_probe.gd: 1 fetch for 2 load_all, a 384x512 decode (~1 ms) off the main thread |
| U11 | Town labels sorted, projected and measured every moving frame | map_labels.gd 63-100 | F | fixed: the towns under the frame sorted only when that set or a rank changed; each label's words and size worked out only when its words may have changed (_gen, the talk's turn, talk distance), a moving frame only projects and places. Drawn A/B /tmp/goc-small-3base vs -2: map_labels 0.0374 to 0.0334 ms/call |
| U12 | `_sync_pass` work when nothing changed; /court every second | main.gd 1228-1347 | F | open |
| U13 | Music mood scans towns and players at 4 Hz | main.gd 1020-1052 | F | open |
| U14 | Director `_process` while inactive; map seats toggle every frame | director.gd 74; map_seat.gd 64 | F | fixed: the director processes only while active (a setter on active); a map seat sets visible and scale only when they change. Drawn A/B /tmp/goc-small-3base vs -2: director 0.0060 ms/call to not processed, map_seat 0.0040 to 0.0020 ms/call |
| U15 | Chronicle entries and the minimap's seen-scenes never pruned | chronicle_panel.gd 90; minimap.gd 95 | H |won't fix: the entries are the book of the reign's record, and the seen keys are a few short strings a turn |
| U16 | Voice clips turned into audio on the main thread | bridge.gd 163-170 | B | fixed: the voice clip's WAV made into an AudioStreamWAV on a Jobs worker, its request on HTTPRequest threads; tools/small_fixes_probe.gd: a 4 s clip 1054 us on the main thread before, 82 us to hand off now, the same stream back |

## Already solved (the audits' evidence)

Visibility ranges and HLOD on towns; small things cast no shadow; people shadows within 6 units; occluders; towns
stopped OFF; Life only NEAR; GPU crowd (VAT) past 6 units; poses on worker lanes; scenes and chatter only for near
towns; one frame budget (view_tier spend_ok); chunk instancing, road routing, mover routes and nav bakes on workers;
nav idle when nothing changed; camera-at-rest skips; bridge JSON parsed on a worker; panels redraw only on key change;
soundscape at 10 Hz in slices; decisions_world dirty sets; traffic re-reads only on sync; units by notifier events;
the frame-rate card off for players.

## Audit 2026-12-05 (five read-only audits; map at docs/review/perf-graph, scanner docs/review/system-map/scan.py)

| # | Issue | Where | Class | Status |
|---|---|---|---|---|
| B18 | Battlefield chosen in one frame by the sync `battlefield()`: 1.5 s (ground.clear_points 1539 ms) | battle.gd 155; army_field.gd 311; cinematics.gd 166; shot_harness.gd 481-488 | C | fixed: all three callers on `battlefield_paced` (allies4: no clear_points spike; frames over 50 ms 11.3% -> 5.4%, worst 3.0 -> 1.3 s) |
| U17 | The intro's six paused systems resumed in one frame (anim_lod 97-169 ms, render 243 ms as the card lifts) | intro_story.gd 56-62; anim_lod.gd `_shade` 436 | C | in work: resumed one a frame (allies4: still a 410 ms unnamed frame as the card lifts); next: cast_shadow off in add(), skeleton cached for vat_crowd.enter |
| W15 | Warm-up loads every model and keeps it: 5.25 GB video memory at the title (SceneCache._held never released) | main.gd 171-174; scene_cache.gd 19-80; realistic.gd 425; jobs.gd 9 | H | measured (A/B 2026-12-05): the warm-ups hold ~800 MB video at the title (5250 -> 4451 MB) and ~750 MB in play; 4.45 GB is held with no warm-up at all, so the big holder is elsewhere. Staging buffer ruled out (capped 2048 -> 256 MB: title 5239 vs 5250 MB, more stalls; left as is). Title by boot step (LOAD marks, 2026-12-05): window 0, environment 111 MB, land and towns 168, roads/countryside 384, interface (first full draw) 1624, set up 1772 MB; then +3.5 GB with nobody on screen. Single skips: the towns' models (Real.warm) hold the whole ~800 MB; the scene cache, dressing and people warm-ups hold ~0. The texture walk finds only 29 MB of material textures on nodes, so >4 GB is engine-side (render targets, SDFGI/fog/SSIL volumes, shadow atlas, FSR2) or held outside nodes. Lighting effects and shadows removed (Mac: "can we remove all of it?", d4417b2a): title 5.25 -> 3.99 GB, battle peak 7.8 -> 6.7 GB. Exact census (one loader thread, LOADED lines from jobs.gd, 2026-12-05): of 3.96 GB at the title, 2.58 GB is files read ahead: market pack 451 MB (whole pack for a handcart and melons: split into handcart.gltf / melons.gltf by tools/gltf_subset.py), town models ~1.2 GB (mill 85, low wall 66, royal castle 59, tile cottage 57, fence 43, longhouse 38), townsfolk bodies 340 MB (42 files), army VAT textures 228 MB, props 135 MB (bows 44, shield 31), fire masks 56 MB; ~1.4 GB is made in code (screen buffers, terrain, minimap, crowd buffers). A 4.8 GB transient at 7.1 s of boot. Next: load a town's models, the bodies and the soldiers when first in view (not at the title); then the code-made 1.4 GB. Weapons were already 1024 + compressed (2026-11-20); the census puts on-screen textures at 1.6-1.8 GB of 7.9 |
| W16 | Textures (corrected: weapons already capped at 1024): 826 texture imports with no size limit, 465 uncompressed; rule 1 (RULES.md): capped only below what the camera can show, by shots; the barrow loads a 127-texture pack (~0.5 GB); no import size limit (136 at 4096); 468 uncompressed | weapons.gd 20-48; .import files | H | open: size_limit 2048/1024, VRAM compression, a 1k barrow |
| T19 | Towns off to the side stay whole (only FAR shelled): +1.3 GB memory over a pan | towns.gd 221-229 | H | fixed: OFF towns shelled after towns.json stream.shell_after_off (20 s, hysteresis); pan video memory held flat at ~6.9 GB (was climbing 7.1 -> 7.7 GB) |
| T20 | Castle dressing builds four bailey houses and loads a torch in one untimed timer tick (likely the 2.8 s load frame) | castle_life.gd 59, 160 | A C | open: time it, keep the meshes in the bake, pace the pieces |
| W17 | Load steps in one frame behind the card: land3d layers 0.6-0.75 s, forest kits 0.5-0.9 s (mesh duplicate reads back from the GPU), first soldier kit 0.3 s | land3d.gd 44-184; forest.gd 348; army_visual.gd 22 | A C | open: these lengthen loading (the card waits 3 s of steady frames) |
| P1 | Probe walks the whole tree once a minute (perf.walk 0.3-1.2 s); worker bake time booked to the main thread (nav_world.bake, false 2.8 s) | perf_tools.gd 628-636; nav_world.gd 1830 | probe only | in work: nav_world.bake worker time (16699f68); fps meter no longer waits on the render thread or opens perf.log on the main thread; each walk job named (perf.walk.<name>), the texture walk every 5 min; waiting on a run |
| C1 | No standard eviction: every cache a hand-rolled global dictionary that never let go (town models, scene cache, lighter meshes, mesh arrays, nav outlines/feet/cells/layouts, ground hooks, fire's sooty and charred materials); a town freed far off kept its meshes and textures in video memory | realistic.gd; scene_cache.gd; bulk.gd; mesh_cpu.gd; nav_ground.gd; ground.gd; fire.gd | memory | in work: one Cache (cache.gd: idle + unheld, or the owner's stale rule; one sweeper in Jobs; report on PERF lines; headless check tools/cache_probe.gd 8/8); RULES.md rule 10; scan.py rule 4 ratchets the 168 global dictionaries (now 162). Pan: 22 mesh arrays and 2 models let go. Audit list of the rest (bounded caches holding meshes: house_builder._baked, dressing._meshes, vat_crowd._baked, army_visual._cache, people._undyed_of) next |
| J1 | Jobs.take waited behind the whole loader queue: a town's model taken while ~190 scene reads were queued froze the main thread 18 s (pan, 69 s) once town models stopped being read at the title | jobs.gd take | A | in work: a queued file is taken out of the queue and read at once; pan re-run queued |
| G1 | Finest (this machine's setting) drew supersampled AND with 4x MSAA; lighting effects and shadows on | main.gd finest_view, _setup_environment; look.gd; interior.gd | GPU, memory | effects and shadows off (d4417b2a, Mac); MSAA off everywhere (Mac: "drop the MSAA"), on/off shots queued for the quality check. Title 5.25 -> 2.31 GB with lazy town models |
