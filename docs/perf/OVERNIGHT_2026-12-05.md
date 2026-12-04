# Overnight, 2026-12-05: Game of Crowns playable (performance and quality)

Mac's ask (00:35): the game properly playable from a performance and quality point of view by 8am; every gap in the bake
listed (a finite list) and then built out. The box was shared with the LFM3 harvest (Qwen4 at ~99% GPU, ~14 of 32 cores).

## Landed on main

- ec5cf8be: one gate, WorldStore.missing, for every world piece the bake should hold (36 sites).
- fb705f9b: GOC_BAKE_LANES caps the bake's slice Godots (shared box: 6 lanes on cores 20-31).
- 3c5e3ba9: docs/perf/MISSING_FROM_BAKE.md started; load probe PASS (0 gaps at the opening).
- 544d71a0: draw census no longer errors on a node freed mid-walk (the frame-rate card).
- 0ca68733: play builds a missed piece again, still named and counted (the refusal left dark holes in reign
  edits); village_talk.gd's talk spot reads TownNav like villagers.gd (it read a missing `v.nav`: a script error).

## Measured (GPU screen via realm/tools/gpu_screen.sh, harvest holding the GPU, so pessimistic)

| Phase | fps | frames over 100 ms |
|---|---|---|
| Title | 146-149 | 1-3 |
| Loading (last 85 s) | 24 | 54-62 |
| Kingsmere settled | 24-33 | 18-22 |
| Opening view (playthrough) | 50 | - |

The probe's own screen (:99, Xvfb) has no DRI3: every frame is copied on the CPU (8-9 fps even with no world), so
drawn measurements belong on the GPU screen. The 135-345 ms spikes in those runs were the frame-rate card's census and
`_drawn()`, which run only with the card set to full detail (off by default) or under GOC_PERF_PROBE.

## Quality (playthrough: title, new chronicle, opening, council/royal/book, Kingsmere, a minute on)

- Title, new-chronicle picker, opening, Kingsmere: render and play; seasons turn (summer -> winter snow).
- Fixed: the one script error (village_talk.gd), the census error.
- Found: dark squares over the countryside in the Kingsmere wide view (playthroughs 1-5). They are the far woods'
  impostor cards for pine_big_1..3 and nt_bush: their albedo atlases (assets/impostors, baked 12-04 15:55) have alpha
  255 everywhere, so each card draws its black background. The other seven models' atlases cut out properly. Not
  the bake gate and not the shader's scissor (play5 with a discard cut-out: same squares). Fix: rebake them with
  tools/impostor_bake.gd on the GPU screen (gpu_screen.sh, --display-driver wayland), check every albedo has alpha
  0..255, --import, play. A rebake at 02:25 on the Linux GPU screen (wayland, worktree copy) made all 11 atlases
  opaque and Godot aborted on exit (134), so the bake itself loses the alpha: PhotoStudio's albedo pass or the
  SubViewport's transparent_bg on this renderer. The good 7 were the 12-04 15:56 ones; the originals are kept
  (worktree restored, nothing shipped). Next: find where the albedo pass drops alpha (addons/Imposter
  albedo_maper / photostudio), fix the bake, rebake all 11, check alpha, --import, play.
  Lead (02:28, read, not yet tested): the albedo's alpha comes back from dilatate.gd's DilateViewport, read after
  `await RenderingServer.frame_post_draw` with the viewport's size, texture and material set that same frame. A read
  before the viewport has drawn its new contents is a race, and would match the pattern: the first models baked on
  the Mac (pines, bush) came out opaque, all 11 on the busier Linux GPU. Test: in impostor_bake.gd, after each
  model, read its albedo png's alpha and stop if it is all 255; then make the dilate wait for its own draw
  (render_target_update_mode ONCE, then await frame_post_draw until it has drawn).
  Tested 02:27: dilate waiting 4 drawn frames, rebake on Linux: still all 11 opaque, so not (only) that race.
  Reverted. Next to look at: the capture itself (photostudio.gd bake_texture: view_port.get_texture().get_image()
  before dilate; is its alpha already 255?) and the bake viewport's transparent_bg under Linux Vulkan; the Mac bake
  got 7 of 11 right, so try the bake on the Mac (arch -arm64 godot ... -s res://tools/impostor_bake.gd).
- Found, not fixed: `show council/royal/book` opened nothing visible in the autoplay (panels []), to check by hand.
- The six gaps in docs/perf/MISSING_FROM_BAKE.md, now built in play again (no holes) and named.

## Next, in order

1. A reliable "opening stood" fact in WorldStore, then gaps vs edits (MISSING_FROM_BAKE.md "Next").
2. Town life's single-step spikes: a construction site's plot search and scaffold (~98 ms), minds (~68 ms).
3. Check the council, royal and book screens by hand.
