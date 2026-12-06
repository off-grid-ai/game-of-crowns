#!/usr/bin/env python3
"""System map scanner: reads every game script and records, per component, the facts that decide performance.

Run from the repo root:  python3 docs/review/system-map/scan.py [game.log ...] > docs/review/system-map/map.json
Facts are found by pattern, so they are leads to read, not proofs. Each fact keeps the line numbers it came from.
"""
import json, os, re, sys
from collections import defaultdict

ROOT = os.path.join(os.path.dirname(__file__), "..", "..", "..", "realm")
ROOT = os.path.abspath(ROOT)

# What each fact means, and the patterns that find it.
FACTS = {
    "frame":    (r"^func _(process|physics_process)\(", "runs every frame"),
    "gated":    (r"ViewTier\.|spend_ok\(|on_screen\(|AnimLOD\.every|PerfTools\.next_frame|_due\(|set_process\(false\)|set_physics_process\(false\)|set_process\(\w|process_mode\s*=|get_process_frames\(\)\s*%|VisibleOnScreen|is_visible_in_tree\(\)|_accum\s*[<>]|_since\s*[<>]|_wait\s*[<>]|Hz\b", "limits its work (frame budget, on screen, LOD, paced, throttled, switched off)"),
    "thread":   (r"WorkerThreadPool|Thread\.new|PerfTools\.task\(|Jobs\.(add|run|post)|Mutex\.new|Semaphore", "uses worker threads"),
    "gpu":      (r"MultiMesh|GPUParticles|ShaderMaterial|\.gdshader|RenderingDevice|VAT|vat_|shader_parameter|instance_shader", "hands work to the GPU (shaders, batches, particles, compute)"),
    "gen":      (r"Image\.create|\.set_pixel|SurfaceTool|ArrayMesh|add_surface_from_arrays|blit_rect|ImageTexture\.create_from_image|\.resize\(|create_from_arrays", "builds images or meshes while running"),
    "baked":    (r"Kept\.|WorldStore|world_store|\.missing\(|Kept\.baking|kept_file", "reads what the bake prepared"),
    "load":     (r"(?<!pre)load\(\"|ResourceLoader\.load\(|load\(\w", "loads files on the main thread"),
    "tload":    (r"load_threaded", "loads files on a thread"),
    "walk":     (r"get_children\(\)|find_child\(|find_children\(|get_nodes_in_group\(|call_group\(|propagate_", "walks the scene tree"),
    "spawn":    (r"\.instantiate\(|(MeshInstance3D|Node3D|Decal|Sprite3D|Label3D|OmniLight3D|AnimationPlayer|Timer)\.new\(", "makes nodes"),
    "free":     (r"queue_free\(|\.free\(\)", "frees nodes"),
    "timer":    (r"create_timer\(|Timer\.new|\.timeout\.connect", "acts on timers"),
    "static":   (r"^static var ", "keeps shared static state"),
}
SINGLETON_HINT = re.compile(r"static var _?(one|single|instance|me)\b|static func get_one\(|^static var \w+ *:= *\{\}", re.M)

