# Godot 4 performance practices: audit of the realm (bp/practices)

Engine: Godot 4.7.2-stable (Forward+, Vulkan, Jolt). Code audited: `realm/` at 74ba42e2 (worktree `goc-bp`, branch
`bp/practices`). Read-only audit first, then fixes on this branch (section 4). Verdicts: **followed**, **partly**,
**violated**. Evidence is file:line in `realm/scripts` unless named. ISSUES ids refer to `docs/perf/ISSUES.md`.

What stands out: most of the docs' advice is already adopted (central Ticker/Relevance, manual animation LOD, VAT
crowds, MultiMesh batches, visibility ranges, light distance fade, the pipeline cache, warm-up, no shadows/GI/SSAO).
What was left was mostly **thread safety** (a class of hang/crash bugs, not frame time) and a few **render-thread
syncs** and **pool-task leaks**. The remaining big frame-time items are architectural and already in ISSUES (M1, B3,
B5, B6, B9, M8, W2); the practice that names each is given below.

## 1. Sources

| # | Source | URL |
|---|---|---|
| S1 | General optimization | https://docs.godotengine.org/en/stable/tutorials/performance/general_optimization.html |
| S2 | CPU optimization | https://docs.godotengine.org/en/stable/tutorials/performance/cpu_optimization.html |
| S3 | GPU optimization | https://docs.godotengine.org/en/stable/tutorials/performance/gpu_optimization.html |
| S4 | Optimizing 3D performance | https://docs.godotengine.org/en/stable/tutorials/performance/optimizing_3d_performance.html |
| S5 | Using MultiMesh | https://docs.godotengine.org/en/stable/tutorials/performance/using_multimesh.html |
| S6 | Using servers | https://docs.godotengine.org/en/stable/tutorials/performance/using_servers.html |
| S7 | Thread-safe APIs | https://docs.godotengine.org/en/stable/tutorials/performance/thread_safe_apis.html |
| S8 | Using multiple threads | https://docs.godotengine.org/en/stable/tutorials/performance/using_multiple_threads.html |
| S9 | Pipeline compilations (ubershaders, 4.4+) | https://docs.godotengine.org/en/stable/tutorials/performance/pipeline_compilations.html |
| S10 | Vertex animation (animating thousands of fish) | https://docs.godotengine.org/en/stable/tutorials/performance/vertex_animation/animating_thousands_of_fish.html |
| S11 | Occlusion culling | https://docs.godotengine.org/en/stable/tutorials/3d/occlusion_culling.html |
| S12 | Visibility ranges (HLOD) | https://docs.godotengine.org/en/stable/tutorials/3d/visibility_ranges.html |
| S13 | Mesh LOD | https://docs.godotengine.org/en/stable/tutorials/3d/mesh_lod.html |
| S14 | Large world coordinates | https://docs.godotengine.org/en/stable/tutorials/physics/large_world_coordinates.html |
| S15 | Jolt Physics | https://docs.godotengine.org/en/stable/tutorials/physics/using_jolt_physics.html |
| S16 | Physics interpolation | https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/index.html |
| S17 | Navigation: optimizing performance | https://docs.godotengine.org/en/stable/tutorials/navigation/navigation_optimizing_performance.html |
| S18 | Navigation path query objects | https://docs.godotengine.org/en/stable/tutorials/navigation/navigation_using_navigationpathqueryobjects.html |
| S19 | Background loading | https://docs.godotengine.org/en/stable/tutorials/io/background_loading.html |
| S20 | GDScript static typing | https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/static_typing.html |
| S21 | GDScript typed instructions (blog) | https://godotengine.org/article/gdscript-progress-report-typed-instructions |
| S22 | AnimationMixer (callback_mode_process, advance) | https://docs.godotengine.org/en/stable/classes/class_animationmixer.html |
| S23 | WorkerThreadPool (every task must be waited on) | https://docs.godotengine.org/en/stable/classes/class_workerthreadpool.html |
| S24 | Godot 4.4 release (ubershaders, Jolt, 3D physics interpolation) | https://godotengine.org/releases/4.4/ |
| S25 | `instance_geometry_get_shader_parameter_list` made a syncing call (4.7.2) | https://github.com/godotengine/godot/pull/120858 |
| S26 | get_property_list/duplicate() regression from S25 (10 calls 1 ms -> 85 ms on a worker; not fixed) | https://github.com/godotengine/godot/issues/125919 |
| S27 | ProjectSettings (thread_model experimental; cluster elements; shadows; scaling_3d modes) | https://docs.godotengine.org/en/stable/classes/class_projectsettings.html |
| S28 | Engine source: which RenderingServer calls sync (`FUNC*R*`, `FUNC*S*` in server_wrap_mt_common.h) | https://github.com/godotengine/godot/blob/master/servers/server_wrap_mt_common.h |

