# One world, built once: the load design

Status: approved by Mac 2026-12-04; being built (realm/scripts/world_store.gd).

## The goal

A new chronicle builds nothing. The bake makes the world once, on every core. Play reads it on loader threads and
lays it down a little each frame. The main thread only applies finished work.

## Why every attempt so far failed

Each fix made one system read its bake. The next run, a different system built live. It looks like whack-a-mole
because it is: the design makes it so.

How it works today, in 20 systems (`kept.gd` and its callers):

1. Each system names its own kept files, with its own key.
2. At load, each system works its inputs out again from the live realm and makes the key.
3. If the file is there it reads it. If not, it builds the piece live (`kept.gd`: "else made and kept there").
4. Navigation goes further: it lays the bake, then compares every chunk's signature with the live realm
   (`nav_world.gd` `_judge`) and rebuilds the ones that differ (`_drift`).

So the bake only counts if 20 systems work out the exact same inputs at load as they did in the bake. Any small
difference silently becomes live building, with no error. What we measured today:

| What differed | Where | Result |
|---|---|---|
| 94 nav chunks' signatures | `nav_world.gd` `_judge` | 777 nav layers rebuilt at load |
| Razed places' outline keys | `ground.gd` `missed` | 457 outlines worked out at load |
| Roadside plan: 24 sites in one bake, 32 in another | `roadside.gd` `_sites` planned live | sites raised live |
| Lives keyed by live facts in play, world facts in the bake | `town_life.gd:250-252` | keys never match |
| Crops change by season | nav inputs | nav differed every season (fixed 42f936bd) |
| Ruins catalogue empty in the bake (static init order) | `ruins.gd` | bake's ruins and nav never match play |
| Kingsmere town id 248 in the bake, 246 in play | stakes | fixed c748236b |

Every row is a different system with a different cause. Fixing rows one by one never ends, because a new row
appears whenever anyone changes anything. The root cause is step 2 to 4: **load re-derives and re-checks instead
of trusting the bake.**

## The design

One owner for the world: `WorldStore` (an autoload, the single source of truth). Every world piece (ground,
outlines, nav, roads, roadside, towns, lives, forest, ruins, fire scars, crops, rivers) registers with it and
implements one small contract:

```
build(plan) -> data     # bake only. Pure: same plan in, same data out. Runs on worker threads.
restore(data)           # load only. Read on a loader thread, applied on the frame budget (ViewTier.spend_ok).
edit(change)            # play only. A change the realm made (town grew, road laid, town razed). Built on a worker.
```

Rules, each one checked by a probe or `rules_check.sh`:

1. **The plan is made once, first, in the bake.** Every choice (roadside sites, town layouts, who holds what at the
   opening) is decided in one pass and written down. Slices only build from it. This removes the nondeterminism
   instead of chasing it.
2. **One key.** The bake writes one manifest: the opening world's facts plus the code version (`kept.json`). Load
   checks that one stamp, once. No per-piece keys at load.
3. **Restore is the truth.** Load never works inputs out again, never compares signatures, never "puts right" a
   restored piece. Nav's `_judge`/`_drift` on packed chunks goes.
4. **No build path at load.** A world piece has no "build if missing" code in play. If the bake is missing or stale,
   the game says so at once (dev) and the probe fails. It never quietly builds.
5. **Changes are edits, not detections.** After the opening, a piece changes only when the store says something
   changed (`awareness.gd` `record_changed`, already used by 8 views): that chunk, that town, built on a worker, applied on the budget. A saved chronicle
   is the opening world plus its edits.
6. **No clock.** Far towns stream in long after the loading card, so "the opening" never ends at a moment. Each
   piece knows whether it is restoring or editing and says so: `WorldStore.built()` (should have been restored:
   always a defect) or `WorldStore.edited()` (the realm changed it). Navigation rebuilds a chunk only where an edit
   opened it (a town's record changed after the first /world, a road laid once the roads stood, held ground).
7. **One inventory.** `WorldStore` lists every piece and how it came in (restored / edited / built). The load probe
   reads that list and fails on any "built" at the opening. This replaces the scattered `missed`, `why_packed`,
   `PerfTools.built` counters.
8. **The reign's own is not the world.** What a reign sets on a restored piece (its banners at the house's favour, a
   tool taken up, a sound) and what stands a while and moves on (a host at rest, carved out of the maps by Godot's
   rule for what stays put) were never the bake's. Such a node has no owner from the piece's file, so the piece tells
   it apart without guessing and says `WorldStore.played_on()`: counted and listed, never a fail. Anything the bake
   should have had (a town's wall, a horse's model) is cooked into the piece's file instead.

This fits what we decided already: the opening world is fixed (every chronicle opens on the same pre-built world),
one owner per fact, main thread only applies.

## What it deletes

- Each system's own key, its `Kept.has` check and its live rebuild on a miss.
- Nav's drift rebakes and the opening `_streaming` latch.
- `ground.gd` `missed`, roadside's live plan, `town_life.gd`'s second key.
- `kept.gd`'s "make it and keep it in user://" path for world pieces. `kept.gd` stays as plain file reading for
  `WorldStore`.

## Order of work (each step 5-10 minutes, its probe passes, old path deleted in the same commit)

1. `WorldStore` with the contract, the manifest stamp and the inventory. No pieces yet. Probe: stamp mismatch fails.
2. Plan pass in the bake: roadside sites and town layouts written once. Probe: two bakes give the same plan.
3. Navigation on the contract: restore the pack, no `_judge` on packed chunks; town and road edits mark their chunk.
   Probe: new chronicle, 0 nav layers built.
4. Outlines and ruins (keep today's `ruins.gd` catalogue fix). Probe: 0 outlines missed.
5. Roadside, then lives (one key), then castle life and gold mines (built live today).
6. Forest, crops, rivers, roads, dressing, terrain: already read from the bake; move them onto the contract so
   their own keys go.
7. Load probe reads the inventory; any "built" at the opening is a fail. Then one bake, one GPU run, the table to Mac.

## What this does not fix (separate, after)

- Townsfolk animation (`anim_lod`) at 55 s on the main thread: a crowd problem, not a bake problem.
- GPU-bound play frames (~870 ms): needs one GPU profile.
- 140 s to the title screen and the bake using few cores.

## Later: an incremental cook

Big studios key every cooked asset by a hash of its inputs, so changing one town re-cooks one town. Our bake re-runs
the whole realm headless. Once every piece is on the contract, the bake can skip pieces whose inputs' hash is
unchanged.

## Risks

- **Bake slices disagree.** Rule 1 removes this: slices build from one written plan.
- **Edits miss a change** (a town grows and nav does not hear). The store's `record_changed` is the one place
  changes come from; each piece's probe makes a change and checks the piece followed.
- **Bigger baked files** (the plan and manifest). Small next to meshes.
