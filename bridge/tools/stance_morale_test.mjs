// The one stance, the one morale and the one town state (duplication audit M6, M7, M8), checked without a live
// server: node bridge/tools/stance_morale_test.mjs. Every caller that decides war between houses is driven with the
// same world, once at war and once under a truce; morale, the rout rule and the card word are checked to be one
// number; the town state's precedence and the granary's cuts are checked against data/townstate.json.
import * as Stance from "../stance.js";
import * as View from "../view.js";
import * as War from "../war.js";
import * as Reign from "../reign.js";
import * as Coalition from "../coalition.js";
import * as Hosts from "../hosts.js";
import * as Battles from "../battles.js";
import { readFileSync } from "node:fs";

let fails = 0, passes = 0;
const check = (ok, what) => { if (ok) passes++; else { fails++; console.log(`FAIL ${what}`); } };

// --- a small realm ------------------------------------------------------------------------------------------------
// 0 the Crown, 1 Goldcrest, 2 Thornvale, 4 Wolfholt, 5 Stormhold, 3 raiders. Freeciv: 1 and 2 at war.
const TURN = 10;
function realm({ war12 = true, crownWar1 = false, truce12 = false, armistice12 = false } = {}) {
  const players = [
    { id: 0, name: "King", nation: "norman", gold: 1000, units: 4 },
    { id: 1, name: "Goldcrest", nation: "english", gold: 800, units: 6 },
    { id: 2, name: "Thornvale", nation: "french", gold: 400, units: 3 },
    { id: 3, name: "Raiders", nation: "barbarian", gold: 0, units: 2 },
    { id: 4, name: "Wolfholt", nation: "scottish", gold: 300, units: 2 },
    { id: 5, name: "Stormhold", nation: "welsh", gold: 300, units: 2 },
  ];
  const town = (id, owner, x, y, extra = {}) => ({ id, owner, x, y, size: 4, ...extra });
  const cities = [town(10, 0, 0, 0, { capital: true }), town(11, 1, 10, 0, { capital: true }), town(12, 1, 12, 0), town(13, 1, 14, 0),
    town(14, 1, 16, 0), town(15, 2, 20, 0, { capital: true }), town(16, 4, 30, 0, { capital: true }), town(17, 5, 40, 0, { capital: true })];
  const rows = players.map((p) => ({ slot: p.id, atWarWith: [], allies: [], truces: [] }));
  const war = (a, b) => { rows[a].atWarWith.push(b); rows[b].atWarWith.push(a); };
  if (war12) war(1, 2);
  if (crownWar1) war(0, 1);
  if (armistice12) { rows[1].truces.push({ with: 2, left: 8 }); rows[2].truces.push({ with: 1, left: 8 }); }
  const detail = { players: rows, cities: Object.fromEntries(cities.map((c) => [c.id, { foodStock: 20 }])), units: {} };
  // The court as characters.js keeps truces: the lords' key and the houses' key (h:a:b), until a turn.
  const lords = Object.fromEntries(players.map((p) => [p.id, { id: `L${p.id}`, playerId: p.id, name: `Lord ${p.name}`, house: p.name, alive: true }]));
  const court = {
    turnNow: TURN, truces: {}, people: Object.fromEntries(Object.values(lords).map((l) => [l.id, l])),
    lordOfHouse: (pid) => lords[pid], opinion: () => 0, boundTo: () => [], saveCourt() {},
    truce(a, b) {
      const k = [a, b].sort().join(":");
      if ((this.truces[k] ?? 0) > this.turnNow) return true;
      const [pa, pb] = [a, b].map((id) => this.people[id]?.playerId);
      return pa != null && pb != null && (this.truces[`h:${Math.min(pa, pb)}:${Math.max(pa, pb)}`] ?? 0) > this.turnNow;
    },
    schemes: [], wars: [], scheme(x) { this.schemes.push(x); }, onWar(pair) { this.wars.push(pair); },
  };
  if (truce12) court.truces["h:1:2"] = TURN + 16;
  for (const p of players) p.cities = cities.filter((c) => c.owner === p.id).length;  // Freeciv's count, as /world players carry it
  const world = { turn: TURN, players, cities, units: [] };
  const meta = { wars: [], alliances: {}, battles: [], supply: {}, captains: {} };
  const favour = { 1: 20, 2: 20, 4: 20, 5: 20 };
  const records = [];
  return { world, meta, court, detail: () => detail, favourOf: (pid) => favour[pid] ?? 50, favour, rows, records, record: (e) => records.push(e) };
}

