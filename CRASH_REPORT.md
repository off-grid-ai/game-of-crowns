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
