#!/usr/bin/env python3
"""Performance gate evaluator: reads the title / pan / battle run dirs, checks them against budgets.json.

Prints metric | budget | actual | result, writes gate.json into each run dir and a combined summary
(default: <common parent>/perf_gate_summary.json). Exit 0 = all pass; 2 = every failure is a known_open
budget (see budgets.json and docs/perf/GATE.md); 1 = any other failure, including a missing run or metric.

    python3 realm/tools/perf_gate/evaluate.py --title DIR --pan DIR --battle DIR [--budgets FILE] [--summary FILE]
"""
import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
VIDEO_RE = re.compile(r"\bvideo=(\d+)MB")
DRAWS_RE = re.compile(r"\b([a-z_]+)=(\d+)\b")  # a DRAWS line's "part=calls" pairs (perf_tools.gd draws, build 16)
DRAW_PARTS = ["land", "towns", "troops", "vegetation", "sky_fx", "other", "all", "engine"]
MS_COL = 2  # frames.tsv: frame, t_s, ms, ...
PLAY_DRAWS = 300  # play frames: from the first frame drawing this many draw calls (the realm on screen) to the run's end
SMOOTH_MS = 1000.0 / 60.0  # a frame at 60 fps or better


def pct(sorted_vals, p):
    """The p-th percentile (0..100) of a sorted list, nearest rank."""
    if not sorted_vals:
        return None
    i = min(len(sorted_vals) - 1, max(0, int(round(p / 100.0 * len(sorted_vals) + 0.5)) - 1))
    return sorted_vals[i]


def play_metrics(header, rows):
    """Steady-play frame metrics: frame ms p50/p90/p99, process ms p90, gpu ms p50/p90, and smooth (the share of play
    time, in %, spent in frames of 16.7 ms or less). Frames before the realm is first drawn (title, loading) are left
    out: they are fast and hid steady slowness in the run's median."""
    col = {name: i for i, name in enumerate(header)}
    # Play starts once the realm has begun loading (the first frame with a load stage) and is then on screen. The title
    # draws over PLAY_DRAWS on its first frame, so a draws-only start counted ~28,000 title frames at ~1 ms into the
    # median (2026-12-06: battle p50 read 1.3 ms; in play it is 12.0 ms).
    begun = 0
    if "stage" in col:
        for i, cols in enumerate(rows):
            try:
                if cols[col["stage"]].strip():
                    begun = i
                    break
            except IndexError:
                continue
    start = None
    for i, cols in enumerate(rows):
        if i < begun:
            continue
        try:
            if int(cols[col["draws"]]) >= PLAY_DRAWS:
                start = i
                break
        except (KeyError, IndexError, ValueError):
            continue
    if start is None:
        return {}
    def series(name):
        out = []
        if name not in col:
            return out
        for cols in rows[start:]:
            try:
                out.append(float(cols[col[name]]))
            except (IndexError, ValueError):
                pass
        return sorted(out)
    ms = series("ms")
    if not ms:
        return {}
    proc, gpu = series("process_ms"), series("gpu_ms")
    total = sum(ms)
    r1 = lambda v: None if v is None else round(v, 1)
    return {"play_frames": len(ms), "frame_p50_ms": r1(pct(ms, 50)), "frame_p90_ms": r1(pct(ms, 90)),
            "frame_p99_ms": r1(pct(ms, 99)), "process_p90_ms": r1(pct(proc, 90)),
            "gpu_p50_ms": r1(pct(gpu, 50)), "gpu_p90_ms": r1(pct(gpu, 90)),
            "smooth": r1(100.0 * sum(v for v in ms if v <= SMOOTH_MS) / total) if total > 0 else None,
            # in play only (the run-wide worst_frame_ms and frames_over_200ms include loading): the hitches a player feels
            "play_worst_ms": r1(ms[-1]), "play_over_100ms": sum(1 for v in ms if v > 100.0),
            "play_over_200ms": sum(1 for v in ms if v > 200.0)}


