#!/bin/zsh
# Shared start/stop for the gate's drawn runs. Sourced by title.sh, pan.sh, battle.sh after they set OUT.
# gate_start: bridge (own GOC_HOME under OUT) + a drawn Godot on the GPU screen with frame logging.
# gate_play: drive it with play.sh steps. gate_stop: wait for the hand, tear everything down.
export PATH=~/.local/bin:$PATH FREECIV_SHARE=${FREECIV_SHARE:-/usr/share/games/freeciv}
GATE=${0:A:h}                        # realm/tools/perf_gate
R=${R:-${GATE:h:h:h}}                # repo root
PORT=${PORT:-8862} FC_PORT=${FC_PORT:-5612}
rm -rf $OUT; mkdir -p $OUT/shots
S=$OUT/shots

gate_start() {  # $@: extra game args after --bridge
  local H=$OUT/state-home; mkdir -p $H
  cd $R/bridge
  PORT=$PORT FC_PORT=$FC_PORT GOC_HOME=$H node server.js > $OUT/bridge.log 2>&1 &
  BP=$!
  for i in {1..60}; do curl -s -m 3 -o /dev/null "localhost:$PORT/world?peek=1" && break; sleep 1; done
  eval "$($R/realm/tools/gpu_screen.sh)"
  export GOC_FRAME_LOG=$OUT/frames.tsv GOC_HAND=$OUT/hand; mkdir -p $GOC_HAND
  cd $R/realm
  nice -n 5 ${=GODOT:-godot} $( [ "${GOC_GATE_VSYNC:-0}" = 1 ] || echo --disable-vsync ) --path . --display-driver wayland -- --bridge=http://127.0.0.1:$PORT "$@" > $OUT/game.log 2>&1 &
  GP=$!
  # Screen grabs on by default: the seeded budgets were measured with them running (GOC_GATE_GRAB=0 to skip).
  [ "${GOC_GATE_GRAB:-1}" = 1 ] && bash $GATE/grab.sh $GP $OUT/frames &
}

gate_play() { $R/realm/tools/play.sh "$@" > $OUT/play_out.txt 2>&1; }

gate_stop() {  # $1: seconds to wait for the hand to finish
  for i in {1..${1:-30}}; do [ -f $GOC_HAND/done.txt ] && break; sleep 1; done
  cp $GOC_HAND/play.log $OUT/play.log 2>/dev/null
  kill $GP 2>/dev/null; sleep 3
  kill $BP 2>/dev/null; sleep 2; pkill -f "freeciv-server -p $FC_PORT "
  echo "${OUT:t} done: $(ls $S | wc -l) shots, $(grep -c 'SCRIPT ERROR' $OUT/game.log) script errors"
}
