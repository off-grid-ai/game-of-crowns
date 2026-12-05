#!/bin/zsh
# Gate run 2: a new chronicle, then the camera panned Kingsmere -> Rosegarden -> Bitterford -> Kingsmere.
# Peak video memory and town-load spikes.
OUT=${OUT:-/tmp/goc-gate/pan}
source ${0:A:h}/common.sh
gate_start
gate_play "wait 35" "button Begin a New Chronicle" "wait 3" "button Begin" "wait 60" \
  "city Kingsmere 20" "wait 40" "snap $S/00-kingsmere.jpg" \
  "city Rosegarden 20" "wait 40" "snap $S/01-rosegarden.jpg" \
  "city Bitterford 20" "wait 30" "snap $S/02-bitterford.jpg" \
  "city Kingsmere 20" "wait 40" "snap $S/03-back.jpg" "look back"
gate_stop 420
