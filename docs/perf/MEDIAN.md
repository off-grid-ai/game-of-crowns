# The steady frame: what every ordinary frame costs (branch steady/median)

Goal from Mac: a median frame time at what big studios ship, a steady 60 fps or better, with no loss of look. This
branch owns the ordinary frame. Spikes, land, towns arriving, roadside, scenes and the season's turn belong to other
branches and aren't touched here.

Worktree `~/wednesday/goc-median`, branch `steady/median` from main a32b59ee. Not pushed, not merged.

## Where the steady frame goes

From the latest clean gate battle (`/tmp/goc-gate-r6/battle/frames.tsv`, 5,686 play frames). That run shared the
machine with the harvest, so treat these numbers as a rough split, not a reference:

| Part of the frame | Median | p90 |
|---|---|---|
| Whole frame | 16.5 ms | 43.8 ms |
| GPU | 14.0 ms | 17.9 ms |
| Render thread, drawing | 6.8 ms | 24.4 ms |
| Main thread: every node's process | 4.6 ms | 10.2 ms |
| Main thread: after the nodes (sync with the render thread) | 2.8 ms | 10.1 ms |
| Draw calls | 832 | 911 |

- **The median is set by the GPU.** About 14 ms of GPU work against a 16.7 ms budget: opaque ~5, transparent ~2.7,
  depth of field ~1.6, sky ~1.5. Depth of field and sky stay (Mac). The GPU sat at 100% with the harvest during these
  runs, so the real floor is lower. The levers that remain on the GPU are decals (W2), transparent visibility fades
  (W11) and draw count (B9). Each one either changes pixels or changes a system's design, so they are proposals
  below, not commits.
- **The main thread is already mostly lean.** Named script costs per frame in a battle: anim_lod 0.8 ms, movers
  0.5, minds 0.3, nav 0.3, army 0.2, field 0.2. The earlier rounds already did the work: one Ticker, Relevance tiers,
  animation on a stride by distance, a VAT crowd, still-lens skips, off-screen gates.
- **The render thread and the sync are where per-copy writes cost.** Each MultiMesh write marks it dirty. The render
  thread then re-uploads the buffer, re-boxes it over every instance and moves it in the culling tree (engine
  `mesh_storage.cpp` `_multimesh_mark_dirty`, `_update_dirty_multimeshes`, `multimesh_set_buffer`). The fixes below
  remove writes that changed nothing.

Audit, against GODOT_PRACTICES and GAME_PRACTICES G1-G20 (steady frame only):

| Check | Finding |
|---|---|
| Draw calls | 832 a battle frame. About 100 come from troops, a MultiMesh, material, banner, bar and decal per 8-man troop (B9). The rest are world batches, already per cell with ranges. |
| Overdraw and transparency | FADE_SELF bands draw two tiers transparent at once (W11, fade.gd:14/24). Every other material that writes ALPHA uses a scissor (army_vat, worn_arms, banner_cloth, impostors). The sky's AtmFog pass stays. |
| Second passes | The roof snow/wet overlay already discards at alpha 0 (W4, 503988af). |
| Decals | About 1,000 a town (W2): 2-3 ms GPU in towns. |
| Shadows and lights | No shadow-casting light in play (main.gd:929/1005, moon off). Small lights fade and cull (fade.gd `light`). Nothing to do. |
| MultiMesh writes | **Field figures written every frame, standing or not** (field_host.gd `_follow`): fixed. **Arrows sent as a 2,048-slot room** whatever flew (army_field.gd `_fly`): fixed. The march blots (army.gd `_blot` → `Bulk.move`) and townsfolk crowd (vat_crowd.gd `flush`) already skip unchanged copies or only move what moves. |
| Every-entity loops | **Every troop re-dressed every frame** (a height read a man) because its runners were "moved" whether or not they had (army_field.gd `_follow_runners`, B4): fixed. Townsfolk crowd: anything handed to the crowd is in sight, so an off-screen skip there would save nothing (checked; not done). |
| Tick rate by significance (G8) | In place: Ticker tiers, Mover `_due` (strides by AnimLOD, off-screen steps 4 times a second), anim_lod strides. In sight a fighter still steps every frame (B6, proposal 4). |
| Animation budget (G9) | Strides by distance, a minds budget (MIND_BUDGET_MS), but no global budget for bodies (proposal 6). |
| Physics on things that don't need it | None found: 1 Area3D (monitoring off) and 1 CharacterBody3D; people and soldiers have no bodies (G13). |
| Lookups by name per frame | `_walk_men_timed` asked Data six times per troop per frame: fixed. Smaller ones are left (army_near.gd `_process`, host_command.gd ring), each well under 0.05 ms. |

## (a) What was fixed

Each fix goes through the system that already owns that job, and each is pixel-identical by construction: the same
transforms, marks and values reach the GPU, just without the writes that changed nothing. Proof is
`realm/tools/steady_writes_probe.gd` (headless, no realm), run as
`godot --headless --path realm -s res://tools/steady_writes_probe.gd`: 0 failures. `perf_gate.sh --mechanics-only`:
exit 0, `mechanics: 0 failures`, both bridge tests ok, no abort, 0 SCRIPT ERROR (log `/tmp/goc-median/after/mechanics.log`).