// --- 1. stance ----------------------------------------------------------------------------------------------------
{
  check(Stance.stance(realm(), 1, 2) === "war", "Freeciv war is war");
  check(Stance.stance(realm({ truce12: true }), 1, 2) === "truce", "a court truce over Freeciv's war is a truce");
  check(!Stance.atWar(realm({ truce12: true }), 1, 2), "a truce is not at war");
  check(Stance.stance(realm({ war12: false, armistice12: true }), 1, 2) === "truce", "Freeciv's armistice is a truce");
  check(Stance.stance(realm({ war12: false }), 1, 2) === "peace", "no war, no truce: peace");
  const warm = realm({ war12: false, crownWar1: true });
  warm.favour[1] = 60;
  check(Stance.stance(warm, 0, 1) === "peace", "the crown's old diplomacy with a warm house is not war");
  warm.favour[1] = 10;
  check(Stance.stance(warm, 0, 1) === "war", "the crown's Freeciv war with a cold house is war");
  warm.favour[1] = 60;
  warm.meta.wars = [{ house: 1 }];
  check(Stance.stance(warm, 0, 1) === "war", "a war the King declared is war, however warm the house");
  const sw = realm({ war12: false });
  sw.meta.alliances[2] = TURN + 4;
  check(Stance.stance(sw, 0, 2) === "allied" && Stance.stance(sw, 2, 0) === "allied", "a house sworn to the crown is allied, both ways");
  const br = realm({ truce12: true });
  check(Stance.endTruce(br, 1, 2) && Stance.stance(br, 1, 2) === "war", "a declared war breaks the truce (endTruce)");
  check(Stance.engineWar(realm({ truce12: true }), 1, 2), "engineWar still reads Freeciv's raw record under a truce");
  const t = Stance.table(realm({ truce12: true }));
  check(t[1][2] === "truce" && t[2][1] === "truce", "the stance table is symmetric");
}

// --- 2. every caller under a truce: not at war ---------------------------------------------------------------------
for (const truce12 of [false, true]) {
  const tag = truce12 ? "under a truce" : "at war";
  const atWar = !truce12;
  // Town atWar (view.js townStates).
  {
    const r = realm({ truce12 });
    View.townStates({ ...r, scenes: [], besiegers: () => [] });
    const c = r.world.cities.find((x) => x.id === 11);
    check(c.atWar === atWar, `town atWar ${tag}`);
    check(c.states.includes("war") === atWar, `town states carry war ${tag}`);
  }
  // War-join chance and the sides (war.js joinChance, sides, crownFoe).
  {
    const r = realm({ truce12 });
    const j = War.joinChance(r, 2, { house: 1 });
    const base = War.joinChance(realm({ war12: false }), 2, { house: 1 });
    check((j.chance > base.chance) === atWar, `war-join odds count the war only when not under truce (${tag})`);
    // At cooling favour the house never leans to the foe, so its lean to the crown shows the war's weight alone.
    const warmish = (x) => { x.favour[2] = 30; return x; };
    const side = War.sides(warmish(realm({ truce12 })), 1).find((x) => x.pid === 2);
    const sideBase = War.sides(warmish(realm({ war12: false })), 1).find((x) => x.pid === 2);
    check((side.chance > sideBase.chance) === atWar, `war sides weigh the war only when not under truce (${tag}: ${side.chance} vs ${sideBase.chance})`);
    const cr = realm({ war12: false, crownWar1: true });
    if (truce12) cr.court.truces["h:0:1"] = TURN + 16;
    check(War.crownFoe(cr, 1) === atWar, `crownFoe ${tag}`);
  }
  // The reign's goal and ambitions (reign.js goalNow, AMBITIONS endwar).
  {
    const r = realm({ truce12 });
    check((Reign.goalNow(r).fighting > 0) === atWar, `goal's fighting count ${tag}`);
    const endwar = Reign.AMBITIONS.find((a) => a.key === "endwar");
    check((endwar.draw(r) != null) === atWar, `ambition "end the war" drawn only when at war (${tag})`);
  }
  // The coalition (coalition.js): a house under truce with the blob does not join the league against it.
  {
    const r = realm({ truce12, war12: false });
    if (truce12) r.court.truces["h:1:2"] = TURN + 16;
    Coalition.season({ ...r, shiftFavour() {} }, TURN);
    const members = r.meta.coalition?.members ?? [];
    check(members.includes(2) === atWar, `league member under truce with the blob stays out (${tag})`);
    check(r.court.wars.some(([m, foe]) => m === 2 && foe === 1) === atWar, `no war written for a truced house (${tag})`);
  }
  // A host's foe (hosts.js foeOf): a truced house's men near the King's host are not its foe.
  {
    const r = realm({ war12: false, crownWar1: true });
    r.favour[1] = 10;
    if (truce12) r.court.truces["h:0:1"] = TURN + 16;
    r.world.units = [{ id: 1, owner: 0, type: "Pikemen", x: 5, y: 5, hp: 10 }, { id: 2, owner: 1, type: "Pikemen", x: 6, y: 5, hp: 10 }];
    check((Hosts.foeOf(r, [r.world.units[0]], 0) != null) === atWar, `a host's foe ${tag}`);
  }
}

