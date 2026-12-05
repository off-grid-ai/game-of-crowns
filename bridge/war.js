// The King's war on a great house (Mac 2026-11-16: "a campaign to eliminate a house, that will attack the smaller
// houses and then try to topple the main house"; CK3's war goal and war score, Total War's campaign against a
// faction's settlements, its capital last). One owner, meta.wars [{house, seat, since, plan, target, ordered, fallen,
// passed, allies, commit, asked, warned, struck, waits, atWarSeen}], one a house the King makes war on: declared by the King's decree (crown.js war), it plans the
// house's towns, its bannermen's outlying and weakest first and its seat last, and each season gives the King's
// hosts the next town through the hosts' own orders (hosts.js besiege; campaigns.js lays and storms the siege, and
// sworn houses send their men with it, campaigns.js startCampaign). Freeciv fights every blow and its AI, at war in
// Freeciv (the one diplomacy writer), fights back; the house's lord answers in kind (characters.js retaliate). It ends
// when the seat falls (the house toppled: the crown holds its towns until the King names a warden, warden.js) or at
// the peace table (peace.js ruled -> ended). /world war. Numbers: data/war.json.
// Nothing here reads server.js: the realm's state and helpers come in as one context (season.js, routes_decree.js).
import fs from "node:fs";
import { crownOf, greatHouses } from "./realm.js";
import { houseFor, cityName } from "./narrator.js";
import { CIVILIAN, sworn as swornOf } from "./campaigns.js";
import { BANDS } from "./favour.js";
import * as Hosts from "./hosts.js";
import * as Lua from "./lua.js";
import * as Peace from "./peace.js";
import * as Coalition from "./coalition.js";
import * as chron from "./chronicles.js";
import * as kingDeeds from "./ledger.js";
import * as Warden from "./warden.js";
import * as Stance from "./stance.js";

export const WAR = JSON.parse(fs.readFileSync(new URL("./data/war.json", import.meta.url), "utf8"));

const cheb = (a, b) => Math.max(Math.abs(a.x - b.x), Math.abs(a.y - b.y));
const short = (p) => houseFor(p ?? {}).name?.replace(/^House /, "") ?? "the house";
const soldiersAt = (world, pid, at) => (world.units ?? []).filter((u) => u.owner === pid && !CIVILIAN.has(u.type) && u.x === at.x && u.y === at.y).length;
// Freeciv's own record of a war, for the diplomacy writes below only (stance.js engineWar): whether Freeciv still
// needs telling. Whether two houses ARE at war is the one stance (stance.js atWar), never this.
const atWarInFreeciv = (ctx, a, b) => Stance.engineWar(ctx, a, b);
// At war with the crown in truth (stance.js: a war the King declared, or Freeciv's war with a house not warm to him,
// a truce never). What upkeep and the houses' sides count.
export const crownFoe = (ctx, pid) => {
  const crown = crownOf(ctx.world);
  if (!crown || pid === crown.id) return false;
  return Stance.atWar(ctx, crown.id, pid);
};

// The King's wars now (several at once, each its own plan, sides and upkeep), and the one on a house, or null.
export const wars = (meta) => meta?.wars ?? [];
export const warOn = (meta, house) => wars(meta).find((w) => w.house === Number(house)) ?? null;
// The war the King's envoy asks a house to join: the latest the house is not already part of, or null.
export const askable = (meta, pid) => [...wars(meta)].reverse().find((w) => w.house !== pid && !(w.allies ?? []).includes(pid)) ?? null;

// The house's towns in the order the King's captains take them: its bannermen's first, the weakest held (fewest
// companies inside) and the farthest from its seat before the rest, its seat last. [city ids].
export function plan(world, house) {
  const towns = (world.cities ?? []).filter((c) => c.owner === house);
  const seat = towns.find((c) => c.capital) ?? null;
  const rest = towns.filter((c) => c !== seat)
    .sort((a, b) => soldiersAt(world, house, a) - soldiersAt(world, house, b) || (seat ? cheb(b, seat) - cheb(a, seat) : 0) || a.id - b.id);
  return [...rest, ...(seat ? [seat] : [])].map((c) => c.id);
}