| file:line | Practice | Fix (owner) | Commit | Proof |
|---|---|---|---|---|
| realm/scripts/field_host.gd:54 `_follow` | G11 skip writes when nothing moved; GODOT S5/S6 (ISSUES M1, B2) | A figure is written to the troop's VAT MultiMesh only when his mark or facing differs from what was last written for him (`r.drawn_at`, `r.drawn_yaw`, on the troop's record). A fallen man's slot is forgotten, so he is always written if he stands again. follow.turn read once (army.gd `_FOLLOW_TURN`, Data). Owner: army.gd's figures. | a95f7b19 | Probe, 8 troops of 8 for 600 frames, 2 of them fighting from frame 300: **4,801 writes vs 38,350** (12.5%), and every living man's slot equals the old every-frame write on every frame (fall and raise included). A troop at rest no longer dirties its MultiMesh at all. |
| realm/scripts/army_field.gd:1429 `_follow_runners` | G6 dirty flags / work on change (ISSUES B4) | `moved` set only when a runner stands somewhere new in the block. A turn alone needs no re-dress: marks come from places, and the yaws field_host reads are still updated every frame. Block moves are still caught by `_keep_up` (Mover, kept_xf). Owner: `_keep_up`, the one re-dress. | 576714fa | Probe: **2 re-dresses in 120 frames vs 120** (the first look and one step); the stepped man's place and the turned man's facing both arrive. Each saved re-dress is a `Footing.height` read a man, `_keep_dead` and new marks. |
| realm/scripts/army_field.gd:1669 `_fly`, realm/scripts/bulk.gd:333 `room`, realm/scripts/vat_crowd.gd:615 | G11 bulk write and tight `custom_aabb` (G12); GODOT S5 (ISSUES B14) | The arrows' room is grown by `Bulk.room` to the arrows in the air (64 for a volley, was 2,048 fixed) and sent by `Bulk.send` with a box from the arrows' own places, so the server stops re-boxing every slot. `Bulk.room` is a small new piece of the Bulk owner: vat_crowd.gd's batches did the same doubling inline and now use it. Owner: Bulk. | be47429d | Probe: **768 floats a send vs 24,576** for 12 arrows. The box holds every arrow, the drawn count is unchanged, 212 arrows grow the room to 256 and all are drawn, and `Bulk.room` gives vat_crowd's sizes exactly. |
| realm/scripts/army_field.gd:1291 `_walk_men_timed` | GODOT S2: no lookups by name per frame | Five battle.json numbers (`field.cells.tick/pace`, `field.fight.swing/hitOdds/blockOdds`) are read once into statics, as army.gd's follow.* (d075b5c8). Owner: Data. | 35a9b177 | Same values, read once: 6 locked, string-keyed Data calls per troop per frame removed. Mechanics pass. |
| realm/tools/steady_writes_probe.gd | Prove it headless | The probe for the three above. | 7c22300e | `STEADY 0 failures`, exit 0. |

What these are worth: they remove work, but they can't move a GPU-bound median on their own. In a battle they take
the standing troops' MultiMesh uploads, re-boxes and culling moves off the render thread, and a height read a man
off the main thread. That's well under a millisecond on the median and more in archery and long standoffs. It is
below what this shared machine can time (run-to-run noise ~2x), which is why the proof is counts. No drawn run was
made: nothing here changes pixels, so no shots are needed.

Checked and left alone: `scan.py --check` fails on main too (160 global dictionaries vs 158, not from this branch);
`rules_check.sh` flags only danger.gd:339 and shader_warm.gd:77, as on main.

## (b) Proposals for Mac, ranked by expected median gain

None of these is built. Each one either changes pixels or changes a system's design.

**1. Ground decals become paint in the terrain maps (W2).** About 1,000 Decals a town (terrain.gd:1152, roads.gd:1119,
wear.gd:222) become roads, squares and fields painted into the Terrain3D control and colour maps at bake time. Practice:
GODOT S3 (decals cost per pixel), G18 (bake what never changes). Expected: **2.3-3.2 ms GPU in towns, ~1.9 ms in
battles near towns** (round-2 in-run A/B, GODOT_PRACTICES §6). Files: terrain.gd, roads.gd, wear.gd, terrain.gdshader,
the bake. This overlaps the land/land_bake owners, so it should be built with them. Risk: matching how decals
blend at their edges, `normal_fade` on slopes and snow thinning (`paint_snow`). Paint resolution has to hold a road
edge at the closest zoom. After: the same roads and squares, with edges as soft as now. Wear stays a decal while it
changes. Verify: zoomed side-by-side shots at 3 zooms, season and time locked, plus the decal count (0 ground decals
in a town). **Approve building W2 with the land owners, or skip?**

