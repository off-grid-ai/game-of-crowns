# World load: before and after (2026-12-04)

Design: [WORLD_LOAD_DESIGN.md](WORLD_LOAD_DESIGN.md). Cook once in the bake, restore at load, only real changes rebuild.

## A new chronicle's load (tools/load_builds_probe.sh, private bridge, same machine)

| | Before (lb1) | After (lb9) |
|---|---|---|
| Probe verdict | FAIL | **PASS** (nothing built, nothing edited at the opening) |
| Main-thread work at load | 102 s | **17 s** |
| Worker-thread work at load | 79 s | 22 s |
| Navigation rebuilt for the realm | 897 chunk layers | **0** (19 round hosts at rest, by design) |
| Navigation read back from the bake | 1,680 | 1,716 |
| Ground outlines worked out live | 407 (lb2, the first count) | **0** |
| Pieces built live that the bake should hold | castle life, gold mines, navigation, ruins | **none** |

### Main-thread time by component (ms)

| Component | Before | After |
|---|---|---|
| nav | 76,609 (built) | 764 (read) |
| ground.land_mask | 2,898 | 1,437 |
| scenes (per reign) | 1,441 | 1,640 |
| life | 1,094 | 782 |
| land3d | 808 | 587 |
| roads | 766 | 756 |
| towns | 742 | 605 |
| army (per reign) | 669 | 394 |
| roadside | 392 | 208 |
| castle_life | 124 (built) | 41 (per reign) |

## Played on the GPU screen (same drive: title, Begin a New Chronicle, Begin, 150 s)

| | Before (19:34) | After (21:47) |
|---|---|---|
| New Chronicle button answered (after a fixed 40 s wait) | 144 s | 44 s |
| Longest frame | 2,865 ms | 1,007 ms |
| Frames over 100 ms | 168 | 55 |
| Frames over 500 ms | 95 | 2 |
| Last 30 s | ~1 fps | **50 fps** |

## What changed

- One owner, `realm/scripts/world_store.gd`: every piece says whether it was built (a defect), edited (the realm
  changed it) or the reign's own (banners, hosts at rest).
- Navigation: the baked pack is the truth; only a town that changed or a road laid opens its ground.
- Restored from the bake: roadside, ruins, towns, roads, tiled ground, Lives (one key), outlines, town walls.
- Bugs found on the way: every kept horse drew two models; the King's seat's Life was dropped by the bake's watchdog
  while the bake still passed; the town wall was built on the main thread at every load.

## Left

- Delete the build-on-miss paths that now only report (no fallbacks).
- The bake's Lives slices that sit 180 s at start (restarted; they pass).
- 110 s until the opening view is fully steady: the realm's streaming, separate work.