# Subsystem by file name (first match wins).
GROUPS = [
    ("Probe", r"^(perf|fps_meter|shot_harness|autoplay|hand_play|freeze|checks|draw_census|gpu_probe)"),
    ("Engine core", r"^(main|app_services|jobs|data|bridge|control|control_plane|keys|settings|world_clock|awareness|on_screen|batch|bulk|mesh_cpu|mesh_lods|scene_cache|world_units|spacing|world_anchor|pointer|touch_scroll|theme|motion|later|hot)$"),
    ("Sound", r"^(sound|soundscape|mic|bell|barks|herald)"),
    ("Events and scenes", r"^(feast|funeral|gallows|riot|sack|raid|plague|crowning|convoy|bonfire|camp|muster|mourning|dole|devoted|handover|leaving|grant|omens|rebels|reckoning|scene_kind|moment|interior|quay|stalls|woodpiles|yards|doorsteps|hearths|beacons|spark|shut_roads|walking|village|rider|news|decisions|reign|royal|lore|scrawl|scheme|credits|title|character|overview|pause|political|world_cover|painted|heraldry|realistic|particles|gold_mines|stone_wall|features)"),
    ("Battles", r"^(army|field_|battle|siege|regiment|host_|clash|cells|war_|banner|blood|arrow|vat|godot_vat|troop|fighting|combat|weapons)"),
    ("People", r"^(npc|mover|people|villager|traffic|chatter|crowd|folk|refugee|presence|gait|horse|animals|likeness|units|mind)"),
    ("Towns", r"^(town|house|works|market|dressing|scenes|castle|wall|life|kept_town)"),
    ("World", r"^(terrain|ground|road|land|forest|river|nav_|realm_|vegetation|fields|countryside|wear|occluder|fade|kept|world_store|roadside|water|bridge_geo|chunk)"),
    ("Look", r"^(weather|fire|sky|light|look|season|team_colour|smoke|anim_lod|view_tier|camera|cinematic|director|imposter|lod)"),
    ("UI", r"(panel|_bar|minimap|map_|tip|_card|ui|hud|menu|chronicle|top_|strip|intro|toast|label)"),
    ("Core", r"."),
]

ALIAS = {"land": "land_use", "field": "army_field", "tiled": "terrain", "life": "town_life", "scenes": "town_scenes",
         "army": "army", "perf": "perf_tools", "minds": "npc_mind", "rivers": "rivers", "stage": "battle"}


def group_of(name):
    for g, pat in GROUPS:
        if re.search(pat, name):
            return g
    return "Core"


def scan_file(path, rel):
    text = open(path, encoding="utf-8", errors="replace").read()
    lines = text.split("\n")
    facts = {}
    for key, (pat, _) in FACTS.items():
        rx = re.compile(pat)
        hits = [i + 1 for i, l in enumerate(lines) if rx.search(l) and not l.lstrip().startswith("#")]
        if hits:
            facts[key] = {"n": len(hits), "lines": hits[:12]}
    calls = set(re.findall(r'res://scripts/([\w/]+)\.gd', text))
    calls |= set(re.findall(r'\bmain\.(\w+)\b', text))
    return {
        "lines": len(lines),
        "class": (re.search(r"^class_name (\w+)", text, re.M) or [None, None])[1],
        "extends": (re.search(r"^extends (\w+)", text, re.M) or [None, None])[1],
        "singleton_hint": bool(SINGLETON_HINT.search(text)),
        "facts": facts,
        "refs": sorted(calls),
    }


def autoloads():
    out = {}
    src = open(os.path.join(ROOT, "project.godot")).read()
    block = re.search(r"\[autoload\](.*?)(\n\[|\Z)", src, re.S)
    for name, p in re.findall(r'^(\w+)="\*?res://([^"]+)"', block.group(1) if block else "", re.M):
        out[p] = name
    return out


def probe_costs(logs):
    """Per label: the largest cumulative ms seen in any log's last PERF line, and the memory figures."""
    cost, mem = defaultdict(float), {}
    for lg in logs:
        last = None
        for l in open(lg, errors="replace"):
            if l.startswith("PERF "):
                last = l
        if not last:
            continue
        for k in ("video", "buffers", "static"):
            m = re.search(rf"\b{k}=(\d+)MB", last)
            if m:
                mem[k] = max(mem.get(k, 0), int(m.group(1)))
        jobs = re.search(r"jobs=(.*)", last)
        for lab, ms, n in re.findall(r"([\w.:@/]+):([\d.]+)ms/(\d+)", jobs.group(1) if jobs else ""):
            cost[lab] = max(cost[lab], float(ms))
    return cost, mem


def label_file(lab, names):
    for part in re.split(r"[.:@]", lab):
        if part in ("resume", "build") or not part:
            continue
        p = ALIAS.get(part, part)
        if p in names:
            return p
        return None
    return None


