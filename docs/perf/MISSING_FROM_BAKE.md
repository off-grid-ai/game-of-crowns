# Missing from the bake

Every world piece play would have to build because the bake doesn't hold it. Since ec5cf8be play never builds one:
`WorldStore.missing` names it ("WORLD: <piece> built in play (<why>)") and the piece stands nothing. The list is
finite: one row per piece, counted (`WorldStore.builds`, printed by tools/load_builds_probe.gd).

| Piece | Why | Count | Status |
|---|---|---|---|
| (none) | | 0 | |

## Runs

- 2026-12-05 01:12, /tmp/goc-nb3 on origin/main fb705f9b with the v26 bake (code bea09102756b): **PASS**. The opening
  view stood after 115 s; 0 pieces missing, 0 built in play, outlines worked out live 0; nav 1716 chunk layers read
  back, 19 baked around hosts at rest (the reign's own, by design); 0 script errors.
- Probe setup on the Linux box over ssh: `export PATH=~/.local/bin:$PATH FREECIV_SHARE=/usr/share/games/freeciv`
  (both live only in the interactive ~/.zshrc). Without FREECIV_SHARE the bridge's freeciv-server exits 1 and the game
  waits at "set up" forever (/tmp/goc-nb2). A fresh worktree also needs the gitignored art (realm/assets) and the
  bake (realm/baked) from a full checkout.
