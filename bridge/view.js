// What the bridge shows the game: the /world response (worldView), and the
// towns' states (townStates) and their uproar news (uproar), set at each
// snapshot. Nothing here reads server.js: the realm's state and the bridge's
// own helpers come in as one context argument, built fresh by server.js on
// each call (server.js keeps wrappers of the same names).

import { crownOf, northTowns } from "./realm.js";
import * as Contagion from "./contagion.js";
import * as Prices from "./prices.js";
import * as Risings from "./risings.js";
import * as Households from "./households.js";
import * as War from "./war.js";
import { houseFor, cityName, HOUSES } from "./narrator.js";
import { BUILD_COST, granarySize } from "./rules.js";
import { menOf, SHIPS } from "./hosts.js";
import { DECREES, TITHE_HIGH } from "./crown.js";
import { powerOf } from "./power.js";
import { shortOf, titheWait } from "./treasury.js";
import { BANDS, band, word, isLoyal } from "./favour.js";
import { calendar } from "./calendar.js";
import { readJson } from "./chronicles.js";
import * as names from "./names.js";
import { situation, scarLine } from "./situation.js";
import * as Stance from "./stance.js";
import { load } from "./data.js";

// Lords whose first names were borrowed from A Song of Ice and Fire, renamed
// in realm.serv; realms begun before then still carry the old names in their
// saved game, so they are shown by the new ones.
const RENAMED = {
  "Lady Olenna Thornvale": "Lady Isolde Thornvale",
  "Lord Robb Stormhold": "Lord Rhys Stormhold",
  "Princess Arianne Sunspire": "Princess Ximena Sunspire",
  "Lord Jon Highfell": "Lord Declan Highfell",
};

