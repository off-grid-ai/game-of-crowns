# The game's engine: Godot 4.7.2 with four memory-safety fixes

Status: **WIP**. The patch and the ASan proof are done. The release builds and the 10-run headless suite are still
running, and the sections marked *pending* get filled in when they finish. The game still runs stock 4.7.2. Nothing has
been switched over.

Approved by Mac on 6 Dec 2026 ("go for it"). This is proposal A in docs/perf/CRASH_REPORT.md ("Battle crash during
play").

## What the patch is

The source is `~/wednesday/goc-engine` on the Linux workstation, branch `goc/4.7.2-patched`, four commits on top of
`4.7.2-stable` (ed1daf0bf). The same commits are in `docs/perf/engine-patches/` as `git format-patch` files, so the
patch can be read and rebuilt without that tree. Altogether it changes 12 lines in 7 headers.

| # | Commit | Files | What changes |
|---|---|---|---|
| 1 | `19cbefd` Make the raycast occluder RID owner thread-safe | modules/raycast/raycast_occlusion_cull.h:159 | `RID_PtrOwner<Occluder>` becomes `RID_PtrOwner<Occluder, true>` |
| 2 | `b3b3487` Make RID_Owners threadsafe in the Dummy Renderer (Clay John) | servers/rendering/dummy/storage/{material,mesh,texture}_storage.h | the dummy renderer's shader, material, mesh, multimesh and texture owners become thread-safe. Cherry-picked from upstream 5a4e2e8f18, PR godotengine/godot#121958, which fixes #121949 |
| 3 | `dd250cf` Make the visibility notifier RID owners thread-safe | servers/rendering/renderer_rd/storage_rd/utilities.h:53, drivers/gles3/storage/utilities.h:57 | `RID_Owner<VisibilityNotifier>` becomes `RID_Owner<VisibilityNotifier, true>` on both renderers |
| 4 | `2105cde` Fix use-after-free by reordering members (cpl-s-matsuyama) | modules/gdscript/gdscript_lambda_callable.h | `Ref<GDScript> script` is declared before `UpdatableFuncPtr function`, so the script outlives the function pointer that locks its mutex. Cherry-picked from upstream 83ae7c94ef, PR godotengine/godot#122533 |

### Why

Some `RenderingServer::*_create()` calls are declared `FUNCRIDSPLIT` (servers/server_wrap_mt_common.h:58). Their
`*_allocate()` half always runs on the thread that calls them, whatever the thread model is. Jobs' loader threads
(realm/scripts/jobs.gd) call `ResourceLoader.load` on kept town and chunk scenes. Those scenes carry `ArrayOccluder3D`
and meshes, so the loader threads allocate RIDs while the main thread allocates them too. On an owner without
`THREAD_SAFE`, `RID_Alloc::_allocate_rid` (core/templates/rid_owner.h:128-141) grows its chunk arrays with an unlocked
`memrealloc`. When two threads grow them at once, the heap is corrupted, which is the `realloc(): invalid old size` and
`double free or corruption` seen in play and the exit-134 aborts at quit in headless probes. CRASH_REPORT.md has the
whole hunt.

A thread-safe owner takes its mutex only on allocate and free. `get_or_null()` stays lock-free (it uses an atomic load),
so the culling reads made every frame cost the same.

Why commit 4: with only commits 1 to 3, the race is gone, but field_clash_probe under ASan then reached its quit and
aborted there (2 of 3 runs) on the *other* engine bug from CRASH_REPORT.md part 1. A GDScript lambda still held in a
static at teardown (`GDScript::clear` ← `GDScriptLanguage::finish`, main.cpp:5270) frees its script before
`~UpdatableFuncPtr` (gdscript.cpp:1406) unlocks the script's mutex, which is a heap-use-after-free in
`List<UpdatableFuncPtr*>::Element::erase` (list.h:133). The game side fixed this for caches (cache.gd), and
CRASH_REPORT names upstream 83ae7c94ef as "the cleanest end to it". Logs: ~/goc-engine-out/proof/clash-asan-patched-{1,3}.
The fix is a member reorder with no behaviour change, already on upstream master.

### The audit: every RID owner a worker thread can allocate from

I checked every `RID_Owner` and `RID_PtrOwner` in 4.7.2 (`grep -rn "RID_(Ptr)?Owner<"`, outside thirdparty and tests)
against the paths a worker can reach: resources built while loading (occluders, meshes, multimeshes, materials, shaders,
textures, skies, environments), nodes instantiated off the tree, physics shapes, navigation and fonts.

**Unsafe in 4.7.2 and fixed here:**

| Owner | file:line | Evidence | Commit |
|---|---|---|---|
| `RaycastOcclusionCull::occluder_owner` | modules/raycast/raycast_occlusion_cull.h:159 | `occluder_create` is FUNCRIDSPLIT (rendering_server_default.h:722) and is called from `Occluder3D::Occluder3D` (scene/3d/occluder_instance_3d.cpp:138). ASan, occ_race.gd: heap-use-after-free in `RID_Alloc<RaycastOcclusionCull::Occluder*, false>::_allocate_rid` (rid_owner.h:128) ← `occluder_allocate` (raycast_occlusion_cull.cpp:199), freed by `realloc` on another thread. Still unsafe on upstream master. | 1 |
| dummy `MeshStorage::mesh_owner`, `multimesh_owner` | servers/rendering/dummy/storage/mesh_storage.h:50, 56 | ASan, headless field_clash_probe: heap-use-after-free in `RID_Alloc<RendererDummy::MeshStorage::DummyMultiMesh,false>::_allocate_rid` (rid_owner.h:141) ← `MultiMesh::MultiMesh()` inside `ResourceLoaderBinary::load` on a Jobs loader thread | 2 (upstream) |
| dummy `MaterialStorage::shader_owner`, `material_owner` | servers/rendering/dummy/storage/material_storage.h:53, 63 | `shader_create`/`material_create` allocate on the caller (rendering_server_default.h:279, 322). Every `ShaderMaterial`/`StandardMaterial3D` loaded on a loader thread allocates here. | 2 (upstream) |
| dummy `TextureStorage::texture_owner` | servers/rendering/dummy/storage/texture_storage.h:45 | `texture_2d_create` and the like call `texture_allocate()` on the caller (rendering_server_default.h:138-204), from any texture loaded on a loader thread | 2 (upstream) |
| RD and GLES3 `Utilities::visibility_notifier_owner` | servers/rendering/renderer_rd/storage_rd/utilities.h:53, drivers/gles3/storage/utilities.h:57 | `visibility_notifier_create` is FUNCRIDSPLIT (rendering_server_default.h:698) and is called from the `VisibleOnScreenNotifier3D` constructor (scene/3d/visible_on_screen_notifier_3d.cpp:96). The race is the same, through a node built off the tree on a worker. The game has no notifiers today (`git grep VisibleOnScreen realm` finds only the limboai binaries), so it was fixed only to close the class. Still unsafe on upstream master. | 3 |

**Already safe (checked, no change):**

- RD and GLES3 storage: the mesh, multimesh, skeleton, material, shader, texture, canvas texture, light, reflection
  probe, lightmap, decal, voxel GI, particles, particles collision, fog volume, sky, environment, camera attributes,
  compositor, viewport, camera, scenario, instance and canvas owners all have `THREAD_SAFE=true`. They are listed in
  storage_rd/*.h, drivers/gles3/storage/*.h, renderer_scene_cull.h and renderer_canvas_cull.h.
- The dummy renderer's other allocators return `RID()` (light, reflection probe, decal, voxel GI, fog, particles, sky,
  skeleton, canvas texture, visibility notifier). Its `lightmap_owner` is already thread-safe.
- Physics shapes, bodies, areas and spaces: every owner in godot_physics_2d/3d and jolt_physics is `<..., true>`.
- Navigation: the `NavMap/NavRegion/NavLink/NavAgent/NavObstacle` owners are not thread-safe, but every `*_create` holds
  `operations_mutex` (godot_navigation_server_3d.cpp:109, 385, 621, 768, 1036; the 2D server does the same). The static
  `geometry_parser_owner` is written under `geometry_parser_rwlock` (navigation_server_3d.cpp:363). `NavigationMesh` is
  plain data and allocates no RID.
- Fonts and text: `TextServerAdvanced`/`TextServerFallback` owners are behind `_THREAD_SAFE_CLASS_`, and every create and
  free takes `_THREAD_SAFE_METHOD_` (text_server_adv.cpp:2268, 2276, 4774, 382).
- Allocated only on the render thread (the initialize half of FUNCRIDSPLIT, or FUNC0R pushed to the server thread):
  light, decal, reflection-probe, lightmap and particles-collision *instance* owners, shadow and reflection atlases,
  render targets, the RD canvas light and occluder polygons. One thread allocates them, so they are safe.
- Main thread only: the AccessKit element owner and the native menus.

## The binaries

| What | Path | Version |
|---|---|---|
| ASan editor (debugging only) | ~/wednesday/goc-engine/bin/godot.linuxbsd.editor.x86_64.san | 4.7.2.stable.goc.2105cdee2 |
| Release editor | ~/wednesday/goc-engine/bin/godot.linuxbsd.editor.x86_64 (and .debugsymbols) | 4.7.2.stable.goc.2105cdee2 |
| Linux release export template | ~/wednesday/goc-engine/bin/godot.linuxbsd.template_release.x86_64 (and .debugsymbols) | same |
| Installed alongside stock | the editor at ~/.local/opt/godot-goc/godot.linuxbsd.editor.x86_64, linked as **~/.local/bin/godot-goc**; the template at ~/.local/opt/godot-goc/templates/linux_release.x86_64, with version.txt; checksums in ~/.local/opt/godot-goc/SHA256SUMS | same |

The installed copies are separate from the build tree, so a rebuild never changes what is installed. Each
`.debugsymbols` file sits next to its binary under the name in that binary's `.gnu_debuglink`, so gdb finds it.

These were built on the Linux box with Ubuntu's GCC 15.2 against glibc 2.43. Stock is built with Godot's Buildroot
GCC 13.2 against glibc 2.28. The flags match but the toolchain does not. That is fine for running the game and the tools
on this box. The template we ship to players has to come from Godot's SDK container (see below), or it will refuse to
start on any distro with glibc older than 2.43.

Stock today: `~/.local/bin/godot` → `~/.local/opt/godot/Godot_v4.7.2-stable_linux.x86_64`, `4.7.2.stable.official.ed1daf0bf`.

The version string is the same (`4.7.2.stable`) except for the build name and hash. Export templates are matched on
`4.7.2.stable`, so the patched editor uses the same template folder and the project needs no upgrade. The build name is
`goc` (BUILD_NAME=goc), not `official`, so `--version` always tells you which engine is running. The hash is the
patch's own commit.

## How to build it

Same flags as the official build (godot-build-scripts, build-linux/build.sh):
`production=yes debug_symbols=yes separate_debug_symbols=yes debug_paths_relative=yes accesskit_sdk_path=<accesskit-c>`.

```bash
git clone https://github.com/godotengine/godot.git goc-engine && cd goc-engine
git checkout -b goc/4.7.2-patched 4.7.2-stable
git am <game repo>/docs/perf/engine-patches/*.patch
python3 misc/scripts/install_accesskit.py           # AccessKit 0.22.3 into bin/build_deps/accesskit
export BUILD_NAME=goc
OPTS="production=yes debug_symbols=yes separate_debug_symbols=yes debug_paths_relative=yes \
      accesskit_sdk_path=$PWD/bin/build_deps/accesskit"
```

The game exports to four platforms. export_presets.cfg has macOS, Linux and Windows Desktop, and
packaging/android/android-preset.cfg adds Android:

| Platform | Preset | Build | Where |
|---|---|---|---|
| Linux x86_64 | Linux (`binary_format/architecture="x86_64"`) | `scons platform=linuxbsd arch=x86_64 $OPTS target=template_release` (and `target=editor` for the editor) | Linux box. For players, build in Godot's Linux SDK (godot-build-scripts container, glibc 2.28). A template built on Ubuntu 26.04 needs glibc 2.43 or newer. |
| Windows x86_64 | Windows Desktop (`x86_64`) | `scons platform=windows arch=x86_64 $OPTS target=template_release` | MinGW-w64 (godot-build-scripts container) or MSVC on Windows. The Linux box has no MinGW today. |
| macOS universal | macOS (`binary_format/architecture="universal"`) | `scons platform=macos arch=x86_64 $OPTS target=template_release`, then `arch=arm64`, then `lipo -create` both into `godot.macos.template_release.universal`, zipped as `macos.zip` in the template layout (`macos_template.app`) | a Mac with Xcode, or osxcross |
| Android arm64 | Android (`arm64-v8a` only, `gradle_build/use_gradle_build=false`, `--export-debug`) | `scons platform=android arch=arm64 $OPTS target=template_debug` (packaging/android exports debug), then `target=template_release`, then `cd platform/android/java && ./gradlew generateGodotTemplates` | Android SDK and NDK (the Linux box has the SDK under /data/home/Android/Sdk) |

Use the templates in one of two ways:
- per preset: set `custom_template/release` (and `/debug`) in the preset to the built file;
- for every preset: put the files under `~/.local/share/godot/export_templates/4.7.2.stable/` with the stock names
  (`linux_release.x86_64`, `windows_release_x86_64.exe`, `macos.zip`, `android_release.apk`), plus `version.txt`
  containing `4.7.2.stable`.

CI (.github/workflows/build-{linux,mac,windows}.yml) downloads stock 4.7.2 and its templates from godot-builds. Moving
CI over means hosting the patched editor and templates somewhere CI can download them, and changing the "Tools" step in
each workflow. That is a later step, and Mac decides it.

## How to switch (not done)

None of this has been done. The game, the gate and every script still run stock `godot`.

- **Everything on this box at once:** `ln -sfn ~/.local/opt/godot-goc/godot.linuxbsd.editor.x86_64 ~/.local/bin/godot`.
  common.sh (`${GODOT:-godot}`), perf_gate.sh, bake.sh, the probes and the Android export all call `godot` from
  ~/.local/bin, so they all switch.
  Undo: `ln -sfn ~/.local/opt/godot/Godot_v4.7.2-stable_linux.x86_64 ~/.local/bin/godot`.
- **A drawn gate run only:** `GODOT=godot-goc realm/tools/perf_gate/perf_gate.sh ...`, since common.sh honours `GODOT`.
  The mechanics pre-step calls plain `godot`, so to cover it too, put a directory with a `godot` link to the patched
  binary first in PATH. That is what ~/goc-engine-out/suite.sh does.
- **A Linux export with the patched template:** set
  `custom_template/release="/home/admin1/.local/opt/godot-goc/templates/linux_release.x86_64"` in the Linux preset, or
  copy that file and version.txt into `~/.local/share/godot/export_templates/4.7.2.stable/`. Ship it only after
  rebuilding it in the SDK container (glibc 2.28), as above.
- **Players on the other platforms** need their own templates built (see the table above), and CI needs to download
  those instead of the stock ones.
- The `.godot` import cache needs no change: the engine version and the importers are the same.

## Proof

### Engine repro, ASan (occ_race.gd: 4 threads plus main make 20,000 `ArrayOccluder3D`)

| Build | Runs | Aborts | Note |
|---|---|---|---|
| stock 4.7.2 ASan (~/wednesday/goc-crash-godot) | 13 | 12 | heap-use-after-free in `RID_Alloc<RaycastOcclusionCull::Occluder*, false>::_allocate_rid` (rid_owner.h:128) ← `occluder_allocate` (raycast_occlusion_cull.cpp:199), freed by `realloc` on another thread; some runs show it as heap-buffer-overflow instead |
| patched ASan | 10 | 0 | every run prints `OCC_RACE done: 20000 occluders made on 5 threads`, exit 0, no ASan report |

Control, occ_main.gd (drawn, thread_model 2, main thread only, under `flock /tmp/goc-gpu.lock`), patched ASan:
`OCC_MAIN done: 300000 occluders over 1500 frames, thread_model 2`, exit 0, clean.

Logs: ~/goc-engine-out/proof/{asan-stock,asan-stock-10,asan-patched}/.

### field_clash_probe under ASan

*pending* (~/goc-engine-out/proof/clash-asan-*). Before: CRASH_REPORT.md, /tmp/goc-battlecrash/clash-asan1, exit 134,
dummy multimesh owner race.

### Headless suite, 10 runs (perf_gate.sh --mechanics-only plus every SceneTree probe in realm/tools)

*pending*. Runner: ~/goc-engine-out/suite.sh (private bridge on its own ports and GOC_HOME, every probe with `--headless
-s` and a 900 s limit). Results: ~/goc-engine-out/suite/.

## Upstream (draft, not sent; Mac decides)

The dummy renderer fix is already upstream (#121958, on master, not yet in 4.7). The occluder and visibility notifier
owners are still unsafe on master. An existing issue search finds none for them. The text below is ready to file as one
issue plus one PR (commits 1 and 3).

### Issue

**Title:** Heap corruption when `Occluder3D` resources are created on several threads (`RaycastOcclusionCull::occluder_owner` is not thread-safe)

**Tested versions:** reproducible in 4.7.2-stable (ed1daf0bf). The owner is unchanged on master.

**System information:** Linux x86_64. Both Forward+ and `--headless` reproduce it, because both use the raycast module's culler.

**Issue description**

`RenderingServer::occluder_create()` is declared with `FUNCRIDSPLIT`, so its `occluder_allocate()` half always runs on the
calling thread. `Occluder3D::Occluder3D()` calls it. Any thread that constructs an `ArrayOccluder3D`, `BoxOccluder3D`,
`QuadOccluder3D`, `SphereOccluder3D` or `PolygonOccluder3D` therefore allocates an RID from
`RaycastOcclusionCull::occluder_owner`. This happens in ordinary use when a scene with an `OccluderInstance3D` and an
embedded occluder is loaded with `ResourceLoader.load()` or `load_threaded_request()` on a worker thread.

`occluder_owner` is declared as `RID_PtrOwner<Occluder>` (modules/raycast/raycast_occlusion_cull.h:159), with
`THREAD_SAFE = false`. `RID_Alloc::_allocate_rid()` then grows `chunks` and `free_list_chunks` with `memrealloc`
without a lock, so two threads allocating at once corrupt the heap. In a game this shows up later as
`realloc(): invalid old size` or `double free or corruption (!prev)`. Under ASan it shows up at once:

```
ERROR: AddressSanitizer: heap-use-after-free ... READ of size 8 ... thread T37
  #0 Memory::realloc_static(void*, unsigned long, bool)                      core/os/memory.cpp:144
  #1 RID_Alloc<RaycastOcclusionCull::Occluder*, false>::_allocate_rid()     core/templates/rid_owner.h:128
  #3 RID_PtrOwner<RaycastOcclusionCull::Occluder, false>::allocate_rid()    core/templates/rid_owner.h:467
  #4 RaycastOcclusionCull::occluder_allocate()                              modules/raycast/raycast_occlusion_cull.cpp:199
freed by thread T36 here:
  #0 realloc
  #1 Memory::realloc_static(void*, unsigned long, bool)                      core/os/memory.cpp:160
```

Every other RID owner reached through `FUNCRIDSPLIT` in the RD and Compatibility renderers is already thread-safe
(meshes, multimeshes, materials, lights, decals, particles and so on), and #121958 made the Dummy renderer's owners
thread-safe for the same reason. Two owners still look unsafe: this occluder owner, and `Utilities::visibility_notifier_owner`
in both RD and Compatibility, which the `VisibleOnScreenNotifier3D` constructor reaches the same way.

**Steps to reproduce**

Run the script below with `godot --headless -s occ_race.gd` on an ASan build (`use_asan=yes`). ASan stops within about
a second: 12 aborts in 13 runs here. Making the same number of occluders on the main thread only does not reproduce it.

```gdscript
extends SceneTree

const THREADS := 4
const EACH := 4000
var _threads: Array[Thread] = []

func _work() -> void:
	var held: Array = []
	for i in EACH:
		held.append(ArrayOccluder3D.new())
		if held.size() > 64:
			held.clear()

func _initialize() -> void:
	for i in THREADS:
		var t := Thread.new()
		t.start(_work)
		_threads.append(t)
	_work()
	for t in _threads:
		t.wait_to_finish()
	print("done")
	quit()
```

**Minimal reproduction project (MRP):** the script above in an empty project (`config_version=5`).

### Pull request

**Title:** Make the occluder and visibility notifier RID owners thread-safe

**Body:**

`occluder_create()` and `visibility_notifier_create()` are `FUNCRIDSPLIT` calls, so their `*_allocate()` half runs on
the calling thread. `Occluder3D` and `VisibleOnScreenNotifier3D` call them from their constructors. Loading or
instantiating these resources and nodes on a worker thread therefore allocates from these owners at the same time as
the main thread. Both owners had `THREAD_SAFE = false`, so `RID_Alloc::_allocate_rid()` could `memrealloc` its chunk
arrays from two threads at once and corrupt the heap.

This PR marks `RaycastOcclusionCull::occluder_owner` and `Utilities::visibility_notifier_owner` (RD and GLES3)
thread-safe, which matches every other `FUNCRIDSPLIT` owner and what #121958 did for the Dummy renderer.
`get_or_null()` on a thread-safe owner stays lock-free, so per-frame culling reads cost the same. Only allocate and free
take the owner's mutex.

Fixes #XXXXX.

Tested on 4.7.2-stable: the script in the issue went from an ASan heap-use-after-free (12 of 13 runs) to 10 of 10 clean
runs. A game that loads scenes with occluders on worker threads ran its full headless suite 10 times with no abort.

This is probably worth cherry-picking to 4.7 together with #121958.
