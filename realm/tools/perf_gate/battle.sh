#!/bin/zsh
# Gate run 3: an allied field battle staged at Kingsmere (shot_harness --battle --allies), seen from 14 camera spots.
OUT=${OUT:-/tmp/goc-gate/battle}
source ${0:A:h}/common.sh
gate_start --city=Kingsmere --battle --allies --dist=3
steps=("wait 35" "button Begin a New Chronicle" "wait 3" "button Begin" "wait 30")
for i in {0..13}; do steps+=("wait 4" "look t$i" "snap $S/$(printf %02d $i).jpg"); done
gate_play "${steps[@]}" "wait 60" "snap $S/99-after.jpg"
gate_stop 420