**2. Visibility-range fades without transparency (W11).** fade.gd's `out`/`tier` use `VISIBILITY_RANGE_FADE_SELF`, so
anything inside its fade band draws in the transparent pass, two tiers at once for the woods. Change: a dithered fade
sampled in the faded materials (Godot's pixel-dither distance fade, or an alpha-hash on the fade), so the band draws
opaque with a depth prepass. Practice: GODOT S12, S3 (overdraw). Expected: **1.3-2.6 ms GPU in battle** (A/B rows),
unclear in town. Files: fade.gd plus each faded material's shader (forest, bulk, countryside, vegetation, particles,
towns HLOD). Risk: this is a look change. Inside the band (15% of the reach) a soft alpha cross-fade becomes a fine
screen-door dither, softened by FXAA and FSR. It is never a pop. After: the same tiers at the same distances; up
close in the band, a fine stipple instead of a translucent ghost of both tiers. Verify: zoomed shots inside a band,
plus a short motion clip, both locked. **Approve a dither fade, shots first, or skip?**

**3. One troop MultiMesh per side and kit (B9).** About 100 draws a battle (a MultiMesh, material, banner, bar and
decal per 8-man troop) become about 10, with team colour and arms per instance (custom data) instead of per
material. Practice: GODOT S4/S5, G11. Expected: **0.5-1 ms GPU and render thread** in battle, from a measured upper
bound of 1.0-3.5 ms for all troop drawing. Files: army.gd `_regiment`, army_vat.gdshader (a per-instance colour
channel, arms from a texture array), army_banners.gd, field_host.gd, army_near.gd. Risk: the shader has to reproduce
each troop's colour and arms exactly; fades and VAT state already use custom data. After: identical if per-instance
colour equals per-material colour. Verify: side-by-side battle shots and a draw count (troop draws 100 → ~10).
**Approve, or skip?**

**4. Battle men as data, not a Node3D and Mover each (B6, G8).** Today each runner is a node with a Mover asked every
frame in sight (`Mover.toward`, steer). They would become packed arrays stepped on the cell tick and interpolated
between ticks, through a crowd API on the one Mover (CLAUDE.md: one way to move). Practice: G5, G8, G13. Expected:
**~1.7 ms main thread in battle** (movers, steer, put_clear, drive: GODOT_PRACTICES §6). Files: mover.gd (new crowd
entry), army_field.gd, field_cells.gd, field_host.gd. Risk: steering, rerouting, clear-ground checks and avoidance
live in the Mover; moved into arrays, the way men move must stay exactly the same or it shows on screen. After: the
same men, the same steps and the same fights, with movement made identical by a recorded-path comparison. Verify: a
headless probe that runs the old and new paths on one battle and compares every man's place per tick. **Approve
designing the Mover crowd API, or skip?**

**5. Crowd flush from a dirty list (M8).** vat_crowd.gd `flush` reads every crowd member's skeleton transform every
frame to find who moved. The Mover would tell the crowd who moved this frame (one signal or a moved set on the
Mover), and flush would read only those. Practice: G5, G6. Expected: **0.2-0.5 ms main thread in a busy town**
(ISSUES M8). Files: mover.gd, vat_crowd.gd. Risk: anything that moves a crowd body outside the Mover (a scene
setting a position) would be missed. Those would have to go through the Mover first, as CLAUDE.md already requires.
After: identical. Verify: a probe comparing the buffer from both paths. **Approve, or skip?**

**6. A global animation budget (G9).** anim_lod.gd strides bodies by distance (every frame, 1 in 3, 1 in 4.5) but has
no total cap: a crowded town costs 2.4 ms a frame of anim_lod, and one moment of many near bodies costs what it
costs. A budget on ViewTier's pot would let the nearest bodies keep every frame and stretch the furthest ones'
stride when over budget, with the time they're owed (as minds do now with MIND_BUDGET_MS). Practice: G9 (Unreal
Animation Budget Allocator). Expected: caps town frames at the budget; **~0.5-1.5 ms off busy-town medians**, little
in battle (0.8 ms). Files: anim_lod.gd, view_tier.gd. Risk: far bodies could step less often under load. That is
visible as choppier far animation unless poses are interpolated between steps. After: near bodies unchanged; far
ones at their present stride except under load. Verify: probe counting poses per frame under a fixed crowd.
**Approve with interpolation, or skip?**

**7. Name the draws by part in the gate.** draw_census.gd already counts draw calls by part (`calls`), but the gate's
CHECK lines print only triangles. Printing the calls at each battle and pan shot would show which parts make the
832 draws. That ranks the next draw-count work (after B9) on evidence. It's tooling only, no frame gain of its
own. Files: perf_tools.gd `budget_check`. **Approve (small), or skip?**

## Open

- No drawn run was used. The fixes don't change pixels, and timings on this machine aren't a reference.
- The real share of standing troops in a played battle (how many of the 38k writes a minute are skipped in play) can
  be counted in the next gate battle: `FieldHost.written` and `ArmyField.redressed` are static counters for a probe
  to print.
