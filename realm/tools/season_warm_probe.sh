#!/bin/zsh
# The drawn half of the season warm-up's proof (H7, build 10; the headless half is season_warm_probe.gd): a new
# chronicle at Kingsmere held in summer, then turned to winter, and the pipelines Godot compiles counted from the frame
# log (perf_tools.gd pipe_surface / pipe_draw columns) over the same span before and after the turn.
# Pass: none compiled in the span after the turn. A drawn run: take the GPU lock first; counts only, never frame times.
#   flock /tmp/goc-gpu.lock zsh realm/tools/season_warm_probe.sh                       # OUT=/tmp/goc-season-warm
#   GOC_SEASON_WARM=0 flock /tmp/goc-gpu.lock zsh realm/tools/season_warm_probe.sh     # the A/B: no season warm-up
OUT=${OUT:-/tmp/goc-season-warm}
SPAN=${SPAN:-12}  # seconds counted on each side of the turn
export GOC_PERF_PROBE=1 GOC_GATE_GRAB=0
source ${0:A:h}/perf_gate/common.sh
gate_start --city=Kingsmere --season=summer --dist=3
gate_play "wait 35" "button Begin a New Chronicle" "wait 3" "button Begin" "wait 75" "look before" \
  "wait $SPAN" "snap $S/summer.jpg" "season winter" "wait $SPAN" "snap $S/winter.jpg" "look after"
gate_stop 300
python3 -I - "$OUT" "$SPAN" <<'EOF'
import sys, os
out, span = sys.argv[1], float(sys.argv[2])
turn = None
for line in open(os.path.join(out, "play.log")):
    if line.split(">", 1)[-1].strip() == "season winter":
        turn = float(line.split()[0])
rows = [l.rstrip("\n").split("\t") for l in open(os.path.join(out, "frames.tsv"))]
col = {n: i for i, n in enumerate(rows[0])}
if turn is None or "pipe_draw" not in col:
    print("season_warm_probe: FAIL (no turn in play.log or no pipe columns)"); sys.exit(1)
# The realm must have stood before the turn (intro.gd marks "steady"), or nothing was drawn to compile: a run whose
# chronicle never loaded counts 0 on both sides and proves nothing.
stood = [l for l in open(os.path.join(out, "game.log")) if l.split("|")[0].rstrip().endswith(" steady")]
if not stood:
    print("season_warm_probe: FAIL (the realm never stood: no steady mark in game.log)"); sys.exit(1)
def span_sum(a, b):
    s = d = n = 0
    for r in rows[1:]:
        try:
            t = float(r[col["t_s"]])
        except (ValueError, IndexError):
            continue
        if a <= t < b:
            s += int(r[col["pipe_surface"]]); d += int(r[col["pipe_draw"]]); n += 1
    return s, d, n
bs, bd, bn = span_sum(turn - span, turn)
as_, ad, an = span_sum(turn, turn + span)
warm = [l for l in open(os.path.join(out, "game.log")) if "season passes warmed" in l]
print("season passes: %s" % (warm[-1].strip() if warm else "none warmed (GOC_SEASON_WARM=0?)"))
print("before the turn (%.0f s, %d frames): %d pipelines at surface creation, %d at draw" % (span, bn, bs, bd))
print("after the turn  (%.0f s, %d frames): %d pipelines at surface creation, %d at draw" % (span, an, as_, ad))
ok = as_ + ad == 0
print("season_warm_probe: %s" % ("PASS" if ok else "FAIL"))
sys.exit(0 if ok else 1)
EOF
