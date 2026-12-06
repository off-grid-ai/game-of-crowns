# Performance gate

RULES 14: a regression fails like a test, not found by eye in a probe log. Lives in `realm/tools/perf_gate/`.

## Run it

```
realm/tools/perf_gate/perf_gate.sh                # title + pan + battle, then evaluate (~15 min, run in background)
realm/tools/perf_gate/perf_gate.sh pan            # one run, the others evaluated from what is in $GATE_OUT
realm/tools/perf_gate/perf_gate.sh --eval-only    # just re-evaluate the logs
python3 realm/tools/perf_gate/evaluate.py --title DIR --pan DIR --battle DIR   # any run dirs
```

Runs go to `$GATE_OUT/{title,pan,battle}` (default `/tmp/goc-gate`) with `GOC_PERF_PROBE=1`. Before each run the
driver waits until no drawn Godot is up and the GPU has at least `GATE_MIN_FREE_MIB` (8000) MiB free.

| Run | Script | What it does |
|---|---|---|
| title | `title.sh` | title screen, 30 s |
| pan | `pan.sh` | new chronicle, camera to Kingsmere, Rosegarden, Bitterford, back |
| battle | `battle.sh` | allied field battle at Kingsmere, 14 camera spots |

## Mechanics pre-step

Before any drawn run (and in `--eval-only`), `perf_gate.sh` runs the game's mechanics headless (no GPU, ~20 s):
`cd realm && godot --headless --path . -s tools/mechanics/scenarios.gd`, then `node tools/mechanics_test.mjs` and
`node tools/stance_morale_test.mjs` in `bridge/` when they exist. Any `FAIL` line, or no final `mechanics: 0 failures`
line, fails the gate with exit 1, and so does a non-zero exit after the last line (an abort, 134: the quit's heap
crash, fixed 2026-12-06, see the quit row). Log: `$GATE_OUT/mechanics.log`. `--mechanics-only` runs just this;
`GATE_MECHANICS=0` skips it (say why in the commit).

| Scenario | What it proves |
|---|---|
| vocab | `data/happenings.json` loads; every kind realm code posts (Happen.post/seen, awareness emit, minds witness, Danger.raise) is in it |
| danger | a fire posted through happen.gd makes `Danger.should_flee` answer near it and stay quiet far off (SKIP without danger.gd) |
| rout | the bridge's battle payload (battles.js `morale`, `heart`, `routing`, `routAt`) read by `army_field.gd heart_of`; with no decay the field breaks exactly when hosts.js `routs` does; `minds.regiment` has its `flee` state |
| happen | danger kinds forwarded to Danger, quiet kinds not, aliases resolved, reach in game units, posts stamped on WorldClock |
| clocks | happen.gd, army_field.gd, army_mind.gd read the wall clock only in prints |
| quit | no cache (cache.gd) keeps a lambda: one kept in a static to the engine's teardown outlived its script and crashed every quit ("double free or corruption") |

## What it checks (`budgets.json`)

A metric fails when actual > budget. Video memory comes from the `PERF video=` lines (title: the last; pan and
battle: the peak); frame times come from `frames.tsv`; `SCENE-COLD` and `SCRIPT ERROR` are line counts in `game.log`.
A missing run, log or metric fails.

- Memory budgets: the round-2 runs (2026-12-05) + ~5%: title 1397 MB, pan peak 6312 MB, battle peak 5645 MB.
- Frame budgets: the owner's target in every run: worst frame at most 250 ms, at most 5 frames over 200 ms.
  Pan and battle fail these today; they are listed in `known_open`.
- `SCENE-COLD` 0, script errors 0.
- Steady play (pan and battle): the spike budgets above miss a game that is slow every frame (r4: battle at a median
  81 ms, 12 fps, passed none of them yet failed nothing new). Measured on the **play frames** only: from the first frame
  with 300 or more draw calls (the realm on screen) to the run's end; the title and loading frames before it run at
  300 fps and hid the slowness in the run's median.
  - `frame_p50_ms` 16.7 and `frame_p90_ms` 33.3: wall time between frames (`frames.tsv` `ms`).
  - `process_p90_ms` 16: the `process_ms` column, Godot's `TIME_PROCESS`. Read it with care: the engine reports the
    **slowest** process step (every node's `_process`, navigation, `RenderingServer.sync` and the draw call) of the
    last second, refreshed once a second, so p90 16 means about nine seconds in ten have no frame whose process step
    took over 16 ms. It is not a per-frame time.
  - `smooth` at least 80: the share (%) of play time spent in frames of 16.7 ms or less. A floor, written
    `{"min": 80}` in `budgets.json`.
  - Also measured and written to `gate.json` (`measured`), not budgeted: `frame_p99_ms`, `gpu_p50_ms`, `gpu_p90_ms`,
    `play_frames`.

### Where a slow frame's time went (`frames.tsv`, `GOC_PERF_PROBE=1`)

Besides the columns above, each line ends with the frame's main-thread phases (`perf_tools.gd` `_phase`):
`phys_n` physics steps run, `phys_ms` their wall time (physics scripts, navigation, the physics server's step),
`listen_ms` process_frame listeners (our staged coroutines), `nodes_ms` every node's `_process` (and the engine's own
internal process: animation mixers on the engine's clock, agents, particles), `after_ms` from the last node to the draw
call (deferred calls, timers, tweens, navigation, and `RenderingServer.sync`: the wait for the render thread),
`gap_ms` from the last draw call to this frame's start (audio, input, work done at the draw point, and on Wayland
the vsync wait: without the compositor's FIFO protocol Godot emulates vsync by waiting for its frame callback on the
main thread; battle 2026-12-05 gap 5.5 ms median, 21.8 p90 with vsync, 0.1 and 3.2 with `GODOT="godot
--disable-vsync"`), `rt_draw_ms` the render thread's draw of the last frame. `GOC_PERF_CENSUS=1` adds a `census` every
5 s once the loading card is off (animation mixers,
skeletons, particles, agents, bodies, 3D audio players, multimesh instances, nodes): a tree walk, so it is off in gate runs.

`evaluate.py` prints metric, budget, actual, result, writes `gate.json` in each run dir and
`perf_gate_summary.json` in their common parent. Exit **0** pass, **2** every failure is `known_open`, **1** anything else (including a failed mechanics pre-step).

## When to commit

Commit only when the gate exits 0, or exits 2 and each `known_open` entry names an open ISSUES item. A new failure (exit 1)
is fixed or explained in ISSUES before committing. When a known-open budget starts passing, the gate says so: take
it out of `known_open`. Lower a memory budget when a fix lands (new peak + ~5%); never raise one to make a run pass
without an ISSUES entry saying why.

## Owner calls (2026-12-06)

- Gate runs have vsync off (`common.sh`; `GOC_GATE_VSYNC=1` turns it back on). Players keep vsync; the gate measures the game, not Wayland's emulated vsync wait.
- No `process_p90_ms` budget: it is the engine's max per second. Frame p50/p90 and `smooth` are the gauge; process_ms is still recorded.
- Depth of field and sky stay until the frame spikes (land, towns arriving, navigation) are gone.
- The harvest/training keeps running during gate runs; never stop it.
