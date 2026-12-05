#!/bin/bash
# The performance gate: title, town pan, allied battle (one drawn Godot at a time, each waits for GPU room),
# then evaluate.py against budgets.json. Exit 0 = pass, 2 = only known-open failures, 1 = a new failure.
#   realm/tools/perf_gate/perf_gate.sh               # all three runs into $GATE_OUT (default /tmp/goc-gate)
#   realm/tools/perf_gate/perf_gate.sh pan battle    # some runs (the rest are evaluated from what is there)
#   realm/tools/perf_gate/perf_gate.sh --eval-only   # re-evaluate existing logs, no runs
# Takes ~15 min: start it in the background.
G=$(cd "$(dirname "$0")" && pwd)
GATE_OUT=${GATE_OUT:-/tmp/goc-gate}
MIN_FREE=${GATE_MIN_FREE_MIB:-8000}
runs=(); eval_only=0
for a in "$@"; do if [ "$a" = --eval-only ]; then eval_only=1; else runs+=("$a"); fi; done
[ ${#runs[@]} = 0 ] && runs=(title pan battle)
room() {  # one drawn Godot at a time, and >= MIN_FREE MiB free on the GPU
  while pgrep -f "[g]odot --" > /dev/null || \
        [ "$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | head -1)" -lt "$MIN_FREE" ]; do sleep 5; done
}
if [ $eval_only = 0 ]; then
  mkdir -p "$GATE_OUT"
  for r in "${runs[@]}"; do
    [ -f "$G/$r.sh" ] || { echo "no run '$r' (title, pan, battle)"; exit 1; }
    room
    echo "== $r ($(date +%T))"
    GOC_PERF_PROBE=1 OUT="$GATE_OUT/$r" zsh "$G/$r.sh" > "$GATE_OUT/$r.run.log" 2>&1
    tail -1 "$GATE_OUT/$r.run.log"
  done
fi
exec python3 "$G/evaluate.py" --title "$GATE_OUT/title" --pan "$GATE_OUT/pan" --battle "$GATE_OUT/battle"
