# Build: looks (W11 and 15, approved after the shots, 6 Dec 2026)

Branch `build/looks` from main f3f6717e, worktree `~/wednesday/goc-looks`. Not pushed, not merged.

- **15, leaf colour as a shader parameter: built.** Every leaf draws its season through shader parameters. The detail
  layer's textures are gone, and a season change compiles nothing.
- **W11, dithered distance fades: not built. It needs a decision** (below). The shot's method can't be built for
  play on the engine the game runs. A real dithered fade needs the engine's per-thing fade in the opaque pass.

## 15. Leaf colour as a shader parameter

### Design

- **Owner.** Forest stays the one maker and marker of leaves (`leaves`, `set_turn`, `scissor_of`, `marked`). It now
  makes a LeafMaterial (realm/scripts/leaf_material.gd): a ShaderMaterial whose parameters carry the leaf's colour,
  cut-out and turn. Its `albedo_color`, `alpha_scissor_threshold` and `albedo_texture` are the same three things the
  season pass read and wrote on a StandardMaterial3D. So terrain.gd's season pass and leaf snow keep their code and
  change only their types.
- **The shader.** realm/scripts/leaf.gdshaderinc is Godot 4.7.2's own generated StandardMaterial3D code for these
  leaves (scene/resources/material.cpp: albedo times texture times vertex colour, metallic and roughness reads, the
  cut-out, the near pixel dither, the normal and AO maps). The detail layer's MIX becomes one line:
  `ALBEDO = mix(ALBEDO, turn.rgb, turn.a)`, where `turn` is a `vec4 : source_color`, as the far cards' impostor
  shader already has.
- **Variants.** Six shader files, only the ones the game's leaves make: opaque or cut out, near dither or not, and the
  big pines' normal and AO maps (cut out only).
  - Near and far stay apart on purpose: a shader that may discard turns off Apple's hidden-surface removal
    (forest.gd `_kit_pair`).
  - `LeafMaterial.unsupported` refuses any leaf that uses something the shaders don't draw, so a new model can't
    come out wrong without an error.
  - A read of every model the game loads (607 leaf materials: Leaves_NormalTree, MI_Leaves, Leaf_Pine_Needles) found
    no other shape.
- **Same colours.** `set_turn` holds the turn to 8 bits a channel, as the old 4x4 textures held it. It writes the
  parameter only when that 8-bit colour moves, the same skip H4 made for textures.
- **Cost shape.**
  - Per frame: nothing new.
  - On a season change: each leaf's settle step writes one uniform, where it used to regenerate a texture image and
    replace it on the render thread.
  - Per leaf pixel: two texture reads fewer.
  - At load: the six shaders compile behind the card (ShaderWarm `SHADERS`). No new threads or loading.

### What was built

| file:line | owner | commit | proof |
|---|---|---|---|
| realm/scripts/leaf_material.gd:12 `SHADERS`, :44 `from_source`, :88 `unsupported` | Forest (new LeafMaterial under it) | 01cf5c7b | leaf_param_probe: 24 leaves made from 12 sources, 0 refused |
| realm/scripts/leaf.gdshaderinc, leaf*.gdshader (6) | Forest | 01cf5c7b | leaf_param_probe: every leaf drawn by one of the six |
| realm/scripts/forest.gd:570 `leaves`, :627 `set_turn`, :650 `scissor_of`, :668 `marked` | Forest | 01cf5c7b | hidden_probe H4: 601 settle steps, 154 turn writes, the same 8-bit colour; 0 textures |
| realm/scripts/terrain.gd:211, :245 `_leaf_snow` (types only; ground owns the rest of the file) | terrain season pass | 01cf5c7b | leaf_param_probe: a four-season round through `set_season`; winter bares 10 and lays snow on 18 |
| realm/scripts/shader_warm.gd:37-38 `SHADERS` | ShaderWarm | 01cf5c7b | leaf_param_probe: every leaf shader is warmed at boot |
| realm/tools/leaf_param_probe.gd (new); hidden_probe, season_warm_probe, nature_set_probe (leaf reads) | probes | bc109959 | below |
| realm/data/shader_variants.json (75 to 71 keys) | shader_variants_bake.gd | ebde1ec4 | `shader_variants_bake.gd --check`: same |

