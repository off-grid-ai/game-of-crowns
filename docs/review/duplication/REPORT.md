# Functional duplication audit: one owner per responsibility

Read-only audit of `realm/` and `bridge/` at `b8001590` (2026-12-05). Headless greps and reads only, no code changed.
Here, duplication means **one capability built N ways**, not repeated lines. Each cluster lists every place it is
built, how the copies disagree, what that does to play, a proposed single owner, then effort (S/M/L) and risk.
`relevance.gd`, `ticker.gd`, `pool.gd` and `shader_warm.gd` were still untracked in the shared tree (another session's
work in progress), so they are counted as owners on the way, not finished.

## Executive list (ranked by impact on game correctness, then performance)

| # | Cluster | Copies | What breaks in play | Owner | Effort | Risk |
|---|---|---|---|---|---|---|
| 1 | Event stream / stimulus bus (M2) | 7 streams, 2 vocabularies | A riot seen in the street moves no feelings. A man struck down breeds no fear. The same riot is remembered twice under two kinds | `bridge/happen.js` + `realm/scripts/happen.gd` | L | M |
| 2 | Panic / flee (M1) | 7 | Farmers, carters and castle folk never flee. Flee distance runs 0.9 to 3.5 by code path. Raid, struck and fire all look different | `npc_mind.gd` Flee as the one reaction; `Danger.near()` decides | M | M |
| 3 | Town state interpretation (M6) | bridge 1 + realm 12 | Precedence differs (riot>hunger>feast on the bridge, hunger>feast in `works.gd`, disorder>famine>war in `chatter.gd`). "Granary low" is defined twice | `view.js` townStates as sole decider; realm `TownState` read-only mirror | M | L |
| 4 | Relationship scales (M3) | 7 scales | A lord who loathes the King (opinion -80) can sit in a loyal house (favour 70) with loyalty 85. Nothing ties them together | `bridge/regard.js`: one -1..1 store, views for favour/opinion | L | H |
| 5 | Favour thresholds and words (M5) | 10 literals + 3 word maps | "Loyal" means 75 in `matters/house.js` and 60 in `favour.json`. The realm never says "Sworn" from `mood_of` | `favour.js` band()/word() only; `/world` sends the word | S | L |
| 6 | Morale and rout (M7) | 2 formulas, 1 rout | The card says a host is "eager" (bridge 0..1 health×supply) while the field fights it at 0.5 (realm size ratio × purse). Routs happen on the bridge, never on the field | `bridge/hosts.js moraleOf` owns morale; realm reads it; rout in `field_cells` | M | M |
| 7 | War / stance between houses (M8) | 4 definitions | Houses under a truce still count as at war everywhere except `reign.js` ambitions (town `atWar`, war-join chance, campaigns) | `bridge/stance.js stance(a,b)` | S | L |
| 8 | Relevance / LOD deciders (E1) | 3 deciders + ~33 own distance checks | Each system culls at its own radius, so crowds, sound, labels and minds pop in at different moments. The same checks are paid again every frame | `relevance.gd` (finish it); `view_tier` and `anim_lod` become its clients | M | M |
| 9 | Threads that block the frame (E3) | 8 direct users, 4 spin-wait on main | Beach-ball stalls in `roadside`, `town_scenes`, `roads` and `countryside` while a pool task runs | `jobs.gd` only | S | L |
| 10 | Ground height (E4) | `Ground.height` (3 callers) vs `terrain.height_at` (38 files, ~140 calls) + 6 local wrappers | Only `army_assault` stands men on breach rubble, so villagers, movers and horses sink into it. Height rules drift per system | `Ground.height(p)` only | S | L |
| 11 | Grief (M9) | 3 definitions | A sacked town dresses in mourning (`c.grief`) while its folk's grief feeling stays at calm, and the reverse | `minds.js` town grief = mean mind grief; `view.js` reads it | S | L |
| 12 | Named-lord memory and nature (M4) | 2 stores, 2 trait maps | A lord tells the court one history (`characters.memories`) and the street another (`minds.memories`) | `minds.js` the one memory; `characters.js` reads it | M | M |
| 13 | Data defaults in code (E5) | 95 of 488 `Data.num` fallbacks differ from data; 10 keys missing; 10 realm + 47 bridge self-readers | A missing or renamed key silently swaps in a different tuning (e.g. `army.gap` 0.35 vs data 0.15) | `Data` (realm) / `bridge/data.js`; fallbacks deleted, keys asserted | S | L |
| 14 | Clocks and randomness (M10/M11) | 2 clocks (51 vs 152 calls); 2 seeded RNGs + 58 `Math.random` | Paused or sped-up play desyncs timers that read `Time.get_ticks_msec`. The "same opening world" is not reproducible | `WorldClock`; `bridge/rng.js` seeded per reign | M | L |
| 15 | Ticking / timers (E2) | 67 `_process`, 24 `Timer.new`, 125 `create_timer` | No global pacing. Off-screen systems tick anyway | `ticker.gd` (finish it) | M | L |
| 16 | Move speeds, clips, play paths (E6) | Speed literals in 7 files; 4 `play()` paths | Walk 0.17 / 0.2 / 0.3, run 0.42 / 0.55. Panic runs differ by who triggered it | `gait.json` speeds + `People.play` | S | L |
| 17 | Small engine owners (E7-E9) | Caches, formatting, house colour, file writes | Minor drift: two number formatters, three house-colour lookups | `cache.gd`, `ui.gd`, `team_colour.gd`, `kept.gd` | S | L |

