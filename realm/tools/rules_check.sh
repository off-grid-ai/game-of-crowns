#!/bin/zsh
# The project's architecture rules, checked (CLAUDE.md): a rule nobody checks drifts. Run before committing
# realm/scripts changes; prints each breach as file:line and exits 1 if any. Known breaches being moved onto the
# one way are listed in tools/rules_known.txt (file:rule); the list only ever shrinks.
#   one-way-to-move: nothing but mover.gd tweens or path-follows a body's position to travel.
#   One store (docs/TOWN_LIFE.md, goc-cpto): Freeciv -> bridge -> /world -> awareness.gd; everything else reads it.
#   raw-world: no script but the store (awareness.gd) and the bridge's client (bridge.gd) takes /world itself:
#     no world_updated connection, no `world: Dictionary` parameter, no read of bridge.world, no copy of its own.
#   view-fetch: no script but bridge.gd asks the bridge itself (an HTTPRequest of its own, or the bridge's address).
#   cross-mind-write: no script but the store writes into another mind's blackboard (x.blackboard.set_var,
#     get("blackboard"), or a blackboard taken from another node); a mind writes only its own `blackboard`.
cd "${0:A:h}/.."
known=tools/rules_known.txt
# Every game script, in every scripts subfolder (scene_kinds, town_dress...); scripts/tools holds probes, not the game.
srcs=(${(f)"$(print -l scripts/**/*.gd | grep -v '^scripts/tools/')"})
fail=0
check() {  # rule, pattern, files exempt (regex on the path)
  local rule=$1 pat=$2 exempt=$3
  for hit in $(grep -lE "$pat" $srcs | grep -vE "$exempt"); do
    if grep -qx "$hit:$rule" $known 2>/dev/null; then continue; fi
    grep -nE "$pat" $hit | sed "s#^#$hit:#;s#\$#   <- $rule#"
    fail=1
  done
  # A known breach that's gone comes off the list in the same change: the list only shrinks.
  for f in $(grep -E ":$rule\$" $known 2>/dev/null | cut -d: -f1); do
    if [[ ! -f $f ]] || ! grep -qE "$pat" $f; then echo "$f:$rule   <- fixed: take it off $known"; fail=1; fi
  done
}
check "one-way-to-move" 'tween_property\([^,]*, *"(global_)?position"|PathFollow3D\.new\(\)' \
  'scripts/(mover|intro|news_chips)\.gd'  # intro and news chips: screen-space UI slides, not travel
#   one-way-to-move, the step form: a script walking a body by adding steps to its position itself (n.position.x += ...)
#   follows a path of its own beside the Mover's (FPS audit 2026-11-15 item 6: villagers.gd _step walked the crowd).
check "one-way-to-move-step" '\bposition\.[xz] *[-+]= ' 'scripts/mover\.gd'
check "raw-world" 'world_updated\.connect|func [A-Za-z0-9_]+\([^)]*\bworld: Dictionary|bridge\.world\b|^var world\b|\.world = ' \
  'scripts/(awareness|bridge)\.gd'
check "view-fetch" 'HTTPRequest\.new\(\)|bridge\.BASE|bridge\.gd"\)\.BASE|127\.0\.0\.1:8787' \
  'scripts/(bridge|app_services)\.gd'  # app_services starts the packaged bridge; it asks it nothing
check "cross-mind-write" '[A-Za-z0-9_)]\.blackboard\.set_var\(|get\("blackboard"\)|=[^=]*[A-Za-z0-9_)]\.blackboard[[:space:]]*(#.*)?$' \
  'scripts/awareness\.gd'
