# Heap crash: "double free or corruption" at every quit

Branch `fix/heap-crash` (from origin/main f51f4633), commit 370d91cb17e67d7bde8a7700f94f2f606490fc2d (`370d91cb`). Not pushed, not merged.

## What it was

Every headless run of the mechanics aborted after its last line: `double free or corruption (!prev)` or
`corrupted size vs. prev_size while consolidating`, exit 134. It was not the scenarios. A five-line `-s` script
that prints one line and quits aborted 3 runs out of 3. The abort happens in the engine's last teardown, on the
main thread, inside glibc `free`. Before the fix, gdb on the shipped binary showed `malloc_printerr("corrupted size
vs. prev_size while consolidating")` <- `_int_free_merge_chunk` <- addresses in godot (log /tmp/goc-crash/gdb2.log).
That binary is stripped, so the cause was found by elimination, then confirmed with an ASan build (below):

| Experiment (minimal script, 3 runs each) | Aborts |
|---|---|
| as on main | 3/3 |
| any one autoload removed (Jobs, Clock, AppServices, TouchScroll) | 3/3 each |
| every cache's held/dropped/stale callables cleared before quit | 0/3 |
| only the lambdas among them cleared (15 callables) | 0/3 |
| only the named-method callables cleared (5 callables) | 3/3 |
| fix applied, then one lambda put back (weapons.gd) | aborts again, and the new check FAILs |

## Root cause

Eight `static var` caches were made with inline lambdas as their `held` / `stale` callables:

- realm/scripts/ground.gd:101 (`ground hooks`)
- realm/scripts/mesh_cpu.gd:10 (`mesh arrays`)
- realm/scripts/nav_ground.gd:19, :21, :79, :298 (`town outlines`, `mesh feet`, `town layouts`, `mesh cells`)
- realm/scripts/bulk.gd:202 (`lighter meshes`)
- realm/scripts/people.gd:1404 (`undyed cloth`)
- realm/scripts/weapons.gd:136 (`weapon fits`)

`Cache.make` also adds each cache to cache.gd's own `static var _all` (realm/scripts/cache.gd:27), so the
lambdas live until cache.gd's statics are cleared in `GDScriptLanguage::finish()`. That happens after the
script that made them has been cleared, so the lambda is then the last holder of its own script.

Godot 4.7.2 frees things in the wrong order at that point. In `modules/gdscript/gdscript_lambda_callable.h`,
`GDScriptLambdaCallable` declares `GDScript::UpdatableFuncPtr function;` before `Ref<GDScript> script;`, so its
default destructor releases `script` first. The script is freed, and `~GDScript` frees its `func_ptrs_to_update`
list. Then `~UpdatableFuncPtr` (gdscript.cpp:1401) locks `script->func_ptrs_to_update_mutex` and calls
`list_element->erase()` on that freed memory. glibc catches it as a double free. A named function
(`Callable(script, "name")`) holds only an object id, so it carries no such hazard.

An ASan build of Godot 4.7.2 (same commit as the shipped binary, ed1daf0bf; at
~/wednesday/goc-crash-godot/src/bin/godot.linuxbsd.editor.x86_64.san) confirms it with symbols. With one lambda
put back (weapons.gd), the five-line script reports this (log /tmp/goc-crash/asan_regress.log):

    ERROR: AddressSanitizer: heap-use-after-free ... READ of size 8 thread T0
    #0 List<GDScript::UpdatableFuncPtr*>::Element::erase()        core/templates/list.h:133
    #1 GDScript::UpdatableFuncPtr::~UpdatableFuncPtr()            modules/gdscript/gdscript.cpp:1406
    #2 GDScriptLambdaCallable::~GDScriptLambdaCallable()          modules/gdscript/gdscript_lambda_callable.h:67
    ...  Callable / Variant / GDScriptInstance (the cache) / Array (cache.gd _all)
    #33 GDScript::clear()                                         modules/gdscript/gdscript.cpp:1453 (static_variables.clear)
    #34 GDScriptLanguage::finish()                                modules/gdscript/gdscript.cpp:2261
    #36 Main::cleanup()                                           main/main.cpp:5270

On the fixed tree, the whole mechanics run under ASan is clean: exit 0, `mechanics: 0 failures`, no ASan report
(log /tmp/goc-crash/asan_fixed.log).

