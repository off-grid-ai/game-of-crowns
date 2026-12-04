#!/bin/zsh
# The load-builds gate (tools/load_builds_probe.gd) on a private bridge (8862/5612), headless: the real game begins a
# new chronicle from its title and loads it; every world piece built at load instead of read from the bake is listed,
# and any fails it. Everything it starts it stops.
#   zsh realm/tools/load_builds_probe.sh
# Output in $SP/load-builds (default /tmp/goc-load-builds): bridge.log, game.log, result.txt.
SP=${SP:-/tmp/goc-load-builds}
R=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$SP/load-builds; mkdir -p $OUT
H=$SP/state-home; rm -rf $H; mkdir -p $H
cd $R/bridge
PORT=8862 FC_PORT=5612 GOC_HOME=$H node server.js > $OUT/bridge.log 2>&1 &
BP=$!
cleanup() { kill $BP 2>/dev/null; sleep 2; pkill -f "freeciv-server -p 5612 "; }
trap cleanup EXIT
for i in {1..60}; do curl -s -m 3 -o /dev/null "localhost:8862/world?peek=1" && break; sleep 1; done
cd $R
GODOT=${GODOT:-godot}
[[ $(uname) == Darwin ]] && GODOT="arch -arm64 godot"
# Drawn on the virtual screen (DISPLAY=:99; headless, the dummy renderer's meshes made on threads crash the load):
# HEADLESS=1 for the headless run.
VIEW=(--resolution 1280x720)
[[ -n $HEADLESS ]] && VIEW=(--headless --render-thread safe)
DISPLAY=${PROBE_DISPLAY:-:99} timeout 1100 ${=GODOT} $VIEW --path realm -s res://tools/load_builds_probe.gd -- --bridge=http://127.0.0.1:8862 > $OUT/game.log 2>&1
CODE=$?
grep -E "^LOAD BUILDS|^BUILT|SCRIPT ERROR" $OUT/game.log | head -120 > $OUT/result.txt
echo "exit $CODE" >> $OUT/result.txt
cat $OUT/result.txt
exit $CODE