# one-way-to-move, the tween form: a tween_method whose lambda sets a position anywhere in its body (the lines indented
# under it) walks a body by hand across the map. A thrown thing (an arrow, a stone) flies an arc (`(1.0 - t)` in it or
# just above it) and is not travel. Every scripts subfolder (scene_kinds, town_dress...) is scanned.
check_tween() {
  local rule="one-way-to-move-tween"
  for f in $srcs; do
    [[ $f == scripts/mover.gd ]] && continue
    local hits=$(awk 'function ind(x){match(x, /^\t*/); return RLENGTH} {b[FNR]=$0} END{for(l=1;l<=FNR;l++) if(b[l] ~ /tween_method\(/){w=b[l]; for(i=l+1;i<=FNR&&(b[i] ~ /^[ \t]*$/ || ind(b[i])>ind(b[l]));i++) w=w"\n"b[i]; a=w; for(i=(l>8?l-8:1);i<l;i++) a=a"\n"b[i]; if(w ~ /position *=[^=]/ && a !~ /\(1\.0 - t\)/) print FILENAME":"l": "b[l]}}' $f)
    if [[ -n $hits ]]; then
      grep -qx "$f:$rule" $known 2>/dev/null && continue
      print -r -- "$hits" | sed "s#\$#   <- $rule#"; fail=1
    elif grep -qx "$f:$rule" $known 2>/dev/null; then
      echo "$f:$rule   <- fixed: take it off $known"; fail=1
    fi
  done
}
check_tween
#   one-writer: each fact has one writer (goc-cpto, docs/GROUND_TRUTH.md). The store's scopes are written only by the
#   store; a fact in tools/facts.txt (key owner) is set only by its owner; Engine holds handles, never a copy of a fact
#   (the allowed Engine keys are the facts.txt rows marked engine).
check "one-writer" '(\brealm|town\([^)]*\))\.set_var\(' 'scripts/awareness\.gd'
facts=tools/facts.txt
while read -r key owner scope; do
  [[ -z $key || $key == \#* || $scope == engine ]] && continue
  check "one-writer-$key" "set_meta\\(\"$key\"" "$owner"
done < $facts
allowed=$(awk '$3=="engine"{printf "%s%s", s, $1; s="|"}' $facts)
for f in $(grep -lE 'Engine\.set_meta\(' $srcs); do
  hits=$(grep -nE 'Engine\.set_meta\(' $f | grep -vE "Engine\.set_meta\(\"($allowed)\"")
  if [[ -n $hits ]]; then
    grep -qx "$f:engine-copy" $known 2>/dev/null && continue
    print -r -- "$hits" | sed "s#^#$f:#;s#\$#   <- engine-copy#"; fail=1
  elif grep -qx "$f:engine-copy" $known 2>/dev/null; then
    echo "$f:engine-copy   <- fixed: take it off $known"; fail=1
  fi
done
#   one-drawer: repeated things are drawn by bulk.gd (cells of CELL units, culled a cell at a time; Mac 2026-11-15:
#   "most of it isn't even seen"). batch.gd and town_store.gd make the kept towns' batches, realm_chunks.gd the kept
#   realm chunks' (a chunk's batches culled a block at a time). A layer's own MultiMesh is a batch no camera can cull.
check "one-drawer" 'MultiMesh\.new\(\)' 'scripts/(bulk|batch|town_store|realm_chunks)\.gd'
#   one-cover: whether the realm is drawn at all has one owner (world_cover.gd): a screen covering the window says so
#   there; no script sets disable_3d itself (Mac 2026-11-15: the reign's end drew the realm under its painting).
check "one-cover" 'disable_3d *=' 'scripts/world_cover\.gd'
#   one-scale: metres to world units is Units.M (scripts/world_units.gd); no script keeps its own 0.12 (audit #17).
check "one-scale" '^const [A-Z_]*(S|SCALE) := 0\.12\b' 'scripts/world_units\.gd'
#   one-loader: realm/data is read only through data.gd (Data.read/value/num); one-colour: a data colour becomes a
#   Color only through Data.colour (audit #18).
check "one-loader" 'FileAccess\.(open|get_file_as_string)\(("res://data/|DATA\b)|"res://data/[a-z_]+\.json"' 'scripts/data\.gd'
check "one-colour" 'func _rgb|Color\(float\([A-Za-z_]+\[0\]\), *float\([A-Za-z_]+\[1\]\), *float\([A-Za-z_]+\[2\]\)' 'scripts/data\.gd'
#   unread-switch: every switch a launch script hands the game (realm/tools render/play/stills/media.sh, the rounds in
#   docs/review/*.sh) is read by some script (its "--name in a .gd), so a switch that does nothing can't ride a launch
#   line (the look audit, a65fa3c3). Godot's, git's and the apply scripts' own flags are not the game's.
not_game='path|headless|resolution|fixed-fps|audio-driver|import|check|oneline|remote-debug|disable-vsync|position'
launch=(tools/render.sh tools/play.sh tools/stills.sh tools/media.sh ../docs/review/*.sh(N))  # (N): the review rounds are archived (517f191f)
for sw in $(grep -hv '^[[:space:]]*#' $launch | grep -oE -- '--[a-z][a-z0-9-]*' | sort -u); do
  [[ ${sw#--} =~ "^($not_game)\$" ]] && continue
  grep -qF -- "\"$sw" scripts/**/*.gd tools/*.gd 2>/dev/null && continue
  echo "$sw   <- unread-switch: passed by $(grep -lv '^[[:space:]]*#' $launch | xargs grep -l -- "$sw" | tr '\n' ' ')but read by no script"; fail=1
done
#   one-ground: where a body may stand is ground.gd's one answer (Mac: 'OOP, SOLID, SRP, SSOT, DRY'; troops in the
#   sea and townsfolk in houses were every placer's own idea of clear ground). No script but the ground and the walk
#   maps it shares footprints with (nav_ground, town_nav) reads the footprints off what's standing; and no
#   script that sets down people, beasts, carts or camps asks the terrain for land or water itself: it asks
#   Ground.is_clear / nearest_clear / area_clear.
check "one-ground" 'inside_something\(|NavGround\.all\(|TownNav\.footprints\(' \
  'scripts/(ground|nav_ground|town_nav)\.gd'
placers=(${(f)"$(print -l scripts/{scenes,units,villagers,control,npc_mind,town_life,town_scenes,castle_life,castle_folk,gold_mines,siege_camp,camp_kit,animals,army,army_*}.gd scripts/scene_kinds/*.gd scripts/town_dress/*.gd(N) | grep -vE 'scripts/town_dress/quay\.gd')"})  # quay: turns its edge to the water, sets nobody down
for f in $placers; do
  [[ -f $f ]] || continue
  hits=$(grep -nE 'terrain\.(is_land|walkable)\(' $f)
  if [[ -n $hits ]]; then
    grep -qx "$f:one-ground-water" $known 2>/dev/null && continue
    print -r -- "$hits" | sed "s#^#$f:#;s#\$#   <- one-ground-water#"; fail=1
  elif grep -qx "$f:one-ground-water" $known 2>/dev/null; then
    echo "$f:one-ground-water   <- fixed: take it off $known"; fail=1
  fi
done
#   asset-exists: every asset file the game loads (docs/art/assets-loaded.txt, generated by tools/asset_manifest.py) is
#   in the shared tree's realm/assets, the art's one home (Mac, 2026-11-12: the art stays local, never in git; a copy
#   links it with tools/link_assets.sh). A loaded file gone from it fails.
manifest=../docs/art/assets-loaded.txt
if [[ -f $manifest ]]; then
  while IFS= read -r p; do
    [[ -e $p ]] || { echo "$p: the game loads it and realm/assets hasn't it   <- asset-exists"; fail=1; }
  done < <(grep -v '^#' $manifest | cut -f1 | sed 's#^res://##')
fi
#   vat-data-lossless: a soldier's baked motion (assets/armies/*/offsets.exr, normals.png) is data, one texel per vertex
#   per frame (the VAT plugin's import guide: lossless, no mipmaps). VRAM compression blends neighbours and drops the
#   negatives, flinging the men's vertices across the land (Mac 2026-11-15, the streaks; a13e3e30 compressed them).
for f in assets/armies/*/(offsets.exr|normals.png).import(N); do
  [[ $f == *.bak/* ]] && continue
  grep -q '^compress/mode=0' $f && grep -q '^mipmaps/generate=false' $f || { echo "$f: baked motion must import lossless without mipmaps   <- vat-data-lossless"; fail=1; }
done
#   character-textures-hq: a character's textures (the people, the army's men and horses) import whole and at full size:
#   lossless or high-quality compression, no size cap (Mac 2026-11-20, "whatever is causing pixelation of all characters":
#   the low-quality block compression and the 1024 px cap made every soldier, horse and townsman read rough and blocky).
#   The baked motion (offsets.exr, normals.png) has its own rule above.
for f in assets/people/mixamo/*/*.import(N) assets/armies/*/*.import(N) assets/cavalry/horse/*.import(N); do
  [[ $f == *.bak/* || $f == */offsets.exr.import || $f == */normals.png.import ]] && continue
  grep -q '^importer="texture"' $f || continue
  { grep -q '^compress/mode=0' $f || grep -q '^compress/high_quality=true' $f; } && ! grep -q '^process/size_limit=[1-9]' $f \
    || { echo "$f: a character's texture must import lossless or high quality, uncapped   <- character-textures-hq"; fail=1; }
