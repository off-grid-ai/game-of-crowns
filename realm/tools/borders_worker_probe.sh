#!/usr/bin/env zsh
# STUDIO_BAR.md S2: borders_worker_probe.gd against set_realm as it stood before the worker paint (f70d944a).
# Usage (from the repo root): zsh realm/tools/borders_worker_probe.sh [out dir]
set -e
OUT=${1:-$HOME/goc-steady-out}
mkdir -p $OUT
git show f70d944a:realm/scripts/political_overlay.gd > $OUT/political_overlay.ref.gd
G=${GODOT:-$HOME/.local/opt/godot/Godot_v4.7.2-stable_linux.x86_64}
GOC_REF_OVERLAY=$OUT/political_overlay.ref.gd timeout 600 $G --headless --path realm -s tools/borders_worker_probe.gd
