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
MS_COL = 2  # frames.tsv: frame, t_s, ms, ...


def read_lines(path):
    try:
        with open(path, errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return None


def measure(run_dir):
    """Every metric the gate knows for one run dir; a metric is None when its source is missing."""
    m = dict.fromkeys(["video_mb", "peak_video_mb", "worst_frame_ms", "frames_over_200ms",
                       "scene_cold", "script_errors"])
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
    frames = read_lines(os.path.join(run_dir, "frames.tsv"))
    if frames is None or len(frames) < 2:
        notes.append("no frames.tsv")
    else:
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
            if val is None:
                result = "MISSING"
            elif val <= budget:
                result = "PASS"
            else:
                result = "FAIL"
            row = {"metric": key, "budget": budget, "actual": val, "result": result,
                   "known_open": known.get(key) if result == "FAIL" else None}
            run_rows.append(row)
        rows += run_rows
        per_run[run] = {"dir": d, "notes": notes, "rows": run_rows}
        if os.path.isdir(d):
            with open(os.path.join(d, "gate.json"), "w") as f:
                json.dump(per_run[run], f, indent=1)

    w = max(len(r["metric"]) for r in rows)
    print(f"{'metric':<{w}}  {'budget':>8}  {'actual':>9}  result")
    print("-" * (w + 34))
    for r in rows:
        act = "-" if r["actual"] is None else r["actual"]
        tag = r["result"] + (f"  (known: {r['known_open']})" if r["known_open"] else "")
        print(f"{r['metric']:<{w}}  {r['budget']:>8}  {act:>9}  {tag}")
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