// The King's chances against the whole house, as his captains put them (campaigns.js marchOdds, with his sworn houses
// and the allies of this war beside him): 0..1, or null for a house the King can't make war on.
export function odds(ctx, house) {
  const { world } = ctx;
  const foe = world?.players?.find((p) => p.id === house);
  if (!foe || houseFor(foe).crown || houseFor(foe).wild || !(world.cities ?? []).some((c) => c.owner === house)) return null;
  const allies = greatHouses(world).filter((p) => p.id !== house && swornOf(ctx, p.id)).map((p) => p.id);
  return ctx.marchOdds?.(house, allies, { turn: (world.turn ?? 0) + 2 }) ?? null;
}

// Whether a house would answer the King's envoy and join the war (data/war.json join): {chance 0..1, warns, why}. A
// house bound to the foe by a pact or a marriage, or whose lord likes the foe's lord (join.friendly), refuses and
// sends the foe word; one sworn to the crown comes all but surely; else its favour, and more if it is already at war
// with the foe. null when there is no war, or the house is the foe, the crown's or the wild's.
export function joinChance(ctx, pid, w = askable(ctx.meta, pid)) {
  const { world, court } = ctx;
  const p = world?.players?.find((q) => q.id === pid);
  if (!w || !p || pid === w.house || houseFor(p).crown || houseFor(p).wild || !(world.cities ?? []).some((c) => c.owner === pid)) return null;
  if ((w.allies ?? []).includes(pid)) return null;
  const J = WAR.join;
  const foe = world.players.find((q) => q.id === w.house);
  const bound = court?.boundTo?.(pid)?.includes(w.house);
  const a = court?.lordOfHouse?.(pid), b = court?.lordOfHouse?.(w.house);
  const liking = a && b ? court.opinion(a.id, b.id) : 0;
  if (bound) return { chance: 0, warns: true, why: `bound to ${short(foe)}` };
  if (liking >= J.friendly) return { chance: 0, warns: true, why: `a friend of ${short(foe)}` };
  if (swornOf(ctx, pid)) return { chance: J.sworn, warns: false, why: "sworn to the crown" };
  const f = ctx.favourOf?.(pid) ?? 50;
  let chance = (f - J.floor) / J.span + (Stance.atWar(ctx, pid, w.house) ? J.atWar : 0) - Math.max(0, liking) * J.likingWeight;
  chance = Math.max(0, Math.min(J.most, chance));
  return { chance, warns: false, why: f >= BANDS.sworn ? "trusts the crown" : f >= BANDS.steady ? "is wary" : "is cold to the crown" };
}

// Where every other great house stands if the King makes war on a house (data/war.json sides; Mac 2026-11-16: "the
// houses take a side, some commit men, some don't, some join the other side"; CK3's call to arms, Diplomacy's
// balancing and bandwagoning). Each: {pid, side "crown"|"foe"|"wait", chance (of the side it leans to), commit
// (share of its companies), why}. A house bound to the foe or a friend of its lord goes with the foe; one sworn to the
// crown comes; the rest weigh their favour, who is likely to win (they want to be on the winning side) and, for the
// foe, how frightened the realm is of the King (coalition.js alarm). The forecast the King sees before he declares
// (view.js warSides) and the roll when he does (declare) are this one reckoning.
export function sides(ctx, house) {
  const { world, meta, court } = ctx;
  const S = WAR.sides, J = WAR.join;
  const foe = world?.players?.find((q) => q.id === house);
  if (!foe) return [];
  const win = odds(ctx, house) ?? 0.5;  // the crown's chance of beating the foe
  const crownId = crownOf(world)?.id;
  const b = court?.lordOfHouse?.(house);
  return greatHouses(world).filter((p) => p.id !== house && !houseFor(p).crown && (world.cities ?? []).some((c) => c.owner === p.id)).map((p) => {
    const a = court?.lordOfHouse?.(p.id);
    const liking = a && b ? court.opinion(a.id, b.id) : 0;
    if (court?.boundTo?.(p.id)?.includes(house)) return { pid: p.id, side: "foe", chance: 1, commit: S.commit.eager, why: `bound to ${short(foe)}` };
    if (liking >= J.friendly) return { pid: p.id, side: "foe", chance: 0.9, commit: S.commit.eager, why: `a friend of ${short(foe)}` };
    if (crownFoe(ctx, p.id)) return { pid: p.id, side: "foe", chance: 0.9, commit: S.commit.eager, why: "already at war with the crown" };
    if (swornOf(ctx, p.id)) return { pid: p.id, side: "crown", chance: J.sworn, commit: S.commit.sworn, why: "sworn to the crown" };
    const f = ctx.favourOf?.(p.id) ?? 50;
    const withKing = Math.max(0, Math.min(J.most, (f - J.floor) / J.span + (Stance.atWar(ctx, p.id, house) ? J.atWar : 0) - Math.max(0, liking) * J.likingWeight + S.bandwagon * (win - 0.5)));
    const against = f < BANDS.cooling ? Math.max(0, Math.min(J.most, S.against + S.bandwagon * (0.5 - win) + (meta?.alarm ?? 0) * S.alarmWeight)) : 0;
    if (against > withKing) return { pid: p.id, side: "foe", chance: against, commit: S.commit.grudging, why: "cold to the crown" };
    return { pid: p.id, side: withKing >= 0.2 ? "crown" : "wait", chance: withKing, commit: withKing >= S.likely ? S.commit.eager : S.commit.grudging, why: f >= BANDS.sworn ? "trusts the crown" : f >= BANDS.steady ? "is wary" : "is cold to the crown" };
  });
}

