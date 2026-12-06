#!/bin/zsh
# One world state for side-by-side shots (before and after a change, two builds): a film reign begun once, run until
# its towns stand, paused, and its whole bridge home kept; every shot then serves a fresh copy of that home on a
# private bridge, paused before the game connects, its weather staged and held. Both builds see the same turn, the
# same towns, the same fires and marks: only the code differs. Holding the weather on a new reign each run is not
# enough (the reign plays out differently each run: a town burnt in one and not the other).
#   held_world.sh make <dir> [weather]            begin the reign (scenario aldmere, the baseline's dice), keep it in <dir>
#   held_world.sh serve <dir> <port> <fc_port>    serve a copy of <dir> on 127.0.0.1:<port>, paused; prints "bridge <url>"
#   held_world.sh stop <port> <fc_port>           stop what serve started
# Then run the game against it as usual, e.g. godot --path realm -- --bridge=http://127.0.0.1:<port> --shot=... --season=...
# Weather: clear (default) | showers | rain | storm | snow. Needs the bridge's test hooks (a reign named as a film).
set -u
R=$(cd "$(dirname "$0")/../.." && pwd)
export PATH=~/.local/bin:$PATH FREECIV_SHARE=${FREECIV_SHARE:-/usr/share/games/freeciv}
cmd=$1; shift

_up() {  # <home> <port> <fc_port> <log>: a bridge on that home, waited for
  (cd $R/bridge && PORT=$2 FC_PORT=$3 GOC_HOME=$1 node server.js > $4 2>&1 & echo $! > $1.pid)
  for i in {1..60}; do curl -s -m 3 -o /dev/null "http://127.0.0.1:$2/world?peek=1" && return 0; sleep 1; done
  return 1
}

_towns() {  # <api>: the realm's towns stand
  for i in {1..60}; do
    curl -s -m 5 $1/world | python3 -I -c "import json,sys; sys.exit(0 if len(json.load(sys.stdin).get('cities',[]))>5 else 1)" 2>/dev/null && return 0
    sleep 3
  done
  return 1
}

_down() {  # <home> <fc_port>
  # The bridge saves and quits Freeciv itself on a stop: wait for that, or the newest save is left half written and
  # the next serve resumes nothing (Freeciv "End-of-file", the realm at turn 0).
  [ -f $1.pid ] && kill $(cat $1.pid) 2>/dev/null
  for i in {1..20}; do pgrep -f "freeciv-server.*$2" > /dev/null || break; sleep 1; done
  rm -f $1.pid
  pkill -f "freeciv-server.*$2" 2>/dev/null
  true
}

case $cmd in
  make)
    D=$1; WX=${2:-clear}
    rm -rf $D; mkdir -p $D
    H=$D.making; rm -rf $H; mkdir -p $H
    API=http://127.0.0.1:8879
    _up $H 8879 5629 $D.make.log || { echo "no bridge"; _down $H 5629; exit 1; }
    r=$(curl -s -m 30 -X POST $API/chronicles -d '{"name":"Held world film","scenario":"aldmere","minutes":60,"wealth":"comfortable","options":{}}')
    id=$(print -r -- "$r" | python3 -I -c "import json,sys; print(json.load(sys.stdin).get('id',''))")
    for i in {1..40}; do curl -s -m 5 $API/chronicles | grep -q "\"active\":\"$id\"" && break; sleep 2; done
    _towns $API || { echo "no towns"; _down $H 5629; exit 1; }
    curl -s -m 5 -o /dev/null -X POST $API/court/close
    curl -s -m 5 -o /dev/null -X POST $API/pause
    _down $H 5629
    cp -a $H/. $D/ && rm -rf $H
    for f in $D/chronicles/*/saves/*.sav.zst; do zstd -tq $f 2>/dev/null || { echo "dropped a half-written save: ${f:t}"; rm -f $f; }; done
    echo $WX > $D/.held_weather
    echo "held world $id kept in $D (turn $(python3 -I -c "import json,glob; print(json.load(open(glob.glob('$D/**/world.json', recursive=True)[0])).get('turn'))" 2>/dev/null))"
    ;;
  serve)
    D=$1; P=$2; FC=$3
    H=/tmp/held-world-$P; rm -rf $H; mkdir -p $H; cp -a $D/. $H/
    API=http://127.0.0.1:$P
    _up $H $P $FC $H.log || { echo "no bridge"; exit 1; }
    curl -s -m 5 -o /dev/null -X POST $API/pause  # before any window watches: no turn, no event, no raid
    _towns $API || { echo "no towns"; exit 1; }
    curl -s -m 5 -o /dev/null -X POST $API/court/close
    curl -s -m 5 -o /dev/null -X POST -H 'X-Test: 1' $API/test/stage -d "{\"weather\":\"$(cat $D/.held_weather 2>/dev/null || echo clear)\"}"
    echo "bridge $API turn $(curl -s -m 5 $API/world | python3 -I -c "import json,sys; print(json.load(sys.stdin).get('turn'))")"
    ;;
  stop)
    _down /tmp/held-world-$1 $2
    ;;
  *)
    echo "usage: held_world.sh make <dir> [weather] | serve <dir> <port> <fc_port> | stop <port> <fc_port>"; exit 2;;
esac
