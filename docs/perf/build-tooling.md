# Build: tooling (items 10 and 16), and shots for 2, 5 and 15

Branch `build/tooling` from main 99013177, worktree `~/wednesday/goc-tooling`. Not pushed, not merged.

Approved and built:

- **10, the season warm-up (H7).** Snow on the leaves and on the towns' roofs, and the imported models' material
  variants, compiled behind the loading card, not at the first winter.
- **16, draw calls by part.** The gate prints draw calls for land, towns, troops, vegetation and sky/effects, in
  every run and in its summary.

Not approved, so shots only, each on its own throwaway branch, never merged: 2 (W11, dithered distance fades),
5 (G9, a global animation budget), 15 (leaf colour as a shader parameter).

## Commits

| Commit | What |
|---|---|
| 31507fd5 | 16: DRAWS lines (perf_tools), the census grouped by part (draw_census, data/census.json), the gate's table (evaluate.py), draws_part_probe |
| bc1f8b62 | 10: ShaderWarm season pass, model variants, held materials, one drawer; pipeline compile columns in the frame log; season_warm_probe (headless and drawn) |
| e2204ebd | 16: the census boxes a batch by its copies (vegetation read 0 before); castle dressing counted as towns |
| 4d7dd495 | season_warm_probe.sh fails a run whose realm never stood |

## Design

**10. Who owns what.** ShaderWarm stays the one owner of warm-ups. It gains `season()`, which intro.gd calls once
the realm stands behind the card (`_is_ready`, next to `draw_behind`).

- **What it walks.** The season pass walks main and root/Bulk, paced by `ViewTier.pace(&"shader_warm")` at 64 nodes
  a slice. Measured in play: 47 ms of main-thread time over 7 slices.
- **What it warms.** For each pass, it takes one mesh of every vertex make the realm has and draws it once under the
  pass's material. Godot keys a pipeline by shader and vertex format, so one draw per pair is enough.
  - Leaves are the materials Forest marks; their pass is terrain.gd's SNOW_LEAF.
  - Roofs are the batches WeatherFx takes snow on; their pass is weather_fx.gd's SNOW, read through the new
    `WeatherFx.takes_roof`, the same test `_dress_towns` uses.
- **How it draws.** Plain meshes and streamed one-copy batches both go through Bulk (`stream`/`send`/`unstream`).
  The `MultiMesh.new()` that broke the one-drawer rule (shader_warm.gd:77) is gone. rules_check now flags only
  danger.gd:339, which was there before.
- **Model variants.** A BaseMaterial3D's shader is keyed by its class, features, flags and modes, never by its
  textures or colours.
  - tools/shader_variants_bake.gd reads every model the game loads: 1555 files, 18124 materials, plus the game's own
    changes to them (Realistic.fade_near, Forest.leaves, leaves with dither).
  - It writes the keys beyond the flag sets to data/shader_variants.json: 75 keys, 0 mismatched on read-back.
  - At boot, ShaderWarm builds one textureless material per key (`from_key`). Nothing extra is loaded.
- **Held for the session.** A BaseMaterial3D frees its shader when its last user goes. The old warm-up freed its
  materials after 3 frames, so the same variants compiled again at first sight. `ShaderWarm.held` now keeps them.
- **Cost.** About 32 MB of video memory at load for the extra compiled shaders and pipelines (battle, branch against
  base: 4545 against 4513 MB at "loading screen off", textures and buffers equal). No threads and no loading are
  added.

**16. Who owns what.**

- **Census.** DrawCensus still counts, walked by fps_meter on the frame's budget and counted on a Jobs worker. The
  worker now also groups the calls by part (`DrawCensus.groups`, data/census.json; first prefix wins). Unmatched keys
  count as "other", and the line names them so a new part shows up.
- **Output.** PerfTools prints `DRAWS t=... land= towns= troops= vegetation= sky_fx= other= all= engine=` while
  probing, and budget_check adds a `CHECK calls` line.
- **Gate.** evaluate.py reads the lines (samples with all ≥ a third of PLAY_DRAWS), prints p50 and max per part per
  run, and puts them in the summary JSON.
- **Census fix (e2204ebd).** A batch.gd batch with no custom box (every woods and wild chunk) was boxed by one tree's
  mesh at the chunk's origin. That box fell out of range, so vegetation read 0 with trees on screen.
  - The walk now hands the worker a copy of the batch's own list of places (`xfs`, which batch.gd publishes for this),
    once per batch; the worker keeps the box.
  - The main thread pays one array copy per batch, once.
  - The cleaner fix is for realm_chunks.gd `batch()` to set `custom_aabb`, but that file is the towns agent's.

## Proof