RULES_DOC = """Rules (scan.py --check): 1. no per-frame work without a limit (frame budget, on screen, LOD, paced);
2. no one-frame twin of a paced function (foo() beside foo_paced()); 3. every texture import has a size limit;
4. no new global dictionary: a cache is a Cache (cache.gd), one eviction for all; 5. reads through tickets;
6. threads through Jobs; 7. one fallback per data key (a key read in two places never disagrees on its default);
8. no new probe counter kept in a game script (a field a tools/ probe reads that the script bumps: PerfTools' to own).
A known case is listed in KNOWN below with its ISSUES id, so the check fails only on new ones."""

# Known cases being fixed, by issue id: the check fails only when a new one appears.
KNOWN = {
    "frame": set(),  # none left (2026-12-05): the last 15 moved onto the one tick (ticker.gd, P4); a new system registers there, never its own _process
    "twin": {"fire.gd:_alight"},  # one house per call is fine; the loops go through _alight_paced
    "texture_limit_missing": 815,  # a count: textures without a size limit today (W16); the check fails if it grows
    "direct_reads": 75,  # a count (2026-12-05, before the callers moved onto tickets): load()/ResourceLoader.load outside jobs.gd and assets.gd (rule 5)
    "own_threads": 2,  # a count: Thread / WorkerThreadPool tasks outside jobs.gd and perf_tools.gd (rule 6)
    "data_fallbacks": 7,  # a count (2026-12-06, central review 10; P4 people.seen_to, siege.band, battle.field.play.kinds one fallback: 7): data keys read with two different fallbacks (rule 7)
    "probe_counters": 43,  # a count (2026-12-06, central review): game-script ints bumped there and read by a probe (rule 8)
    "static_dicts": 158,  # a count: global dictionaries in scripts/ today (2026-12-05: the central owners' own state added: the pipeline (assets.gd), the pool, the bake step, 152 -> 158; before: 168, then the leaking nav, ground and fire caches onto Cache; then 162 -> 152: house bakes, dressing, crowd bakes, army soldiers, undyed cloth, crops, weapon fits, heraldry x3); every new cache is a Cache (cache.gd), so the check fails if it grows
}


