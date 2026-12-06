# Spikes: towns arriving and coming to life (spike/towns)

Family: towns arriving (gate r6 `towns.read`, t about 46-50 s, and mid-play `roadside:raise`, `scenes.sync`,
`scenes:stage`). Method (Mac, 2026-12-06): audit against docs/perf/GODOT_PRACTICES.md and docs/perf/GAME_PRACTICES.md
(G1-G20) and fix the violations; proof is the code path and headless checks, not timings on this shared machine. The
r6 numbers below only say where to look; no before/after frame numbers were taken (the one baseline gate run was
cancelled when the method changed).

## Violations and fixes

| # | file:line (before) | Practice broken | Why it spiked | Fix | Proof |
|---|---|---|---|---|---|
| T21 | view_tier.gd `_open_pot` (the `loading` branch) | G1 per-frame budget; Godot: no feedback between frame length and work done | Under the loading card the pot was 0.8 x (frame length - pot). A 200 ms physics step (bodies added) or any unbudgeted piece counted as idle, so the next frame's staging pot grew to 100-800 ms and the staged towns took it all: r6 `resume.town_scenes.cast` 479 ms in a 1127 ms frame, physics 136-207 ms beside it | Idle is measured: from the end of the frame's process step (`FrameEnd`, a child of ViewTier processed last) to the start of the next (its first physics step, else its process). Only waits count (frame callback, render sync, draw), so a covered window still loads at up to load_cap_ms; physics and our own work never feed the pot. Tools without a ViewTier keep the old guess | Code path; mechanics 0 failures |
| T5 | town_scenes.gd 204-226 `_measure_square` | G6 dirty flags (P9) | `_setts_of` walked the whole town's outlines before the code read `square_budget` from the root's metas, which the bake's kept Life already brings (people_store ROOT_METAS): r6 `town_scenes.square` 93-189 ms for an answer it then ignored | The metas are read first; measured once otherwise (`_square_off`), with `square_m2` kept beside the budget | probe: "a measured square is read from its metas, never worked out again" |
| T5 | nav_ground.gd 30-48 `outlines`, 85-99 `layout` | G16 build off the tree on workers, attach in slices; G6 | A town just arrived had no outlines kept; the first ask walked every node and worked out every mesh's foot on the main thread in that frame. And the town part's key counted the Life node, so every new Life (cast, read back, swapped) walked the whole town again | `NavGround.warm(root)` (via `TownNav.warm`): node reads a top piece at a time on the pot, the mesh work (`outline_from`, `_grid`) on a worker, kept under the same key; awaited before the square's census and the open/stops anchors. The town part's key leaves the Life out | probe: warm's outlines equal the synchronous read; kept under the layout key (next ask a hit); a new Life keeps the key, a town piece changes it |
| T5 | town_scenes.gd 483-552 `cover_people`, 575-663 `open_spots` | Godot: heavy pure work belongs on a worker; G1 | Distances from every cell to every footprint, farthest-point sampling and the coverage's repeated flood fills ran in the stage's frame: r6 `town_scenes.anchor.stops` 111 ms, 81-123 ms mid-play, `anchor.open` 30 ms | Split into main-thread reads (footprints; the lane test, which reads the roads' nodes, on the pot) and pure parts on a worker (`_open_far`, `_open_pick`, `_cover_cells`, `_cover_pick`); `_stage_role` awaits `_ready_open` before `_anchor`, which stays synchronous. Same answers, same keyed cache | probe: `open_spots_off == open_spots`, `cover_people_off == cover_people` (G4), cell distances worked out off the main thread; square_open_probe and square_crowd_probe PASS |
| T10 | people_store.gd 324-346 `remake` | G1; G16 attach in slices | After the last body, two walks over the whole kept Life (every particle lit, every group and meta turned back) ran in one step: r6 `life.kept` 233 ms | Each walk a node at a time on the caller's pace (the Life is off the tree, so nothing is seen) | Code path; mechanics 0 failures |
| T6 | towns.gd 1351 `_readied`, 332 revive, 3095 `relight` | G2 spawns capped per frame | A read-back town's dozen hearths and chimneys (a GPU emitter each) lit in one step: r6 `build@towns.gd:1352` 67 ms inside `resume.towns:377` 93 ms | `relight(root, pace)` lights one fire a step; the read-back town is off the tree until shown whole | Code path |
| T22 | ground.gd 1384-1386 `_add_shapes` | G13 no mass colliders in one frame; Godot/Jolt: change a body's shapes out of the space | Shapes were added one by one to a body standing in the space, so Jolt rebuilt the compound per shape; a square's bin holds hundreds as a Life's stalls and props arrive. `_fill` already took the body out first; `_add_shapes` did not (r6 physics 136-207 ms in towns.read) | Out of the space while its shapes are added, back in once: the compound is built once | Code path (the same rule `_fill` keeps) |
| T9 | scenes.gd 41-42 `kind()` | G16 load on threads; G18 | The scene kind's class was `load()`ed on the main thread the first time a kind played, with all it preloads. Headless: battle.gd 2130 ms, siege.gd 104 ms, sack.gd 27 ms. r6: the first battle's `resume.scenes:stage` 210 ms with `scenes.play.battle` 1.2 ms; the first siege's `scenes.sync` 228 ms with 122 ms unnamed | Every kind's script asked of Jobs' loader threads in `_ready`; `_stage` waits for it like the assets ticket; `kind()` takes it. `scenes.staged` is now named (G19) | Code path; mechanics 0 failures |
| M14 | siege_camp.gd 57-82 `pitch`, 303-330 `_palisade` | G2 | The palisade's stakes, a scene each, made in one call with the camp: part of r6 `scenes.play.siege` 106 ms | `pitch` awaits the siege's pace between stakes. Stakes are made hidden (works raises them), so the slicing is never seen; tents, fires, wagons and engines are still set down whole in one step | Code path |
| T16 | roadside.gd `_hamlet` field loop, end of `_raise` | G1 | A hamlet's field (painted, ploughed, sown) and the site's ground claim ran in one lap: r6 `resume.roadside:raise` 144 ms | Paint, plough and sow are three pieces on the pot, each named (`roadside.field.*`); the ground claim its own step | Code path |

Every fix keeps the look and behaviour: the worker and paced paths return the same values (probe), and nothing that
is shown appears in slices that weren't already there. One item to know: a hamlet raised in play was already set down
a piece a frame (cottages, pieces, fields) before this branch; its field is now three of those pieces instead of one.

## Checks (headless only)

- Changed scripts parse (`--check-only`); siege_camp.gd prints the same "Resource file not found: res://" on main.
- `tools/towns_arrival_probe.gd` (new): 9/9 ok, 0 failures.
- `tools/square_open_probe.gd` PASS, `tools/square_crowd_probe.gd` PASS.
- `perf_gate.sh --mechanics-only`: `mechanics: 0 failures`, 0 SCRIPT ERROR; bridge tests ok.
- `tools/rules_check.sh`: same output as main (its breaches are main's). `scan.py --check`: rule 4 at 160 global
  dictionaries, as on main (this branch adds none).

## Left open (and proposals for Mac)

- `open_spots`/`cover_people` keep their one-frame form beside the `_off` form (probes and a fallback in `_anchor`
  use it). Both share every step, but scan.py rule 2 ("no one-frame twin") is about exactly this. Proposal: move the
  two probes and the fallback onto the `_off` form and drop the one-frame entry points (town_scenes.gd, two tools).
- `_restate`'s `hit.has` quadratic (T10), only when a row is taken away.
- ground.gd `_commit` fills every changed bin of a root in one call: the colliders of a whole town still enter the
  space in one frame (G13). Proposal: commit a root's bins on the frame's pot when the read is budgeted (ground.gd
  only; risk: an ask must still see its own area committed, which `_fresh` already handles).
- A hamlet raised in play is built in the tree, so it shows piece by piece (pre-existing). Proposal (G16): build the
  site off the tree and add it whole (roadside.gd `_raise`; risk: `Ground.stands` and the forest clearing read it in
  place).
- The field's ground texture (`tiled`, land.tex up to 560 ms) is the land family's (W3).
- Siege camp stakes are still a node each (M14): bulk drawing them is a design change for Mac.
- No frame numbers: by Mac's method change these fixes are proven by code path and headless checks, not timed.

## Commits

See `git log 3a11e2ae..spike/towns` (each names its ISSUES row).