// The realm as the view sees it (GET /world): the bridge's world with each
// house, town and unit filled in from the save, the crown, the threat and the
// rest. counsel() reads the same, once a season and after the King acts
// (refreshCounsel), never on every poll.
export function worldView(ctx) {
  const { world, meta, history, court, stakes, turnSeconds, counselNow, scenes, effects, favourWhy, favourPast, lastSeason, detail, favourOf, marchOdds, greatHouses, sworn, priceOf, seasonsLeft, crownOf, crownSeat, reignInfo, storyNow, marksNow, goalNow, CIVILIAN, TURNING, GOAL_FAVOUR, soulsOf } = ctx;
  const d = detail();
  // Each house's head by the one name the court knows them by (gameplay review #10: one lady had three
  // names, Freeciv's leader on /world, another on her court card, a third in the counsel); the title
  // (Lord, Lady, Princess) stays Freeciv's.
  const headOf = (p) => {
    const l = court?.lordOfHouse(p.id);
    const was = RENAMED[p.name] ?? p.name;
    if (!l?.name) return was;
    // The title by the head's own sex (a fresh reign may seat a lady where Freeciv has a lord); a prince stays a prince.
    const royal = /^(Prince|Princess)\b/.test(was);
    return `${l.gender === "female" ? (royal ? "Princess" : "Lady") : royal ? "Prince" : "Lord"} ${l.name}`;
  };
  const players = world.players.map((p) => ({ ...p, name: houseFor(p).crown || houseFor(p).wild ? RENAMED[p.name] ?? p.name : headOf(p), house: houseFor(p), atWarWith: d?.players[p.id]?.atWarWith ?? [] }));
  const cities = world.cities.map((c) => {
    const x = d?.cities[c.id];
    // The lesser family seated here (a bannerman), whose banner the town flies.
    const holder = court?.lordOfTown(c.id);
    const family = holder?.rank === "bannerman" ? holder.surname ?? null : null;
    // A town is shown by its realm name only: Freeciv's own (its nations' stock lists: Lyon, Dundee) never leaves the
    // bridge, so a town Freeciv founds mid-reign is named like the rest (narrator.js cityName).
    if (!x) return { ...c, name: cityName(c.id), title: cityName(c.id), family };
    const cost = BUILD_COST[x.building] ?? 0;
    return {
      ...c, name: cityName(c.id), title: cityName(c.id), family,
      building: x.building, buildingKind: x.buildingKind,
      progress: cost ? Math.min(1, x.shieldStock / cost) : 0,
      ...(!houseFor(world.players.find((p) => p.id === c.owner)).crown && !houseFor(world.players.find((p) => p.id === c.owner)).wild && world.players.some((p) => p.id === c.owner) ? { odds: Math.round(marchOdds(c.owner, greatHouses().filter((p) => p.id !== c.owner && sworn(p.id)).map((p) => p.id), { extra: 8, turn: (world?.turn ?? 0) + 2 }) * 100) / 100 } : {}),
      // The King's own works under way show as the town's building site, rising season by season.
      ...(meta.works?.[c.id] && houseFor(world.players.find((p) => p.id === c.owner)).crown ? { building: meta.works[c.id].building, buildingKind: "Building", royal: true,
        // In twentieths: read off the clock to the millisecond, the towns record changed on every poll, so the game's
        // change-keyed syncs (towns, land use, units, scenes, the map's labels) ran every second (audit 2026-12-05).
        progress: Math.floor(20 * Math.min(0.99, (meta.works[c.id].seasons - meta.works[c.id].left + Math.min(1, (Date.now() - meta.works[c.id].since) / (turnSeconds * 1000))) / meta.works[c.id].seasons)) / 20, worksLeft: meta.works[c.id].left } : {}),
      // A film's staged work (test reigns only, /test/stage).
      ...(meta.stage?.[c.id] ?? {}),
      // The royal host before this town: seasons until it falls or holds.
      ...((() => { const s = (meta.campaigns ?? []).find((k) => k.city === c.id); return s ? { siegeLeft: Math.max(1, 2 + (s.extra ?? 0) - ((world?.turn ?? s.turn) - s.turn)) } : {}; })()),
    };
  });
  const units = world.units.map((u) => {
    const x = d?.units[u.id];
    // A test reign's staged soldiers (/test/stage soldiers) over the save's own.
    const w = x ? { ...u, hp: x.hp, activity: x.activity, goto: x.goto, home: x.home, ...(meta?.stageUnits?.[u.id] ?? {}) } : u;
    return { ...w, men: menOf(w) };  // the company's men by its kind and health (hosts.js): every host's strength sums them
  });
  const last = history[history.length - 1];
  const crownP = players.find((p) => p.house.crown);
  const crown = { treasury: crownP?.gold ?? 0, tithe: meta.tithe, titheWait: titheWait(meta, world.turn ?? 0), titheHigh: TITHE_HIGH, decrees: Object.fromEntries(Object.entries(DECREES).map(([k, v]) => { const cost = priceOf(k); const short = shortOf(crownP?.gold ?? 0, cost); return [k, { ...v, cost, wait: seasonsLeft(k === "feast" ? "feast:court" : k), ...(short ? { short } : {}) }]; })), favourWait: Object.fromEntries(world.players.map((p) => [p.id, seasonsLeft(`favour:${p.id}`)]).filter(([, n]) => n > 0)), perSeason: lastSeason.net, threat: meta.director?.threat ?? null };
  for (const p of players) {
    p.favour = p.house.wild || p.house.crown ? null : favourOf(p.id);
    p.favourWhy = favourWhy[p.id] ?? [];
    p.sworn = sworn(p.id) ? meta.alliances[p.id] : null;  // until what turn the house is sworn to the crown
    p.besieged = (meta.campaigns ?? []).filter((x) => x.house === p.id).map((x) => x.city);
    // The King's war (war.js): his chances against the whole house while he is at war with none, and, while he is, each
    // other house's answer to his envoy {chance, warns, why, wait} (the town card's war rows).
    const warOnIt = War.warOn(meta, p.id);
    p.warOdds = warOnIt || p.house.crown || p.house.wild ? null : War.odds(ctx, p.id);
    p.warCouncil = p.warOdds == null ? null : War.council(ctx, p.id);  // the war council: sides, men, upkeep, alarm (war.js council)
    const askWar = War.askable(meta, p.id);  // the war the King's envoy would ask it into
    p.joinWar = askWar && !p.house.crown && !p.house.wild ? ((a) => (a ? { ...a, on: houseFor(world.players.find((q) => q.id === askWar.house) ?? {}).name, wait: War.askWait(meta, p.id, world.turn ?? 0) } : null))(War.joinChance(ctx, p.id)) : null;
    // Whom the house is at odds with, by name, and with whom it keeps a truce: the one stance (stance.js), so a truce
    // the King commanded, the crown's old diplomacy with a house warm to it and a pretender on the march read here as
    // everywhere else. stance: {other player id: "war" | "truce" | "peace" | "allied"} for every other player.
    p.stance = Object.fromEntries(players.filter((q) => q.id !== p.id).map((q) => [q.id, Stance.stance(ctx, p.id, q.id)]));
    const named = (q) => q.house.crown ? "the Crown" : q.house.name.replace(/^House /, "");
    const others = players.filter((q) => q.id !== p.id && !q.house.wild);
    p.wars = others.filter((q) => p.stance[q.id] === "war").map(named);
    p.truces = others.filter((q) => p.stance[q.id] === "truce").map(named);
    // How far favour has moved in the last year (four seasons), shown beside it.
    const yearAgo = favourPast[(world?.turn ?? 0) - 4];
    p.favourTrend = p.favour == null || !yearAgo || yearAgo[p.id] == null ? 0 : Math.round(p.favour - yearAgo[p.id]);
    // How far the house has turned against the King (0-1): full, its ultimatum comes.
    p.turning = Math.min(1, (meta.turning?.[p.id]?.seasons ?? 0) / TURNING);
    // Where the house stands with the King, in one word (the goal's bar and the banners' 35).
    p.band = p.favour == null ? null : band(p.favour);  // loyal, sworn, steady, cooling or angry (favour.js, data/favour.json)
    p.word = p.favour == null ? null : word(p.favour);  // that band's word (Loyal, Sworn, Content, Cold, Angry): the realm shows this, never its own mapping
    // Its last season's gold by source, as Freeciv's books say (treasury.js income): towns, mines, tithe, court, dealings.
    p.income = meta.income?.[p.id] ?? null;
  }
  // Each house's measures as the ledger keeps them (one reckoning, recordTurn).
  // The Crown's own row reads like the houses' (the ledger keeps only theirs).
  const own = (p) => {
    const mine = world.cities.filter((c) => c.owner === p.id);
    return { towns: mine.length, pop: mine.reduce((t, c) => t + c.size, 0), souls: mine.reduce((t, c) => t + soulsOf(c.size), 0), gold: p.gold, armies: p.units, grain: mine.reduce((t, c) => t + (d?.cities[c.id]?.foodStock ?? 0), 0) };
  };
  for (const p of players) p.measures = last?.houses?.[p.house.name] ?? (p.house.crown ? own(p) : null);
  // A house's power (power.js) and how it has moved over the ledger's last year: the houses strip's number and
  // "who is rising" (Crusader Kings III's realm strength), measured among the great houses.
  const yearBack = history[Math.max(0, history.length - 5)];
  const peers = players.filter((p) => !p.house.crown && !p.house.wild);
  const now = powerOf(peers.map((p) => p.measures));
  const then = powerOf(peers.map((p) => yearBack?.houses?.[p.house.name] ?? null));
  for (const p of players) {
    p.power = now(p.measures);
    const was = then(yearBack?.houses?.[p.house.name] ?? null);
    p.powerTrend = was > 0 ? Math.round((p.power - was) / was * 100) : 0;  // percent over the year
  }

  const usurper = stakes?.s.usurper.stage ?? "none";
  const u = stakes?.s.usurper;
  // The odds at Kingsmere: fighting companies of the pretender and of the crown
  // within a few leagues of the walls (200 men to a company, as the table counts).
  const seatNow = stakes?.s.seat;
  const fighting = (pid) => seatNow ? (world?.units ?? []).filter((x) => x.owner === pid && !CIVILIAN.has(x.type) && Math.hypot(x.x - seatNow.x, x.y - seatNow.y) <= 6).length : 0;
  const crownId = players.find((p) => p.house.crown)?.id;
  // The dead: which northern town they strike, how many came, and when the next comes.
  const nn = stakes?.s.north ?? {};
  const northTown = northTowns(world)[0];
  const dead = { town: northTown ? cityName(northTown.id) : null, owner: northTown?.owner ?? null,
    last: (3 + (nn.waves ?? 0) * 2) * 200, next: (3 + ((nn.waves ?? 0) + 1) * 2) * 200, in: nn.nextAt ? Math.max(0, nn.nextAt - (world?.turn ?? 0)) : null };
  const threat = { usurper, north: (stakes?.s.north.waves ?? 0), dead, pretender: u?.house ?? null, since: u?.since ?? 0, turn: world?.turn ?? 0,
    // The King's side is his whole host: the garrisons defend Kingsmere too.
    ended: u?.ended && !u.ended.settled && (world?.turn ?? 0) - u.ended.turn <= 8 ? u.ended.house : null,
    theirs: u?.house != null ? fighting(u.house) : 0, ours: crownId != null ? (world?.units ?? []).filter((x) => x.owner === crownId && !CIVILIAN.has(x.type)).length : 0 };
return { ...world, spentSeams: meta.spentSeams ?? [], players, cities, units, turnSeconds, bands: BANDS, civilian: [...CIVILIAN], ships: [...SHIPS], crownId: crownOf()?.id ?? null, seatId: crownSeat()?.id ?? null, reign: reignInfo(), story: storyNow(), date: calendar(world.turn), threat, counsel: counselNow, sitting: meta.court?.sitting ?? null, fallen: Object.values(HOUSES).filter((h) => !h.crown && !h.wild && !world.players.some((p) => houseFor(p).key === h.key && (world.cities.some((c) => c.owner === p.id) || (world.units ?? []).some((u) => u.owner === p.id)))).map((h) => ({ ...h, name: names.shown(h.name) })), effects: effects.slice(-10), peace: last?.peace ?? 1, prosperity: last?.pop ?? 0, souls: world.cities.reduce((t, c) => t + soulsOf(c.size), 0), crown, owners: d?.owners ?? [], worked: d?.worked ?? [], tilled: d?.tilled ?? [], scenes: scenes.filter((x) => Date.now() - x.at < 90000), marks: marksNow().map((m) => ({ ...m, seasons: ctx.markSeasons?.[m.kind] ?? null, line: scarLine({ world }, m) })), goal: goalNow(), kingWars: War.view(meta, world), weather: meta.weather ?? null, intrigue: [...(world.intrigue ?? []), ...(meta.stage?.intrigue ?? [])] };
}

