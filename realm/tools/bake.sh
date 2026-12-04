#!/usr/bin/env bash
# The whole bake on every core (tools/bake.gd: towns and Lives in slices, each its own headless Godot writing its own
# towns' kept files, a hung one stopped at 15 min and started once more), timed, with its verdict lines.
#
# Never into the live res://baked: the bake runs in a staging copy of the project (every entry of realm/ linked, its
# own empty baked/), and only a bake that ends with "BAKE done" and passes --check is swapped in. The bake it replaces
# is kept as baked.prev beside the stage until the next bake. A failed or hung bake leaves the last good one as it was.
#   realm/tools/bake.sh [log]      (macOS: GODOT="arch -arm64 godot")
set -u
REALM="$(cd "$(dirname "$0")/.." && pwd)"
LOG="${1:-${TMPDIR:-/tmp}/goc_bake.log}"
GODOT="${GODOT:-godot}"
ROOT="${GOC_BAKE_STAGE:-$HOME/.cache/goc-bake}"
STAGE="$ROOT/realm"
rm -rf "$STAGE"
mkdir -p "$STAGE/baked"
for e in "$REALM"/* "$REALM"/.godot; do
	[ "$(basename "$e")" = baked ] || ln -s "$e" "$STAGE/$(basename "$e")"
done
ln -sfn "$REALM/../bridge" "$ROOT/bridge"  # res://../bridge/baseline (tools/bake.gd opening_world)
t0=$(date +%s)
(cd "$STAGE" && $GODOT --headless --path . -s res://tools/bake.gd > "$LOG" 2>&1)
# Its verdict is its "BAKE done" line: a headless Godot may abort at quit after it (exit 134), which is no failure.
grep -q "^BAKE done" "$LOG" && rc=0 || rc=1
grep -E "^BAKE" "$LOG" | grep -v "^BAKE lives: .* kept$" | cut -c1-200
echo "BAKE wall: $(( $(date +%s) - t0 )) s, log $LOG"
if [ $rc = 0 ] && (cd "$STAGE" && $GODOT --headless --path . -s res://tools/bake.gd -- --check > /dev/null 2>&1); then
	rm -rf "$ROOT/baked.prev"
	[ -d "$REALM/baked" ] && mv "$REALM/baked" "$ROOT/baked.prev"
	mv "$STAGE/baked" "$REALM/baked"
	echo "BAKE check: PASS, swapped into realm/baked (the previous bake kept as $ROOT/baked.prev)"
else
	echo "BAKE check: FAIL, realm/baked left as it was (the failed bake stays in $STAGE/baked)"
	rc=1
fi
exit $rc
