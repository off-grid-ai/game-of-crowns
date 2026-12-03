// Guards "a new reign opens already lost" (Mac 2026-11-20: every take of the battle film showed "The King the Deposed:
// Kingsmere has fallen to fire"). The crown's seat is remembered in stakes.json by Freeciv's town id, and a new reign
// starts from the baseline's state beside a realm whose towns may carry other ids (the baseline's Kingsmere is #248,
// its aged realms' Kingsmere #246). The seat is the town on its tile: an unknown id with a town still standing there
// is that town, not a burnt Kingsmere. A seat taken by a house, or razed (no town left on the tile), still deposes.
//   node tools/seat_probe.mjs        (from bridge/; no Freeciv, no bridge)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { checker } from "./fc_probe_lib.mjs";
import { Stakes } from "../stakes.js";

const { check, done } = checker("SEAT");
const here = path.dirname(new URL(import.meta.url).pathname);
const ages = path.join(here, "../baseline/aldmere/ages");
const world0 = JSON.parse(fs.readFileSync(path.join(ages, fs.readdirSync(ages).filter((f) => f.endsWith(".world.json")).sort()[0]), "utf8"));
const seat0 = JSON.parse(fs.readFileSync(path.join(here, "../baseline/aldmere/state/stakes.json"), "utf8")).seat;
const king = world0.cities.find((c) => c.title === "Kingsmere");

// One season of a reign begun from the baseline's state on this world; returns how it ended, or null.
function season(world, seat = seat0) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "seat-"));
  fs.writeFileSync(path.join(dir, "stakes.json"), JSON.stringify({ usurper: { stage: "none", house: null, since: 0 }, north: { awakeAt: 0, waves: 0, nextAt: 0 }, seat }));
  let ended = null;
  const s = new Stakes(dir, () => {}, (text, how) => { ended = { text, how }; });
  s.tick(world.turn ?? 40, world, { watched: true, favour: () => 50, options: { dead: "off", usurper: false } });
  fs.rmSync(dir, { recursive: true, force: true });
  return ended;
}

check(king && seat0 && king.x === seat0.x && king.y === seat0.y, "the baseline's seat isn't Kingsmere's tile");
const fresh = season(world0);
check(!fresh, `a new reign on the baseline opens deposed: ${fresh?.text}`);

const taken = structuredClone(world0);
const foe = taken.players.find((p) => p.id !== king.owner && taken.cities.some((c) => c.owner === p.id));
taken.cities.find((c) => c.id === king.id).owner = foe.id;
const lost = season(taken, { ...seat0, id: king.id });
check(lost?.how === "deposed" && !/fire/.test(lost.text), `Kingsmere taken by a house doesn't depose by its name: ${lost?.text}`);

const razed = structuredClone(world0);
razed.cities = razed.cities.filter((c) => c.id !== king.id);
const burnt = season(razed);
check(burnt?.how === "deposed" && /fire/.test(burnt.text), `a razed Kingsmere doesn't depose: ${burnt?.text}`);

done();