// The war council (WAR.md step 1; EU4's declare-war screen, CK3's call to arms): everything the King weighs before he
// declares, from the one reckoning of the sides. {odds, sides: [{house, side, likely, why, men}], ours, theirs (the
// companies each camp would field, counting only the likely), towns (the foe's, the seat last), upkeep (what each
// season costs once this war is on, rising with the wars already run), alarm (what it adds, and the league's line)}.
const companies = (world, pid) => (world.units ?? []).filter((u) => u.owner === pid && !CIVILIAN.has(u.type)).length;
export function council(ctx, house) {
  const { world, meta } = ctx;
  const crown = crownOf(world);
  const foe = world?.players?.find((q) => q.id === house);
  if (!crown || !foe) return null;
  const likely = (x) => x.chance >= WAR.sides.likely;
  const all = sides(ctx, house).map((x) => ({ house: short(world.players.find((q) => q.id === x.pid)), side: x.side, likely: likely(x), why: x.why, men: Math.max(x.side === "wait" ? 0 : 1, Math.round(companies(world, x.pid) * x.commit)) }));
  const sum = (side) => all.filter((x) => x.side === side && x.likely).reduce((n, x) => n + x.men, 0);
  const now = upkeepNow(ctx);
  let gold = 0;
  for (let i = 0; i <= now.wars; i++) gold += WAR.upkeep.base * (1 + WAR.upkeep.step * i);
  return { odds: odds(ctx, house), sides: all, ours: companies(world, crown.id) + sum("crown"), theirs: companies(world, house) + sum("foe"),
    towns: plan(world, house).length, upkeep: Math.round(gold), alarm: { adds: Coalition.raiseOf("war"), now: Math.round(meta?.alarm ?? 0), at: Coalition.view(meta).at } };
}

// How long until the King may ask a house again (seasons), 0 when he may.
export function askWait(meta, pid, turn) {
  const at = askable(meta, pid)?.asked?.[pid];
  return at == null ? 0 : Math.max(0, at + WAR.join.again - turn);
}