def check(comps):
    """Returns the list of rule breaks not already known."""
    bad = []
    for name, c in comps.items():
        if "frame" in c["facts"] and "gated" not in c["facts"] and name not in KNOWN["frame"]:
            bad.append(f"rule 1: {c['file']} runs every frame with no limit (lines {c['facts']['frame']['lines']})")
    for dp, _, fs in os.walk(os.path.join(ROOT, "scripts")):
        for f in fs:
            if not f.endswith(".gd"):
                continue
            text = open(os.path.join(dp, f), errors="replace").read()
            paced = set(re.findall(r"^func (\w+)_paced\(", text, re.M))
            for base in paced:
                if re.search(rf"^func {base}\(", text, re.M):
                    # the twin may stay only while nothing calls it
                    callers = []
                    for dp2, _, fs2 in os.walk(os.path.join(ROOT, "scripts")):
                        for f2 in fs2:
                            if f2.endswith(".gd"):
                                t2 = open(os.path.join(dp2, f2), errors="replace").read()
                                if re.search(rf"\.{base}\(", t2) or (f2 == f and re.search(rf"[^_\w]{base}\(", t2.replace(f"func {base}(", ""))):
                                    callers.append(f2)
                    if callers and f"{f}:{base}" not in KNOWN["twin"]:
                        bad.append(f"rule 2: {f} {base}() has a paced twin but is still called from {sorted(set(callers))}")
    missing = 0
    for dp, _, fs in os.walk(os.path.join(ROOT, "assets")):
        for f in fs:
            if f.endswith((".png.import", ".jpg.import", ".jpeg.import", ".webp.import", ".exr.import")):
                t = open(os.path.join(dp, f), errors="replace").read()
                if 'importer="texture"' in t and not re.search(r"process/size_limit=[1-9]", t):
                    missing += 1
    limit = KNOWN["texture_limit_missing"]
    if limit is not None and missing > limit:
        bad.append(f"rule 3: {missing} textures have no size limit (was {limit})")
    # Rule 4: one cache, one eviction (cache.gd). A global dictionary is how a hand-rolled cache starts: their count may
    # only fall as caches move onto Cache and state is named for what it is.
    dicts = 0
    for dp, _, fs in os.walk(os.path.join(ROOT, "scripts")):
        for f in fs:
            if f.endswith(".gd"):
                for line in open(os.path.join(dp, f), errors="replace"):
                    if re.match(r"static var [A-Za-z_]+ *(: *Dictionary)? *:?= *\{\}", line):
                        dicts += 1
    if dicts > KNOWN["static_dicts"]:
        bad.append(f"rule 4: {dicts} global dictionaries in scripts/ (was {KNOWN['static_dicts']}): a cache is a Cache (cache.gd)")
    # Rules 5 and 6: one way to read, one way to thread (Mac 2026-12-05: "centralized way to handle loading, lazy loading,
    # caching and eviction, delegation, multi-threading ... good software engineering practices"). A model, texture or
    # bake is read through assets.gd tickets (on jobs.gd's loader threads); work off the main thread goes through
    # jobs.gd (or PerfTools.task). Scripts, shaders and data files read by path are not assets. Counts may only fall.
    reads = threads = 0
    owners_read = {"jobs.gd", "assets.gd"}
    owners_thread = {"jobs.gd", "perf_tools.gd"}
    for dp, _, fs in os.walk(os.path.join(ROOT, "scripts")):
        for f in fs:
            if not f.endswith(".gd"):
                continue
            for line in open(os.path.join(dp, f), errors="replace"):
                code = line.split("#", 1)[0]
                if f not in owners_read:
                    for m in re.finditer(r"(?<![A-Za-z_.])load\(([^)]*)\)|ResourceLoader\.load\(([^)]*)\)|load_threaded_request\(", code):
                        arg = (m.group(1) or m.group(2) or "")
                        if re.search(r'\.(gd|gdshader|json|tres|cfg)"', arg):
                            continue
                        reads += 1
                if f not in owners_thread and re.search(r"Thread\.new\(|WorkerThreadPool\.add_(group_)?task\(", code):
                    threads += 1
    for key, n, what in (("direct_reads", reads, "rule 5: %d direct reads outside assets.gd/jobs.gd (was %d): ask a ticket (Assets.want)"),
                         ("own_threads", threads, "rule 6: %d threads/pool tasks outside jobs.gd (was %d): Jobs.run / PerfTools.task")):
        if KNOWN[key] is not None and n > KNOWN[key]:
            bad.append(what % (n, KNOWN[key]))
    # Rule 7: Data is the one source of a tunable (data.gd). A "read once" copy (static var NAME = Data.num(...)) is
    # fine, but a key read in two places with two fallbacks has two truths the moment the data file lacks it.
    # Rule 8: a probe's counter (static var written := 0, bumped in the game script, read by tools/*.gd) is probe
    # state living in game code; PerfTools should own counters (proposal in docs/review/CENTRAL.md). Counts only fall.
    fallbacks, counters = _data_fallbacks(), _probe_counters()
    for key, n, what in (("data_fallbacks", fallbacks, "rule 7: %d data keys read with different fallbacks (was %d): one read, one fallback (Data)"),
                         ("probe_counters", counters, "rule 8: %d probe counters in game scripts (was %d): count through PerfTools")):
        if n > KNOWN[key]:
            bad.append(what % (n, KNOWN[key]))
    if os.environ.get("SCAN_COUNTS"):
        print(f"counts: direct_reads={reads} own_threads={threads} static_dicts={dicts} data_fallbacks={fallbacks} probe_counters={counters}")
    return bad, missing


