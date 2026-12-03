// Guards "every new reign starts in a different world from the bake" (2026-12-03): bridge/baseline/aldmere/saves held
// two turn-38 saves of two different worlds (realm-T0038-Y-3992-manual, the one world_served.json and realm/baked were
// made from, and a stale realm-T0038-Y-2150-auto, deleted upstream on 2026-11-19 but left in this checkout). Freeciv
// loads the newest save (freeciv.js newestSave), and with equal file times it took the stale one: every reign's towns
// sat on other tiles under other ids, so none came from the bake, and the morning's seat (Kingsmere #248 vs #246)
// pointed at a town that wasn't there. Each fixed start must hold exactly one save, and its cities must be the ones
// its world_served.json names, id and tile.
//   node bridge/tools/baseline_probe.mjs
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { BASELINES, baselineDir } from "../chronicles.js";

let bad = 0;
for (const scenario of Object.keys(BASELINES)) {
  const dir = baselineDir(scenario);
  const savesDir = path.join(dir, "saves");
  if (!fs.existsSync(savesDir)) continue;
  const saves = fs.readdirSync(savesDir).filter((f) => f.includes(".sav"));
  if (saves.length !== 1) {
    bad++;
    console.log(`BASELINE FAIL ${scenario}: ${saves.length} saves (${saves.join(", ")}); a fixed start holds one`);
    continue;
  }
  const served = path.join(dir, "state", "world_served.json");
  if (!fs.existsSync(served)) continue;
  const text = zlib.zstdDecompressSync(fs.readFileSync(path.join(savesDir, saves[0]))).toString();
  // A city row in a Freeciv save starts y,x,id (the c={"y","x","id",...} table).
  const inSave = new Set();
  for (const m of text.matchAll(/^(\d+),(\d+),(\d+),/gm)) inSave.add(`${m[3]}@${m[2]},${m[1]}`);
  const cities = JSON.parse(fs.readFileSync(served, "utf8")).cities ?? [];
  const missing = cities.filter((c) => !inSave.has(`${c.id}@${c.x},${c.y}`)).map((c) => `${c.name} #${c.id} at ${c.x},${c.y}`);
  if (missing.length) {
    bad++;
    console.log(`BASELINE FAIL ${scenario}: ${missing.length} of ${cities.length} served towns not in ${saves[0]}: ${missing.slice(0, 4).join("; ")}`);
  } else {
    console.log(`BASELINE ok ${scenario}: ${saves[0]}, ${cities.length} served towns all in it`);
  }
}
console.log(bad ? "BASELINE FAIL" : "BASELINE PASS");
process.exit(bad ? 1 : 0);
