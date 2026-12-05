// The game's mechanics in one headless scenario (no freeciv, no server, no Godot): the one event stream
// (happen.js), perception (who learns of it, when), the one relation store (regard.js), the one favour word
// (favour.js) and town grief (minds.js). node bridge/tools/mechanics_test.mjs; exit 0 when every check holds.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import * as Happen from "../happen.js";
import * as Regard from "../regard.js";
import * as Households from "../households.js";
import { BANDS, band, word, WORDS } from "../favour.js";
import * as Book from "../favourbook.js";
import { Court } from "../characters.js";
import { Minds } from "../minds.js";

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "goc-mech-"));
const state = path.join(dir, "state");
fs.mkdirSync(state, { recursive: true });
let fails = 0;
const check = (ok, what, got = "") => { console.log(`${ok ? "ok  " : "FAIL"} ${what}${got !== "" ? `  (${got})` : ""}`); if (!ok) fails++; };

// A small realm: three towns of one house (one near, one far), and a town of another house.
const world = {
  turn: 8,
  players: [{ id: 1, name: "Alda", nation: "x1" }, { id: 2, name: "Brec", nation: "x2" }, { id: 0, name: "Crown", nation: "x0" }],
  cities: [
    { id: 1, x: 10, y: 10, owner: 1, size: 6 },
    { id: 2, x: 14, y: 10, owner: 1, size: 5 },
    { id: 3, x: 70, y: 10, owner: 1, size: 5 },
    { id: 4, x: 12, y: 40, owner: 2, size: 5 },
  ],
};
let day = world.turn * Happen.WORD.days_per_season;
Households.open(state);
const court = new Court(dir, () => {});
const minds = new Minds(state, { world: () => world, court: () => court, tithe: () => 0.1, town: () => ({}) });
Happen.use({ now: () => day, roads: () => [{ from: 1, to: 2 }] });

// --- 1. a riot witnessed raises fear in the witnesses only, at once ------------------------------------------
const town = minds.town(1).minds;
const witnesses = town.slice(0, 2), others = town.slice(2);
const fearOf = (ms) => ms.reduce((n, m) => n + m.mood.fear, 0) / ms.length;
const before = { saw: fearOf(witnesses), rest: fearOf(others) };
const r = minds.witness({ city: 1, kind: "riot", text: "Fighting in the streets: a crowd at the keep's door.", who: witnesses.map((m) => m.i) });
check(r.remembered === witnesses.length, "the riot reaches its witnesses at once", r.remembered);
check(fearOf(witnesses) > before.saw + 0.05, "witnesses' fear rises", `${before.saw.toFixed(2)} -> ${fearOf(witnesses).toFixed(2)}`);
check(Math.abs(fearOf(others) - before.rest) < 1e-9, "the rest of the town feels nothing yet");
const farMinds = minds.town(3).minds;
const farHas = () => farMinds.some((m) => m.memories.some((x) => x.hid === r.happening));
check(!farHas(), "the far town knows nothing yet");

// --- 2. word spreads: the town hears soon after, the near town next, the far town later ------------------------
day += Happen.WORD.same_town_days;
Happen.pump();
check(others.every((m) => m.memories.some((x) => x.hid === r.happening)), "the rest of the town hears of it after half a day");
check(fearOf(others) > before.rest, "and is moved by hearing of it");
day += 10;
Happen.pump();
check(minds.town(2).minds.some((m) => m.memories.some((x) => x.hid === r.happening)), "the near town (on the road) hears within days");
check(!farHas(), "the far town still hasn't heard");
day += 200;
Happen.pump();
check(farHas(), "word reaches the far town later");
check(!minds.town(4).minds.some((m) => m.memories.some((x) => x.hid === r.happening)), "another house's far town never hears a riot this small");

// --- 3. the same riot told by the town's state is one happening, not two -------------------------------------
const n = Happen.recent(200).length;
Happen.happen({ kind: "riot", city: 1, turn: world.turn, source: "state", text: "Fighting in the streets of the town." });
Happen.happen({ kind: "unrest", city: 1, turn: world.turn, text: "The town is in uproar: the people take to the streets.", source: "chronicle", seq: 1 });
check(Happen.recent(200).length === n, "the realm's riot, the state's and the chronicle's uproar are one happening");

// --- 4. favour words follow the bands ---------------------------------------------------------------------------
for (const [f, b] of [[BANDS.loyal, "loyal"], [BANDS.sworn, "sworn"], [BANDS.steady, "steady"], [BANDS.cooling, "cooling"], [BANDS.cooling - 1, "angry"]]) {
  check(band(f) === b && word(f) === WORDS[b], `favour ${f} is ${b}, said "${word(f)}"`);
}
check(BANDS.words === WORDS, "/world bands carries the words");