// --- 3. one morale, one rout rule, one word --------------------------------------------------------------------------
{
  const M = Hosts.HOSTS.morale;
  const r = realm({ war12: false, crownWar1: true });
  r.favour[1] = 10;
  const pike = (id, owner, x, hp = 10) => ({ id, owner, type: "Pikemen", x, y: 0, hp });
  // A fresh host with no foe in sight.
  const fresh = Hosts.morale(r, { owner: 0, units: [pike(1, 0, 50), pike(2, 0, 50)] });
  check(fresh.morale === 1 && fresh.heart === 1, "a fresh, fed host with no foe: morale 1, heart 1");
  check(Hosts.moraleWord(fresh.morale) === "eager", "its word is eager");
  // A bloodied, starving host that outnumbers its foe four to one: no longer fights at full heart.
  const ours = [1, 2, 3, 4].map((i) => pike(i, 0, 50, 5));
  for (const u of ours) r.meta.supply[u.id] = 0;
  const foe = { owner: 1, units: [pike(9, 1, 51)] };
  const weak = Hosts.morale(r, { owner: 0, units: ours }, foe);
  check(weak.condition === 0.25, `bloodied and starving: condition 0.25 (${weak.condition})`);
  check(weak.odds > 1, `outnumbering: odds above 1 (${weak.odds})`);
  check(weak.morale < 1 && weak.heart < 1, `it no longer fights at full heart (morale ${weak.morale}, heart ${weak.heart})`);
  check(weak.heart === Math.max(M.least, Math.min(M.most, weak.condition * weak.odds)) || Math.abs(weak.heart - Math.max(M.least, Math.min(M.most, weak.condition * weak.odds))) < 0.011, "heart is the same product, held least..most");
  // The rout rule and the word agree: under rout.morale is breaking, and routs.
  for (const m of [0.1, 0.29, 0.3, 0.5, 0.9]) {
    check(Hosts.routs({ morale: m }) === (m < M.rout.morale), `routs at morale ${m}`);
    check((Hosts.moraleWord(m) === M.words.at(-1)[1]) === (m < M.words.at(-2)[0]), `word at morale ${m}`);
  }
  check(M.rout.morale === M.words.at(-2)[0], "rout threshold is where the word turns to breaking");
  check(Hosts.routs({ morale: 0.9, men: 1000, lost: 500 }), "a side that lost the rout share routs, whatever its heart");
  check(!Hosts.routs({ morale: 0.9, men: 1000, lost: 400 }), "a side under the rout share and in heart stands");
  // The host card (hosts.js list): its word and routing from its morale.
  r.world.units = [...ours, pike(9, 1, 51)];
  const host = Hosts.list(r).find((h) => h.units.includes(1));
  check(host && host.moraleWord === Hosts.moraleWord(host.morale) && host.routing === Hosts.routs({ morale: host.morale }), "host card: word and routing read its morale");
  check(host && host.morale === weak.morale && host.heart === weak.heart, `host card's morale is the one morale (${host?.morale} vs ${weak.morale})`);
  // The battle (battles.js fields, card): the field's numbers are the same morale, and its sides rout by the same rule.
  const f = Battles.fields(r.world, { x: 51, y: 0, owner: 1, unit: "Pikemen" }, r.meta);
  check(Array.isArray(f.morale) && f.morale.length === 2 && Array.isArray(f.heart) && Array.isArray(f.routing), "battle fields carry morale, heart, routing");
  check(f.routAt.morale === M.rout.morale && f.routAt.share === M.rout.share, "battle fields carry the rout thresholds");
  const beatenUnits = r.world.units.filter((u) => u.owner === 1);
  const wonUnits = r.world.units.filter((u) => u.owner === 0);
  const expect = Hosts.morale({ world: r.world, meta: r.meta }, { owner: 0, units: wonUnits }, { owner: 1, units: beatenUnits });
  check(f.morale[1] === expect.morale && f.heart[1] === expect.heart, `the victor's field morale is the host card's (${f.morale[1]} vs ${expect.morale})`);
  const card = Battles.card(r.meta, r.world, f, TURN, 0);
  check(card.sides.every((s) => s.routing === Hosts.routs(s)), "battle card sides rout by the one rule");
  // Fight to the death (Mac 2026-11-17, restated 2026-12-05): routing is only the card's word ("breaking"); the field
  // (realm army_field.gd) never acts on it while realm/data/battle.json field.rout.enabled is false.
  const battleJson = JSON.parse(readFileSync(new URL("../../realm/data/battle.json", import.meta.url), "utf8"));
  check(battleJson.field?.rout?.enabled === false, "no field rout: realm battle.json field.rout.enabled is false");
  check(Hosts.routs({ morale: 0.1 }) && Hosts.moraleWord(0.1) === M.words.at(-1)[1], `a routing host is only a word on the card (${Hosts.moraleWord(0.1)})`);
  const fieldSrc = readFileSync(new URL("../../realm/scripts/army_field.gd", import.meta.url), "utf8");
  const gated = ["_rout_check", "_rout", "_rout_in", "_flee"].every((fn) => new RegExp(`func ${fn}\\([^\\n]*\\n(?:\\t[^\\n]*\\n){0,2}?\\t[^\\n]*rout_enabled\\(\\)`).test(fieldSrc));
  check(gated, "no field rout: every rout step in army_field.gd (_rout_check, _rout, _rout_in, _flee) is gated on rout_enabled()");
}