---

## Mechanics clusters

### M1. Panic / flee: 7 implementations

Responsibility: "danger is near me, so I run, cower, then come back".

| Where | How it differs |
|---|---|
| `realm/scripts/npc_mind.gd:859` `class Flee` | Runs `panic.flee_min..max` (2.0-3.5) away from `seen.at`, speed `RUN := 0.42` (literal, :860), cowers `panic.cower_min..max` 4-8 s. Triggered by React when `tone==HOSTILE and near<0.5` (:929) |
| `npc_mind.gd:1814` `villager_danger()` | A different tree. On `danger==true` it runs **home** ("Running"), one Terrified/Looking_Around beat, no distance, no cower timer |
| `villagers.gd:1046` `struck()` | Its own scatter radius `< 1.2` (literal, :1057), sets `flee_from`, then `_flee` (:1069) just raises `danger` (so villager_danger, not Flee) |
| `villagers.gd:273` `_raid_indoors` / `_steel_near` (:291) | Raid or steel near sends everyone indoors in `raid.indoors` 2-5 s. Steel reach comes from `awareness.steel_near` entries' own `reach` |
| `town_scenes.gd:1997` `DoReact` "flee" | Third flee: speed `0.42` literal (:2011), distance `react.r` default 3.0, clip `Running_A`, cycles `react.clips` |
| `fire.gd:489` `_alarm` | Its own radii: flee = `scene_kinds fire.reach × 0.5` (0.9), bucket pick `pick_within` 4.0. Skips anyone already `danger` |
| `bridge/minds.js:553-555` | Fear > 0.65 or plague means "keeping indoors, the door barred". Fear rises from MOVES. The realm never reads `fear` to make anyone flee |
| Missing: `field_work.gd`, `traffic.gd`, `roadside.gd`, `castle_life.gd`, `horse.gd` | No danger handling at all (grep finds no `danger`/`flee`/`raid`) |

**In play:** raiders burn a hamlet while its ploughmen keep ploughing and carts roll through. A struck villager runs
home but a hostile scene's villager runs 3 units and cowers. The bridge mind is "barred indoors" while the body is in the
square. Three runs use three different radii for the same fire.