def read_lines(path):
    try:
        with open(path, errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return None


def draws_by_part(log):
    """Draw calls by part, from the DRAWS lines (the census each ~2 s while probing, build 16): per part its median and
    its most over the samples that drew the realm, and the busiest sample whole. None without DRAWS lines."""
    samples = []
    for line in log:
        if not line.startswith("DRAWS "):
            continue
        d = {k: int(v) for k, v in DRAWS_RE.findall(line) if k in DRAW_PARTS}
        if d.get("all", 0) >= PLAY_DRAWS // 3:  # the realm on screen (the census counts no shadows, so a lower bar)
            samples.append(d)
    if not samples:
        return None
    out = {"samples": len(samples), "p50": {}, "max": {}, "busiest": max(samples, key=lambda d: d.get("all", 0))}
    for k in DRAW_PARTS:
        vals = sorted(d.get(k, 0) for d in samples)
        out["p50"][k] = pct(vals, 50)
        out["max"][k] = vals[-1]
    return out


def print_draws(per_run):
    """The draw calls by part, one row per run and statistic (census: one call a drawn surface, no shadows; engine:
    Godot's own count for that frame, every pass)."""
    rows = [(run, info["measured"].get("draws")) for run, info in per_run.items()]
    rows = [(run, d) for run, d in rows if d]
    if not rows:
        print("\ndraw calls by part: no DRAWS lines in any run")
        return
    print("\ndraw calls by part (census, no shadows; engine = Godot's count for the frame)")
    print(f"{'run':<14}" + "".join(f"{k:>11}" for k in DRAW_PARTS) + "   samples")
    for run, d in rows:
        for stat in ("p50", "max"):
            print(f"{run + ' ' + stat:<14}" + "".join(f"{d[stat].get(k, 0):>11}" for k in DRAW_PARTS) + f"   {d['samples']}")


def measure(run_dir):
    """Every metric the gate knows for one run dir; a metric is None when its source is missing."""
    m = dict.fromkeys(["video_mb", "peak_video_mb", "worst_frame_ms", "frames_over_200ms",
                       "scene_cold", "script_errors", "play_frames", "frame_p50_ms", "frame_p90_ms", "frame_p99_ms",
                       "process_p90_ms", "gpu_p50_ms", "gpu_p90_ms", "smooth", "draws",
                       "play_worst_ms", "play_over_100ms", "play_over_200ms"])
    notes = []
    log = read_lines(os.path.join(run_dir, "game.log"))
    if log is None:
        notes.append("no game.log")
    else:
        videos = [int(v) for line in log if line.startswith("PERF ") for v in VIDEO_RE.findall(line)]
        if videos:
            m["video_mb"] = videos[-1]          # what is resident when the run settles
            m["peak_video_mb"] = max(videos)
        else:
            notes.append("no PERF lines (GOC_PERF_PROBE=1 not set?)")
        m["scene_cold"] = sum("SCENE-COLD" in line for line in log)
        m["script_errors"] = sum("SCRIPT ERROR" in line for line in log)
        m["draws"] = draws_by_part(log)
    frames = read_lines(os.path.join(run_dir, "frames.tsv"))
    if frames is None or len(frames) < 2:
        notes.append("no frames.tsv")
    else:
        header = frames[0].split("\t")
        m.update(play_metrics(header, [line.split("\t") for line in frames[1:]]))
        ms = []
        for line in frames[1:]:
            cols = line.split("\t")
            try:
                ms.append(float(cols[MS_COL]))
            except (IndexError, ValueError):
                pass
        if ms:
            m["worst_frame_ms"] = round(max(ms), 1)
            m["frames_over_200ms"] = sum(v > 200 for v in ms)
    return m, notes


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for run in ("title", "pan", "battle"):
        ap.add_argument("--" + run, default=f"/tmp/goc-gate/{run}", help=f"{run} run dir (OUT)")
    ap.add_argument("--budgets", default=os.path.join(HERE, "budgets.json"))
    ap.add_argument("--summary", help="combined JSON summary path")
    a = ap.parse_args()

    with open(a.budgets) as f:
        cfg = json.load(f)
    known = cfg.get("known_open", {})
    dirs = {run: getattr(a, run) for run in cfg["runs"]}

    rows, per_run = [], {}
    for run, budgets in cfg["runs"].items():
        d = dirs[run]
        actual, notes = measure(d) if os.path.isdir(d) else ({}, ["run dir missing"])
        run_rows = []
        for metric, budget in budgets.items():
            key = f"{run}.{metric}"
            val = actual.get(metric)
            # A budget is a ceiling (actual <= budget), or {"min": x} for a floor (smooth: actual >= x).
            floor = budget.get("min") if isinstance(budget, dict) else None
            if val is None:
                result = "MISSING"
            elif (val >= floor) if floor is not None else (val <= budget):
                result = "PASS"
            else:
                result = "FAIL"
            row = {"metric": key, "budget": budget, "actual": val, "result": result,
                   "known_open": known.get(key) if result == "FAIL" else None}
            run_rows.append(row)
        rows += run_rows
        per_run[run] = {"dir": d, "notes": notes, "rows": run_rows, "measured": actual}
        if os.path.isdir(d):
            with open(os.path.join(d, "gate.json"), "w") as f:
                json.dump(per_run[run], f, indent=1)

    w = max(len(r["metric"]) for r in rows)
    print(f"{'metric':<{w}}  {'budget':>8}  {'actual':>9}  result")
    print("-" * (w + 34))
    for r in rows:
        act = "-" if r["actual"] is None else r["actual"]
        bud = r["budget"]
        bud = ">=%s" % bud["min"] if isinstance(bud, dict) else bud
        tag = r["result"] + (f"  (known: {r['known_open']})" if r["known_open"] else "")
        print(f"{r['metric']:<{w}}  {bud:>8}  {act:>9}  {tag}")
    print_draws(per_run)
    for run, info in per_run.items():
        for n in info["notes"]:
            print(f"note: {run}: {n} ({info['dir']})")

    bad = [r for r in rows if r["result"] != "PASS"]
    new = [r for r in bad if not r["known_open"]]
    stale = [k for k in known if any(r["metric"] == k and r["result"] == "PASS" for r in rows)]
    code = 1 if new else (2 if bad else 0)
    verdict = {0: "PASS", 1: "FAIL", 2: "FAIL (known open only)"}[code]
    print(f"\ngate: {verdict}: {len(rows) - len(bad)}/{len(rows)} pass, "
          f"{len(bad) - len(new)} known-open failing, {len(new)} new failing/missing")
    for k in stale:
        print(f"note: {k} now passes: remove it from known_open in budgets.json")

    summary = {"verdict": verdict, "exit": code, "budgets": os.path.abspath(a.budgets),
               "runs": per_run, "stale_known_open": stale}
    path = a.summary or os.path.join(os.path.commonpath([os.path.abspath(d) for d in dirs.values()]),
                                     "perf_gate_summary.json")
    try:
        with open(path, "w") as f:
            json.dump(summary, f, indent=1)
        print(f"summary: {path}")
    except OSError as e:
        print(f"note: summary not written ({e})")
    return code


if __name__ == "__main__":
    sys.exit(main())