// The realm's states, one definition each (SSOT, Mac 2026-11-10): set on each
// town in the bridge's world from Freeciv's own fields, at load, each reckoning
// and on every /world. The court, the deck, the arcs, counsel, the minds and
// the view all read these fields; none works them out again.
const PLAGUE_SEASONS = readJson(new URL("./data/stories.json", import.meta.url)).plagueSeasons;  // a town is still sick this many seasons after plague strikes
const TS = load("townstate", ["crownFull", "order", "joyless", "joy", "mood", "sackSeasons", "granary.empty", "granary.low", "granary.half"]);
export const TOWN_STATES = TS.order;

// The town's stores in one word, by the share of its granary full (data/townstate.json granary): "empty", "low",
// "half" or "full"; null when Freeciv's detail has no stock for it. The one definition of "granary low".
export function granaryWord(food, store) {
  if (food == null || !(store > 0)) return null;
  const r = food / store;
  return r < TS.granary.empty ? "empty" : r < TS.granary.low ? "low" : r < TS.granary.half ? "half" : "full";
}

// The one precedence (data/townstate.json order): from the town's conditions {sacked, riot, hunger, plague, siege,
// war, mourning, feast, dread, prosperous}, its states in order (joy dropped while a joyless one holds) and the first.
export function townState(flags) {
  const joyless = TS.joyless.some((k) => flags[k]);
  const states = TS.order.filter((k) => k !== "calm" && flags[k] && !(joyless && TS.joy.includes(k)));
  return { state: states[0] ?? "calm", states };
}