done
#   ask-the-troop: battle code never branches on what kind a regiment is (Mac 2026-11-17: "all kinds of soldiers need to
#   implement some interface", after a day of horse-only branches drifting from the foot's). It asks the regiment's
#   Troop (troops.gd of(r): holds_line, shoots, mounted...); a kind's own answer lives in its troop_<kind>.gd.
for f in scripts/army*.gd scripts/field_cells.gd scripts/troop*.gd scripts/fighting_unit.gd scripts/scene_kinds/battle.gd; do
  [[ $f == scripts/troops.gd ]] && continue
  grep -nE '"role"\] *[!=]=|"role"\] in |"role", *"[a-z]*"\) *[!=]=' $f | sed "s#^#$f:#;s#\$#   <- ask-the-troop#" | grep . && fail=1
done
#   main-thread-work: the main thread never calculates; it only applies finished results (Mac 2026-12-03: "can't you
#   create some singleton that just uses multithreading and delegates to the GPU?"). Inside a _process or
#   _physics_process body (the lines indented under it): no loop over 1000+ items (a for/while whose count is a literal
#   of four digits or more), no JSON.parse, no ResourceSaver.save, no Image. call, no get_image(). That work goes to
#   Jobs (scripts/jobs.gd: run, latest, group, gpu, heights) and only its result is applied on the frame.
check_main_thread() {
  local rule="main-thread-work"
  for f in $srcs; do
    [[ $f == scripts/jobs.gd ]] && continue
    local hits=$(awk 'function ind(x){match(x, /^\t*/); return RLENGTH} {b[FNR]=$0} END{for(l=1;l<=FNR;l++) if(b[l] ~ /^\t*(static )?func _(physics_)?process\(/){for(i=l+1;i<=FNR&&(b[i] ~ /^[ \t]*$/ || ind(b[i])>ind(b[l]));i++){c=b[i]; sub(/#.*/, "", c); if(c ~ /JSON\.parse|ResourceSaver\.save|(^|[^A-Za-z0-9_])Image\.|get_image\(\)/ || c ~ /^[ \t]*(for|while)[ \t].*[^A-Za-z0-9_.][1-9][0-9][0-9][0-9]+([^0-9.]|$)/) print FILENAME":"i": "b[i]}}}' $f)
    if [[ -n $hits ]]; then
      grep -qx "$f:$rule" $known 2>/dev/null && continue
      print -r -- "$hits" | sed "s#\$#   <- $rule#"; fail=1
    elif grep -qx "$f:$rule" $known 2>/dev/null; then
      echo "$f:$rule   <- fixed: take it off $known"; fail=1
    fi
  done
}
check_main_thread
#   walk-in-frame: no frame or timer walks the scene to find its work (Mac 2026-12-04: "only incremental updates: work
#   only on what changed, and only within the view"). Inside a _process, _physics_process or _process_timed body, or a
#   lambda a timer's timeout runs (the lines indented under it), and inside the script's own _functions those call: no
#   get_nodes_in_group, no find_children. What it needs is handed over as it is made (a list, a cell grid, a signal) and
#   changes come as events (the store's record_changed, a dirty set).
check_walk_in_frame() {
  local rule="walk-in-frame"
  for f in $srcs; do
    local hits=$(awk 'function ind(x){match(x, /^\t*/); return RLENGTH}
      {b[FNR]=$0}
      END{
        for(l=1;l<=FNR;l++) if(b[l] ~ /^\t*(static )?func _(physics_process|process|process_timed)\(/ || b[l] ~ /timeout\.connect\(func/){
          for(i=l+1;i<=FNR&&(b[i] ~ /^[ \t]*$/ || ind(b[i])>ind(b[l]));i++){c=b[i]; sub(/#.*/, "", c); s=c
            while(match(s, /(^|[^A-Za-z0-9_.])_[a-z][a-z0-9_]*\(/)){n=substr(s, RSTART, RLENGTH); sub(/^[^_]*/, "", n); sub(/\($/, "", n); called[n]=1; s=substr(s, RSTART+RLENGTH)}
            if(c ~ /get_nodes_in_group\(|find_children\(/) print FILENAME":"i": "b[i]}}
        for(l=1;l<=FNR;l++) if(match(b[l], /^\t*(static )?func _[a-z][a-z0-9_]*\(/)){n=b[l]; sub(/^\t*(static )?func /, "", n); sub(/\(.*/, "", n)
          if(!(n in called) || n ~ /^_(physics_process|process|process_timed)$/) continue
          for(i=l+1;i<=FNR&&(b[i] ~ /^[ \t]*$/ || ind(b[i])>ind(b[l]));i++){c=b[i]; sub(/#.*/, "", c); if(c ~ /get_nodes_in_group\(|find_children\(/) print FILENAME":"i": "b[i]"   (in "n")"}}
      }' $f | sort -u)
    if [[ -n $hits ]]; then
      grep -qx "$f:$rule" $known 2>/dev/null && continue
      print -r -- "$hits" | sed "s#\$#   <- $rule#"; fail=1
    elif grep -qx "$f:$rule" $known 2>/dev/null; then
      echo "$f:$rule   <- fixed: take it off $known"; fail=1
    fi
  done
}
check_walk_in_frame
#   pool-by-hand: the worker pool is Jobs' (scripts/jobs.gd: run, latest, group, start/start_group/Ticket, off;
#   perf_tools.gd until its old task, loose and group_task go: pool-via-perftools). No other script hands it a task or
#   waits on one itself: a task id kept and polled (is_task_completed, wait_for_task_completion) is a private copy of
#   Jobs.start/off, its quit-time wait forgotten
#   (central review 2026-12-06: eleven copies of that loop; docs/review/CENTRAL.md).
check "pool-by-hand" 'WorkerThreadPool\.(add_task|add_group_task|is_task_completed|wait_for_task_completion|is_group_task_completed|wait_for_group_task_completion)\(' \
  'scripts/(jobs|perf_tools)\.gd'
#   pool-via-perftools: Jobs hands out every pool task (Jobs.start, start_group, off; a dropped ticket is fire and forget);
#   PerfTools only times them. No script asks PerfTools.task / loose / group_task for one (CENTRAL.md P5).
check "pool-via-perftools" '(PerfTools|perf_tools\.gd"\))\.(task|loose|group_task)\(' 'scripts/perf_tools\.gd'
#   pace-by-hand: a staged loop paces with `await ViewTier.pace(who, wait_as)`, never its own
#   `if not spend_ok(..): await next_frame(..)` pair (one pacing step, one place to change it; CENTRAL.md).
check_pace() {
  local rule="pace-by-hand"
  for f in $srcs; do
    [[ $f == scripts/view_tier.gd ]] && continue
    local hits=$(awk '{c=$0; sub(/#.*/, "", c)} c ~ /not +(ViewTier|preload\("res:\/\/scripts\/view_tier\.gd"\))\.spend_ok\(/ {p=FNR; l=$0; next} p && FNR==p+1 && c ~ /next_frame\(/ {print FILENAME":"p": "l} {p=0}' $f)
    if [[ -n $hits ]]; then
      grep -qx "$f:$rule" $known 2>/dev/null && continue
      print -r -- "$hits" | sed "s#\$#   <- $rule#"; fail=1
    elif grep -qx "$f:$rule" $known 2>/dev/null; then
      echo "$f:$rule   <- fixed: take it off $known"; fail=1
    fi
  done
}
check_pace
#   private-reach: no script reads or calls another script's _private member (Kept._held, HouseBuilder._ahead,
#   TownLife()._gone): the owner gives a public function for what others need (SRP; CENTRAL.md). A script's own
#   inner classes and its own constants of itself are not "another".
#   Comments are not code; Godot's own virtuals (_process, _ready...) named in passing are not a reach.
check_private() {
  local rule="private-reach"
  for f in $srcs; do
    local hits=$(awk '{c=$0; sub(/#.*/, "", c)} c ~ /(^|[^A-Za-z0-9_])[A-Z][A-Za-z0-9]*(\(\))?\._[a-z][A-Za-z0-9_]*/ && c !~ /\._(process|physics_process|ready|init|enter_tree|exit_tree|notification|draw|input|unhandled_input)\(/ {print FILENAME":"FNR": "$0}' $f)
    if [[ -n $hits ]]; then
      grep -qx "$f:$rule" $known 2>/dev/null && continue
      print -r -- "$hits" | sed "s#\$#   <- $rule#"; fail=1
    elif grep -qx "$f:$rule" $known 2>/dev/null; then
      echo "$f:$rule   <- fixed: take it off $known"; fail=1
    fi
  done
}
check_private
#   static-lambda: a static var made from an inline lambda (Cache.make(.., func(..)), `static var f := func`): the lambda
#   outlives its script until the engine's last teardown and corrupts the heap at quit (docs/perf/CRASH_REPORT.md).
#   A named static function instead (cache.gd held_none, gone_id, gone_first_id).
check "static-lambda" '^static var [^#]*[^A-Za-z0-9_]func *\(' 'scripts/(tools)/'
exit $fail
