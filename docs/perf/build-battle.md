# build-battle: items 3, 4, 14 (ISSUES B6, B9, M14)

| item | commit | owner | headless proof |
|---|---|---|---|
| 14 M14 siege stakes in bulk | e747edf8 | Bulk | siege_stakes_probe 0 failures |
| 3 B6 battle men as data (Mover crowd) | 6217087a, 1dc0a368, dbb80edb | Mover, Ticker, AnimLOD | battle_crowd_probe: 26854 men-frames, 0 off, yaw worst 1.4e-6; field nodes 419 vs 631 (106 men) |
| pool/pacing on owners | 2b50c179 | Jobs, ViewTier | rules_known entries removed |
| 4 B9 one troop draw a side and kit | see log | Bulk, VAT addon public calls, Heraldry | troop_batch_probe 0 failures, 0 SCRIPT ERROR: colour per soldier equals colour per material bit for bit; draws 6 (one a troop) vs 4 (one a kit) |

perf_gate.sh --mechanics-only passed before the rebase onto 05ed2b02.

## Shots: pending the batched run
Held world (realm/tools/held_world.sh on build/ground), before = 05ed2b02, after = build/battle, all with --battle --city=Kingsmere:
- --season=summer --dist=3 (whole field)
- --season=summer --dist=1.4 (zoomed on the troops)
- --season=winter --dist=3
- --season=winter --dist=1.4
Check: troops wear the same house colour, bands and arms on both sides; nothing collapses in the shadow pass.

## Open
- T18 load crash (signal 11 in propagate_notification on a worker) hit about 5 of 8 headless realm runs; the crowd probe retries.
- Quit double free (exit 134), the other agent's.
- Banners, bars and decals per troop are outside B9 (proposal).
- Hidden rows still cost vertex work; keep_up rewrites a moving troop's rows; no LOD per batch yet.
- vat_crowd.gd get_shader_parameter_list warning, not ours.
