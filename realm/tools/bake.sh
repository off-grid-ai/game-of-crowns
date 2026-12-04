#!/usr/bin/env bash
# The whole bake on every core (tools/bake.gd: towns and Lives in slices, each its own headless Godot writing its own
# towns' kept files, a hung one stopped at 15 min and started once more), timed, with its verdict lines.
#   realm/tools/bake.sh [log]      (macOS: GODOT="arch -arm64 godot")
set -u
cd "$(dirname "$0")/.."
LOG="${1:-${TMPDIR:-/tmp}/goc_bake.log}"
GODOT="${GODOT:-godot}"
t0=$(date +%s)
$GODOT --headless --path . -s res://tools/bake.gd > "$LOG" 2>&1
rc=$?
# Its verdict is its "BAKE done" line: a headless Godot may abort at quit after it (exit 134), which is no failure.
grep -q "^BAKE done" "$LOG" && rc=0 || rc=1
grep -E "^BAKE" "$LOG" | grep -v "^BAKE lives: .* kept$" | cut -c1-200
echo "BAKE wall: $(( $(date +%s) - t0 )) s, log $LOG"
$GODOT --headless --path . -s res://tools/bake.gd -- --check > /dev/null 2>&1 && echo "BAKE check: PASS" || { echo "BAKE check: FAIL (no bake for this kept version)"; rc=1; }
exit $rc
