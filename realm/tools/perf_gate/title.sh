#!/bin/zsh
# Gate run 1: the title screen, held 30 s. What is resident before play (video memory at the title).
OUT=${OUT:-/tmp/goc-gate/title}
source ${0:A:h}/common.sh
gate_start
gate_play "wait 30" "snap $S/00-title.jpg"
gate_stop 30
