#!/bin/bash
# The performance gate: title, town pan, allied battle (one drawn Godot at a time, each waits for GPU room),
# then evaluate.py against budgets.json. Exit 0 = pass, 2 = only known-open failures, 1 = a new failure or a failed
# mechanics pre-step.
#   realm/tools/perf_gate/perf_gate.sh               # all three runs into $GATE_OUT (default /tmp/goc-gate)
#   realm/tools/perf_gate/perf_gate.sh pan battle    # some runs (the rest are evaluated from what is there)
#   realm/tools/perf_gate/perf_gate.sh --eval-only   # re-evaluate existing logs, no runs
#   realm/tools/perf_gate/perf_gate.sh --mechanics-only   # just the mechanics pre-step (~20 s, headless)
# Pre-step, every mode: the game's mechanics (tools/mechanics/scenarios.gd, headless, no GPU; and the bridge's
# tools/mechanics_test.mjs, tools/stance_morale_test.mjs when present). Any FAIL fails the gate (exit 1) before a
# drawn run starts. GATE_MECHANICS=0 skips it (say why in the commit).
# Takes ~15 min: start it in the background.
G=$(cd "$(dirname "$0")" && pwd)
REALM=$(cd "$G/../.." && pwd)
export PATH=~/.local/bin:$PATH  # godot, as common.sh has it
GATE_OUT=${GATE_OUT:-/tmp/goc-gate}
MIN_FREE=${GATE_MIN_FREE_MIB:-8000}
runs=(); eval_only=0; mech_only=0
for a in "$@"; do
  case "$a" in --eval-only) eval_only=1 ;; --mechanics-only) mech_only=1 ;; *) runs+=("$a") ;; esac
done
[ ${#runs[@]} = 0 ] && runs=(title pan battle)
mechanics() {  # the printed lines and the exit code: an abort after the last line (134, a heap crash) fails it
  mkdir -p "$GATE_OUT"
  local log="$GATE_OUT/mechanics.log" t rc
  echo "== mechanics ($(date +%T))"
  { (ulimit -c 0; cd "$REALM" && timeout 300 ${GODOT:-godot} --headless --path . -s tools/mechanics/scenarios.gd) > "$log" 2>&1; } 2> /dev/null
  rc=$?
  grep -E '^(PASS|FAIL|SKIP|NOTE) |^mechanics: ' "$log"
  if grep -q '^FAIL ' "$log" || ! grep -q '^mechanics: 0 failures$' "$log"; then
    echo "mechanics: FAILED (log: $log)"; return 1
  fi
  if [ "$rc" != 0 ]; then
    grep -E 'double free|corrupt|invalid (old )?size|free\(\)|SCRIPT ERROR' "$log" | head -5
    echo "mechanics: FAILED, exit $rc after the last line (log: $log)"; return 1
  fi
  for t in mechanics_test.mjs stance_morale_test.mjs; do
    [ -f "$REALM/../bridge/tools/$t" ] || continue
    if (cd "$REALM/../bridge" && timeout 300 node "tools/$t") > "$GATE_OUT/$t.log" 2>&1; then
      echo "bridge $t: ok"
    else
      tail -20 "$GATE_OUT/$t.log"; echo "bridge $t: FAILED (log: $GATE_OUT/$t.log)"; return 1
    fi
  done
}
if [ "${GATE_MECHANICS:-1}" != 0 ]; then mechanics || exit 1; fi
[ $mech_only = 1 ] && exit 0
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