Upstream fixed this same ordering on master in godotengine/godot 83ae7c94ef ("Fix use-after-free by reordering
members", 2026-08-18): `script` is now declared first, with a comment saying why. That fix is not in 4.7.2-stable,
which this project runs. The game-side fix below is still right once the engine has it, because a named function
is the cheaper and clearer thing to keep in a static.

cache.gd already said "No lambdas kept in statics: one outliving its script crashed the exit" for its own
`video_used` / `video_budget`. The same hazard came in through the arguments to `make()`.

## Fix

- realm/scripts/cache.gd: named `held_none`, `gone_id` and `gone_first_id` for the common cases; `is_lambda()`;
  `make()` push_errors when it is handed a lambda; the rule and its reason are in the header.
- The eight call sites above use those (weapons.gd gets its own `_fit_parts`). Behaviour is unchanged: the same
  bodies, now as static functions.
- realm/tools/mechanics/scenarios.gd: new `quit` scenario. It loads every script that makes a cache and FAILs if
  any cache keeps a lambda.
- realm/tools/perf_gate/perf_gate.sh: the "known heap bug" tolerance is gone. A non-zero exit after
  `mechanics: 0 failures` now fails the gate (exit 1). docs/perf/GATE.md says the same and lists the quit scenario.

## Proof

- 10 consecutive headless mechanics runs (`/tmp/goc-crash/ten.sh`, logs `/tmp/goc-crash/ten_*.log`): 10 of 10 exit 0,
  38 PASS, 0 FAIL, `mechanics: 0 failures`, 0 aborts, 0 SCRIPT ERROR. A second set of 10 (`more_*.log`) gave the same,
  so that is 20 in a row. Before the fix: 3 of 3 aborted (and every gate log in /tmp/goc-gate*/mechanics.log).
- The five-line quit script (`_min.gd`): 3 of 3 aborted before the fix, 0 of 3 after.
- `perf_gate.sh --mechanics-only`: exit 0 (mechanics 0 failures, both bridge tests ok).
- Native backtrace, before and after. Before: gdb on the shipped binary aborts in glibc free (gdb2.log), and ASan names
  the use-after-free (asan_regress.log, above). After: gdb on the shipped binary shows a normal exit ("Inferior 1 exited normally", no signal, "No stack";
  /tmp/goc-crash/gdb_after.log), and the ASan build runs the whole mechanics clean (asan_fixed.log).
- No battle run. Mac changed the rule mid-task: the machine is shared, so proof is headless only. One drawn run
  (goc_battle.sh) had already finished, and it never staged a battle because it stayed on the intro card: 8 minutes
  drawn, 0 SCRIPT ERROR, no abort (/tmp/goc-crash/battle1/game.log). The queued gate battle was cancelled seconds
  after it started.

## Open

- The played battle's `realloc(): invalid old size` at about 59 s (/tmp/goc-small-5 is gone) is not reproduced or
  explained here. This crash happens only at the engine's teardown, so it cannot cause a mid-run abort. Nothing
  covers the mid-run case now that drawn runs are off; the ASan build above is the tool for it when someone can run
  a played battle with it.
- Other statics still hold lambdas from other scripts until they are reaped (kept.gd `_held`, perf_tools.gd
  `_loose`). They are normally empty at quit, but one left there at a game's quit would hit the same engine bug.
  The cleanest end to it is a Godot with upstream 83ae7c94ef.
- realm/tools/rules_check.sh flags danger.gd:339 and shader_warm.gd:77. Neither file is touched here.
- The worktree has untracked hardlinked assets, a .godot/imported and baked copied from goc-probe, and a
  bridge/node_modules symlink, all needed for runs. None of it is staged.

Status: heap crash at quit fixed and committed on fix/heap-crash (370d91cb). Not pushed.
Proof: 20/20 headless mechanics runs clean, ASan clean; the played-battle abort is still unexplained.


# Battle crash during play (fix/battle-crash, from main 99013177)

This is the in-play `double free or corruption (!prev)` / `realloc(): invalid old size` crash. It is a different crash
from the quit-time one above.

## Root cause

Several threads allocate RIDs at once from engine RID owners that are not thread-safe.

- Under the thread-safe render server (thread_model 2), `*_create()` runs the `_allocate` half on the *calling*
  thread (servers/server_wrap_mt_common.h:58, FUNCRIDSPLIT). The RID owner behind it therefore has to be thread-safe.
- `RaycastOcclusionCull::occluder_owner` is `RID_PtrOwner<Occluder>`, and its THREAD_SAFE parameter is false
  (modules/raycast/raycast_occlusion_cull.h:159). That is true in 4.7.2 and still on upstream master.
- Every `Occluder3D` (here `ArrayOccluder3D`) calls `occluder_create()` in its constructor
  (scene/3d/occluder_instance_3d.cpp:138).
- `RID_Alloc::_allocate_rid` (core/templates/rid_owner.h:130-141) grows `chunks` and `free_list_chunks` with
  `memrealloc` and has no lock. Two threads growing it at once give exactly the two aborts seen in play:
  `realloc(): invalid old size` and `double free or corruption`.
- **Who allocates off the main thread.** Jobs' loader threads (realm/scripts/jobs.gd `_ld_loop`, LOADERS from
  data/jobs.json, 3 threads) call `ResourceLoader.load` on kept town and realm-chunk scenes.
  - 18 of 31 baked towns and the realm's woods_far chunks carry `ArrayOccluder3D` sub-resources, which
    realm/scripts/occluders.gd `land()` and towns.gd `_occlude` put there.
  - At the same time, the main thread builds occluders of its own: Occluders.land in realm_chunks.gd `_regraded`,
    and towns.gd `_occlude`.