export function townStates(ctx) {
  const { world, meta, scenes, detail, besiegers, favourOf } = ctx;  // and marksNow, for the situation line
  if (!world?.cities) return;
  const d = detail();
  const turn = world.turn ?? 0;
  for (const c of world.cities) {
    const x = d?.cities?.[c.id];
    const food = x?.foodStock ?? null;
    const store = granarySize(c.size);
    Object.assign(c, {
      food, granary: store,
      famine: Boolean(x?.hadFamine),  // Freeciv's word: the town starved this season
      granaryWord: granaryWord(food, store),  // empty | low | half | full (null: unknown), the one cut (data/townstate.json granary)
      granaryLow: ["empty", "low"].includes(granaryWord(food, store)),
      plagueTurn: x?.plagueTurn ?? null,
      // Freeciv's own illness; and plague in the realm's eyes: that, or the sickness walking the roads (contagion.js).
      freecivPlague: x?.plagueTurn != null && x.plagueTurn >= 0 && turn - x.plagueTurn <= PLAGUE_SEASONS,
      plague: (x?.plagueTurn != null && x.plagueTurn >= 0 && turn - x.plagueTurn <= PLAGUE_SEASONS) || Contagion.sick(meta, c.id),
      // The season the sickness came (the walking plague's, else Freeciv's), for the town's "now" line; no sick share is
      // known (Freeciv's illness isn't read), so none is sent.
      plagueSince: meta?.contagion?.towns?.[c.id]?.since ?? (x?.plagueTurn != null && x.plagueTurn >= 0 && turn - x.plagueTurn <= PLAGUE_SEASONS ? x.plagueTurn : null),
      closed: Contagion.closed(meta, c.id),  // its roads shut against the sickness: no carts (trade.js)
      disorder: Boolean(x?.disorder),
      // Freeciv's rapture, or a feast the King gave there this season or last.
      celebrating: Boolean(c.rapture ?? x?.celebrating) || scenes.some((s) => s.kind === "feast" && s.city === c.id && s.turn >= turn - 1),
      // The royal host before its walls, or an enemy host at them.
      besieged: (meta?.campaigns ?? []).some((k) => k.city === c.id) || besiegers(c).length >= 3,
      // The King's siege starving it out (campaigns.js: no cart goes in or out; hungry once hunger bites the garrison).
      siege: ((k) => k?.starve ? { starve: true, hungry: Boolean(k.hungry), since: k.starveSince ?? k.turn } : null)((meta?.campaigns ?? []).find((k) => k.city === c.id)),
    });
    // The town's house at war with another great house or the crown, wild raiders aside: the one stance (stance.js), so a
    // truce is never war here either.
    const owner = world.players.find((p) => p.id === c.owner);
    const others = world.players.filter((p) => p.id !== c.owner && !houseFor(p).wild).map((p) => p.id);
    c.atWar = Stance.foesOf(ctx, c.owner, others).length > 0;
    // The crown grasps: a heavy tithe weighs on every town but the King's own.
    c.grasping = (meta?.tithe ?? 0) >= TITHE_HIGH && !houseFor(owner ?? {}).crown;
    // Grief: the town's folk's (minds.js mourning and townGrief, duplication audit M9: one grief, the minds'): the town
    // mourns when its folk do. Without minds (a test, a realm still opening) the last two seasons' sack, burning,
    // death, want or sickness stand in.
    c.grief = ctx.mourningOf ? Boolean(ctx.mourningOf(c.id))
      : scenes.some((s) => s.city === c.id && ["sack", "razed", "vigil", "death", "famine", "plague"].includes(s.kind) && s.turn >= turn - 2);
    c.griefLevel = ctx.griefOf?.(c.id) ?? null;  // its folk's mean grief 0..1 (null: no minds there yet)
    // Good times: a house loyal to the crown (favour.js isLoyal; the crown's own: a treasury at townstate.json crownFull),
    // no want, no riot, no grief.
    const fond = houseFor(owner ?? {}).crown ? (owner?.gold ?? 0) >= TS.crownFull : isLoyal(favourOf(c.owner));
    c.prosperity = fond && !c.famine && !c.disorder && !c.grief;
    // A test reign's staged mood (/test/stage), so the court sees what the film shows.
    const st = meta?.stage?.[c.id];
    if (st) for (const k of ["famine", "celebrating", "disorder", "atWar", "grasping", "grief", "prosperity"]) if (k in st) c[k] = st[k];
    // A harsh ruling given nearby (rulings.js heardOf) leaves the town in dread when nothing stronger stands.
    c.heard = ctx.heardOf?.(c) ?? null;
    // The town's state, decided here once (data/townstate.json order): state, the strongest; states, every one that
    // holds, in order. The realm reads these and works out no precedence of its own. mood, the old one word (riot,
    // hunger, feast, a ruling's dread), is the first state that has one, so it can never disagree with state.
    c.sacked = scenes.some((s) => s.city === c.id && ["sack", "razed"].includes(s.kind) && s.turn >= turn - TS.sackSeasons);
    const { state, states } = townState({ sacked: c.sacked, riot: c.disorder, hunger: c.famine || Boolean(c.siege?.hungry), plague: c.plague,
      siege: c.besieged, war: c.atWar, mourning: c.grief, feast: c.celebrating, dread: Boolean(c.heard?.mood), prosperous: c.prosperity });
    c.state = state;
    c.states = states;
    const moodOf = (k) => (k === "dread" ? c.heard?.mood : TS.mood[k]);
    c.mood = moodOf(states.find((k) => moodOf(k))) ?? "";
    c.market = Prices.market(meta, c);  // what its stalls ask, against normal (prices.js)
    // Why the town looks as it does, in one line (situation.js): the card's first line.
    c.situation = situation({ world, scenes, marks: ctx.marksNow?.() ?? [], besiegers }, c);
    c.thoughts = ctx.thoughtsOf?.(c.id) ?? [];  // what the town is saying (chatter.js; the crowd thinks out loud)
    c.garrison = ctx.garrisonOf?.(c) ?? null;  // a royal company standing here, and its seasons left (garrison.js, the one owner)
    c.rising = Risings.townRising(meta, c);  // a house split in a rising: which side holds the town (risings.js)
    c.ruling = ctx.rulingOf?.(c) ?? null;  // the King's latest ruling here and its seasons left (rulings.js, the one owner)
    c.damage = ctx.damageOf?.(c) ?? null;  // its walls' sections and its burnt houses (damage.js, the one owner)
    c.lives = Households.lately(c.id, turn);  // this season's weddings, births and burials (households.js, the one owner)
  }
}

// A town falling into riot, hunger, feast, siege or levy is told once, by happen.js watchTowns (the one detector;
// server.js uproar calls it). The old uproar here is gone.