Key facts used: a RenderingServer getter (`mesh_get_surface` behind `surface_get_arrays`, `multimesh_get_buffer`,
`texture_2d_get`, `instance_geometry_get_shader_parameter_list` behind `get_property_list`/`duplicate()` on any
GeometryInstance3D in 4.7.2) blocks the caller until the render thread drains (S25, S26, S28); `ArrayMesh.get_aabb()`
is cached and does **not** sync (S28). Every WorkerThreadPool task must be waited on or it leaks (S23). Containers may
be read across threads but not grown while another thread reads (S7). Fading visibility ranges draw transparent
during the fade (S12). Occlusion culling has a CPU cost and suits enclosed scenes; open scenes gain more from LOD and
visibility ranges (S11, S27). `thread_model=2` is experimental (S27).

## 2. Verdicts, practice by practice

### Frame loop and scripts
| Practice (source) | Verdict | Evidence | Fix / gain |
|---|---|---|---|
| Few nodes doing per-frame work; event-driven over polling (S2) | **partly** | 50 scripts define `_process`, 2 `_physics_process`; ticker.gd:117 is the one tick for registered systems, relevance.gd judges tiers once a frame. All 50 are managers (one node each), except **horse.gd:338** (one per horse, own camera + AnimLOD check every frame, 0.06 ms/frame measured in a battle). | horse into Ticker: ~0.05 ms; low priority |
| Disable processing when idle (S2) | followed | set_process(false) in realm_chunks, rivers, roads, army_near, walking, cinematics, omens, control, anim_lod, stone_wall; nav_world.gd `_idle()` early-out | - |
| Static typing in hot code (S20, S21: typed opcodes 25-70% faster) | **partly** | Declarations are typed (army.gd 455 typed / 9 untyped `var`, army_field 371/4, mover 175/0). Loop variables are mostly untyped: army.gd 125 untyped `for` vs 2 typed, army_field 83/3, town_scenes 110/3, field_cells 37/0. Many hot containers are plain `Array`/`Dictionary` read as Variant. | Typed loop vars + `Array[T]`/Packed arrays in the per-man loops (army.gd 2178-2212, field_cells.gd 265-437): ~5-15% of those loops' time |
| No per-frame allocation in hot loops (S2) | **partly** | `Data.num/value` (string concat key + now a mutex, 0.5 us/call measured) inside per-frame functions: army.gd 2169-2174 (6 per regiment per frame), army.gd:1971, army_field.gd:1128 (per man). `marks.duplicate()` per regiment on resize only. | Hoist to static vars at load: ~0.05-0.1 ms/frame in a battle |
| Cache node lookups (@onready / held refs) (S2) | **partly** | 30 `get_node`/`$` in play code; hot ones: npc_mind.gd:80/84/96/372/879/901/933 `get_node_or_null("Anim")` per mind step; army.gd:2167 `get_node_or_null("Mover")` per regiment per frame | Hold the ref at spawn: small (<0.05 ms) |
| Timers: avoid node/timer churn (S2) | **partly** | 25 `Timer.new()` in play code (one per beast animals.gd:52, per drilling soldier town_life.gd:674/697, per yielding path mover.gd:1358); 41 `create_timer` outside tools (sound_v2 4, army_field 4, army 4). SceneTreeTimer is light and self-freeing; per-instance Timer nodes each process while running. | Move per-instance clocks into Ticker: small |
| Signals not in storms (S2) | followed | 452 connects, 200 emits; per-frame emits not found in hot loops; awareness emits record_changed per changed record (event-driven by design) | - |
| Per-frame node creation/freeing; pooling (S2) | **partly** | Pools exist (pool.gd; blood.gd emitters reused, B10). Open: villagers freed and remade across the view (T13), runner Node3D + Mover per man made in one frame (B6), siege arrows a node + tween each (B10) | Pools: removes 30-180 ms spikes, not the median (ISSUES T13/B6/B10) |

