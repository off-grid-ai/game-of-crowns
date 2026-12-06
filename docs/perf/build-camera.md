# Build: camera, figures read on screen (6 Dec 2026)

Branch `build/camera` from main 2970bb7d. Zoom the camera in, through camera.json only (the rig is the one owner);
the figures keep their size. Headless proof; shots pending the batched run.

## Change
- `floor` 10 -> 4.5, `town_view.dist` 4.0 (clamped to the floor, so 10) -> 5.5, and a `readability` target added.
  The floor stays at 4 or above: below that, `camera_rig.ground_view_at` starts dropping the eye to the street.
- Mac pulled the floor back 4 -> 6 -> 8 -> 10 on 2026-11-17 ("it can't zoom in so much"). This brings it back under
  that. **Mac decides on the shots.**
- docs/TUNING.md floor line updated. New probe: realm/tools/figure_size_probe.gd (projects the figures' posed bounds
  through the real rig at 1920x1080).

## Figure heights, px at 1080p (figure_size_probe, headless)
| view | person | soldier | cow | ground in frame |
|---|---|---|---|---|
| default before (d10, 39 deg) = closest before | 24.2 | 22.3 | 17.2 | 125 x 151 m |
| default after (d5.5) | 44.6 | 41.0 | 31.5 | 69 x 83 m |
| closest after (d4.5) | 55.2 | 50.8 | 39.0 | 56 x 70 m |

## Draws and objects at the default (one drawn summer run each on the held world, taken before the stop)
| view | draws before -> after | objects before -> after |
|---|---|---|
| Kingsmere square | 733 -> 1175 | 1310 -> 1818 |
| barn yard (cattle) | 443 -> 560 | 832 -> 945 |
| battle | 328 -> 277 | 716 -> 664 |

**Not fewer in towns.** The likely cause is people.json `lod.vat` 7.5, the skeleton-or-VAT split, which is keyed to
lens distance. At the old floor under 30% of the frame kept skinned skeletons; at 5.5 it is about 75%. Caveat: the
before run logged `chunks: false` (still loading), so the batch needs to confirm these counts.

## Ranges tuned to the old distance (not changed)
- people.json `lod.vat` 7.5: see above. anim_lod_still_probe's "at the floor only the foreground keeps skeletons"
  will fail at floor 4.5. Proposal for Mac: keep the skeletons (the better look), or bring lod.vat in? Yes or no.
- people.json `lod.shadow_near` and `lod_rich`, and army `near.reach` 14: more figures now fall inside them (shadows,
  skinned soldiers). It looks better and costs more.
- people `seen_to` 22 sat right at the old frame's top edge (22.5 units). Now everything in the frame is within it.
- The pitch curve: mid zooms are 1-2 deg steeper because t now counts from the new floor (go_to castle 29.5 -> 30.9 deg).
- go_to for a town (10-16), the castle (11) and a host (12) is unchanged, so a clicked town or host still frames
  figures at 16-27 px.
- Depth of field, depth fog and the minimap box scale with distance, so they are unchanged in frame terms. The battle
  framing comes in to max(span, 4.5).
- town_look_probe wants the eye 9-15 m up: it was 53.6 m before and is 29.5 m after, so it fails on both.

## Checks
- Parse: 0 SCRIPT ERROR (`--quit`, and `--check-only` on the probe). perf_gate `--mechanics-only`: pass (exit 0).
- Full probe suite: stopped on the coordinator's instruction, not run.

## Shots: pending the batched run
All on held_world.sh (from build/ground). Before = main, after = this branch, --hour=12, 1920x1080, each in summer and winter:
1. Kingsmere square: `home Kingsmere` (d10 tilt 10 before; d5.5 tilt 9.5 after), no battle.
2. Kingsmere barn yard with cattle: `work Kingsmere barn 10 10` / `work Kingsmere barn 5.5 9.5`, no battle.
3. The field battle by Kingsmere: `--city=Kingsmere --battle`, then `home Kingsmere`, `battle 10` / `battle 5.5`.
4. After only, summer: the closest zoom, `home Kingsmere 0 0.8182` (d4.5).
The summer before and after frames already exist in ~/goc-camera-out/runs/{before,after}_summer.