// --- 4. town state, decided once -------------------------------------------------------------------------------------
{
  const order = View.TOWN_STATES;
  const ts = (flags) => View.townState(flags);
  check(ts({ riot: true, hunger: true, feast: true }).state === "riot", "riot outweighs hunger");
  check(!ts({ riot: true, hunger: true, feast: true }).states.includes("feast"), "no feast in a rioting, starving town");
  check(ts({ sacked: true, riot: true }).state === "sacked", "a sack outweighs a riot");
  check(ts({ hunger: true, plague: true, war: true }).state === "hunger", "hunger outweighs plague and war");
  check(ts({ plague: true, siege: true, war: true }).state === "plague", "plague outweighs a siege");
  check(ts({ siege: true, war: true }).state === "siege", "a siege outweighs war");
  check(ts({ war: true, feast: true }).state === "war" && ts({ war: true, feast: true }).states.includes("feast"), "war outweighs a feast, the feast kept as a secondary flag");
  check(ts({ mourning: true, feast: true }).state === "mourning", "mourning outweighs a feast");
  check(ts({ feast: true, dread: true, prosperous: true }).state === "feast", "a feast outweighs dread and good times");
  check(ts({}).state === "calm", "nothing: calm");
  check(order.indexOf("riot") < order.indexOf("hunger") && order.indexOf("hunger") < order.indexOf("plague") && order.indexOf("plague") < order.indexOf("war") && order.indexOf("war") < order.indexOf("feast"), "data order: riot > hunger > plague > war > feast");
  check(View.granaryWord(1, 100) === "empty" && View.granaryWord(20, 100) === "low" && View.granaryWord(50, 100) === "half" && View.granaryWord(90, 100) === "full" && View.granaryWord(null, 100) === null, "granary words by the one cut");
  // On /world's towns: state, states, mood and granaryLow from one decision.
  const r = realm({ war12: false });
  r.detail().cities[11] = { foodStock: 2, hadFamine: true, disorder: true, celebrating: true };
  r.detail().cities[12] = { foodStock: 2, hadFamine: true, celebrating: true };
  r.detail().cities[13] = { foodStock: 30, celebrating: true };
  View.townStates({ ...r, scenes: [], besiegers: () => [] });
  const [a, b, c] = [11, 12, 13].map((id) => r.world.cities.find((x) => x.id === id));
  check(a.state === "riot" && a.mood === "riot", `riot and famine and feast: state riot, mood riot (${a.state}/${a.mood})`);
  check(b.state === "hunger" && b.mood === "hunger" && !b.states.includes("feast"), `famine and feast: state hunger, mood hunger (${b.state}/${b.mood})`);
  check(c.state === "feast" && c.mood === "feast", `a feast alone: state feast (${c.state})`);
  check(a.granaryLow === ["empty", "low"].includes(a.granaryWord) && c.granaryLow === ["empty", "low"].includes(c.granaryWord), "granaryLow is the granary word's low or empty");
  check(typeof a.atWar === "boolean" && "famine" in a && "celebrating" in a && "disorder" in a, "the old fields stay for compatibility");
}

console.log(`${passes} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
