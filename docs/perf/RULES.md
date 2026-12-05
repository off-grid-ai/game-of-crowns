# Game of Crowns performance rules

Mac's bar (2026-12-05): no drop in quality; extremely small memory, CPU and GPU use; multithreading; the GPU does what it can; lazy loading by what is visible; work scaled by zoom. Every change is judged against these rules, and the numbers below are checked on every run. A rule broken by new code fails `python3 docs/review/system-map/scan.py --check`; cases being fixed are listed there by ISSUES id.

## Targets (measured by a drawn run with GOC_PERF_PROBE=1, at High settings, 2285x1484)

| Measure | Target | 2026-12-05 |
|---|---|---|
| Process memory (RSS) | under 2 GB | 8.4 GB |
| Video memory | under 2.5 GB | 7.9 GB |
| Main thread, average | under 6 ms | 22-25 ms in battles |
| Worst frame in play | under 33 ms; none over 100 ms | 3.0-3.5 s |
| Frames over 50 ms in a battle | under 1 in 200 | 1 in 8 |
| GPU time, average | under 8 ms | 4-17 ms |
| CPU cores busy | under 1.5 | 3.5-4.5 |
| Idle (menu, pause, still camera) | 30 fps or less, near-zero CPU | full rate |

## The rules

1. **Quality is fixed.** No texture, model, shadow or effect is made worse to save cost. A texture is capped only below the most pixels the camera can ever give it, proven by before-and-after shots.
2. **Visible decides loaded.** What isn't on screen or about to be isn't loaded, simulated in detail or drawn. Loading and freeing follow the camera with a margin (hysteresis), never flicker at an edge.
3. **Zoom decides detail.** Each zoom band has its own level: far is batched impostors and numbers; near is full models and minds. Simulation drops with detail, not only drawing.
4. **Bake what can be known ahead.** Anything worked out from data that ships (layouts, fields, textures, meshes, paths) ships prepared. Play never builds what the bake could have; a missing bake copy is built on a worker, never on the main thread.
5. **Nothing big in one frame.** Work over about 2 ms goes through the frame budget (`ViewTier.spend_ok`, `PerfTools.next_frame`) or a worker (`PerfTools.task`, `Jobs`). One way per job: no one-frame twin beside a paced function.
6. **Work on change, not on poll.** Nothing re-checks every frame what an event or signal can tell it.
7. **Threads for pure work.** Arithmetic on copies (plans, bakes, paths, decoding) runs on workers. The scene tree is touched only on the main thread.
8. **The GPU does GPU work.** Animation (VAT), batches (MultiMesh), particles, ground paint, wind, water and turning wheels live in shaders, not per-node CPU updates.
9. **Few, big things.** One batch per kind, not a node per item; reuse (pools), never create-and-free churn in play.
10. **Memory has an owner and an end: one cache, one eviction.** Every cache is a `Cache` (`realm/scripts/cache.gd`): made by name, registered, swept by the one sweeper (Jobs, inside the frame budget). An entry goes when it is idle past its cache's `idle_s` and nothing outside holds it (reference counts back at the cache's own), or at once when its owner's `stale` says what it describes is gone; the owner's `dropped` does its teardown. The policy (`idle_s`, `held`, `stale`) is the owner's; the mechanism is shared. No hand-rolled global dictionary of things: `scan.py --check` rule 4 fails if their count grows. Nothing is held "just in case" past the realm or the view that needs it.
11. **Idle is free.** Menus, pauses and a still camera drop the frame rate and skip the simulation that can't change.
12. **Scales down, not up.** Lower settings for weaker machines; High is the look, unchanged.
13. **Measure honestly.** The probe's own cost stays out of the frame it measures; worker time is worker time.