| Check | Result |
|---|---|
| Parse | all changed scripts load; probes below run them |
| `perf_gate.sh --mechanics-only` | exit 0, mechanics 0 failures, bridge mechanics_test and stance_morale_test ok, 0 SCRIPT ERROR |
| tools/season_warm_probe.gd (headless, with `-- --models`) | 0 failures: leaf and roof makes each drawn as a mesh and as a stream, streams given back, a second walk adds nothing; held 95/95; variants read back 75/75; model keys left cold 0 |
| tools/draws_part_probe.gd (headless) | 0 failures: every key in its part, parts sum to the census, other key named, evaluate.py reads the line back. The batch-box check fails on the old walk (vegetation 0) and passes now (1) |
| tools/shader_variants_bake.gd --check | 1555 files, 18124 materials, 75 keys, 0 mismatched |
| Every headless probe (177) | no regressions. 62 of the failures repeat exactly on the base commit. The other 15 vary between runs: crash codes 134/139 trading places, or nav and roads errors in untouched files. The five that looked worse on the branch, run one at a time on both trees, give the same result on both. No probe failure names a changed file |
| rules_check | only danger.gd:339 (there before) |
| Drawn A/B, tools/season_warm_probe.sh (GPU lock) | with the warm-up: 0 pipelines compiled in the 12 s after summer turns to winter, PASS. Without it (GOC_SEASON_WARM=0): 2 compiled at surface creation, FAIL. Before the turn: 0 in both |
| Gate pan and battle, 0 SCRIPT ERROR | only the known-open failures (worst frame, smooth). Title was not run |

Gate draws table (`~/goc-tooling-out/gate2/evaluate.out`, after e2204ebd):

```
run                  land      towns     troops vegetation     sky_fx      other        all     engine   samples
pan p50                43        558          2        306          0          2       1046       1711   92
pan max                79        913         17        429        233          2       1432       2231   92
battle p50             53         53          1        511          0          0        618        866   55
battle max             53        777          6        511        233          2       1182       2085   55
```

The census counts draws without shadows, and Godot's `engine` count includes the shadow passes. The 233 sky_fx
maximum is the boot warm-up, which draws behind the card and ends before play.

Battle video memory: one run's gate read 5793 MB against a 5645 MB budget. That reading is a single PERF sample on a
transient that both trees reach (frame-level peaks: 6109 MB on the branch, 6058 MB on base). The re-run reads 5396 MB
and passes, and base reads 5346 MB.

## Shots (not approved: nothing of these is on build/tooling)

Each pair was taken in one run on the throwaway branch, under `flock /tmp/goc-gpu.lock`, at Kingsmere at 11:00 in
clear weather. The land and leaves are held at the season named; roof snow follows the realm's own calendar (winter
in these runs). W11 and leaf are the same frozen moment before and after the change. G9 needs time running, so it
shows six consecutive frames as drawn, without and then with the budget.

| Shot | Branch | What it shows |
|---|---|---|
| /tmp/goc-shots/w11-summer.png, w11-winter.png | shots/w11 (0065dcb7) | 0.42% and 0.40% of pixels change, only where distant trees and houses are inside their fade band (407 of ~9,400 fading things), and the change is dither, not a see-through blend. Smoke, fire and every see-through thing keep their own fade. The step is a snapshot: it dithers only what sits inside a band at that moment (`ditherfade` hand step: dither_fade.gdshaderinc for the game's shaders, PIXEL_DITHER for the rest) |
| /tmp/goc-shots/leaf-summer.png, leaf-winter.png | shots/leaf (44351e2c) | No visible change (85 pixels move by more than 8/255, at most 34). 21 leaf materials become 3 shader variants with the colour as a parameter (`leafparam`, leaf_param.gdshaderinc), over 1,552 drawn things |
| /tmp/goc-shots/g9-summer.png, g9-winter.png | shots/g9 (3b0b04aa) | Six consecutive frames (about 36 ms apart, the frame read-back slows the run), without and then with a budget of 60 poses a frame. At the square, ~176 poses fall due a frame, every one on stride 1 (counted at 3, 9 and 14 units out: 0 strided). So the budget puts off ~116 a frame (42,340 over 365 frames), most owed first weighed by nearness, so none starves. Put-off bodies hold their last pose for a frame or two and then catch up with the time they're owed: a step, not a blend. G9 as proposed would also blend between poses; this throwaway has no blending. Its first take exempted stride-1 bodies, which here is all of them, so it put off nothing. `animbudget N`, `rtsnap` |


## Open

- **Vegetation snow overlay.** terrain.gd's OVERLAY_SNOW is false, so the snow overlay on vegetation batches named in
  H7 is never drawn and there is nothing to warm. Whether to remove it is the terrain owner's call.
- **Roofs in the drawn probe.** The "season winter" step turns the land, not the realm's calendar, so roof snow does
  not come on in the drawn A/B. Roofs are proven by the headless walk (made, drawn, given back) only.
- **Second season walk.** `season()` runs again if the realm stops standing and stands again (intro.gd resets
  `_built_at`). The second walk draws only makes not yet warmed: 0 meshes in the runs above.
- **Census box at the source.** realm_chunks.gd `batch()` could set `custom_aabb` from its transforms. That would give
  the census, and Godot, the box directly. The file is the towns agent's.
- **Particles.** Particle process materials are still not warmed (from P5).
- **G9 premise.** Every skeleton body due a pose at Kingsmere is already on stride 1: the far ones are the VAT
  crowd's. So a global budget means skipping poses of near bodies, not stretching strides, and it is only smooth with
  the blending the throwaway leaves out.
- **Shared /tmp quota.** The tmpfs user quota (all agents run as admin1) filled during this build and killed one gate
  run and one probe run. Run outputs for this build are in `~/goc-tooling-out` on disk.
