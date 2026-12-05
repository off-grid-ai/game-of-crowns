#!/bin/bash
# Rebuilds map.json from the current code and the newest drawn runs' logs (run after each fix lands).
cd "$(dirname "$0")/../../.."
logs=$(ls -t /tmp/goc-allies*/game.log /tmp/goc-siege*/game.log /tmp/goc-pan*/game.log /tmp/goc-sweep-*/game.log 2>/dev/null | grep -v nowarm | head -3)
python3 docs/review/system-map/scan.py $logs > docs/review/perf-graph/map.json && echo "map.json from: $logs"
python3 docs/review/system-map/scan.py --check | tail -1