def _game_scripts():
    for dp, _, fs in os.walk(os.path.join(ROOT, "scripts")):
        for f in fs:
            if f.endswith(".gd"):
                yield os.path.join(dp, f)


def _data_fallbacks():
    """Data keys ("file", "dotted.path") read with more than one fallback across the game scripts."""
    pat = re.compile(r'(?:Data|data\.gd"\))\.(?:num|value)\(\s*"([A-Za-z_]+)"\s*,\s*"([^"]+)"\s*,\s*([^)]*?)\)')
    seen = defaultdict(set)
    for p in _game_scripts():
        for line in open(p, errors="replace"):
            for m in pat.finditer(line.split("#", 1)[0]):
                seen[(m.group(1), m.group(2))].add(m.group(3).strip())
    return sum(1 for v in seen.values() if len(v) > 1)


def _probe_counters():
    """Ints a game script declares (var x := 0) and bumps (x += ), which a tools/ script reads (.x)."""
    tools = ""
    for dp, _, fs in os.walk(os.path.join(ROOT, "tools")):
        for f in fs:
            if f.endswith(".gd"):
                tools += open(os.path.join(dp, f), errors="replace").read()
    n = 0
    for p in _game_scripts():
        text = open(p, errors="replace").read()
        for m in re.finditer(r"(?m)^(?:static )?var ([a-z][a-z0-9_]*) *(?:: *int)? *:?= *0\b", text):
            name = m.group(1)
            if re.search(r"\b%s \+= " % name, text) and re.search(r"\.%s\b" % name, tools):
                n += 1
    return n


def main():
    if "--check" in sys.argv:
        al = autoloads()
        comps = {}
        for base in ("scripts", "addons/godot_vat"):
            for dp, _, fs in os.walk(os.path.join(ROOT, base)):
                for f in fs:
                    if f.endswith(".gd") and "/tools" not in dp:
                        full = os.path.join(dp, f)
                        d = scan_file(full, os.path.relpath(full, ROOT))
                        d["file"] = os.path.relpath(full, ROOT)
                        comps[f[:-3]] = d
        bad, missing = check(comps)
        print(RULES_DOC)
        print(f"textures with no size limit: {missing}")
        for b in bad:
            print("BREAK", b)
        print("check: %s" % ("FAIL" if bad else "ok"))
        sys.exit(1 if bad else 0)
    logs = sys.argv[1:]
    al = autoloads()
    comps = {}
    for base in ("scripts", "addons/godot_vat"):
        for dp, _, fs in os.walk(os.path.join(ROOT, base)):
            for f in fs:
                if not f.endswith(".gd") or "/tools" in dp:
                    continue
                full = os.path.join(dp, f)
                rel = os.path.relpath(full, ROOT)
                name = f[:-3]
                d = scan_file(full, rel)
                d["file"] = rel
                d["group"] = group_of(name)
                d["autoload"] = al.get(rel)
                comps[name] = d
    names = set(comps)
    cost, mem = probe_costs(logs)
    for c in comps.values():
        c["ms"] = 0.0
        c["labels"] = {}
    for lab, ms in cost.items():
        n = label_file(lab, names)
        if n:
            comps[n]["labels"][lab] = round(ms, 1)
    for c in comps.values():
        # the component's own top-level label if present, else the sum of its sub-labels (they nest, so take the max as a floor)
        if c["labels"]:
            c["ms"] = round(max(c["labels"].values()), 1)
        c["labels"] = dict(sorted(c["labels"].items(), key=lambda kv: -kv[1])[:8])
        c["refs"] = [r.split("/")[-1] for r in c["refs"] if r.split("/")[-1] in names and r.split("/")[-1] != c["file"]]
    json.dump({"facts": {k: v[1] for k, v in FACTS.items()}, "memory_mb": mem, "logs": logs, "components": comps}, sys.stdout, indent=1)


if __name__ == "__main__":
    main()