**Owner:** one `Danger` service (realm, static) that every body asks, and one reaction (`npc_mind.gd Flee`).
```
Danger.threats_near(p: Vector3) -> Array   # from awareness stimuli + steel_near + fires, each with reach and power
Danger.should_flee(p, nerve) -> Dictionary  # {from, dist}: radius and distance from scene_kinds/towns.json only
Danger.raise(kind, at, reach)               # fire, struck, raid, battle all post here (the one emit)
```
Every mover-owning system (villagers, field_work, traffic, roadside, castle_life, horses) subscribes to it. `villager_danger`,
`DoReact.flee` and `struck`'s scatter are deleted, and fire's bucket line picks from whoever is *not* fleeing per
`Danger`. Bridge fear feeds `nerve` through `/world`. Effort **M**, risk **M** (behaviour trees in two files).

### M2. Event stream / stimulus bus: 7 streams, 2 vocabularies

Responsibility: "something happened; tell everyone who should know".

| Stream | Where | Consumers / gaps |
|---|---|---|
| Chronicle `record()` | `bridge/server.js:263` (grouped, deduped 4 turns) via 33 bridge files | minds `hear` (`minds.js:362`), ticker, chronicle panel |
| `scene()` | `server.js:149` (120 kept), 10 files | View stages scenes. `view.js:207` derives `c.grief` from it |
| `effects` | `server.js:180` | `/world.effects` last 10 |
| `uproar` | `view.js:233` records "unrest" when disorder starts | minds hear it as `unrest` (MOVES anger 0.15) |
| `awareness.emit` / `stimulus` signal | `realm/scripts/awareness.gd:26`, 8 emitters | npc_mind perceive/React |
| `minds_witness` | `realm/scripts/bridge.gd:545` ← `villagers.gd:1062` (struck), `:1103` (`_witness`: feast/riot/hunger/built) | `minds.js:392 witness` |
| `Awareness.assign` | 6 writers (fire bucket, villagers danger, ...) | One-off blackboard pokes |

**Vocabulary contradiction:** `minds.js:77 MOVES` has no key for `riot`, `struck`, `hunger`, `built` or `fire`, which
are the kinds the realm sends (`villagers.gd:1086-1092`, `:1062`). So **a riot or a stabbing witnessed in the street
moves no feeling**, and gets the default weight 0.4 (`minds.js:397`). The same riot also arrives from `view.js:239` as
`unrest`, which does move anger. The two vocabularies are `scene_kinds.gd:16` (siege, storm, battle, sack, razed,
raid, struck, fire, handover...) and `minds.js` MOVES/WEIGHT (plague, famine, unrest, ...). `villagers._witness`
(:1077) re-derives feast/riot/hunger transitions the bridge already detects (`view.js:232`).

**Owner:** one event record and one kinds table, shared by both sides.
```
bridge/happen.js: happen({kind, at:{city|x,y}, who, text, power}) -> chronicle? scene? minds? by kinds.json flags
bridge/data/kinds.json: kind -> {tone, reach, power, moves, weight, chronicle, scene}   (merges MOVES, WEIGHT, SceneKinds)
realm/scripts/happen.gd: Happen.local(kind, pos, who)  # bodies' stimulus + POST to the bridge, one call
```
`record`, `scene`, `uproar`, `witness` and `awareness.emit` become thin callers. `scene_kinds.gd` reads `kinds.json`
from `/world`. Effort **L**, risk **M**. It unblocks M1, M9 and M11.

### M3. Relationship scales: 7 scales for "how X feels about Y"

| Scale | Where | Range |
|---|---|---|
| Mind bonds `{trust, warmth}` | `bridge/minds.js:194, 404` | -1..1 |
| Character opinion | `bridge/characters.js:448, 497` | -100..100, heir inherits ×0.6 (:575) |
| Character loyalty | `characters.js:326` (50-90 random), roles :65-71 | 0..100 |
| House favour | `favour.js` / `crown.js clampFavour` | 0..100 |
| Deeds | `server.js:173` | clamped ±60 |
| LLM-proposed shifts | `claude.js:282, 328` | clamped ±50 |
| Fresh-realm opinions | `fresh.js:88` | clamped ±100 |
| Rival hostility | `rivals.js:85` (`hostility >= R.war.above`) | own scale |

