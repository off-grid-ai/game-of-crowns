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
line, fails the gate with exit 1. The headless run is judged by its printed lines, not its exit code: a pre-existing
heap bug can abort it (134) after it has printed. Log: `$GATE_OUT/mechanics.log`. `--mechanics-only` runs just this;
`GATE_MECHANICS=0` skips it (say why in the commit).

| Scenario | What it proves |
|---|---|
| vocab | `data/happenings.json` loads; every kind realm code posts (Happen.post/seen, awareness emit, minds witness, Danger.raise) is in it |
| danger | a fire posted through happen.gd makes `Danger.should_flee` answer near it and stay quiet far off (SKIP without danger.gd) |
| rout | the bridge's battle payload (battles.js `morale`, `heart`, `routing`, `routAt`) read by `army_field.gd heart_of`; with no decay the field breaks exactly when hosts.js `routs` does; `minds.regiment` has its `flee` state |
| happen | danger kinds forwarded to Danger, quiet kinds not, aliases resolved, reach in game units, posts stamped on WorldClock |
| clocks | happen.gd, army_field.gd, army_mind.gd read the wall clock only in prints |

## What it checks (`budgets.json`)

A metric fails when actual > budget. Video memory comes from the `PERF video=` lines (title: the last; pan and
battle: the peak); frame times come from `frames.tsv`; `SCENE-COLD` and `SCRIPT ERROR` are line counts in `game.log`.
A missing run, log or metric fails.

- Memory budgets: the round-2 runs (2026-12-05) + ~5%: title 1397 MB, pan peak 6312 MB, battle peak 5645 MB.
- Frame budgets: the owner's target in every run: worst frame at most 250 ms, at most 5 frames over 200 ms.
  Pan and battle fail these today; they are listed in `known_open`.
- `SCENE-COLD` 0, script errors 0.

`evaluate.py` prints metric, budget, actual, result, writes `gate.json` in each run dir and
`perf_gate_summary.json` in their common parent. Exit **0** pass, **2** every failure is `known_open`, **1** anything else (including a failed mechanics pre-step).

## When to commit

Commit only when the gate exits 0, or exits 2 and each `known_open` entry names an open ISSUES item. A new failure (exit 1)
is fixed or explained in ISSUES before committing. When a known-open budget starts passing, the gate says so: take
it out of `known_open`. Lower a memory budget when a fix lands (new peak + ~5%); never raise one to make a run pass
without an ISSUES entry saying why.
