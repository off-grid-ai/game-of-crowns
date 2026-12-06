#!/bin/zsh
# The kept-fields probe (tools/fields_kept_probe.gd, item 8) on a private bridge (8863/5613): the real game loads a
# new chronicle; every starting worked tile must be read back from the bake, none laid in play. Everything it starts
# it stops.
#   zsh realm/tools/fields_kept_probe.sh
# Output in $SP/fields-kept (default /tmp/goc-fields-kept): bridge.log, game.log, result.txt.
SP=${SP:-/tmp/goc-fields-kept}
R=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$SP/fields-kept; mkdir -p $OUT
H=$SP/state-home; rm -rf $H; mkdir -p $H
cd $R/bridge
PORT=8863 FC_PORT=5613 GOC_HOME=$H node server.js > $OUT/bridge.log 2>&1 &
BP=$!
cleanup() { kill $BP 2>/dev/null; sleep 2; pkill -f "freeciv-server -p 5613 "; }
trap cleanup EXIT
for i in {1..60}; do curl -s -m 3 -o /dev/null "localhost:8863/world?peek=1" && break; sleep 1; done
cd $R
GODOT=${GODOT:-godot}
[[ $(uname) == Darwin ]] && GODOT="arch -arm64 godot"
# Drawn on the virtual screen (DISPLAY=:99; headless, the dummy renderer's meshes made on threads crash the load):
# HEADLESS=1 for the headless run.
VIEW=(--resolution 1280x720)
[[ -n $HEADLESS ]] && VIEW=(--headless --render-thread safe)
DISPLAY=${PROBE_DISPLAY:-:99} timeout 1100 ${=GODOT} $VIEW --path realm -s res://tools/fields_kept_probe.gd -- --bridge=http://127.0.0.1:8863 > $OUT/game.log 2>&1
CODE=$?
grep -E "^FIELDS KEPT|^LOAD BUILDS|^BUILT|SCRIPT ERROR" $OUT/game.log | head -120 > $OUT/result.txt
echo "exit $CODE" >> $OUT/result.txt
cat $OUT/result.txt
exit $CODE