`characters.js:598` mixes two of them by hand: `unhappy = max(0, 70-loyalty) + max(0,-opinion)*0.5`. A named lord also
gets a mind via `minds.named()` (`minds.js:225`) with its own empty `bonds`, so **a lord's opinion of the King and
his mind's warmth toward the King are separate numbers that never meet**. A lord can hate the King inside a loyal house.

**Owner:** `bridge/regard.js`, one directed store `regard[a][b] = {trust, warmth}` in -1..1.
```
regard.of(a, b) -> {trust, warmth}; regard.shift(a, b, {trust, warmth}, why)
regard.opinion(a, b) -> -100..100 view;  favour(house) = mean of its lords' warmth to the King, mapped 0..100
loyalty = trust toward liege (no separate stored number)
```
Effort **L**, risk **H** (favour is the game's core score; needs a probe that replays a season and compares bands).

### M4. Named-lord memory and nature: 2 stores, 2 trait maps

- `characters.js:503-506` `memories`: plain strings, 12 kept, used in the LLM prompt (:645) and in decisions (:615).
- `minds.js:225-236` `named()`: weighted memories, beliefs and moods, fed by witness/hear/arcs (`arcs.js:853`).
- Trait→behaviour: `minds.js:20-27 NATURE_MOOD` (feelings) vs `characters.js:48 NO_MOOD` (aggression, loyalty, ambition...).

**In play:** a lord whose town was sacked "remembers" it in `minds` (the street, chatter) but not in `characters`
(court petitions, plots), so the petition he brings ignores it.
**Owner:** `minds.js` memory for every person. `characters.js` reads `minds.recall(id, n)`. One `natures.json` maps a
trait to both feelings and drives. Effort **M**, risk **M**.

### M5. Favour thresholds and favour→word: `favour.js` bypassed

Bands (`bridge/data/favour.json`): loyal 60, sworn 50, steady 35, cooling 25. Literals outside them:

| Where | Literal | Band it should be |
|---|---|---|
| `bridge/matters/house.js:9` | `>= 75` "loyal" | `BANDS.loyal` (60). **Contradiction** |
| `bridge/matters/house_war.js:15` | `< 40` "cold" | none matches (`steady` 35?) |
| `bridge/characters.js:1005` | `< 45` suspect | none |
| `characters.js:1047` | `< 55` grudge first | none |
| `characters.js:1063` | `< 35` threat | `BANDS.steady` |
| `bridge/reign.js:256` | `< 45` cold | none |
| `bridge/season.js:261` | `before >= 20 && < 20` | none (below `cooling` 25) |
| `bridge/view.js:209` | crown `gold >= 1500` as "fond" | crown has no band |
| `bridge/crown.js:71, 255, 308`, `warden.js:108`, `crown.js:237` | default favour 60 / 50 when `favourOf` absent | differs per order |
| `bridge/favourbook.js:173` | start `{loyal:74, wary:55, resentful:34}` | separate from `START` |

Word maps:
- `favour.js:19 band()`: loyal / sworn / steady / cooling / angry.
- `realm/scripts/awareness.gd:590 mood_of()`: Loyal / **Content** / **Cold** / Angry, **no Sworn**. Used by
  `ui.gd:1324`, `map_tip.gd:93`, `royal_sheet.gd:543,818`, `lore.gd:955`, `works.gd:253`.
- `houses_strip.gd:132 _stance` reads `p.band == "sworn"` and its own words (`ui.json houses_strip.words`).
- `barks.gd:33` keys lines by `p.band`; `political_overlay.gd:38` by `p.band`.

**In play:** the same house is "Sworn" on the strip, "Loyal" on the tooltip and "Content" on the royal sheet.
`house.js` picks a "loyal" house only above 75, so the 60-74 loyal band never gets that matter.
**Owner:** `favour.js` only. Add named bands for the matter thresholds (`favour.json`: `suspect`, `cold`, `grudge`),
`word(f)` returns the display word, `/world` sends `band` + `word` per house, and the realm deletes `mood_of`.
Effort **S**, risk **L**.

### M6. Town state interpretation: 1 bridge decider, 12 realm interpreters

The bridge computes the flags once: `bridge/view.js:182-217` (`famine`, `disorder`, `celebrating`, `atWar`,
`grasping`, `grief`, `prosperity`, and `c.mood = riot > hunger > feast > heard`). The realm then re-interprets them:

| Where | Re-interpretation |
|---|---|
| `works.gd:204-237` | Its own state list: hunger first, then feast, grasping, siege, raid, plus its own `rebuilding` (`burnt > rebuilding.from`) |
| `town_life.gd:215-222, 421` | Its own signature of 8 flags for restaging; mourning dress from `grief` |
| `chatter.gd:291-303` | disorder > famine > atWar > grief precedence, plus a tone→topic map |
| `npc_mind.gd:1147-1170` `weight()` | Activity weights from `at_war`, `mood`, `grief`, `prosperity`, `sour` (favour < steady) |
| `npc_mind.gd:1689` `villager_moods` | Mood → clip pools |
| `traffic.gd:185-287` | grief, hunger and prosperity change carts |
| `hearths.gd:149, 182` | hunger → smoke |
| `field_work.gd:401` | mood → work |
| `decisions_world.gd:187` | feast |
| `minimap.gd:228-230` | disorder, famine or `granaryLow` pings |
| `town_panel.gd:329` | Granary words at its own cut-offs 0.05 / 0.34 / 0.67 |
| `map_tip.gd:97-100`, `soundscape.gd:102-118, 222` | Their own lists |
| `realm/data/moods.json` | Mood → look |
| `bridge/routes_test.js:62-65` | Overrides flags straight past `view.js` |

**In play:** a town both rioting and starving shows hunger chores (`works.gd`), riot talk (`chatter.gd`) and a riot
guard (`npc_mind` warn), because each picks its own winner. Granary "low" in the panel is not the minimap's
`granaryLow`.
**Owner:** `view.js townStates` emits one ordered `states: [...]` list per town plus `granary: "empty|low|half|full"`.
Realm `TownState.of(id) -> {states, top, granary}` (on `awareness.gd`) is read-only. Every listed reader switches over;
`works.gd`'s `rebuilding` moves to the bridge. Effort **M**, risk **L**.

### M7. Morale and rout: 2 formulas, rout on one side only

| Where | Formula |
|---|---|
| `bridge/hosts.js:578 moraleOf` | 0..1 = mean health × (0.5 + 0.5·supply/hungry). Shown on the host card |
| `realm/scripts/host_command.gd:1118` + `host_command.json:170` | Words ("eager"...) from the bridge's 0..1 |
| `realm/scripts/army_field.gd:733 _morale` | 0.5..2.0 = (men/foe men)^0.5 × house heart |
| `army_field.gd:748 _house_hearts` | purse^0.1 × army^0.2 × record (from battle cards) |
| `army_combat.gd:58 blow()` | Multiplies by realm morale |
| `bridge/battles.js:162-173 panic` | Rout spreads within `panic.radius` and companies go home |
| `realm/data/army.json _morale` | Documents a nerve/rout system for `army_morale.gd`, **which no longer exists**. The realm field has no rout |

**In play:** a starving, bloodied host whose card reads "wavering" fights at full heart if it outnumbers the foe.
The bridge says companies broke and fled; the field shows them fighting to the last man.
**Owner:** `hosts.js` owns morale (add size ratio and heart there, from `/world`). The realm reads `host.morale` and
maps it into `blow()`. Rout becomes one rule in `field_cells.gd` (the cell rule), fed by `battles.js` panic numbers.
Delete the orphaned `army.json _morale`. Effort **M**, risk **M**.

### M8. War / stance between houses: 4 definitions

| Where | Definition |
|---|---|
| Freeciv `atWarWith` raw | `view.js:203`, `campaigns.js:114, 249`, `war.js:84, 112 atWarInFreeciv`, `server.js:729 ctx.atWar`, `rivalry.js:15-20`, `aftermath.js:70`, `political_overlay.gd:61` |
| `reign.js:127 atWar` | `atWarWith` **minus court truce** (`court.truce`) |
| King's wars `War.wars(meta)` | `war.js`, `routes_decree.js:103` |
| `houses_panel.gd:356` | `p.wars has "the Crown"` |
| Great-house filter | `realm.js:11 greatHouses` vs the same filter inline 13× in 8 files (e.g. `campaigns.js:161`) |

**In play:** two houses under a truce count as at war for town `atWar` (war chores, chatter), war-join odds and
campaigns. Only the reign's ambitions see the truce.
**Owner:** `bridge/stance.js`.
```
stance(a, b) -> "war" | "truce" | "sworn" | "pact" | "wed" | "peace"   # Freeciv + court + War.wars in one place
atWar(a, b) = stance(a,b) === "war";  /world sends players[].stance{}
```
Inline filters move to `greatHouses`. Effort **S**, risk **L**.

### M9. Grief: 3 definitions

- `bridge/minds.js:16-17` feeling `grief` 0..1 (calm 0.1); mourning at > 0.55 (`:557`); moved by MOVES.
- `bridge/view.js:207` town `c.grief` = a sack/razed/vigil/death/famine/plague scene in the last 2 turns. Drives
  mourning dress (`town_life.gd:215`), chatter (`chatter.gd:302`), traffic (`traffic.gd:185`), npc weights.
- `realm/scripts/awareness.gd:348, 365` `_king_mourned` → `royal_funeral`; `arcs.js:289` `mourned` roles.

**In play:** a plague with no scene leaves its folk grieving (mind) in a town dressed for an ordinary day. A
sack's grief ends after 2 turns while minds still mourn.
**Owner:** `minds.js` gives town grief (mean of its minds' grief over a band), and `view.js` reads it instead of
scanning scenes. Effort **S**, risk **L**.

### M10/M11. Clocks and randomness

- Clocks: `WorldClock.msec()` 51 calls in 13 files; `Time.get_ticks_msec()` 152 calls in 42 files, many of them
  gameplay timers (e.g. `host_command.gd:805` pending routes). The hour lives in `villagers.gd:24 hour` (4 readers)
  and `works.gd:352 Works.hour()` (7). Under pause or game speed, wall-clock timers run on.
  **Owner:** `WorldClock` for anything in the world, `Time` only for perf/UI. Effort **M**, risk **L**.
- RNG: `bridge/fresh.js:15 rng` and `characters.js:99 rng` are the same mulberry hash twice (only characters XORs the
  reign seed), plus 58 `Math.random()` in 18 bridge files. Realm: 78 `RandomNumberGenerator.new()`, 468 global
  `randf/randi`. This breaks "every new chronicle opens on the same pre-built world" for anything random-driven.
  **Owner:** `bridge/rng.js` (`rng(stream)` seeded from the reign) and realm `Dice.of(stream)`. Effort **M**, risk **L**.

---

## Engine-side clusters

### E1. Relevance / LOD: 3 deciders plus per-system distance checks

- `view_tier.gd:91 of()`: OFF/FAR/MID/NEAR by lens height and reach (`camera.json view_tier`), plus `spend_ok` budget.
- `relevance.gd` (untracked, in progress): NOW/NEAR/FAR/HIDDEN by distance and frustum (`relevance.json` near 40, far 100).
- `anim_lod.gd`: its own STRIDE/MID distance bands for bodies and minds.
- Own frustum tests (`is_position_in_frustum`/`unproject_position`) in 16 files: `chatter, control, forest, horse,
  host_command, map_labels, map_marks, news, villagers, folk_tip, host_pick, world_anchor, battle_orders_bar, ...`.
- Own camera-distance checks in ~33 files (`get_camera_3d()` + `distance_to`): `army_near, army_melee, castle_life,
  field_work, fire, roadside, soundscape, sound_v2, town_scenes, walls, weather_fx, gold_mines, presence, ...`.
- `visibility_range` set by hand in 13+ files (`towns.gd` 13, `fire.gd` 10, `fade.gd` 8, `batch.gd` 8, `forest.gd` 7).

**Owner:** `relevance.gd` answers "how much does this matter now" (tier + score). `view_tier` keeps only the place
watching and the frame budget, and `anim_lod` maps the tier to a stride. `visibility_range` values come from one
`relevance.json` table by object class. Effort **M**, risk **M** (pop-in shifts; needs a drawn A/B in the batched render).

### E2. Ticking and timers

67 files with `_process`, 24 `Timer.new()`, 125 `get_tree().create_timer()` in 24 files, 14 hand accumulators.
`ticker.gd` (untracked) is the intended owner: `Ticker.every(key, tier_rate, fn)`, driven by Relevance tiers.
Effort **M** (mechanical, file by file), risk **L**.

### E3. Threads outside `jobs.gd`: 8 files, 4 block the frame

Direct `WorkerThreadPool`/`Thread`: `fire.gd:1432` (own Thread), `mover.gd:234-236`, `field_work.gd:78-80`,
`realistic.gd:514`, `nav_world.gd`, `land3d.gd`, `people_store.gd`, `town_store.gd`. **Spin-waits on the main thread**
(`while not is_task_completed` then `wait_for_task_completion`): `roadside.gd:528`, `town_scenes.gd:212`,
`roads.gd:356`, `countryside.gd:381`. That breaks the main-thread-only-applies rule and produces beach-ball frames.
**Owner:** `jobs.gd` (submit, then a callback on the main thread). Effort **S**, risk **L**.

### E4. Ground height

`ground.gd:324 Ground.height(p)` is documented as "the one height every body stands at" but has 3 callers
(`castle_life`, `npc_mind`×2). `terrain.height_at` is called ~140 times from 38 files. Local wrappers:
`army.gd:1921 _ground_at`, `army_assault.gd:190 _height` (the only one that adds `walls.rubble_height`),
`town_life.gd:2274 ground_at`, `towns.gd:2704 _ground_y`, `camera_rig.gd:769 _floor_at` (clamps ≥ 0),
`stone_wall.gd:358 _ground_at`. **In play:** only assault soldiers climb breach rubble, so movers and villagers clip
into it. **Owner:** `Ground.height(p)` (with rubble, water floor, bridges) for anything placed in the world;
`terrain.height_at` private to `ground.gd`/bakes. Effort **S**, risk **L**.

### E5. Data defaults duplicated between code and json

- 488 `Data.num("file","key",literal)` calls; **95 literals differ from the data value** and 10 keys are missing from
  the data. Examples: `army_formation.gd:129` `army.gap` 0.35 vs 0.15; `:130` `line.rowGap` 0.7 vs 0.4;
  `people.readable` 1.0 vs 1.1 in 6 places (`castle_folk.gd:277`, `scenes.gd:189`, `town_life.gd:2123`...);
  `land3d.gd:36` `ground.mesh.size` 48 vs 128; `control_plane.gd:55` 340 vs 520. Missing: `nav_world.gd:675, 803, 911`,
  `army_near.gd:57`, `realistic.gd:241`, `army.gd:1197`, `moment_banner.gd:71`, `scene_kinds/battle.gd:245`, `land3d.gd:122`.
- Realm scripts parsing JSON themselves (not `data.gd`): `army_visual, bridge, forest, painted_faces, castle_builder,
  main, likeness, map_seat, vat_crowd, rivers`.
- Bridge: 47 modules `readFileSync` their own `data/*.json`, each with its own `?? default` (e.g. `favour.js:9-16`).
- Hard-coded tunables beside data: `scene_kinds.gd:16-27` (reach/power per kind, should be data), `MOVES/WEIGHT` in
  `minds.js:72-87`, `villagers.gd:1057` 1.2.

**Owner:** `Data.num(file, key)` with no fallback, which asserts at load (a startup probe lists missing keys). Bridge
`data.js get(file, path)` the same way. Effort **S** (scriptable), risk **L** (95 values change to what data says:
review the list once).

### E6. Move speeds, clip choice, play paths

Speeds: `mover.gd:41` 0.17, `control.gd:27-28` 0.17/0.42, `npc_mind.gd:182` 0.17, `npc_mind.gd:860` 0.42,
`town_scenes.gd:2011` 0.42, `army_melee.gd:22-23` 0.2/0.55, `horse.gd:36` 0.2, `units.gd:343` 0.3.
Play paths: `People.play` (`people.gd:1622`), `gait.gd:106 play`, `motion.gd:189 play`, `army.gd:877 play`, plus inline
fallback chains like `npc_mind.gd:877` ("Running_A" else "Running" else "Walk") and `animals.gd:180 _clip`.
**Owner:** `gait.json` `{walk, run, march, charge}` per body class read by `Mover`; `People.play(person, intent)`
resolves the clip by intent ("run", "cower") with one fallback table. Effort **S**, risk **L**.

### E7-E9. Small owners

- Caches outside `cache.gd`: `fire.gd:27 static var _cache := {}`, `anim_lod.gd:217 _seen`. Move them onto `Cache.make`. **S/L**.
- Number formatting: `ui.gd:819 crowns()` and `title.gd:1568 _thousands()` are the same loop twice; bridge formats
  crowns with `toLocaleString` in 18 places (`favourbook.js:139`...). Use one `UI.number()` in the realm, and words
  sent from the bridge for prices. **S/L**.
- House colour: `team_colour.gd:282 house_colour`, `villagers.gd:302 _house_colour`, `town_life.gd:2325 house_colour`. Keep `TeamColour.house_colour`. **S/L**.
- File writes: 12 realm scripts write files directly (`settings.gd`, `kept.gd`, `keys.gd`, `ui.gd`, `main.gd`,
  `town_layout.gd`, `chronicle_book.gd`, `land_bake.gd`, ...). Play state should go through `kept.gd` (or bridge
  `savefile.js`); bakes through `bake.gd`. **S/L**.
- Already centralized (no action): making a person goes through `people.gd make/make_body` (30+ callers), and caching
  for models, outlines, banners and weapons through `cache.gd`.

---

## Suggested order (what unblocks what)

1. **Quick wins that remove contradictions now (S, L risk, independent):** M5 favour bands/words, M8 `stance()`,
   E3 threads → `jobs.gd`, E4 `Ground.height`, E5 data fallbacks (list → review → delete), E6 speeds.
2. **One kinds table + one happen() (M2).** This is the spine: once `kinds.json` carries tone, reach, power, moves and
   weight, M1 (Danger reads reach/power), M9 (grief moves) and the witness gap (riot/struck/hunger) fall out of it.
3. **Danger + Flee (M1)** on top of M2. Then extend to field_work/traffic/roadside/castle_life (they gain flee for free).
4. **Town state (M6)**: bridge emits ordered `states` + `granary`; realm readers switch one by one. Grief (M9) lands with it.
5. **Morale and rout (M7)**: bridge owns the number; realm `field_cells` gets the rout rule. Needs M8 (who is a foe).
6. **Engine pacing (E1 → E2)**: finish `relevance.gd`, fold `anim_lod`/own distance checks into it, then `ticker.gd`
   uses its tiers. Clocks (M10) go with E2 (Ticker runs on `WorldClock`).
7. **People model (M4 → M3)**: one memory store first (M4, M risk), then the regard store (M3, H risk), behind a
   probe that replays a season and checks every house keeps its band.
8. **RNG (M11)** any time after M2, before the next fixed-opening-world bake.

Each step lands as a replacement in one change (no fallback path, per CLAUDE.md), with a headless probe that pins the
old contradiction (e.g. "a witnessed riot moves anger", "a truce is not war", "a farmer flees a raid").