// --- 5. regard: one store, consistent views -----------------------------------------------------------------------
const favour = { 1: 70, 2: 30 };
const ctx = { favour, favourWhy: {}, deeds: {}, effects: [], world, meta: {}, P: { state }, lastSeason: {}, favourPast: {}, nextEffect: () => 1, detail: () => null };
check(Book.favourOf(ctx, 1) === 70, "favour reads the book");
const lord = court.newPerson({ surname: "Alda", house: "House Alda", playerId: 1, rank: "lord", age: 40 }, Math.random);
const lord2 = court.newPerson({ surname: "Brec", house: "House Brec", playerId: 2, rank: "lord", age: 40 }, Math.random);
lord.loyalty = 100;
check(lord.loyalty === 95, "a lord's loyalty bends to his house's favour (70: at most 95)", lord.loyalty);
lord2.loyalty = 100;
check(lord2.loyalty === Math.round(50 + 50 * (-0.4 + 0.5)), "a lord of a cold house (30) cannot be loyal", lord2.loyalty);
check(Regard.opinion(lord.id, "king") === 40, "a lord's opinion of the King is his house's favour (70 -> 40)", Regard.opinion(lord.id, "king"));
Book.shiftFavour(ctx, { 1: -50 }, "");
check(favour[1] === 20 && lord.loyalty <= Math.round(50 + 50 * (-0.6 + 0.5)), "the house turns cold: the lord's loyalty falls with it", `favour ${favour[1]}, loyalty ${lord.loyalty}`);
const bm = court.newPerson({ surname: "Holt", house: "House Alda", playerId: 1, rank: "bannerman", liege: lord.id }, Math.random);
bm.relationships[lord.id] = { opinion: -80 };
check(bm.loyalty <= Math.round(50 + 50 * (-0.8 + 0.5)), "a bannerman who loathes his liege is not loyal to him", bm.loyalty);
check(bm.relationships[lord.id].opinion === -80 && court.opinion(bm.id, lord.id) === -80, "opinion is one number, whichever way it is read");
check(lord.relationships[lord2.id].opinion === Regard.opinion(Regard.houseKey(1), Regard.houseKey(2)), "a lord's opinion of another lord is his house's of that house");

// --- 6. house to house: what passes between houses moves their regard -------------------------------------------
const w0 = Regard.of(Regard.houseKey(1), Regard.houseKey(2)).warmth;
Happen.happen({ kind: "raid", city: 1, turn: world.turn, by: 2, on: 1, text: "Brec's riders burn the barns outside the walls." });
const w1 = Regard.of(Regard.houseKey(1), Regard.houseKey(2)).warmth;
check(w1 < w0, "a raid by house 2 on house 1 cools house 1 toward house 2", `${w0} -> ${w1}`);
check(court.opinion(lord.id, lord2.id) === Math.round(w1 * 100), "and its lord's opinion of the raider's lord with it", court.opinion(lord.id, lord2.id));

// --- 7. one memory: the court and the street remember the same ---------------------------------------------------
court.remember(lord.id, "The King forbade me Westmarch.");
check(lord.memories.includes("The King forbade me Westmarch.") && minds.recall(lord.id).includes("The King forbade me Westmarch."), "what the court remembers is the mind's memory");
Happen.happen({ kind: "sack", city: 1, turn: world.turn, text: "The town is put to the sword." });
check(lord.memories.some((t) => /put to the sword/.test(t)) || minds.get(lord.id).town !== 1, "a sack the lord perceived is in his court memory too");

// --- 8. grief: a town's grief is its folk's ----------------------------------------------------------------------
const g = minds.townGrief(1);
const mean = minds.town(1).minds.reduce((s, m) => s + m.mood.grief, 0) / minds.town(1).minds.length;
check(g != null && Math.abs(g - mean) < 0.006, "town grief is the mean of its folk's grief", `${g} vs ${mean.toFixed(3)}`);
check(minds.mourning(1) === g >= Happen.H.grief.town_mourns, "the town mourns by the shared threshold", `${g} / ${Happen.H.grief.town_mourns}`);
check(minds.townGrief(3) < g, "the far town, hearing of it by word, grieves less", minds.townGrief(3));

// --- 9. it all saves and opens again ----------------------------------------------------------------------------
minds.flush();
court.save(lord);
court.save(bm);
const court2 = new Court(dir, () => {});
Regard.bindFavour(favour);
check(court2.people[bm.id]?.relationships[lord.id]?.opinion === -80, "a reopened court reads the same opinion");

// --- 10. a restart never replays the chronicle into the stream (happen.js owns the one high-water mark) ----------
{
  const chron = Array.from({ length: 5 }, (_, i) => ({ seq: 100 + i, text: `Chronicle line ${i}`, kind: "decree", turn: world.turn }));
  Happen.catchUp(chron);
  const mark = Happen.chronicleMark();
  check(mark === 104, "catchUp takes the chronicle to its last line", mark);
  Happen.happen({ seq: 105, text: "A new line", kind: "decree", turn: world.turn, source: "chronicle" });
  chron.push({ seq: 105, text: "A new line", kind: "decree", turn: world.turn });
  minds.flush();
  let replayed = 0;
  Happen.open(state);  // the bridge restarts on the same realm
  Happen.on("replay-count", (ev) => { if (ev.source === "chronicle") replayed++; });
  Happen.catchUp(chron);
  check(replayed === 0 && Happen.chronicleMark() === 105, "after a restart no chronicle line is replayed", `${replayed} replayed, mark ${Happen.chronicleMark()}`);
  check(Happen.happen({ seq: 103, text: "Chronicle line 3", kind: "decree", source: "chronicle" }) === null, "a line at or under the mark is not news again");
  check(!("seq" in minds.seen), "minds keep no chronicle mark of their own", JSON.stringify(minds.seen));
  Happen.on("replay-count", null);
}

minds.flush();
fs.rmSync(dir, { recursive: true, force: true });
console.log(fails ? `\n${fails} check(s) failed` : "\nall mechanics checks pass");
process.exit(fails ? 1 : 0);