// The King declares war (routes_decree.js, after crown.js war): the war is kept, Freeciv is told (both ways, its AI
// fights it), every other great house takes its side (sides), and the first town is
// ordered this season.
export function declare(ctx, house) {
  const { world, meta, record } = ctx;
  const crown = crownOf(world);
  const foe = world?.players?.find((p) => p.id === house);
  if (!crown || !foe) return;
  const turn = world.turn ?? 0;
  const order = plan(world, house);
  const seat = (world.cities ?? []).find((c) => c.owner === house && c.capital)?.id ?? order.at(-1) ?? null;
  if (warOn(meta, house)) return;
  const war = { house, seat, since: turn, plan: order, target: null, ordered: null, fallen: [], passed: [], allies: [], commit: {}, asked: {}, warned: [], struck: null, waits: null, atWarSeen: false };
  meta.wars = [...wars(meta), war];
  Stance.endTruce(ctx, crown.id, house);  // a truce with the house is broken by the declaration (stance.js)
  if (!atWarInFreeciv(ctx, crown.id, house)) ctx.diplomacy?.([crown.id, house, 0, "War"]);
  ctx.court?.answerWar?.(house, crown.id, world, turn);  // the foe's lord remembers it
  // Every other great house takes its side now (sides): with the King under oath for the war, with the foe at war
  // with the crown, or it waits. The men each sends: its share of its companies, with each siege (campaigns.js).
  const taken = sides(ctx, house).map((x) => ({ ...x, yes: x.side !== "wait" && Math.random() < x.chance }));
  const joinedKing = taken.filter((x) => x.side === "crown" && x.yes);
  const joinedFoe = taken.filter((x) => x.side === "foe" && x.yes);
  war.allies = joinedKing.map((x) => x.pid);
  war.commit = Object.fromEntries(joinedKing.map((x) => [x.pid, x.commit]));
  war.against = joinedFoe.map((x) => x.pid);  // the houses that took the foe's side
  war.waiting = taken.filter((x) => !x.yes).map((x) => x.pid);
  for (const x of joinedKing) {
    (meta.alliances ??= {})[x.pid] = Math.max(meta.alliances[x.pid] ?? 0, turn + WAR.join.seasons);
    if (!atWarInFreeciv(ctx, x.pid, house)) ctx.diplomacy?.([x.pid, house, 0, "War"]);
  }
  for (const x of joinedFoe) ctx.court?.onWar?.([x.pid, crown.id]);
  const called = joinedFoe.map((x) => x.pid);
  const named = (xs) => xs.map((x) => houseFor(world.players.find((p) => p.id === x.pid) ?? {}).name);
  const waiting = named(taken.filter((x) => !x.yes));
  const towns = order.length;
  record({ turn, kind: "battle", city: seat ?? undefined, attacker: crown.id, defender: house,
    text: `The King declares war on ${houseFor(foe).name}. ${towns} ${towns === 1 ? "town flies" : "towns fly"} its banner; the royal host takes them one by one${seat != null ? `, and ${cityName(seat)} last` : ""}.${joinedKing.length ? ` ${andList(named(joinedKing))} ${joinedKing.length > 1 ? "ride" : "rides"} with the King.` : " No house rides with the King."}${called.length ? ` ${andList(named(joinedFoe))} ${called.length > 1 ? "take" : "takes"} ${short(foe)}'s side against the crown.` : ""}${waiting.length ? ` ${andList(waiting)} ${waiting.length > 1 ? "wait" : "waits"} to see who wins.` : ""}` });
  chron.saveMeta(meta);
  next(ctx, turn, war);
}

// The King's envoy has the house's answer (routes_decree.js, after crown.js join): {house, yes, warns}. Yes: the house
// swears the oath for the war (meta.alliances, so it sends its men with each siege, campaigns.js startCampaign) and
// goes to war with the foe in Freeciv. A friend of the foe refuses and sends it word: the foe's next town is warned
// and raises men (Lua.levy, data/war.json join.warnLevy).
export function joined(ctx, { house, yes, warns, on }) {
  const { world, meta, record } = ctx;
  const w = on != null ? warOn(meta, on) : askable(meta, house);
  if (!w) return;
  const turn = world.turn ?? 0;
  (w.asked ??= {})[house] = turn;
  if (yes) {
    (w.allies ??= []).push(house);
    (meta.alliances ??= {})[house] = Math.max(meta.alliances[house] ?? 0, turn + WAR.join.seasons);
    if (!atWarInFreeciv(ctx, house, w.house)) ctx.diplomacy?.([house, w.house, 0, "War"]);
  } else if (warns) {
    w.warned = [...new Set([...(w.warned ?? []), house])];
    const town = world.cities.find((c) => c.id === (w.target ?? w.plan.find((id) => world.cities.some((c) => c.id === id && c.owner === w.house))));
    if (town) {
      ctx.send(`lua cmd ${Lua.levy(town.id, WAR.join.warnLevy)}`);
      record({ turn, kind: "scheme", city: town.id, text: `${houseFor(world.players.find((p) => p.id === house) ?? {}).name}'s riders reach ${cityName(town.id)} before the King's envoy is home: ${short(world.players.find((p) => p.id === w.house))} knows the crown is seeking friends, and calls more men to its walls.` });
    }
  }
  chron.saveMeta(meta);
}

// The war is over at the peace table (peace.js ruled): said once, kept in the chronicle.
export function ended(ctx, pid) {
  const { world, meta, record } = ctx;
  const w = warOn(meta, pid);
  if (!w) return;
  const foe = world?.players?.find((p) => p.id === w.house);
  const fell = (w.fallen ?? []).map(cityName);
  record({ turn: world?.turn ?? 0, kind: "decree", text: `The war on ${short(foe)} ends at the peace table${fell.length ? `, with ${andList(fell)} taken` : ", and no town taken"}. ${houseFor(foe ?? {}).name} still stands.` });
  meta.wars = wars(meta).filter((x) => x !== w);
  chron.saveMeta(meta);
}

const andList = (xs) => (xs.length > 1 ? `${xs.slice(0, -1).join(", ")} and ${xs.at(-1)}` : xs[0] ?? "");

// What the crown's wars cost this season (data/war.json upkeep): every great house at war with it, each dearer than
// the last, so two wars outrun the season's income. {wars, gold}. Paid each season (season.js), shown on /world.
export function upkeepNow(ctx) {
  const { world } = ctx;
  const crown = crownOf(world);
  if (!crown) return { wars: 0, gold: 0 };
  const n = greatHouses(world).filter((p) => crownFoe(ctx, p.id)).length;
  let gold = 0;
  for (let i = 0; i < n; i++) gold += WAR.upkeep.base * (1 + WAR.upkeep.step * i);
  return { wars: n, gold: Math.round(gold) };
}
export function upkeep(ctx, turn) {
  const { world, meta, record } = ctx;
  const crown = crownOf(world);
  const u = upkeepNow(ctx);
  if (!crown) return;
  ctx.send(`lua cmd ${Lua.warLevy(crown.id, u.wars)}`);  // the soldiers eat more grain while the wars run (lua.js warLevy)
  if (!u.gold) return;
  ctx.send(`lua cmd ${Lua.gold(crown.id, -u.gold)}`);
  if ((meta.upkeepSaid ?? -99) + 4 <= turn) {
    meta.upkeepSaid = turn;
    record({ turn, kind: "decree", text: `The crown's ${u.wars === 1 ? "war costs" : `${u.wars} wars cost`} ${(u.gold * 100).toLocaleString("en-GB")} crowns a season in iron and wages, and every soldier eats ${u.wars >= 2 ? "two more measures" : "a further measure"} of grain. The treasury and the granaries feel it.` });
  }
}

// Each season (season.js): towns fallen are told, the seat taken topples the house, a siege that came to nothing is
// passed over for now, the next town is ordered, Freeciv kept at war, and the house strikes back.
export function season(ctx, turn) {
  for (const w of [...wars(ctx.meta)]) seasonOf(ctx, turn, w);
}
function seasonOf(ctx, turn, w) {
  const { world, meta, record } = ctx;
  if (!world) return;
  const crown = crownOf(world);
  const foe = world.players.find((p) => p.id === w.house);
  const theirs = (id) => world.cities.some((c) => c.id === id && c.owner === w.house);
  if (!crown) return;
  // The house has no town left, or its seat is the crown's: toppled.
  const seat = world.cities.find((c) => c.id === w.seat);
  if (!foe || !world.cities.some((c) => c.owner === w.house) || !seat || seat.owner !== w.house) return topple(ctx, turn, w);
  // Freeciv must be at war too: once it has been (the decree's diplomacy goes in at the next sitting), a truce its AI
  // made on its own is broken again; the King's war ends only at his peace table.
  const fighting = atWarInFreeciv(ctx, crown.id, w.house);
  if (fighting) w.atWarSeen = true;
  else if (w.atWarSeen) { ctx.diplomacy?.([crown.id, w.house, 0, "War"]); w.atWarSeen = false; }
  // Towns of the plan the house no longer holds: fallen (to the crown or another), told once, with what comes next.
  for (const id of w.plan) {
    if (theirs(id) || w.fallen.includes(id)) continue;
    w.fallen.push(id);
    const to = world.cities.find((c) => c.id === id);
    const nextId = w.plan.find((x) => theirs(x) && x !== id);
    const who = to && to.owner !== crown.id ? ` to ${houseFor(world.players.find((p) => p.id === to.owner) ?? {}).name}` : "";
    record({ turn, kind: "sack", city: id, attacker: crown.id, defender: w.house,
      text: `The war on ${short(foe)}: ${cityName(id)} has fallen${who}${nextId != null ? `; ${cityName(nextId)} next` : ""}.` });
    if (w.target === id) { w.target = null; w.ordered = null; }
  }
  // The siege of the target came to nothing (lifted, broken, bought off): the captains regroup and try the next town,
  // coming back to this one before the seat.
  if (w.target != null && theirs(w.target) && !besieging(meta, w.target) && w.ordered != null && turn > w.ordered) {
    const was = w.target;
    w.passed = [...new Set([...(w.passed ?? []), was])];
    w.plan = [...w.plan.filter((id) => id !== was && id !== w.seat), was, ...(w.seat != null ? [w.seat] : [])];
    w.target = null; w.ordered = null;
    w.rest = turn + WAR.regroup;
    const nextId = w.plan.find((x) => theirs(x));
    record({ turn, kind: "battle", city: was, attacker: crown.id, defender: w.house,
      text: `The war on ${short(foe)}: the royal host is gone from before ${cityName(was)}, and the town still flies ${short(foe)}'s banner. The captains regroup${nextId != null && nextId !== was ? `; ${cityName(nextId)} next` : ""}.` });
  }
  next(ctx, turn, w);
  camps(ctx, turn, w);
  // The house answers in kind (characters.js retaliate): a raid on the King's nearest town or its own host on it.
  if (w.struck == null ? turn > w.since : turn - w.struck >= WAR.retaliate.every) {
    const hit = ctx.court?.retaliate?.(w.house, world, { send: (l) => ctx.send(`lua cmd ${l}`), crownId: crown.id, R: WAR.retaliate }, turn);
    if (hit) {
      w.struck = turn;
      record({ turn, kind: hit.kind, city: hit.city, attacker: w.house, defender: crown.id, text: hit.text });
    }
  }
  chron.saveMeta(meta);
}

// The camps move while the war runs (data/war.json camps; WAR.md step 8; Diplomacy's bandwagoning and balancing, CK3's
// allies leaving a lost war): an ally gone cold or on the losing side leaves; a house that waits joins the side that is
// ahead, or, with the realm afraid of the King and him ahead, the foe; the foe's allies leave a war it is losing badly.
// At most one house moves a look, so each move is news. Its men follow its oath (meta.alliances, campaigns.js) and
// Freeciv's diplomacy (the one writer, ctx.diplomacy); the camps on /world (view) and so the map's war mode, the
// houses strip and the war banner follow from w.allies, w.against and w.waiting. seasonOf saves the realm after.
export function camps(ctx, turn, w) {
  const { world, meta, record } = ctx;
  const C = WAR.camps;
  if (!C || turn <= w.since || (turn - w.since) % C.every !== 0) return;
  const crown = crownOf(world);
  const foe = world.players.find((p) => p.id === w.house);
  if (!crown || !foe) return;
  const holds = (pid) => (world.cities ?? []).some((c) => c.owner === pid);
  const nameOf = (pid) => houseFor(world.players.find((p) => p.id === pid) ?? {}).name;
  const score = Peace.standing(meta, world, w.house)?.score ?? 0;
  const fav = (pid) => ctx.favourOf?.(pid) ?? 50;
  const roll = (chance) => Math.random() < chance;
  const leaves = (pid, from, why) => {
    w.waiting = [...new Set([...(w.waiting ?? []), pid])];
    ctx.diplomacy?.([pid, from, C.armistice, "Armistice"]);
    record({ turn, kind: "battle", attacker: pid, defender: from, text: why });
  };
  // An ally of the crown, cold to it or on the losing side.
  for (const pid of [...(w.allies ?? [])].filter(holds)) {
    const cold = fav(pid) < C.leaveBelow, losing = score <= -C.losing;
    if (!(cold || losing) || !roll(C.leave)) continue;
    w.allies = w.allies.filter((x) => x !== pid);
    delete (w.commit ?? {})[pid];
    if (meta.alliances) delete meta.alliances[pid];
    leaves(pid, w.house, `${nameOf(pid)} leaves the war on ${short(foe)}: ${losing ? "it will not bleed for a war the crown is losing" : "it has no love left for the crown"}. Its men march home.`);
    return;  // seasonOf saves the realm
  }
  // The foe's allies, when the crown is well ahead.
  for (const pid of [...(w.against ?? [])].filter(holds)) {
    if (score < C.foeQuits || !roll(C.leave)) continue;
    w.against = w.against.filter((x) => x !== pid);
    leaves(pid, crown.id, `${nameOf(pid)} makes its peace with the crown and leaves ${short(foe)} to fight alone.`);
    return;  // seasonOf saves the realm
  }
  // A house that waits: with the side ahead, or against the King when the realm fears him.
  for (const pid of [...(w.waiting ?? [])].filter(holds)) {
    if (pid === crown.id || pid === w.house) continue;
    const afraid = (meta.alarm ?? 0) >= C.alarmAt && score >= C.ahead && fav(pid) < BANDS.cooling;
    if (afraid && roll(C.balance)) {
      w.waiting = w.waiting.filter((x) => x !== pid);
      w.against = [...new Set([...(w.against ?? []), pid])];
      ctx.court?.onWar?.([pid, crown.id]);
      record({ turn, kind: "battle", attacker: pid, defender: crown.id, text: `${nameOf(pid)} will not watch the crown swallow ${short(foe)}: it takes ${short(foe)}'s side.` });
      return;  // seasonOf saves the realm
    }
    if (score >= C.ahead && fav(pid) >= C.joinFloor && roll(C.bandwagon)) {
      w.waiting = w.waiting.filter((x) => x !== pid);
      (w.allies ??= []).push(pid);
      (w.commit ??= {})[pid] = WAR.sides.commit.grudging;
      (meta.alliances ??= {})[pid] = Math.max(meta.alliances[pid] ?? 0, turn + WAR.join.seasons);
      if (!atWarInFreeciv(ctx, pid, w.house)) ctx.diplomacy?.([pid, w.house, 0, "War"]);
      record({ turn, kind: "battle", attacker: pid, defender: w.house, text: `${nameOf(pid)} sees which way the war goes and rides with the King against ${short(foe)}.` });
      return;  // seasonOf saves the realm
    }
    if (score <= -C.ahead && roll(C.bandwagon)) {
      w.waiting = w.waiting.filter((x) => x !== pid);
      w.against = [...new Set([...(w.against ?? []), pid])];
      ctx.court?.onWar?.([pid, crown.id]);
      record({ turn, kind: "battle", attacker: pid, defender: crown.id, text: `${nameOf(pid)} sees the crown falter and takes ${short(foe)}'s side.` });
      return;  // seasonOf saves the realm
    }
  }
}

const besieging = (meta, city) => (meta.campaigns ?? []).some((c) => c.city === city) || (meta.hostOrders ?? []).some((o) => o.kind === "march" && o.siege && o.city === city);

// The next town given to a host: the first of the plan the house still holds, unless a siege of it is on or the
// captains regroup. The King's biggest host standing at ease (no march, no siege) goes; standing in his seat, it
// leaves half there (hosts.js split). With none fit to march (data/war.json minCompanies), said once until one is.
function next(ctx, turn, w) {
  const { world, meta, record } = ctx;
  if (!w || (w.rest ?? -1) > turn) return;
  const target = w.target != null && world.cities.some((c) => c.id === w.target && c.owner === w.house) ? w.target : w.plan.find((id) => world.cities.some((c) => c.id === id && c.owner === w.house));
  if (target == null) return;
  if (besieging(meta, target)) { w.target = target; w.ordered ??= turn; return; }
  const foe = world.players.find((p) => p.id === w.house);
  const hctx = { world, meta, sworn: ctx.sworn, crownSeat: ctx.crownSeat, send: ctx.send, record, besiege: (c) => ctx.startCampaign?.(c), detail: ctx.detail?.() };
  const seat = ctx.crownSeat?.();
  const idle = (h) => (!h.order || (h.order.kind === "hold" && !(meta.hostOrders ?? []).some((o) => o.units.includes(h.id) && o.siege != null))) && !h.aboard && Hosts.ordersLeft(hctx, h.id) > 0;
  let host = Hosts.list(hctx).filter(idle).filter((h) => h.companies >= WAR.minCompanies)[0] ?? null;
  if (host && seat && host.at?.id === seat.id && host.companies >= 2 * WAR.minCompanies) {
    const [code] = Hosts.order(hctx, { host: host.id, order: "split" });
    if (code === 200) host = Hosts.list(hctx).filter(idle).find((h) => h.at?.id === seat.id && h.id !== host.id && h.companies >= WAR.minCompanies) ?? null;
  }
  if (!host) {
    if (w.waits !== target) {
      w.waits = target;
      record({ turn, kind: "decree", city: target, text: `The war on ${short(foe)} waits before ${cityName(target)}: the crown has no host fit to march. Raise a levy or call the banners.` });
    }
    return;
  }
  const [code, out] = Hosts.order(hctx, { host: host.id, order: "besiege", city: target, declared: true });
  if (code !== 200) return;
  w.target = target; w.ordered = turn; w.waits = null;
  record({ turn, kind: "decree", city: target, attacker: crownOf(world)?.id, defender: w.house,
    text: `The war on ${short(foe)}: ${cityName(target)} next. ${out.text}` });
}

// The seat has fallen, or the house holds nothing: the house is toppled. Its towns left pass to the crown (Freeciv's
// transfer) to hold until the King names a warden for its land, and its lord kneels for his fate (warden.js raise;
// Mac 2026-11-17: a conquered house's land always goes to a minor house as warden, never kept by the crown).
function topple(ctx, turn, w) {
  const { world, meta, record, send } = ctx;
  const crown = crownOf(world);
  const foe = world.players.find((p) => p.id === w.house);
  const left = world.cities.filter((c) => c.owner === w.house);
  const seatNow = world.cities.find((c) => c.id === w.seat && c.owner !== w.house) ?? null;
  for (const c of left) send(`lua cmd ${Lua.transferCity(c.id, crown.id)}`);
  const fell = [...(w.fallen ?? []), ...left.map((c) => c.id)];
  Warden.raise(ctx, w, fell.filter((id) => world.cities.some((c) => c.id === id && (c.owner === crown.id || left.includes(c)))), turn);
  record({ turn, kind: "sack", city: w.seat ?? undefined, attacker: crown.id, defender: w.house,
    text: `${houseFor(foe ?? {}).name} is toppled: ${seatNow ? `${cityName(w.seat)}, its seat, is ${seatNow.owner === crown.id ? "the crown's" : houseFor(world.players.find((p) => p.id === seatNow.owner) ?? {}).name + "'s"}` : w.seat != null ? `${cityName(w.seat)}, its seat, is no more` : "it holds no town"}${left.length ? `, and ${andList(left.map((c) => cityName(c.id)))} ${left.length > 1 ? "open their gates" : "opens its gates"} to the King` : ""}. Its lord kneels, and its lands wait for a warden of the King's choosing. ${fell.length} ${fell.length === 1 ? "town" : "towns"} taken in ${Math.max(1, turn - w.since)} ${turn - w.since === 1 ? "season" : "seasons"}.` });
  ctx.deed?.(kingDeeds.tagsFor("realm", "sack"), { act: false, place: w.seat != null ? cityName(w.seat) : "" });
  meta.wars = wars(meta).filter((x) => x !== w);
  chron.saveMeta(meta);
}

// For /world kingWars: the King's wars in the view's terms. [{house, name, since, next, nextName, fallen, allies,
// against, waiting, seat, seatName}].
export function view(meta, world) {
  if (!world) return [];
  const crownId = crownOf(world)?.id ?? null;
  return wars(meta).map((w) => {
    const foe = world.players.find((p) => p.id === w.house);
    const nextId = w.target ?? w.plan.find((id) => world.cities.some((c) => c.id === id && c.owner === w.house)) ?? null;
    return { house: w.house, name: houseFor(foe ?? {}).name ?? "", since: w.since, towns: (w.plan ?? []).length, next: nextId, nextName: nextId != null ? cityName(nextId) : null,
      fallen: (w.fallen ?? []).map((id) => cityName(id)), allies: w.allies ?? [], against: w.against ?? [], waiting: w.waiting ?? [], seat: w.seat, seatName: w.seat != null ? cityName(w.seat) : null,
      // The two camps as they fell (the map's war mode and the houses strip paint by them; docs/WAR.md) and how it
      // stands (peace.js standing: towns taken and lost, the score that sets the peace terms).
      camps: { crown: [crownId, ...(w.allies ?? [])].filter((x) => x != null), foe: [w.house, ...(w.against ?? [])], waiting: w.waiting ?? [] },
      standing: Peace.standing(meta, world, w.house) };
  });
}
