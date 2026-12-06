#!/bin/zsh
# build-battle item 3's probe (tools/battle_crowd_probe.gd) on a private bridge (8873/5623), headless: a new
# chronicle, then the test aid's field battle walked by the Mover crowd with the old runners beside it, every man
# compared every frame. Everything it starts it stops.
#   zsh realm/tools/battle_crowd_probe.sh
# Output in $SP/battle-crowd (default /tmp/goc-battle-crowd): bridge.log, game.log, result.txt.
SP=${SP:-/tmp/goc-battle-crowd}
R=$(cd "$(dirname "$0")/../.." && pwd)
export PATH=~/.local/bin:$PATH FREECIV_SHARE=${FREECIV_SHARE:-/usr/share/games/freeciv}
OUT=$SP/battle-crowd; mkdir -p $OUT
H=$SP/state-home; rm -rf $H; mkdir -p $H
cd $R/bridge
PORT=8873 FC_PORT=5623 GOC_HOME=$H node server.js > $OUT/bridge.log 2>&1 &
BP=$!
cleanup() { kill $BP 2>/dev/null; sleep 2; pkill -f "freeciv-server -p 5623 "; }
trap cleanup EXIT
for i in {1..60}; do curl -s -m 3 -o /dev/null "localhost:8873/world?peek=1" && break; sleep 1; done
curl -s -m 90 -X POST localhost:8873/chronicles -H 'Content-Type: application/json' -d '{"name":"battle-crowd-probe"}' > $OUT/new.json
sleep 5
cd $R
# ISSUES T18 (a worker's propagate_notification on /root while a town is raised, signal 11 before any battle) is not
# this probe's: a run it ends before the battle is run again, at most three times, each crash's log kept.
for TRY in 1 2 3; do
  (ulimit -c 0; timeout 1000 godot --headless --fixed-fps 30 --path realm -s res://tools/battle_crowd_probe.gd -- \
    --bridge=http://127.0.0.1:8873 > $OUT/game.log 2>&1)
  CODE=$?
  grep -q "^CROWD battle over" $OUT/game.log && break
  grep -q "propagate_notification" $OUT/game.log || break
  cp $OUT/game.log $OUT/t18-$TRY.log
  echo "T18 before the battle (try $TRY): run again" >> $OUT/retries.txt
done
grep -E "^CROWD|^TRACE|SCRIPT ERROR" $OUT/game.log | head -80 > $OUT/result.txt
echo "SCRIPT ERROR lines: $(grep -c 'SCRIPT ERROR' $OUT/game.log)" >> $OUT/result.txt
echo "exit $CODE" >> $OUT/result.txt
cat $OUT/result.txt
