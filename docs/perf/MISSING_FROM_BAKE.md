# Missing from the bake

Every world piece play had to build because the bake didn't hold it, one row per piece. `WorldStore.missing` names each
one loudly ("WORLD: <piece> built in play at <s> (<why>)") and counts it; the load probe (tools/load_builds_probe.gd)
fails on any. Play still builds the piece: refusing it (ec5cf8be) left a reign's own changes (a resized town's fields, a new town's
wall, a sacked square) unbuilt, because play can't yet tell a reign's edit from a gap in the bake (see "Next").

## Open list (2026-12-05 playthrough, /tmp/goc-play1..4 on the Linux box)

All six fire within ~35 s of Begin, as towns grow, get sacked or are founded (30 -> 31 towns), or when new lanes are
laid. None show in the load probe, which stops when the opening first stands.

| Piece | Example (first reason) | Likely cause | Status |
|---|---|---|---|
| crops | beans | the bake only makes the crop kinds its own fields grow; a town's fields can grow any of wheat, barley, cabbage, beans, flax | open: bake every kind in countryside.gd CROP_MODELS (finite) |
| tiled | dry_grass-paint 3.00 x 4.00, sides | a town's fields resized in the reign ask a size the bake never tiled | open: reign edit, or bake the field sizes towns can reach |
| grass | farm:256:2891:... / town:276:... | a farm or town place first seen after a change | open: classify by the place's origin, not "first seen" |
| walls | a town node (@Node3D@1455) | a town raised in the reign has no TownWall in its file yet | open: walls.lay on every _build_town path |
| roads.lanes | 0454268945dab5863f20caa737a482d9 | lanes for a road laid in the reign | reign edit: should be edited(), not missing() |
| outlines | place:sack_17_34 (a sacked town's square) | a reign event's scene, no key in the town file | reign edit: should be played_on() |

## Next

1. Give WorldStore a reliable "the opening has stood" fact. intro.gd's "loading screen off" / "steady" fired 16-29 s
   after Begin in play (vs 115 s in the probe), and check_bake runs more than once per chronicle, so neither is it.
2. Then: before it, a miss is a gap (stands nothing, probe fails); after it, an edit (built, counted).
3. Bake the finite sets (crop kinds) and route the reign's own scenes (sack squares, new lanes) to edited()/played_on().

## Runs

- 2026-12-05 01:12, /tmp/goc-nb3, load probe on fb705f9b with the v26 bake: PASS. Opening stood at 115 s; 0 missing,
  0 built in play, 0 outlines worked out live; nav 1716 chunk layers read back, 19 baked around hosts at rest (by
  design); 0 script errors.
- 2026-12-05 02:0x, playthroughs /tmp/goc-play1..4: the six pieces above, each run. The dark squares across the
  Kingsmere wide view were not these: they stayed with play building again (play4). They were the far woods' impostor
  cards drawn without their cut-out while fading (ImpostorShader, fixed separately).
- Probe setup on the Linux box over ssh: `export PATH=~/.local/bin:$PATH FREECIV_SHARE=/usr/share/games/freeciv`
  (both live only in the interactive ~/.zshrc). Without FREECIV_SHARE the bridge's freeciv-server exits 1 and the game
  waits at "set up" forever. A fresh worktree also needs the gitignored art (realm/assets) and the bake (realm/baked).
