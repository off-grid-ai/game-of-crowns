#!/bin/bash
# Grabs the GPU screen at ~5 fps, 0.4 size, while the game (pid $1) runs, into $2. GOC_GATE_GRAB=0 turns it off.
mkdir -p "$2"; n=0
while kill -0 "$1" 2>/dev/null; do grim -s 0.4 -t png -l 1 "$2/$(printf %06d $n).png" 2>/dev/null; n=$((n+1)); sleep 0.2; done
