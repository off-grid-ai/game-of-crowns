#!/bin/zsh
cd /Users/user/wednesday/civilization/docs/art/battle_formations
CODEX=/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex
STYLE=$(cat style.txt)
while IFS=$'\t' read -r name scene; do
  before=$(ls -t ~/.codex/generated_images 2>/dev/null | head -1)
  $CODEX exec --skip-git-repo-check "Generate one image with your image generation tool and save it as $PWD/$name.png. Image: $STYLE The scene: $scene" > $name.log 2>&1
  [ -f $name.png ] || { f=$(find ~/.codex/generated_images -type f -newer style.txt -name '*.png' | xargs ls -t 2>/dev/null | head -1); [ -n "$f" ] && cp "$f" $name.png; }
  echo "$name: $( [ -f $name.png ] && echo done || echo MISSING)"
  touch style.txt
done < prompts.tsv