### Proof

Fundamentals, headless (`tools/leaf_param_probe.gd`). The same file was run on main f3f6717e (before) and this
branch (after), over every leaf the nature models and the big pines carry, made as the game makes them:

| | before (main) | after |
|---|---|---|
| leaf materials made | 24 | 24 |
| shaders they draw with | 6 (StandardMaterial3D keys, each with the detail feature) | 6 (leaf*.gdshader) |
| textures held for the turn | 48 (two 4x4 per leaf) | 0 |
| texture reads a leaf pixel | 5 (7 with maps) | 3 (5 with maps) |
| summer, autumn, winter, spring: leaves whose shader changed / new shaders | 0 / 0 | 0 / 0 |
| same round: render-thread texture regenerations | 2,352 | 0 (2,112 uniform writes) |

- **Variant count.** It doesn't drop: six before, six after. The detail-layer variants are replaced one for one.
  The trial's "21 materials, 3 variants" folded the near and far crowns together, which this build keeps apart
  (hidden-surface removal, above).
- **What the change cuts.** 48 textures, two texture reads on every leaf pixel, and every render-thread texture
  rebuild while the season settles.
- **Season compiles.** None, before or after. The drawn season_warm_probe.sh (below) counts pipelines over the turn.

| check | result |
|---|---|
| leaf_param_probe (after; before) | PASS; PASS (the after-only checks skipped) |
| hidden_probe, season_warm_probe (headless) | PASS, PASS (0 SCRIPT ERROR; season_warm re-run after the json: 0 failures) |
| season_warm_probe.sh (drawn, GPU lock) | pending the batched run (stopped on the coordinator's call) |
| nature_set_probe | the same 5 failures as on main f3f6717e (its built woods hold no meshes headless, and 3 pines outside realm/assets/nature): not this change |
| `perf_gate.sh --mechanics-only` | exit 0, mechanics 0 failures, bridge mechanics_test and stance_morale_test ok, 0 SCRIPT ERROR |
| every headless probe (182) | run on the branch: 93 exit 0 with no SCRIPT ERROR. Of the rest, 79 were re-run on main f3f6717e before the stop: 73 match main exactly, and 5 differ only by crash code or timeout under load (anim_lod_arrival, nav_settle, presence_cost, roads_read_frame, town_ground). flag_pole aborted at exit on the branch (exit 134, its checks print PASS) and passed on main; it touches no leaf code, so check it in the batched run. The full suite runs again on the integration branch |
| `zsh realm/tools/rules_check.sh` | only danger.gd:339 (on main too) and asset-exists lines (the worktree's realm/assets holds only git fragments) |
| tools/shader_variants_bake.gd --check | 16,970 materials, 71 keys, 0 mismatched: same |

### Shots

Shots: pending the batched run. Needed, all on one held world (realm/tools/held_world.sh), no battle, main f3f6717e against build/looks:
- Kingsmere, dist 14, 11:00, clear, summer: before, after, and before again (the run-to-run floor). Pass if the change stays near the approved 85 px.
- Kingsmere, dist 14, 11:00, clear, winter: before and after (bare crowns and leaf snow).
- Optional: Kingsmere, dist 14, autumn (the turn colour itself).

## W11. Dithered distance fades: a decision for Mac

**Owner found.** Every visibility range in the realm fades through `realm/scripts/fade.gd` (`out`, `tier`): Godot's
own FADE_SELF over camera.json `fade.share` of the reach. Callers: bulk.gd, forest.gd (tiers), vegetation.gd,
countryside.gd, roadside.gd, particles.gd; towns.gd (`detail`, `_hlod`) and hearths.gd set FADE_SELF themselves.
ViewTier is not involved (it decides staging, not draw ranges).

**What the cost is, read from the engine (Godot 4.7.2 source, the binary the game runs).**
- `RendererSceneCull` hands FADE_SELF bands to the renderer (`set_fade_range`, renderer_scene_cull.cpp:1492).
- Each frame the renderer computes one fade per instance from the distance to the instance's AABB centre
  (render_forward_clustered.cpp:980), and any instance under 0.999 is moved to the alpha list (`force_alpha`, :1140):
  no depth prepass, sorted, blended, drawn on top of the next tier.
- Every surface of a fading instance also compiles its transparent pipelines (`uses_fade`, :4822).
- That per-instance value never reaches a material's shader except as alpha in the transparent pass. Godot's docs
  say the same: visibility ranges fade with alpha only; dithering means a separate material per LOD level.

**Why the throwaway cannot be built as it is.** shots/w11 dithered *per pixel* (`length(VERTEX)`) with the band
copied into a duplicate of each material, as a snapshot of what stood in a band at that moment. Built for play,
three things break:
1. **Holes and pops at every tier hand-over.** Godot keeps or culls a whole batch by its centre; a forest block is
   16 units wide (radius ~11) and hands over in a 2-unit band (forest.json tier_fade). A per-pixel dither inside a
   batch the engine keeps or drops as a whole shows trees missing in the near half of a block that just switched
   tier, and dots popping out when it is culled. Widening the engine's ranges by the radius to hide that draws the
   full and middle trees ~11 units further on both sides: more work, not less.
2. **Two fades on one BaseMaterial3D.** Most faded things draw imported BaseMaterial3Ds, which already carry the near
   dissolve (realistic.gd `fade_near`, PIXEL_DITHER) and have room for one distance fade. A tier with a begin and an
   end band, or a house that dissolves at the lens and fades far off, cannot have both.
3. **A copy of each material per band**, made at a moment, misses every later change to the original.

**What a real dithered fade needs: the engine's per-instance fade in the opaque pass.** Two ways:

| | A. Patch the renderer (recommended) | B. Rebuild it in the game |
|---|---|---|
| What | In `_fill_render_list`, an instance inside its band stays in the opaque list (depth prepass kept) and its fade is already in the instance flags (`INSTANCE_FLAGS_FADE`); a scene-shader specialization discards by the same interleaved-gradient dither Godot's PIXEL_DITHER uses, opaque and shadow passes alike; only instances in a band take that pipeline, so everything else keeps early depth. fade.gd unchanged; one project setting | Every faded BaseMaterial3D re-made as a ShaderMaterial from Godot's generated code plus a dither (a new owner); the band and the batch's AABB centre as instance uniforms, re-sent by every batch filler (bulk.gd, realm_chunks.gd, countryside.gd, towns.gd, batch.gd) when copies change; the warm-up taught the new shaders (shader_warm.gd); kept files re-baked |
| Exactness | The same fade Godot computes now, same bands, same smoothstep; only the blend becomes a dither | A copy of the engine's maths in GDScript and shaders, kept in step by hand |
| Files | 3-4 engine files (forward clustered, mobile; scene shader); fade.gd none | fade.gd, a material converter, 5 fill owners (4 belong to running agents), shader_warm.gd, kept.json |
| Risk | A custom engine build to ship (the crash fix A already makes one: engine/patched-4.7.2) | Any material change made after conversion is lost; new compiles at first sight until warmed |
| Verify | Count of instances in the alpha list per frame (to 0), transparent pipelines compiled for faded surfaces (to 0), side-by-sides inside a band and a motion clip | the same, plus a parity probe per converted material |

**Ask: build W11 as a renderer patch on the patched 4.7.2 (A), or as in-game machinery across five owners (B), or
hold it?** A is smaller, exact, and touches no running agent's files.

## Left open

- **W11** waits on the question above.
- **Town trees read back from a kept or baked merge aren't marked** (found here; it was true before this change).
  realistic.gd `_leaves` marks a town or orchard tree's leaves only when the model is built. Read back from
  realm/baked or a kept file, the merged mesh brings its own leaf materials, which never join Forest.marked, so those
  trees don't turn with the season. The baked town trees are also still the old StandardMaterial3D leaves until the
  next bake (kept version, data/kept.json: ground's). The fix is in realistic.gd's read-back (re-mark a merge's
  leaves). That's a towns/realistic change, not made here.
- **realm/tools/held_world.sh** is ground's (build/ground, not on main). It was copied into this worktree to take the
  shots and isn't committed.
- **realm/data/shader_variants.json** still lists the leaf-detail keys of the two baked models (castle_cypress,
  orchard_tree), which keep the old leaves until the next bake.