### Threads
| Practice (source) | Verdict | Evidence | Fix / gain |
|---|---|---|---|
| No unsynchronised shared state between workers and main thread (S7) | **violated -> fixed** | data.gd `_files`/`_found` (crash: "double free or corruption"); cache.gd:27 `_all` grown from static initialisers on loader threads while swept; scene_cache.gd:151 `cold` + `Assets.keep` (emits a ticket's `ready` on a worker); nav_world.gd `_unpack` walking `_chunks`/`_all` while `stop()` clears them; nav_world `_split` reading the in-tree terrain's `_tiles`/`_river` on workers; gpu_probe.gd `_ms` from the render thread; kept.gd `code()` first-call sweep unlocked | Commits 9ca1ab90, 242ae903, bbf75108, 4f476371, 5ff2fd1e, 81cfaf2a. Gain: hangs/crashes removed; no frame cost |
| Wait on every WorkerThreadPool task (S23) | **violated -> fixed** | nav_world.gd:201/221/960/1194 and perf_tools `_flush_log` were fire-and-forget (each nav bake holds its LandFaces) | PerfTools.loose()/reap_loose() (4f476371): no leak per rebake |
| Scene tree only on the main thread; build off-tree on workers (S7, S8) | followed | Jobs.run/then, town_store/realm_chunks/people_store build off-tree; T18 (propagate_notification from a worker, towns.gd:487) still open | T18 open |
| Use ResourceLoader threaded loading, not blocking load in play (S19) | followed (own loader) | jobs.gd:17-21: own loader threads because load_threaded_request deadlocked with thread_model 2; assets.gd tickets; SCENE-COLD gate = 0 | - |
| Threaded renderer (S27: experimental) | deliberate | project.godot:40 `thread_model=2` with its deadlock workarounds documented (jobs.gd:17-21) | Keep; note the experimental warning |
| Never call syncing RenderingServer getters per frame or per copy (S25, S26, S28) | **partly** | Fixed before: mesh_cpu.gd, kept_mesh.gd, vat_crowd.gd:257 (dye from meta, not get_instance_shader_parameter). Open: **town_store.gd:104 `c.duplicate()` and :142 `scene.pack()` on in-tree/whole towns** (each GeometryInstance3D hits the syncing shader-parameter list in 4.7.2; other agent's file), bulk.gd:253-255 `surface_get_arrays` + `mesh_get_surface` (W8), realistic.gd:116/856 (once per model), rivers.gd:183 and army_visual.gd:139 (bake-miss only), forest.gd:252 (census only). heraldry.gd:211 per castle piece **fixed** (f4ac1eb6). `get_aabb()` (32 sites) does not sync: fine. | town_store: avoid duplicate()/pack() of live geometry (copy from the kept file or `DUPLICATE_*` on a pre-tree copy): removes the 60-150 ms town copy frames |

### Rendering
| Practice (source) | Verdict | Evidence | Fix / gain |
|---|---|---|---|
| Pipeline cache + ubershaders + warm-up (S9) | followed | project.godot:59-62 shader and pipeline caches; shader_warm.gd variants (distance fade modes, etc.) | - |
| MultiMesh for many copies (S5, S4) | followed | 20 MultiMesh sites: forest.gd batches, vat_crowd.gd, bulk.gd, batch.gd, army VAT per troop | B9: one MultiMesh per side and kit instead of per 8-man troop (~100 draws -> ~10) |
| Write MultiMesh data in bulk, not per instance (S5, S6) | **violated** (M1) | army.gd:2208 `vat.multimesh.set_instance_transform(s, ...)` per man per frame, plus `_blot` per man | Keep a CPU PackedFloat32Array of the buffer and `RenderingServer.multimesh_set_buffer` once per troop per frame: ~0.2-0.5 ms/frame in a battle |
| Vertex animation for crowds (S10) | followed | vat_crowd.gd + crowd_vat.gdshader (townsfolk), army_vat.gdshader (soldiers) | - |
| Animation: manual/low-rate updates far away, off when unseen (S4, S22) | followed | anim_lod.gd:108 sets every registered mixer to MANUAL and advances by distance; horse.gd:105 and animals.gd:153 register; on_screen.gd/view_tier.gd:250 VisibleOnScreenEnabler3D; people.gd:1619 sets IDLE only for released close-up stages | - |
| Visibility ranges / HLOD (S12) | **partly** | 47 `visibility_range_end` sites; fade.gd:24 uses `VISIBILITY_RANGE_FADE_SELF` (transparent during the fade, two tiers drawn at once: W11) | FADE_DISABLED where a dither fade is not seen; needs side-by-side shots (W11) |
| Mesh LOD (S13) | followed | play: threshold 16 px (project.godot:55), finest 1.0 (main.gd:881); lod_bias set on 31 sites | - |
| Occlusion culling only where it pays (S11, S27) | **kept (measured)** | project.godot:56 on; one occluder per town (towns.gd:958) and per land chunk (occluders.gd:83) (W10) | A/B (section 5): no measurable difference either way; stays on. `GOC_LOOK=noocc` kept for later A/Bs |
| Lights: few, no shadows, fade with distance (S3, S4) | followed | 13 OmniLight3D.new; every one through fade.gd:31 `light()` (distance_fade 40 + 10); sun shadows off (main.gd:927), atlas 256 | - |
| Expensive environment effects (S3) | followed | SDFGI, SSAO, SSIL, volumetric fog, glow off in every mode (main.gd:956-961); height fog only | project.godot:47-48 SDFGI tuning is dead config |
| AA and upscaling (S27) | followed | play: FSR1 at 0.67 + FXAA, no MSAA/TAA (main.gd:878-915); finest supersamples | - |
| Clustered elements budget (S27: lower helps GPU) | kept | project.godot:39 `max_clustered_elements=4096`: needed by ~1000 ground decals a town (W2) | Lower after W2 moves decals into the ground shader |
| Decals and overlays (S3) | **violated** (W2, W4) | terrain.gd:1152, roads.gd:1119, wear.gd:222 decals to 175-210 units; weather_fx.gd:241-277 second pass on every building in rain/snow | Ground paint in the terrain shader; wet/snow from the global uniforms: GPU 1-3 ms in towns |

### Physics and navigation
| Practice (source) | Verdict | Evidence | Fix / gain |
|---|---|---|---|
| Jolt; low tick rate; picking off (S15, S16) | followed | project.godot:28-31: 30 ticks, 2 steps max, picking off, Jolt; physics 0.8 ms p50 in a battle | - |
| Few bodies and areas per character (S2) | followed | 1 Area3D (host_pick.gd:19, monitoring off), 1 CharacterBody3D (interior.gd:103); people have none | - |
| Navigation: server queries, not an agent per character; avoidance only where needed; async map sync (S17, S18) | followed | 1 NavigationAgent3D reference (perf_tools only); mover.gd uses NavigationServer3D directly, avoidance toggled near the lens (mover.gd:541, 628); project.godot `map_use_async_iterations=true`, multi-thread bakes | - |
| Large worlds: stay near origin or use doubles (S14) | n/a | realm spans tiles * 4 units, well inside float precision | - |

## 3. Top 15 by expected frame-time gain (steady play: busy town and battle, shared GPU)

| # | Practice (source) | Our code | Change | Expected gain | Look risk |
|---|---|---|---|---|---|
| 1 | No render-thread syncs from duplicate()/pack() of live geometry (S25, S26) | town_store.gd:104 `c.duplicate()`, :142 `scene.pack(root)` on a worker | Copy from the kept file / build the copy before it enters the tree; never duplicate in-tree GeometryInstance3D in 4.7.2 | the 60-150 ms town-copy frames (p99), some p90 while panning | none (same nodes) - **other agent's file** |
| 2 | Bulk MultiMesh writes (S5, S6) | army.gd:2208 per-man `set_instance_transform` every frame (M1) | CPU buffer per troop + one `multimesh_set_buffer` | 0.2-0.5 ms battle median | none |
| 3 | Few draw calls: one MultiMesh per kind (S4, S5) | ~100 draws: MultiMesh, VAT material, banner, bar, decal per 8-man troop (B9) | One MultiMesh per side and kit; per-instance custom data for colour | GPU + render-thread ~0.5-1 ms in battle | none if per-instance colour equals per-material colour |
| 4 | Work on change, not per frame; per-man state in packed arrays (S2) | army_field.gd 900-922 runner Node3D + Mover per man; `toward()` per man per frame (B6) | Per-man interpolation in PackedVector3Arrays, goals per tick | 1-3 ms battle median | none |
| 5 | Avoid repeated per-frame queries (S2) | five height asks per man per frame (B3: army_field.gd:1002, mover `_put`, army.gd:2203) | One cell grid with heights per field | 0.5-1 ms battle | none |
| 6 | Spread or thread heavy ticks (S8) | field_cells.gd 265-437 whole field every 0.26 s (B5) | ring search on cells or the tick on a worker | removes 5-15 ms every 0.26 s (p90) | none |
| 7 | Decals cost per pixel; prefer shader paint (S3) | ~1000 Decals a town (W2) | paint into Terrain3D control/colour maps | 1-3 ms GPU in towns | must be shot-proven |
| 8 | Avoid second material passes (S3) | weather_fx.gd 241-277 material_overlay / next_pass in rain and snow (W4) | read the wet/snow globals in the main shaders | 1-2 ms GPU in weather | must be shot-proven |
| 9 | Occlusion culling only where it pays (S11) | on, occluders per town and per land chunk (W10) | **measured: no gain from turning it off; left on** | 0 | none (culling only) |
| 10 | Thread safety (S7) | data/cache/scene_cache/nav_world races | **done** | removes hangs and crashes at load | none |
| 11 | Wait on every pool task (S23) | nav and log tasks never waited | **done** | stops memory growth per nav rebake | none |
| 12 | Crowd flush on change (S2) | vat_crowd.gd 382-388 reads every member's transform every frame (M8) | dirty list from the movers | 0.2-0.5 ms in a busy town | none |
| 13 | Visibility-range fade without transparency (S12) | fade.gd:24 FADE_SELF (W11) | FADE_DISABLED or dither in the material where the switch is under a pixel | GPU 0.2-0.5 ms in towns | must be shot-proven |
| 14 | Typed loops in hot GDScript (S20, S21) | army.gd 125 / army_field 83 / field_cells 37 untyped `for` | `for s: int in`, `Array[Vector3]` / Packed arrays in the per-man loops | 5-15% of those loops (~0.1-0.3 ms battle) | none |
| 15 | No lookups by string per frame (S2) | Data.num/value in per-frame paths (army.gd:1971, 2169-2174; army_field.gd:1128); get_node_or_null per step (npc_mind, army.gd:2167) | hoist to static vars / held refs | ~0.05-0.15 ms | none |

## 4. Changes on bp/practices

| Commit | Practice | Files | Gain |
|---|---|---|---|
| 9ca1ab90 | Thread safety (S7) | data.gd: Data caches under a Mutex | removes load hang / "double free or corruption" |
| 242ae903 | Thread safety (S7) | cache.gd: registry copy-on-write under a lock | removes a latent crash |
| bbf75108 | Thread safety (S7) | scene_cache.gd: a worker's cold read only reads; stored on the main thread | removes a latent crash and signals on a worker |
| 4f476371 | Wait on every task (S23); thread safety (S7) | perf_tools.gd loose()/reap_loose(), log flush waited; jobs.gd reaps each frame and makes Kept.code() at boot; nav_world.gd pack on copies | no leaked pool entries; no clear-while-iterating crash |
| 5ff2fd1e | Thread safety (S7) | nav_world.gd: bakes read a water snapshot, not the in-tree terrain | removes a race on terrain rebuild |
| 81cfaf2a | Thread safety (S7) | gpu_probe.gd samples under a Mutex | test aid |
| a623c6fe | No RenderingServer sync per copy (S28) | heraldry.gd peak via MeshCpu | one sync per mesh, not per castle piece |
| d075b5c8 | No lookups by name in hot loops (S2) | army.gd `_follow`/reform, army_field.gd stride hold: Data values read once | ~0.05-0.1 ms in a battle (below the run-to-run noise) |
| 031725d2 | Occlusion culling A/B (S11) | perf_tools.gd `GOC_LOOK=noocc` | measuring aid |

Not changed, with the reason:
- Bulk MultiMesh writes in army.gd (#2): the bulk path exists (vat_crowd.gd `_put_xf` + `Bulk.send`), but army.gd
  also writes transforms at :1120 and field_host.gd:72, and the addon writes custom data per man. A CPU buffer would
  need all three to write through it. Filling 20 floats a man in GDScript costs about as much as the per-man server
  call, so the gain is small unless the buffer is filled natively (goc_native) or on the GPU. Left for M1 or B9.
- town_store.gd duplicate()/pack() (#1): the other agent's file (render syncs). It is listed here and not touched.
- Architectural items #3-#8, #12, #13 are ISSUES M1/B9/B6/B3/B5/W2/W4/M8/W11. #7, #8 and #13 change pixels and need
  side-by-side shots before they can land. All of them are bigger than one practice commit.
- Typed loop variables (#14), per-instance Timers into Ticker, horse `_process` into Ticker: each is under 0.1 ms,
  below what a drawn run on this shared machine can resolve (run-to-run noise is about 2x on the median; see
  section 5).

Measurements and the occlusion A/B: section 5.

## 5. Before and after

Drawn runs: `realm/tools/perf_gate/{battle,pan}.sh`, GOC_PERF_PROBE=1, each under `flock /tmp/goc-gpu.lock`. Play
frames are measured as in goc-play's evaluate.py (from the first frame with 300 or more draws). The machine is shared:
load average 22-40 on 24 cores, and the GPU was 99% busy with other work during the runs.

| Run | Code | frame p50 | frame p90 | frame p99 | process p90 | gpu p50 | >200 ms | peak video |
|---|---|---|---|---|---|---|---|---|
| r4 battle (other agent, 19:36) | 74ba42e2 | 80.6 | 175.7 | 359.9 | 256.1 | 8.1 | 148 | 5433 |
| base2 battle (21:30) | bp/practices, occlusion on | 17.1 | 45.5 | 92.7 | 99.8 | 14.0 | 12 | 5500 |
| noocc battle (21:10) | bp/practices, occlusion off | 17.5 | 51.0 | 119.3 | 113.8 | 14.0 | 23 | 5409 |
| r4 pan (other agent) | 74ba42e2 | 19.3 | 42.0 | 105.7 | 131.0 | 14.8 | 45 | 5456 |
| base pan (21:00) | bp/practices, occlusion on | 10.3 | 25.0 | 49.1 | 66.1 | 8.5 | 10 | 5355 |
| noocc pan (21:20) | occlusion off | 20.4 | 82.8 | 276.8 | 155.7 | 15.1 | 142 | 5451 |
| noocc2 pan (21:38) | occlusion off | 18.1 | 40.5 | 80.3 | 84.3 | 14.7 | 20 | 5390 |
| base2 pan (21:46) | occlusion on | 18.4 | 43.5 | 91.2 | 83.2 | 14.8 | 22 | 6018 |

Reading it:
- **Occlusion A/B:** the back-to-back pair (noocc2 21:38, base2 21:46) is level on every measure: 18.1 vs 18.4 ms
  p50, 14.7 vs 14.8 ms GPU. Occlusion culling neither pays nor costs here, so it stays on. Turning it off cannot change
  the look, but there is nothing to gain from it.
- **Run-to-run noise is about 2x:** the same code gave a pan p50 of 10.3 ms at 21:00 and 18.4 ms at 21:46, and the
  GPU p50 went from 8.5 to 14.8 ms with no change of ours. Other GPU work decides the numbers. A gain under ~1 ms
  cannot be seen in these runs.
- **vs r4 (74ba42e2):** the battle went from 80.6/175.7 ms p50/p90 to 17.1/45.5. Most of that difference is not this
  branch's doing: r4's battle window was dominated by town loading at a busier hour. The frame-time commits here
  (heraldry, the Data hoist) are worth well under 1 ms. This branch's measurable result is 0 script errors, no hang or
  crash in 7 drawn runs (the data.gd race used to hang or crash the load), and no leaked pool tasks.
- **Look:** none of the commits touch drawing (thread locks, reaping, the same vertices read from a CPU copy, the
  same data values read once). The occlusion toggle is a culling switch, and it is not left on. Shots are kept under
  /tmp/goc-bp-*/shots. They come from the same camera spots, but the game clock differs between runs (winter in one,
  autumn in another), so a pixel diff measures the season, not the change. 00-kingsmere side by side shows the same
  buildings, walls and trees.

## 6. Round 2: battles and towns (GOC_LOOK=costs)

Between-run noise on this shared GPU is about 2x, so the open GPU items were measured inside a single run.
`GOC_LOOK=costs` (16f7a1ae) turns each item off for 8 s against an 8 s baseline just before it, three rounds, with
the camera parked (town: Kingsmere; battle: the allied battle at spot t3). Each row below is GPU ms saved by turning
the item off, one number per round. Runs costs2-town 22:17 and costs2-battle 22:34, under the lock, after the asset
restore. The earlier costs-battle run overlapped the 22:09-22:12 asset outage and is discarded.

| Item | Town (3 rounds) | Battle (3 rounds) | Done? |
|---|---|---|---|
| W4 roof snow/wet overlay pass | before fix (costs-town 21:55): 1.25, 1.35, 2.69; after: 5.34, 0.10, 1.26 | 0.75, 0.14, -1.02 (dry) | **503988af**: the overlay discards fragments it would blend at alpha 0. Pixel-identical by construction (blend_mix at alpha 0 leaves dst unchanged). The gain is below this noise. |
| W2 ground decals (all hidden) | 3.14, 3.17, 2.28 | 0.27, 1.94, 1.90 | **No.** The clearest GPU item (~2-3 ms in town). Decals are already distance-faded (terrain.gd:1186) and ring decals are hidden when idle (army.gd `_mark`). The fix is to paint roads, squares and fields into the Terrain3D colour/control maps at bake. That's a bake and terrain-shader project: the look has to match decal blending, normal_fade on slopes and snow thinning (paint_snow). Not one commit. |
| W11 visibility fade SELF -> DISABLED | -1.29, -1.15, 4.21 | 2.58, 1.84, 1.33 | **No.** ~1.5-2 ms in battle, unclear in town. DISABLED or hide/show makes tiers pop instead of cross-fade. That shows in motion and in any still taken inside a fade band, so it can't be proven identical. A dither fade needs every faded material to sample the fade itself. |
| B9 troops' VAT draws (all hidden) | n/a | 3.46, 1.21, 1.02 | **No.** This is the upper bound for all troop drawing. Merging regiments saves only the per-draw share. Each regiment has its own ShaderMaterial (team colour, arms texture), and colour/custom data already carry VAT state, so a merge needs a per-instance colour channel in army_vat.gdshader. |

CPU side of a battle (base2-battle, ms per frame averaged over play): movers 0.76, movers.steer 0.58,
movers.put_clear 0.14, movers.drive 0.15 (B6: about 1.7 ms of Mover per man); ground.clear_points 0.62 (the paced field
search, not steady); anim_lod 0.85; field.walk_men 0.26; army (the M1 per-man transform loop, whole) 0.24.
- **M1 bulk write: not done.** The whole loop costs 0.24 ms and still regiments already skip it (`men_still`). A
  GDScript buffer fill costs about what the per-man call does, and transforms are also written at army.gd:1120,
  field_host.gd:72 and by the addon's tweens. Gain under 0.1 ms, below noise.
- **B6 men as data: not done.** About 1.7 ms. Mover.toward must be asked every frame or the man stands (steer.lapse),
  and steering, rerouting, clear-ground checks and RVO avoidance live in the Mover. Moving men into packed arrays
  re-implements that and changes how men move, which shows on screen. A design change, not a practice fix.
- **B3 heights / B5 field search: not done.** land.field 0.23, field.keep_up 0.13 ms. The field search
  (resume.battle:field 1.18 and ground.clear_points 0.62 averaged) runs at battle start on the frame pot, not in
  steady play.

Found along the way (not mine to fix here): one 17.5 s frame in `army.raise.baggage` (costs2-town, 65.8 s, stage
towns.read). One cart's raise blocked (scenes.cart or Heraldry.standard waiting on a read). Every run logs 4-7
SLOW-FRAME lines naming it, usually 200-350 ms.