- **Headless.** The same class hits the dummy renderer. Its `RID_Owner<DummyMesh/DummyMultiMesh/...>` owners are not
  thread-safe in 4.7.2, so any mesh loaded on a loader thread races. Upstream fixed this in 5a4e2e8 ("Make RID_Owners
  threadsafe in the Dummy Renderer").

## Evidence

- **Drawn play, gdb on the ASan build** (/tmp/goc-battlecrash/run6). `Occluder3D::Occluder3D` was constructed 6 times
  off the main thread, on threads 56/57/58 (Jobs' three loaders), through `ResourceLoader::load` ←
  `CoreBind::ResourceLoader::load` ← GDScript ← `CoreBind::Thread::_start_func`.
- **Engine only, no game code** (`occ_race.gd`): four threads construct `ArrayOccluder3D` in a loop. ASan stops at
  once with a heap-use-after-free:
  - where: `RID_Alloc<RaycastOcclusionCull::Occluder*, false>::_allocate_rid` (rid_owner.h:130)
  - called from: `RaycastOcclusionCull::occluder_allocate` (raycast_occlusion_cull.cpp:199) ← `occluder_create`
    (rendering_server_default.h:722) ← `Occluder3D::Occluder3D` (occluder_instance_3d.cpp:138)
  - freed by: the `realloc` in another thread's `_allocate_rid`

  The control, `occ_main.gd`, builds 300,000 occluders on the main thread only (thread_model 2, drawn, ASan) and
  stays clean. One allocating thread is safe; several are not.
- **Headless field_clash_probe on plain main** (/tmp/goc-battlecrash/clash-asan1/asan.3220045). ASan reports a
  heap-use-after-free:
  - where: `RID_Alloc<RendererDummy::MeshStorage::DummyMultiMesh,false>::_allocate_rid` (rid_owner.h:141)
  - from: `MultiMesh::MultiMesh()` inside `ResourceLoaderBinary::load`, on a Jobs loader thread
  - freed by: the `realloc` on another loader thread

  The stock binary gives exit 134 and signal 11 (clash-stock1).
- **Drawn ASan play runs did not abort.** run3, run4 and run5 (run5 is a full allied battle plus a played Crown vs
  raiders battle) each ran about 25 to 28 minutes clean. The race depends on timing, which matches Mac's crash
  appearing only after long play.

## The two leads from the towns suite

1. **chunks_active_probe abort at quit, and roads_order_probe.** These are the same class: chunk and town scenes
   loaded on Jobs' loader threads race the dummy renderer's mesh owners (headless) and the occluder owner.
   realm_chunks `_make` instantiating on workers is not the problem. The allocation happens earlier, inside
   `ResourceLoader.load` on the loader thread.
2. **"/root: The caller thread can't call propagate_notification()" then signal 11** (suite_main/town_ground_probe.log:929).
   No game code touches the tree here. The crash handler raises that error after the fact:
   - crash_handler_linuxbsd.cpp:109 calls `get_main_loop()->notification(NOTIFICATION_CRASH)` on the thread that
     crashed;
   - SceneTree::_notification passes it to `get_root()->propagate_notification`;
   - node.cpp:2578 `ERR_THREAD_GUARD` refuses the call because that thread is a worker.

   The real fault is the SIGSEGV on the worker before it. The backtrace begins at a thread start, not at main. The
   ASan run above names it: a dummy RID owner race.

   gdb on `Node::propagate_notification if $_thread != 1` found no tree access from a worker in town_ground_probe
   (/tmp/goc-battlecrash/tg1.log).

Both leads come from the same root cause as the battle double free. The headless form hits the dummy owners. The
drawn form hits the occluder owner.

## Fix: proposal, not done

Under the hard rules this is not done. Each correct fix needs either a re-bake of every kept scene or a custom engine
build, and both are Mac's call. "The tree is touched only on the main thread through Jobs" does not cover this crash:
the race happens inside `ResourceLoader.load` on Jobs' loader threads, before anything reaches the tree. Serialising
the loaders, or using a single loader, would only mask it, because the main thread still allocates occluders while
loads run.

**A. Engine (smallest, fixes the whole class).** Build a Godot 4.7.2 with:

- `RID_PtrOwner<Occluder, true> occluder_owner;` (modules/raycast/raycast_occlusion_cull.h:159). This is a one-word
  change. Upstream it too.
- A backport of 5a4e2e8 for the dummy renderer, which is headless only.

| | |
|---|---|
| Files | the engine only, no game change |
| Risk | low; the owner gains a mutex on create/free, and occluders are created rarely |
| Cost | the game ships a custom engine build |
| Verify | `occ_race.gd` and field_clash_probe under ASan go from abort to clean; 10 headless suite runs clean |

**B. Game (no custom engine) at the owners Kept + Occluders.**

- Kept scenes stop carrying `Occluder3D` resources. Occluders.land and towns `_occlude` store the box or array data as
  metadata on the OccluderInstance3D, and Occluders builds the `ArrayOccluder3D` on the main thread when the node
  goes into the tree (Jobs `then` / a ticket's `done()`).
- Guard for the class:
  - `Kept.keep` push_errors on any scene that carries an `Occluder3D`;
  - a probe loads every baked town and realm file and FAILs if any OccluderInstance3D has an occluder resource.
- Proof the guard works: put one occluder back into a kept scene and show the probe FAILs.

| | |
|---|---|
| Files | realm/scripts/occluders.gd, towns.gd (`_occlude`), kept.gd, realm_chunks.gd (apply), one new probe in realm/tools |
| Cost | a full re-bake: the kept.gd `code()` fingerprint changes, so every town and chunk is baked again through bake.sh |
| Risk | medium; occluders appear one frame later, and the bake takes time on the shared box |
| Limit | headless runs still race the dummy mesh owners for every mesh loaded on a loader; only A fixes that |

Recommendation: A, plus upstream PRs for the occluder owner. B only if a custom engine is ruled out.

## Repro files

- /tmp/goc-battlecrash/empty/occ_race.gd (headless, about 1 s to abort under ASan)
- /tmp/goc-battlecrash/occ_tm2/occ_main.gd (control, main thread only)
- /tmp/goc-battlecrash/clash.sh (field_clash_probe headless)
- /tmp/goc-battlecrash/occ_gdb.cmd (catches `Occluder3D` built off the main thread)

The ASan drawn runs need `ASAN_OPTIONS=protect_shadow_gap=0` (NVIDIA Vulkan). They also need occlusion culling off
in an untracked realm/override.cfg, because embree's `checkPadding16` over-reads Godot's unpadded occluder vertex
buffer (raycast_occlusion_cull.cpp:468). That over-read is benign and engine-side, but ASan stops on it first.

## Open

- No fix committed (see the proposal above).
- Mac's played-battle crash was not reproduced end to end under ASan. The occluder race is the cause by mechanism and
  the engine repro, not by a captured in-play backtrace.
- realm/override.cfg in the worktree is for the hunt only. It is untracked and not committed.
