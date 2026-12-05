// The King's hosts and their orders: the one owner (Warcraft III: select, then one of a few fixed
// orders; Total War's campaign map: an army is one thing, ordered as one). The view only asks
// (POST /host/order); this decides and moves the army in Freeciv, a few tiles each season.
//   march     to a tile or a town: it stands there when it arrives; on another's town it halts at the walls and
//             lays siege (campaigns.js), which the card calls Besiege
//   attack    on a foe's men in the field: it follows them, and from beside them strikes each season by
//             Freeciv's Attack (Lua.strike) until they are gone
//   advance   (Warcraft III's attack-move) a march to a tile or a town that falls on any foe's men it meets on the
//             way (data/hosts.json advance.reach), as an attack, then takes up the march again; on a foe's town it lays
//             siege as a march does. Kept as a march with advance: true (so every march rule holds), its fight as an
//             attack with resume: the march it broke off
//   face      (march, attack) the way the host forms its line on arrival: a yaw, atan2 of x and z in the
//             view's world XZ (Total War's drag to face); kept on the order and shown in list()
//   hold      stop where it is
//   garrison  march into a town of the crown's, or of a house sworn to it, and stay
//   return    march home to the King's seat
//   split     half its companies become a host of their own
// A host is the crown's fighting companies standing together (data/hosts.json near), or the
// companies under one order. Orders are kept with the reign (meta.hostOrders). Numbers: data/hosts.json.
import { crownOf, houseName } from "./realm.js";
import fs from "node:fs";
import path from "node:path";
import * as chron from "./chronicles.js";
import { houseFor, cityName } from "./narrator.js";
import { CIVILIAN, sworn } from "./campaigns.js";
import * as Lua from "./lua.js";
import * as Land from "./land.js";
import { calendar } from "./calendar.js";
import { HITPOINTS, HULLS } from "./rules.js";
import { load } from "./data.js";
import * as Stance from "./stance.js";

// data/hosts.json, the one source of every number below (no code fallbacks; data.js warns of a missing key at load).
export const HOSTS = load("hosts", ["near", "speed", "men", "menOf", "splitMin", "ships", "ordersPerHost", "peaceMargin", "shipsOff.seasons", "shipsOff.far",
  "advance.reach", "siegeAssaults", "supply.hungry", "battles.keep", "battles.recent", "battles.panic.radius", "battles.panic.chance",
  "morale.power", "morale.purse", "morale.army", "morale.record", "morale.recordLeast", "morale.recordMost", "morale.leader.perBattle", "morale.leader.most",
  "morale.least", "morale.most", "morale.foeReach", "morale.words", "morale.rout.morale", "morale.rout.share"]);

// A company's men, as the realm counts them: its Freeciv unit type's (data/hosts.json menOf, `men` for any other kind)
// by its health, its hit points over its type's full (the ruleset's hitpoints). Every host's strength is their sum.
export function menOf(u) {
  const full = HITPOINTS[u.type] ?? 10;
  const share = u.hp == null ? 1 : Math.max(0, Math.min(1, Number(u.hp) / full));
  return Math.round((HOSTS.menOf?.[u.type] ?? HOSTS.men) * share);
}
export const SHIPS = new Set(HOSTS.ships);  // the hulls that carry hosts over water (data/hosts.json ships)
const cheb = (a, b) => Math.max(Math.abs(a.x - b.x), Math.abs(a.y - b.y));

const soldiersOf = (world, pid) => (world?.units ?? []).filter((u) => u.owner === pid && !CIVILIAN.has(u.type) && !SHIPS.has(u.type));

// The crown's hosts as they stand: [{id, x, y, companies, men, at, units, order}]. id: its lowest
// company's id (stable while that company lives). at: the town it stands in, or null. order: its
// order's kind, target and seasons to go, or null when it stands at ease.
export function list(ctx) {
  const { world, meta } = ctx;
  const crown = crownOf(world);
  if (!crown) return [];
  const mine = soldiersOf(world, crown.id);
  const byId = new Map(mine.map((u) => [u.id, u]));
  const orders = (meta?.hostOrders ?? []).map((o) => ({ ...o, units: o.units.filter((id) => byId.has(id)) })).filter((o) => o.units.length);
  const taken = new Set(orders.flatMap((o) => o.units));
  const groups = orders.map((o) => ({ units: o.units.map((id) => byId.get(id)), order: o }));
  // The rest, by where they stand: companies within reach of each other are one host.
  for (const u of mine.filter((x) => !taken.has(x.id))) {
    const g = groups.find((x) => !x.order && x.units.some((v) => cheb(u, v) <= HOSTS.near));
    if (g) g.units.push(u);
    else groups.push({ units: [u], order: null });
  }
  return groups.map((g) => {
    const lead = g.units.reduce((a, b) => (a.id < b.id ? a : b));
    const town = world.cities.find((c) => c.x === lead.x && c.y === lead.y);
    const o = g.order;
    return {
      id: lead.id, x: lead.x, y: lead.y, companies: g.units.length, men: g.units.reduce((n, u) => n + menOf(u), 0),
      at: town ? { id: town.id, name: cityName(town.id) } : null, units: g.units.map((u) => u.id),
      order: o ? { kind: o.advance ? "advance" : o.kind, fighting: o.resume ? true : undefined, x: o.x ?? null, y: o.y ?? null, city: o.city ?? null, to: o.city != null ? cityName(o.city) : null,
        seasons: o.x != null ? Math.ceil(Math.max(0, roadTo(lead, o)) / HOSTS.speed) : 0, face: o.face ?? null,
        sea: o.sea ? { phase: o.sea.phase, coast: o.sea.coast, landing: o.sea.landing, ships: o.sea.ships, hulls: o.sea.hulls ?? [] } : null } : null,
      aboard: o?.sea?.phase === "raised" || o?.sea?.phase === "sail",  // at sea in the ships the crown raised (its crossing: hosts.js crossing)
      ordersLeft: ordersLeft(ctx, lead.id),
      kinds: g.units.reduce((k, u) => ({ ...k, [u.type]: (k[u.type] ?? 0) + 1 }), {}),  // {Freeciv unit type: companies}
      ...moraleCard(ctx, g.units, crown.id),  // morale 0..1, heart (the field's blow), moraleWord, routing, foeMen: the one morale (morale)
      ...supplyOf(meta, g.units),  // supply 0..1 and stragglers, the share of its men fallen out of the line (supply)
      banners: o?.joined ?? null,  // banner men just come in (joined): {owner: their house, from: the ids they marched under, city}  // this host's orders still to give this season (data/hosts.json ordersPerHost)
    };
  }).sort((a, b) => b.companies - a.companies);
}

// Steps over land from a host to a place: -1 when the sea lies between (or the place is water), the
// straight count when the land isn't known yet.
function roadTo(h, to) {
  const steps = stepsTo(to);
  return steps ? steps.at(h) : landOf() ? -1 : cheb(h, to);
}

function save(meta, orders) {
  meta.hostOrders = orders;
  chron.saveMeta(meta);
}

// POST /host/order {host, order, x?, y?, city?, face?}: returns [code, {ok, text} | {error}]. order: hold, march (x,y or
// city), advance (x,y or city: a march that fights what it meets), besiege (city), relieve (city), attack (x,y: the
// foe's men there), garrison (city), return, split.
// dry: true (a march only) answers as the order would, by land or by sea, and gives nothing: no order, none of the
// season's orders spent, no declaration (GoC's render pass asks before it spends a host's one order).
export function order(ctx, b) {
  const out = give(ctx, b);
  if (out[0] === 200 && !b.dry) {
    const { world, meta } = ctx;
    const by = meta.hostOrdered?.turn === world.turn ? { ...meta.hostOrdered.by } : {};
    by[Number(b.host)] = (by[Number(b.host)] ?? 0) + 1;
    meta.hostOrdered = { turn: world.turn, by };  // orders given this season, by host (its id: its lowest company's)
    atOnce(ctx, Number(b.host));
    chron.saveMeta(meta);
  }
  return out;
}

// The King's word takes effect at once (Mac 2026-11-15, supervisor's call: 'orders take effect at once'): a march,
// attack or garrison just given takes its first step now, through the same stepOrder the season's turn uses, and the
// host is held from Freeciv's AI as the season holds it. Its far (how near it came last season) is left for the season
// to measure, so a first step never reads as a host that came no nearer.
function atOnce(ctx, hostId) {
  const { world, meta, send } = ctx;
  const crown = crownOf(world);
  const i = (meta.hostOrders ?? []).findIndex((o) => o.units.includes(hostId));
  if (!send || !crown || i < 0) return;
  const o = meta.hostOrders[i];
  if (!["march", "attack", "garrison"].includes(o.kind)) return;
  const byId = new Map(soldiersOf(world, crown.id).map((u) => [u.id, u]));
  const shut = new Set([...(world.cities ?? []), ...(world.units ?? [])].filter((x) => x.owner !== crown.id).map((x) => `${x.x},${x.y}`));
  const units = o.units.filter((id) => byId.has(id));
  if (!units.length) return;
  const after = stepOrder(ctx, o, world.turn, units, byId, shut).map((x) => ({ ...x, far: o.far ?? null }));
  meta.hostOrders.splice(i, 1, ...after);
  meta.hostsHeld ??= [];
  const held = after.filter((x) => x.kind === "march" || x.kind === "garrison" || (x.kind === "hold" && x.siege != null)).flatMap((x) => x.units).filter((id) => !meta.hostsHeld.includes(id));
  if (held.length) send(`lua cmd ${Lua.homewardHold(held)}`);
  meta.hostsHeld.push(...held);
}
// How many more orders host `id` may have this season (each host its own: data/hosts.json ordersPerHost; for /world's
// hosts and the command card).
export const ordersLeft = (ctx, id) => Math.max(0, HOSTS.ordersPerHost - (ctx.meta?.hostOrdered?.turn === ctx.world?.turn ? (ctx.meta.hostOrdered.by?.[Number(id)] ?? 0) : 0));
function give(ctx, b) {
  const { world, meta, sworn, crownSeat } = ctx;
  if (!world || meta?.status !== "running") return [400, { error: "no reign is running" }];
  const hosts = list(ctx);
  const h = hosts.find((x) => x.id === Number(b.host));
  if (!h) return [404, { error: "no such host" }];
  let kind = String(b.order ?? "");
  // Besiege and relieve are marches on a named town (Army command's right-click on a town): besiege a great house's
  // town not sworn to the crown (the march lays siege at the walls), relieve one of the crown's or a sworn house's.
  if (kind === "besiege" || kind === "relieve") {
    const at = b.city != null ? world.cities.find((c) => c.id === Number(b.city)) : null;
    if (!at) return [400, { error: `choose a town to ${kind}` }];
    const p = world.players.find((q) => q.id === at.owner);
    const open = !p || houseFor(p).crown || sworn?.(p.id);
    if (kind === "besiege" && (open || houseFor(p).wild)) return [400, { error: `${cityName(at.id)} is not a foe's town to besiege` }];
    if (kind === "relieve" && !open) return [400, { error: `${cityName(at.id)} is not the crown's, nor a sworn house's, to relieve` }];
    kind = "march";
  }
  const advance = kind === "advance";  // an attack-move: a march, marked (stepOrder falls on the foes it meets)
  if (advance) kind = "march";
  if (b.dry && kind !== "march") return [400, { error: "only a march can be asked dry" }];
  // One order a season to each host (data/hosts.json ordersPerHost): another host may still be ordered.
  if (ordersLeft(ctx, h.id) < 1) return [400, { error: "This host has its orders for this season; the next goes with the season's turn. Another host may still be ordered." }];
  const rest = (meta.hostOrders ?? []).filter((o) => !o.units.some((id) => h.units.includes(id)));
  const name = `The royal host (${h.men.toLocaleString("en-US")} troops)`;
  const crown = crownOf(world);
  const town = b.city != null ? world.cities.find((c) => c.id === Number(b.city)) : null;
  const inside = (x, y) => Number.isFinite(x) && Number.isFinite(y) && x >= 0 && y >= 0 && x < (world.width ?? 9999) && y < (world.height ?? 9999);
  const face = Number.isFinite(Number(b.face)) && b.face !== null && b.face !== "" ? { face: Number(b.face) } : {};
  switch (kind) {
    case "hold":
      save(meta, [...rest, { kind: "hold", units: h.units, since: world.turn }]);
      return [200, { ok: true, text: `${name} holds its ground${h.at ? ` at ${h.at.name}` : ""}.` }];
    case "march": {
      const to = town ? { x: town.x, y: town.y } : { x: Math.round(Number(b.x)), y: Math.round(Number(b.y)) };
      if (!inside(to.x, to.y)) return [400, { error: "choose where on the map" }];
      const road = roadTo(h, to);
      // No road over land: the host takes ship (Mac: "ships are just to move armies from one point to another").
      const sea = road < 0 ? crossing(ctx, h, to, !!town && town.owner !== crown?.id) : null;
      if (sea?.error) return [400, { error: sea.error }];
      // Into a town only where the gates are open to the King's men; before another's walls otherwise.
      // A great house's town not sworn to the crown is marched on: the host lays siege when it arrives,
      // and the house hears of it now (declare: the route moves favour and names the deed).
      const owner = town ? world.players.find((p) => p.id === town.owner) : null;
      // Sent to defend (the chronicle's Defend on a raided town): it falls on the raiders and never on the town's house.
      const foe = !b.defend && owner && !houseFor(owner).crown && !houseFor(owner).wild && !sworn?.(owner.id) ? owner : null;
      if (b.dry) {
        const seasons = sea ? Math.max(1, Math.ceil(sea.walk / HOSTS.speed) + Math.ceil(sea.sail / sea.speed) + Math.ceil(sea.ashore / HOSTS.speed)) : Math.max(1, Math.ceil(road / HOSTS.speed));
        return [200, { ok: true, dry: true, by: sea ? "sea" : "land", seasons, ...(foe ? { siege: true } : {}), ...(sea ? { sea: { coast: sea.coast, ships: sea.ships, cost: sea.cost, landing: sea.landing } } : {}) }];
      }
      save(meta, [...rest, { kind: "march", units: h.units, x: to.x, y: to.y, city: town?.id ?? null, since: world.turn, ...(advance ? { advance: true } : {}), ...(foe ? { siege: true, house: foe.id } : {}), ...face,
        ...(sea ? { sea: { phase: "coast", coast: sea.coast, water: sea.water, ships: sea.ships, cost: sea.cost, landing: sea.landing, ...(sea.walls ? { walls: true } : {}) } } : {}) }]);
      if (sea) {
        const seasons = Math.max(1, Math.ceil(sea.walk / HOSTS.speed) + Math.ceil(sea.sail / sea.speed) + Math.ceil(sea.ashore / HOSTS.speed));
        return [200, { ok: true, text: `${name} marches to the shore, where the crown raises ${sea.ships === 1 ? "a ship" : `${sea.ships} ships`} for ${sea.cost} gold, and ${sea.walls ? `sails under the walls of ${cityName(town.id)}, where there is no shore` : `lands on the far shore${town ? ` for ${cityName(town.id)}` : ""}`}: about ${seasons === 1 ? "a season" : `${seasons} seasons`}${foe ? ", and lays siege when it reaches the walls" : ""}.`,
          ...(foe && !b.declared ? { declare: { city: town.id, house: foe.id } } : {}) }];
      }
      const seasons = Math.max(1, Math.ceil(road / HOSTS.speed));
      if (advance) return [200, { ok: true, text: `${name} advances${town ? ` on ${cityName(town.id)}` : ""}, falling on any foe it meets: ${seasons === 1 ? "a season" : `${seasons} seasons`} on the road${foe ? ", and lays siege when it reaches the walls" : ""}.`,
        ...(foe && !b.declared ? { declare: { city: town.id, house: foe.id } } : {}) }];
      return [200, { ok: true, text: `${name} marches${town ? ` ${foe ? "on" : "for"} ${cityName(town.id)}` : ""}: ${seasons === 1 ? "a season" : `${seasons} seasons`} on the road${foe ? ", and lays siege when it reaches the walls" : ""}.`,
        ...(foe && !b.declared ? { declare: { city: town.id, house: foe.id } } : {}) }];
    }
    case "attack": {
      // The foe's men on the tile named or beside it: another house's, not sworn to the crown, nor the wild's.
      const at = { x: Math.round(Number(b.x)), y: Math.round(Number(b.y)) };
      if (!inside(at.x, at.y)) return [400, { error: "choose the foe's men on the map" }];
      const theirs = (world.units ?? []).filter((u) => u.owner !== crown?.id && !CIVILIAN.has(u.type) && cheb(u, at) <= 1)
        .filter((u) => { const p = world.players.find((q) => q.id === u.owner); return p && !houseFor(p).crown && !sworn?.(p.id); })
        .sort((u, v) => cheb(u, at) - cheb(v, at));
      const target = theirs[0];
      if (!target) return [400, { error: "No foe's men stand there for the royal host to fall on." }];
      const road = roadTo(h, target);
      if (road < 0) return [400, { error: "The royal host can find no road over land to them; the sea lies between." }];
      const who = houseFor(world.players.find((p) => p.id === target.owner) ?? {}).name ?? "the foe";
      save(meta, [...rest, { kind: "attack", units: h.units, x: target.x, y: target.y, target: target.id, house: target.owner, since: world.turn, ...face }]);
      const seasons = Math.max(1, Math.ceil(road / HOSTS.speed));
      return [200, { ok: true, text: `${name} marches to fall on ${who}'s men: ${seasons === 1 ? "a season" : `${seasons} seasons`} on the road.` }];
    }
    case "garrison": {
      if (!town) return [400, { error: "choose a town to garrison" }];
      const open = town.owner === crown?.id || sworn?.(town.owner);
      if (!open) return [400, { error: `${cityName(town.id)}'s gates are not open to the King's men: its house is not sworn to the crown` }];
      const road = roadTo(h, town);
      if (road < 0) return [400, { error: `The royal host can find no road over land to ${cityName(town.id)}; the sea lies between.` }];
      save(meta, [...rest, { kind: "garrison", units: h.units, x: town.x, y: town.y, city: town.id, since: world.turn }]);
      const seasons = Math.ceil(road / HOSTS.speed);
      return [200, { ok: true, text: seasons ? `${name} marches to garrison ${cityName(town.id)}: ${seasons === 1 ? "a season" : `${seasons} seasons`} on the road.` : `${name} garrisons ${cityName(town.id)}.` }];
    }
    case "return": {
      const seat = crownSeat?.();
      if (!seat) return [400, { error: "the crown has no seat to return to" }];
      save(meta, [...rest, { kind: "garrison", units: h.units, x: seat.x, y: seat.y, city: seat.id, home: true, since: world.turn }]);
      return [200, { ok: true, text: `${name} turns for home, to ${cityName(seat.id)}.` }];
    }
    case "split": {
      if (h.companies < HOSTS.splitMin) return [400, { error: "one company can't be split" }];
      const half = Math.floor(h.companies / 2);
      const away = [...h.units].sort((a, b) => b - a).slice(0, half);  // the newest companies go; the host keeps its id
      const stay = h.units.filter((id) => !away.includes(id));
      const was = (meta.hostOrders ?? []).find((o) => o.units.some((id) => h.units.includes(id)));
      save(meta, [...rest, { ...(was ?? { kind: "hold", since: world.turn }), units: stay }, { kind: "hold", units: away, since: world.turn }]);
      const men = away.reduce((n, id) => n + menOf(world.units.find((u) => u.id === id) ?? {}), 0);
      return [200, { ok: true, text: `The host divides: ${men.toLocaleString("en-US")} troops stand apart under their own captain.` }];
    }
  }
  return [400, { error: "no such order" }];
}

// The land as Freeciv wrote it for the reign (snapshot.lua's map.json): which tiles a host can walk.
let land = { file: null };
function landOf() {
  const file = path.join(chron.paths(chron.activeId()).state, "map.json");
  if (land.file !== file) {
    const L = Land.grid(chron.readJson(file));
    if (!L) return null;
    land = { file, ...L };
  }
  return land;
}

// How many steps over land each tile is from a goal, or null when the goal isn't on the land (land.js). shut: tiles
// ("x,y") no host can pass this season (another house's town or men stand there; Freeciv won't put the King's men in).
function stepsTo(goal, shut = null) {
  return Land.steps(landOf(), goal, shut);
}

// The next n tiles of a company's way down the steps, or [] when it can't reach the goal over land.
function wayOn(steps, from, n, stop = 0) {
  const out = [];
  let p = { x: from.x, y: from.y }, here = steps.at(p);
  if (here < 0) return out;
  while (out.length < n && here > stop) {
    let best = null;
    for (let dy = -1; dy <= 1; dy++) for (let dx = -1; dx <= 1; dx++) {
      const q = { x: p.x + dx, y: p.y + dy };
      if (q.x < 0 || q.y < 0 || q.x >= steps.w || q.y >= steps.h) continue;
      const v = steps.at(q);
      if (v >= 0 && v < here && (!best || v < best.v)) best = { ...q, v };
    }
    if (!best) break;
    out.push([best.x, best.y]);
    p = best;
    here = best.v;
  }
  return out;
}

// The way over land from one tile to another, at most n tiles ([[x, y]...], ending at the goal), or [] when the land
// doesn't join them (trade.js's carts walk it as a host does).
export function landWay(from, to, n) {
  const steps = stepsTo(to);
  return steps ? wayOn(steps, from, n) : [];
}

// The eight tiles round (x, y) on the map.
function round(L, x, y) {
  const out = [];
  for (let dy = -1; dy <= 1; dy++) for (let dx = -1; dx <= 1; dx++) {
    const nx = x + dx, ny = y + dy;
    if ((dx || dy) && nx >= 0 && ny >= 0 && nx < L.w && ny < L.h) out.push([nx, ny]);
  }
  return out;
}
const sails = (L, x, y, deep) => L.sea[y * L.w + x] === 1 || (deep && L.sea[y * L.w + x] === 2);

// A sea road for hulls (deep: they may cross deep water) from any of the tiles `from` to any of `to`: the tiles in
// order, its first a start, or null.
function seaRoad(L, from, to, deep) {
  const goal = new Set(to.map(([x, y]) => y * L.w + x));
  const prev = new Int32Array(L.w * L.h).fill(-2);
  const q = from.map(([x, y]) => y * L.w + x);
  for (const k of q) prev[k] = -1;
  for (let i = 0; i < q.length; i++) {
    if (goal.has(q[i])) {
      const out = [];
      for (let k = q[i]; k >= 0; k = prev[k]) out.unshift([k % L.w, (k / L.w) | 0]);
      return out;
    }
    for (const [nx, ny] of round(L, q[i] % L.w, (q[i] / L.w) | 0)) {
      const k = ny * L.w + nx;
      if (prev[k] === -2 && sails(L, nx, ny, deep)) { prev[k] = q[i]; q.push(k); }
    }
  }
  return null;
}

// How a host crosses the water to `to` (Mac: "ships are just to move armies from one point to another"; supervisor's
// ruling, 2026-11-12: the crown raises its ships where it needs them, at Freeciv's own price): it walks to the nearest
// shore it can reach over land, where the crown raises Triremes on the water beside it (enough for every company: the
// ruleset's transport_cap; each costs the treasury the Trireme's build_cost in gold, refused when the crown can't pay),
// sails the sea road a Trireme may take (coastal water) to the shore nearest the goal, lands, the ships are disbanded,
// and it marches on. {coast, water, ships, cost, landing, walk, sail, ashore, speed} or {error: the reason, for the card}.
// walls: the goal is another's town; when no shore near it can be landed on (Highfell, a town on a rock in the sea),
// the ships sail under its walls (landing: the town, walls: true) and the host lays siege from them, storming the town
// from the water (realmrules actions.ruleset attack_town_from_ships).
const SHIP = "Trireme";
function crossing(ctx, h, to, walls = false) {
  const { world } = ctx;
  const L = landOf();
  const crown = crownOf(world);
  const toSteps = stepsTo(to);
  const fromHost = stepsTo(h);
  const T = HULLS[SHIP];
  if (!L || !toSteps || !fromHost || !T) return { error: "Choose a place on the land for the royal host." };
  const ships = Math.ceil(h.units.length / Math.max(1, T.carry));
  const cost = ships * T.cost;
  const purse = crown?.gold ?? 0;
  if (purse < cost) return { error: `The treasury can't pay for the ships: ${ships === 1 ? "a trireme costs" : `${ships} triremes cost`} ${cost} gold, and the crown holds ${purse}.` };
  const coasts = [], shores = [];
  const theirs = new Set((world.cities ?? []).filter((c) => c.owner !== crown?.id).map((c) => `${c.x},${c.y}`));  // no landing in another's town
  for (let y = 0; y < L.h; y++) for (let x = 0; x < L.w; x++) {
    if (!L.walk[y * L.w + x] || theirs.has(`${x},${y}`)) continue;
    const water = round(L, x, y).filter(([a, b]) => sails(L, a, b, false));
    if (!water.length) continue;
    const walk = fromHost.at({ x, y });
    if (walk >= 0) coasts.push({ x, y, walk, water });
    const ashore = toSteps.at({ x, y });
    if (ashore >= 0) shores.push({ x, y, ashore, water });
  }
  if (!coasts.length) return { error: "The royal host can reach no shore to take ship." };
  // The quickest way in seasons, every shore weighed: the walk to the coast, the sail (one search over the sea from
  // the water beside every landing, each tile keeping the landing it is nearest), and the march on from the landing.
  // (Taking the nearest coast that had any sea road sent a host 23 seasons round the realm for Highfell.)
  const under = walls ? round(L, to.x, to.y).filter(([a, b]) => sails(L, a, b, false)) : [];
  const lands = shores.length ? shores : under.length ? [{ x: to.x, y: to.y, ashore: 0, water: under, walls: true }] : [];
  const dist = new Int32Array(L.w * L.h).fill(-1), from = new Int32Array(L.w * L.h).fill(-1), q = [];
  lands.forEach((s, i) => { for (const [x, y] of s.water) { const k = y * L.w + x; if (dist[k] < 0) { dist[k] = 1; from[k] = i; q.push(k); } } });
  for (let i = 0; i < q.length; i++) {
    for (const [nx, ny] of round(L, q[i] % L.w, (q[i] / L.w) | 0)) {
      const k = ny * L.w + nx;
      if (dist[k] < 0 && sails(L, nx, ny, false)) { dist[k] = dist[q[i]] + 1; from[k] = from[q[i]]; q.push(k); }
    }
  }
  let best = null;
  for (const c of coasts) {
    for (const [x, y] of c.water) {
      const k = y * L.w + x;
      if (dist[k] < 0) continue;
      const s = lands[from[k]];
      const seasons = Math.ceil(c.walk / HOSTS.speed) + Math.ceil(dist[k] / T.speed) + Math.ceil(s.ashore / HOSTS.speed);
      if (!best || seasons < best.seasons) best = { seasons, c, s, sail: dist[k], water: { x, y } };
    }
  }
  if (best) {
    const { c, s } = best;
    return { coast: { x: c.x, y: c.y }, water: best.water, ships, cost, landing: { x: s.x, y: s.y }, ...(s.walls ? { walls: true } : {}), walk: c.walk, sail: best.sail, ashore: s.ashore, speed: T.speed };
  }
  return { error: "No sea road a trireme can sail (it keeps to coastal water) reaches a shore near the goal." };
}

// A house's men sent home by a decree (crown.js buyoff, settle, peace, cede): one order, walked each season
// like the King's hosts, to the house's seat, where they disband into its work (lua.js disbandHome). Held from
// their house's AI meanwhile, so the march is Freeciv's moves and nothing vanishes. units: their ids.
export function homeward(ctx, { owner, units }, send) {
  const { world, meta } = ctx;
  const seat = world?.cities?.find((c) => c.owner === owner && c.capital) ?? world?.cities?.find((c) => c.owner === owner);
  const ids = (units ?? []).filter((id) => (world?.units ?? []).some((u) => u.id === id && u.owner === owner));
  if (!seat || !ids.length) return;
  send(`lua cmd ${Lua.homewardHold(ids)}`);
  save(meta, [...(meta.hostOrders ?? []).filter((o) => !o.units.some((id) => ids.includes(id))), { kind: "homeward", owner, units: ids, x: seat.x, y: seat.y, city: seat.id }]);
}

// A house's war host (realmrules realm_war_host: raised at its town nearest the prey, its ids in a war_host event):
// one order, walked each season by the road like the King's hosts and held from its house's AI meanwhile, so the
// realm sees it march from home to the walls (casebook, War and sieges: The march feeds the battle). At the walls,
// or if the prey changes hands to it or is gone, or the road comes no nearer, the men are the AI's again to fight.
// The King's own host raised so (a siege plea answered, campaigns.js marchOn) is the King's march with a siege, the
// same order a host the King sends is given: walked by the road, it lays siege when it reaches the walls, and the
// campaign's clock starts there (besiege). Either order waits a season for its men to be in the world (raised).
export function warpath(ctx, ev, send) {
  const { meta, world } = ctx;
  const owner = Number(ev.owner);
  const city = Number(ev.city);
  const ids = String(ev.units ?? "").split(",").map(Number).filter((id) => id > 0);
  if (!ids.length || !Number.isFinite(city)) return;
  send(`lua cmd ${Lua.homewardHold(ids)}`);
  const rest = (meta.hostOrders ?? []).filter((o) => !o.units.some((id) => ids.includes(id)));
  const town = world?.cities?.find((c) => c.id === city);
  if (owner === crownOf(world)?.id && town) {
    save(meta, [...rest, { kind: "march", units: ids, x: town.x, y: town.y, city, since: Number(ev.turn), siege: true, house: town.owner, raised: true }]);
    ctx.record?.({ turn: Number(ev.turn), kind: "decree", text: `The royal host sets out${ev.from != null ? ` from ${cityName(Number(ev.from))}` : ""} for ${cityName(city)}, and lays siege when it reaches the walls.`, city });
    return;
  }
  // Banner men answering the King (realm_banners: join) join the royal host at the walls instead of falling on them.
  save(meta, [...rest, { kind: "warpath", owner, units: ids, city, since: Number(ev.turn), raised: true, ...(ev.join ? { join: true } : {}), ...(ev.tag === "rebel" ? { rebel: true } : {}) }]);
}

// Banner men at the King's walls became his companies there (realmrules realm_banners_join: banners_joined): they
// stand as a host of their own at the town for a season (a hold, joined: the house and the men who came), so the view
// marches the column it drew on the road in through the gate (units.gd, a host at a town); then they are the town's.
export function joined(ctx, ev) {
  const { meta } = ctx;
  const ids = String(ev.units ?? "").split(",").map(Number).filter((id) => id > 0);
  if (!ids.length) return;
  const from = String(ev.from ?? "").split(",").map(Number).filter((id) => id > 0);
  save(meta, [...(meta.hostOrders ?? []), { kind: "hold", units: ids, since: Number(ev.turn), raised: true, joined: { owner: Number(ev.owner), from, city: Number(ev.city) } }]);
}

// Banner men on the road to the King's town (warpath orders with join), for /world: [{owner, units, city, x, y}],
// x, y the tile of their lead company (its lowest id), units the companies still living. The one owner of the fact.
export function banners({ world, meta }) {
  return onTheRoad(world, meta, (o) => o.join).map(({ rebel, ...b }) => b);
}

// A house's war host on the road to a town it falls on (warpath orders without join: a rebel lord's, a story's, a
// house's war), for /world warhosts: [{owner, units, city, x, y, rebel}], rebel true for a lord risen against the
// crown (characters.js rebel), false for any other.
export function warHosts({ world, meta }) {
  return onTheRoad(world, meta, (o) => !o.join);
}

function onTheRoad(world, meta, which) {
  return (meta?.hostOrders ?? []).filter((o) => o.kind === "warpath" && which(o)).map((o) => {
    const byId = new Map(soldiersOf(world, o.owner).map((u) => [u.id, u]));
    const units = o.units.filter((id) => byId.has(id));
    const lead = units.length ? byId.get(Math.min(...units)) : null;
    return lead ? { owner: o.owner, units, city: o.city, x: lead.x, y: lead.y, rebel: !!o.rebel } : null;
  }).filter(Boolean);
}

// The seasons a host takes by the road from one place to another at the hosts' speed (cheb distance where no land
// way is known): a march set off early so it arrives on a given season (director.js: the finale's host).
export function marchSeasons(from, to) {
  const steps = stepsTo(to);
  const n = steps && steps.at(from) >= 0 ? steps.at(from) : cheb(from, to);
  return Math.ceil(Math.max(0, n - 1) / HOSTS.speed);  // it halts a tile out, at the walls
}

// How many of a house's soldiers are on the road to a town under a war host's order (warpath; not banner men coming to
// join the King): a march still coming, not one broken (stakes.js: the usurper's host on its way to Kingsmere).
export function marchingOn({ world, meta }, owner, city) {
  const ids = new Set((meta?.hostOrders ?? []).filter((o) => o.kind === "warpath" && !o.join && o.owner === owner && o.city === city).flatMap((o) => o.units));
  return soldiersOf(world, owner).filter((u) => ids.has(u.id)).length;
}

// The King's peace with a house (Freeciv: an armistice turns to Peace when its seasons run out, and no soldier may
// then stand in the other's land: any there are sent to their nearest town at once, a jump the realm would see as men
// vanishing). The season the armistice would end before a host in that house's land could walk out of it (with
// data/hosts.json peaceMargin seasons to spare), the host is ordered home to the King's seat by the road: a march like
// any other, walked a few tiles each season (CLAUDE.md, one way to move). The armistice's seasons are the save's
// (savefile.js truces); who holds each tile is Freeciv's border map (savefile.js owners).
function peaceHome(ctx, turn) {
  const { world, meta, detail, crownSeat, record } = ctx;
  const crown = crownOf(world);
  const truces = detail?.players?.find((p) => p.slot === crown?.id)?.truces ?? [];
  if (!truces.length || !detail?.owners?.length) return;
  const seat = crownSeat?.();
  const steps = seat ? stepsTo(seat) : null;
  if (!steps) return;
  const ownerAt = (x, y) => { const v = String(detail.owners[y] ?? "").split(",")[x]; return v == null || v === "-" || v === "" ? null : Number(v); };
  for (const h of list(ctx)) {
    if (h.aboard || (h.order?.kind === "garrison" && h.order.city === seat.id)) continue;
    const t = truces.find((r) => r.with === ownerAt(h.x, h.y));
    if (!t || steps.at(h) < 0) continue;
    const way = wayOn(steps, h, steps.at(h));
    const out = way.findIndex(([x, y]) => ownerAt(x, y) !== t.with);
    const seasons = Math.ceil((out < 0 ? way.length : out + 1) / HOSTS.speed);
    if (t.left > seasons + HOSTS.peaceMargin) continue;
    const rest = (meta.hostOrders ?? []).filter((o) => !o.units.some((id) => h.units.includes(id)));
    save(meta, [...rest, { kind: "garrison", units: h.units, x: seat.x, y: seat.y, city: seat.id, home: true, since: turn, peace: t.with }]);
    const house = houseFor(world.players.find((p) => p.id === t.with) ?? {}).name ?? "the house";
    record?.({ turn, kind: "decree", text: `The King's peace with ${house} is near: the royal host leaves their land for ${cityName(seat.id)}.`, city: seat.id });
  }
}

// The ships that carried a host, once it is ashore (no ship vanishes at the shore): they sail off toward open sea,
// for data/hosts.json shipsOff.seasons, then they go (realm_ferry_gone). Open sea: coastal water beside deep water, at
// least shipsOff.far tiles from where the host came ashore; else any water that far; the nearest by sea. meta.shipsOff:
// [{hulls, from: {x, y}, until}]. Called with hulls at a landing (they set out at once), and each season with none.
function shipsOff(ctx, turn, L, hulls = null, from = null) {
  const { world, meta, send } = ctx;
  const S = HOSTS.shipsOff;
  const fresh = hulls?.length ? [{ hulls, from, until: turn + S.seasons }] : null;
  const todo = fresh ?? meta.shipsOff ?? [];
  if (!todo.length) return;
  const keep = [];
  for (const s of todo) {
    const afloat = s.hulls.filter((id) => (world.units ?? []).some((u) => u.id === id));
    if (!afloat.length) continue;
    if (turn >= s.until) { send(`lua cmd ${Lua.ferryGone(afloat)}`); continue; }
    keep.push(s);
    if (!L) continue;
    const far = (x, y) => Math.max(Math.abs(x - s.from.x), Math.abs(y - s.from.y)) >= S.far;
    const open = [], any = [];
    for (let y = 0; y < L.h; y++) for (let x = 0; x < L.w; x++) {
      if (!sails(L, x, y, false) || !far(x, y)) continue;
      any.push([x, y]);
      if (round(L, x, y).some(([a, b]) => L.sea[b * L.w + a] === 2)) open.push([x, y]);
    }
    for (const id of afloat) {
      const u = world.units.find((v) => v.id === id);
      const at = [[u.x, u.y]];
      const road = (open.length && seaRoad(L, at, open, false)) || (any.length && seaRoad(L, at, any, false)) || [];
      const way = road.slice(1, 1 + (HULLS[u.type]?.speed ?? 1));
      if (way.length) send(`lua cmd ${Lua.ferryOff(id, way)}`);
    }
  }
  meta.shipsOff = fresh ? [...(meta.shipsOff ?? []), ...keep] : keep;
  chron.saveMeta(meta);
}

// Each season (season.js): every host under a marching order moves; one that has arrived stands
// (a march becomes a hold; a garrison stays a garrison, in the town).
// The march feeds the battle (Bannerlord's food, Total War's attrition): each of the King's companies carries its
// supply (meta.supply {unit id: 0..1}). Within data/hosts.json supply.reach of a town of the crown or of a sworn house
// it is fed full; farther, it falls by supply.drain a season (winter times supply.winter). Under supply.hungry the
// company goes hungry: supply.hurt of its full hit points a season, never the last (Freeciv's hit points, so the men
// counted, the wounded look and the next fight's odds follow), and its men straggle (list: a host's supply and
// stragglers). The chronicle says it once a season, by the town nearest the hungriest host.
function supply(ctx, turn) {
  const { world, meta, send, record } = ctx;
  const S = HOSTS.supply;
  const crown = crownOf(world);
  if (!S || !crown) return;
  const fed = world.cities.filter((c) => c.owner === crown.id || sworn(ctx, c.owner));
  const winter = calendar(turn).season === "winter";
  const was = meta.supply ?? {};
  const now = {};
  let hungriest = null;
  for (const u of soldiersOf(world, crown.id)) {
    const home = fed.some((c) => cheb(c, u) <= S.reach);
    const v = home ? 1 : Math.max(0, (was[u.id] ?? 1) - S.drain * (winter ? S.winter : 1));
    now[u.id] = Math.round(v * 100) / 100;
    if (v >= S.hungry) continue;
    const full = HITPOINTS[u.type] ?? 10;
    const loss = Math.min(Math.max(1, Math.round(full * S.hurt)), Number(u.hp ?? full) - 1);
    if (loss > 0) send(`lua cmd ${Lua.hurt(u.id, -loss)}`);
    if (!hungriest || v < now[hungriest.id]) hungriest = u;
  }
  meta.supply = now;
  if (!hungriest) return;
  const near = [...world.cities].sort((a, b) => cheb(a, hungriest) - cheb(b, hungriest))[0];
  record({ turn, kind: "battle", text: `The King's men are far from his granaries${near ? ` near ${cityName(near.id)}` : ""}${winter ? ", and it is winter" : ""}. The carts no longer reach them; they grow thin, and men fall out of the line.`, city: near?.id });
}

// A host's supply (the lowest of its companies'), whether hunger bites it (hungry), and its stragglers: the share of its men fallen out of the line,
// up to data/hosts.json supply.stragglers as the supply runs out under supply.hungry.
// --- morale: the one formula (duplication audit M7) ------------------------------------------------------------------
// A host's heart for the fight, from data/hosts.json morale. Before, the card read 0..1 here (health x supply) while
// the realm's field fought at its own 0.5..2 (size ratio x purse x army x record): a starving, bloodied host that
// outnumbered its foe read "wavering" and fought at full heart. Now both read this one number.
//   condition = health (its companies' hit points over their type's full) x (0.5 + 0.5 x supply/supply.hungry, at most 1)
//   odds      = (men / foe men)^power x (purse / foe purse)^purse x (companies / foe companies)^army x record x leader,
//               record = 1 + record x (battles won - lost among meta.battles), held recordLeast..recordMost;
//               leader = 1 + leader.perBattle x the host's most-fought named man's battles (captains.js), up to leader.most;
//               1 with no foe in sight (foeReach tiles).
//   morale    = condition x odds, held 0..1: the card's number, its word (morale.words) and the rout rule's.
//   heart     = condition x odds, held least..most: what the field multiplies each blow by (army_combat.gd blow).
// host: {owner, units: [/world units]}; foe: the same, or null.
export function morale(ctx, host, foe = null) {
  const M = HOSTS.morale;
  const { world, meta } = ctx ?? {};
  const units = host?.units ?? [];
  const health = units.reduce((t, u) => t + Math.max(0, Math.min(1, u.hp == null ? 1 : Number(u.hp) / (HITPOINTS[u.type] ?? 10))), 0) / Math.max(1, units.length);
  const { supply } = supplyOf(meta, units);
  const condition = health * (0.5 + 0.5 * Math.min(1, supply / HOSTS.supply.hungry));
  let odds = 1;
  if (foe?.units?.length) {
    const men = (us) => us.reduce((n, u) => n + menOf(u), 0);
    const player = (pid) => (world?.players ?? []).find((p) => p.id === pid) ?? {};
    const companies = (pid, us) => soldiersOf(world, pid).length || us.length;
    const ratio = (a, b) => Math.max(a, 1) / Math.max(b, 1);
    const net = (meta?.battles ?? []).filter((b) => (b.sides ?? []).some((x) => x.house === host.owner)).reduce((t, b) => t + (b.victor === host.owner ? 1 : -1), 0);
    const record = Math.max(M.recordLeast, Math.min(M.recordMost, 1 + M.record * net));
    const fought = Math.max(0, ...units.flatMap((u) => (meta?.captains?.[u.id]?.men ?? []).map((m) => Number(m.fought) || 0)));
    const leader = 1 + M.leader.perBattle * Math.min(M.leader.most, fought);
    odds = ratio(men(units), men(foe.units)) ** M.power * ratio(Number(player(host.owner).gold) || 0, Number(player(foe.owner).gold) || 0) ** M.purse
      * ratio(companies(host.owner, units), companies(foe.owner, foe.units)) ** M.army * record * leader;
  }
  const v = condition * odds;
  const r2 = (x) => Math.round(x * 100) / 100;
  return { morale: r2(Math.max(0, Math.min(1, v))), heart: r2(Math.max(M.least, Math.min(M.most, v))), condition: r2(condition), odds: r2(odds) };
}

// The card's word for a morale (data/hosts.json morale.words, [at least, word] from highest).
export function moraleWord(m) {
  return (HOSTS.morale.words.find(([at]) => m >= at) ?? HOSTS.morale.words.at(-1))[1];
}

// The one rout rule (data/hosts.json morale.rout): a side breaks when its morale falls under rout.morale, or when it
// has lost rout.share of its men or more. side: {morale, men?, lost?}. The bridge's panic (battles.js) and the realm's
// field read this same rule and its thresholds (sent with each battle as routAt).
export function routs(side) {
  const R = HOSTS.morale.rout;
  return Number(side?.morale ?? 1) < R.morale || (Number(side?.men) > 0 && Number(side?.lost ?? 0) / Number(side.men) >= R.share);
}
export const routAt = () => ({ morale: HOSTS.morale.rout.morale, share: HOSTS.morale.rout.share });

// The foe a host faces: the soldiers within morale.foeReach tiles of any of its companies, of the houses it is at
// war with (stance.js) and of the wild; the most numerous house among them is its owner. null when none is near.
export function foeOf(ctx, units, owner) {
  const reach = HOSTS.morale.foeReach;
  const wild = (pid) => houseFor((ctx?.world?.players ?? []).find((p) => p.id === pid) ?? {}).wild;
  const near = (ctx?.world?.units ?? []).filter((u) => u.owner !== owner && !CIVILIAN.has(u.type) && !SHIPS.has(u.type)
    && units.some((v) => cheb(u, v) <= reach) && (wild(u.owner) || Stance.atWar(ctx, owner, u.owner)));
  if (!near.length) return null;
  const by = near.reduce((m, u) => m.set(u.owner, (m.get(u.owner) ?? 0) + 1), new Map());
  return { owner: [...by].sort((a, b) => b[1] - a[1])[0][0], units: near };
}

// What a host's card carries: morale, heart, moraleWord, routing (the rout rule on its morale), foeMen (null: none near).
function moraleCard(ctx, units, owner) {
  const foe = foeOf(ctx, units, owner);
  const m = morale(ctx, { owner, units }, foe);
  return { morale: m.morale, heart: m.heart, moraleWord: moraleWord(m.morale), routing: routs({ morale: m.morale }), foeMen: foe ? foe.units.reduce((n, u) => n + menOf(u), 0) : null };
}

function supplyOf(meta, units) {
  const S = HOSTS.supply;
  const v = Math.min(...units.map((u) => meta?.supply?.[u.id] ?? 1));
  return { supply: v, hungry: v < S.hungry, stragglers: v >= S.hungry ? 0 : Math.round(S.stragglers * (1 - v / S.hungry) * 100) / 100 };
}

// One step of a crown host's order (march, attack, garrison, hold, its crossing by sea): the King's men walked toward
// its goal (Freeciv's edit walk, a season's HOSTS.speed), a siege laid at the walls, a foe struck from beside him.
// Returns the order as it stands after the step ([] when it is over). The season's turn (season) and the King's word
// (order: at once, Mac 2026-11-15 'orders take effect at once') both step through here, one path.
function stepOrder(ctx, o, turn, units, byId, shut) {
  const { world, meta, send, record, besiege } = ctx;
  const crown = crownOf(world);
  if (o.joined && turn > (o.since ?? 0) + 1) return [];  // banner men a season in: the town's men now, one host with them
  if (o.x == null) { return [{ ...o, units }]; }
  // An advance (attack-move) meets a foe's men on its way: it turns to fall on them, an attack that keeps the march.
  // A siege march does the same to the besieged house's men (and raiders) barring the road to the walls: their
  // companies camped beside the town otherwise held every tile at its gates, and the host made camp two tiles short.
  if ((o.advance || o.siege) && o.kind === "march" && (!o.sea || o.sea.phase === "landed")) {
    const met = metOnRoad(ctx, o, units, byId, o.advance ? null : o.house);
    if (met) {
      const who = houseFor(world.players.find((p) => p.id === met.owner) ?? {}).name ?? "the foe";
      record?.({ turn, kind: "decree", text: `The royal host meets ${who}'s men on the road and falls on them.` });
      const { far, ...march } = o;
      return stepOrder(ctx, { kind: "attack", units, x: met.x, y: met.y, target: met.id, house: met.owner, since: turn, resume: march, ...(o.face != null ? { face: o.face } : {}) }, turn, units, byId, shut);
    }
  }
  if (o.kind === "attack") {
    // The foe's men are followed where they go; gone (fallen, or home behind walls), the host stands, or, met on an
    // advance, takes up its march again (resume).
    const foe = (world.units ?? []).find((u) => u.id === o.target);
    if (!foe && o.resume) {
      record?.({ turn, kind: "decree", text: `The foe met on the road is gone; the royal host takes up its march${o.resume.city != null ? ` on ${cityName(o.resume.city)}` : ""}.`, city: o.resume.city ?? undefined });
      return stepOrder(ctx, { ...o.resume, units }, turn, units, byId, shut);
    }
    if (!foe) {
      record?.({ turn, kind: "decree", text: "The foe the royal host marched on is gone from the field; the host makes camp." });
      return [{ kind: "hold", units, since: turn, ...(o.face != null ? { face: o.face } : {}) }];
    }
    o.x = foe.x;
    o.y = foe.y;
    const beside = units.filter((id) => cheb(byId.get(id), foe) === 1);
    if (beside.length) send(`lua cmd ${Lua.strike(beside, foe.x, foe.y)}`);  // from beside them, each strikes once
    if (beside.length === units.length) { return [{ ...o, units, far: null }]; }
  }
  // Over the water (crossing): to the shore; there the crown raises and pays for the ships, and the host boards them
  // (one Lua call: realm_ferry_raise); at sea; ashore, the ships disbanded (realm_ferry_land); then the march goes on
  // to its goal. The ships are the King's while they carry his host: held from Freeciv's AI (realm_hold) and let go
  // only for their own sailing.
  if (o.sea && o.sea.phase !== "landed") {
    const sea = o.sea;
    const L = landOf();
    const held = new Set([...(meta.hostsHeld ?? []), ...(meta.siegeHeld ?? [])]);
    const go = (way, hulls = []) => {  // a step of the King's own, let go from any hold for it
      const ids = way.filter(([, w]) => w.length).map(([id]) => id);
      if (ids.length) send(`lua cmd ${Lua.homewardRelease(ids)}`);
      for (const [id, w] of way) if (w.length) send(`lua cmd ${Lua.walk(id, w)}`);
      const back = ids.filter((id) => held.has(id) || hulls.includes(id));
      if (back.length) send(`lua cmd ${Lua.homewardHold(back)}`);
    };
    if (!L) { return [{ kind: "hold", units, since: turn }]; }
    if (sea.phase === "coast") {
      if (units.every((id) => cheb(byId.get(id), sea.coast) === 0)) {
        const triremes = (world.units ?? []).filter((u) => u.owner === crown?.id && u.type === SHIP).map((u) => u.id);
        send(`lua cmd ${Lua.ferryRaise(crown?.id, units, sea.water.x, sea.water.y, sea.ships, sea.cost)}`);
        return [{ ...o, units, sea: { ...sea, phase: "raised", before: triremes } }];
      }
      const steps = stepsTo(sea.coast, new Set([...shut].filter((k) => k !== `${sea.coast.x},${sea.coast.y}`))) ?? stepsTo(sea.coast);
      go(units.map((id) => [id, steps ? wayOn(steps, byId.get(id), HOSTS.speed) : []]));
      return [{ ...o, units }];
    }
    if (sea.phase === "raised") {
      // The ships raised last season: the crown's new Triremes on the water where they were raised, the host in them.
      const fresh = (world.units ?? []).filter((u) => u.owner === crown?.id && u.type === SHIP && !(sea.before ?? []).includes(u.id) && u.x === sea.water.x && u.y === sea.water.y);
      const aboard = units.every((id) => { const u = byId.get(id); return u && u.x === sea.water.x && u.y === sea.water.y; });
      if (fresh.length < sea.ships || !aboard) {
        record?.({ turn, kind: "decree", text: (crown?.gold ?? 0) < sea.cost ? "The treasury could not pay for the ships; the royal host makes camp on the shore." : "No ships could be raised for the royal host; it makes camp on the shore." });
        if (fresh.length) {
          send(`lua cmd ${Lua.ferryLand(units, sea.coast.x, sea.coast.y)}`);
          shipsOff(ctx, turn, L, fresh.map((u) => u.id), sea.coast);
        }
        return [{ kind: "hold", units, since: turn }];
      }
      record?.({ turn, kind: "decree", text: `The royal host takes ship: the crown raises ${sea.ships === 1 ? "a ship" : `${sea.ships} ships`} for ${sea.cost} gold.` });
      o.sea = { ...sea, phase: "sail", hulls: fresh.slice(0, sea.ships).map((u) => u.id), before: undefined };
    }
    // At sea: the ships (and the host in them) sail toward the water beside the landing; there, the host comes ashore
    // and the ships put out to sea (shipsOff).
    const hulls = o.sea.hulls.map((id) => (world.units ?? []).find((u) => u.id === id && u.owner === crown?.id)).filter(Boolean);
    if (hulls.length < o.sea.hulls.length) {
      record?.({ turn, kind: "decree", text: "The ships carrying the royal host are lost." });
      return [{ kind: "hold", units, since: turn }];
    }
    const beside = round(L, o.sea.landing.x, o.sea.landing.y).filter(([x, y]) => sails(L, x, y, false));
    const near = new Set(beside.map(([x, y]) => `${x},${y}`));
    if (hulls.every((u) => near.has(`${u.x},${u.y}`)) && o.sea.walls) {
      // Under the walls of a town with no shore: the host stays aboard and lays siege from the ships, held there.
      send(`lua cmd ${Lua.homewardHold(o.sea.hulls)}`);
      record?.({ turn, kind: "decree", text: `The royal host's ships lie under the walls of ${o.city != null ? cityName(o.city) : "the town"}; there is no shore, and the men will storm it from the water.`, city: o.city ?? undefined });
      return [{ ...o, units, far: null, sea: { ...o.sea, phase: "landed" } }];
    }
    if (hulls.every((u) => near.has(`${u.x},${u.y}`))) {
      send(`lua cmd ${Lua.ferryLand(units, o.sea.landing.x, o.sea.landing.y)}`);
      shipsOff(ctx, turn, L, o.sea.hulls, o.sea.landing);
      record?.({ turn, kind: "decree", text: `The royal host comes ashore${o.city != null ? ` on the road to ${cityName(o.city)}` : ""}; the ships put out to sea.`, city: o.city ?? undefined });
      return [{ ...o, units, far: null, sea: { ...o.sea, phase: "landed" } }];
    }
    go(hulls.map((u) => [u.id, (seaRoad(L, [[u.x, u.y]], beside, false) ?? []).slice(1, 1 + (HULLS[u.type]?.speed ?? 1))]), o.sea.hulls);
    return [{ ...o, units }];
  }
  // There: on the place, or before the walls of a town that isn't the crown's (a march halts at another's gates).
  const goal = o.city != null ? world.cities.find((c) => c.id === o.city) : null;
  const reach0 = (goal && goal.owner !== crown?.id && o.kind === "march") || o.kind === "attack" ? 1 : 0;
  const there = units.every((id) => cheb(byId.get(id), o) <= reach0);
  if (there) {
    // At the walls of a town it marched on: the siege begins (campaigns.js) on whoever holds it now (the town
    // may have changed hands on the road: a rising, a war), if that is still a foe, and the host holds before them.
    const holder = goal && o.siege ? world.players.find((p) => p.id === goal.owner) : null;
    if (holder && holder.id !== crown?.id && !sworn(ctx, holder.id) && !(meta.campaigns ?? []).some((k) => k.city === goal.id)) {
      record?.({ turn, kind: "decree", text: `The royal host reaches ${cityName(goal.id)} and lays siege.`, city: goal.id });
      besiege?.({ city: goal.id, house: holder.id });
      return [{ kind: "hold", units, since: turn, siege: goal.id }];
    }
    if (!o.arrived) record?.({ turn, kind: "decree", text: o.kind === "garrison" ? `The royal host ${o.home ? "is home at" : "garrisons"} ${cityName(o.city)}.` : `The royal host has reached ${o.city != null ? cityName(o.city) : "the place the King named"}.`, city: o.city ?? undefined });
    return [o.kind === "march" ? { kind: "hold", units, since: turn } : { ...o, units, arrived: true }];
  }
  // A host that came no nearer last season (the sea, or gates shut to it) stands where it is.
  // Nearer is counted in steps over land where the way is known (around a lake is nearer too).
  const steps = stepsTo(o, new Set([...shut].filter((k) => k !== `${o.x},${o.y}`))) ?? stepsTo(o);
  const reach = (u) => (steps && steps.at(u) >= 0 ? steps.at(u) : cheb(u, o));
  const far = units.reduce((t, id) => t + reach(byId.get(id)), 0);
  if (o.far != null && far >= o.far && o.kind !== "attack") {  // (a foe followed may draw off a season; it isn't a wall)
    record?.({ turn, kind: "decree", text: `The royal host can go no nearer ${o.city != null ? cityName(o.city) : "the place the King named"}, and makes camp.`, city: o.city ?? undefined });
    return [{ kind: "hold", units, since: turn }];
  }
  const pinned = units.filter((id) => (meta.hostsHeld ?? []).includes(id));  // let go for their own steps, held again after
  if (pinned.length) send(`lua cmd ${Lua.homewardRelease(pinned)}`);
  for (const id of units) {
    // A march on another's town halts at its walls (reach0): the walk never steps onto the town's own tile, where
    // Freeciv's edit move would put the King's men inside an empty town without taking it (besiege_order_probe).
    const way = steps ? wayOn(steps, byId.get(id), HOSTS.speed, reach0) : [];
    send(`lua cmd ${way.length ? Lua.walk(id, way) : Lua.step(id, o.x, o.y, HOSTS.speed, reach0)}`);
  }
  if (pinned.length) send(`lua cmd ${Lua.homewardHold(pinned)}`);
  return [{ ...o, units, far }];
}

// The nearest foe's men an advancing host meets (data/hosts.json advance.reach tiles of any of its companies, or of the
// lead's road ahead this season): another house's soldiers in the field, not sworn to the crown (the attack order's
// foes), not in a town (a town is a siege's), on land the host can reach. Null when none.
// only: a house's id, when only its men (and the wild's) are fallen on (a siege march: never a third house's).
function metOnRoad(ctx, o, units, byId, only = null) {
  const { world } = ctx;
  const crown = crownOf(world);
  const reach = HOSTS.advance.reach;
  const lead = byId.get(Math.min(...units));
  const steps = stepsTo(o);
  const ahead = [...units.map((id) => byId.get(id)), ...(steps && lead ? wayOn(steps, lead, HOSTS.speed).map(([x, y]) => ({ x, y })) : [])];
  const towns = new Set((world.cities ?? []).map((c) => `${c.x},${c.y}`));
  const foes = (world.units ?? []).filter((u) => u.owner !== crown?.id && !CIVILIAN.has(u.type) && !SHIPS.has(u.type) && !towns.has(`${u.x},${u.y}`))
    .filter((u) => { const p = world.players.find((q) => q.id === u.owner); return p && !houseFor(p).crown && !sworn(ctx, p.id) && (only == null || p.id === only || houseFor(p).wild); })
    .map((u) => ({ u, d: Math.min(...ahead.map((p) => cheb(p, u))) }))
    .filter(({ u, d }) => d <= reach && roadTo(lead, u) >= 0)
    .sort((a, b) => a.d - b.d);
  return foes[0]?.u ?? null;
}

export function season(ctx, turn) {
  const { world, meta, send, record, besiege } = ctx;
  if (!world) return;
  supply(ctx, turn);
  peaceHome(ctx, turn);
  shipsOff(ctx, turn, landOf());
  // A host under the King's order is the King's, not Freeciv's AI's: the crown is AI-marshalled (realm.serv), and
  // the AI walked the King's men off the walls between seasons (and a marching host a tile off its road the season
  // it arrived), so no assault came and the siege broke (realm/tools/capture_chain_probe.sh). A host marching or
  // garrisoning, or holding before walls it besieges, is held from the AI (realm_hold, as the homeward men are),
  // let go only for its own steps; freed the season its order ends (a plain hold, at ease).
  const besieging = new Set((meta.campaigns ?? []).map((k) => k.city));
  // A siege over (campaigns.js: the town taken, tribute paid, the siege lifted, the host broken, the town gone to a
  // friend of the crown): the host before the walls doesn't stand there for ever. It marches into the town it took
  // and garrisons it, or turns for home to the King's seat (the herald's "your host gone by morning", the captains'
  // "bring the men home"); with no seat, it stands at ease where it is.
  const seat = ctx.crownSeat?.();
  const crownId = crownOf(world)?.id;
  meta.hostOrders = (meta.hostOrders ?? []).map((o) => {
    if (o.siege == null || o.kind !== "hold" || besieging.has(o.siege)) return o;
    const town = world.cities.find((c) => c.id === o.siege);
    const to = town && town.owner === crownId ? town : seat;
    if (!to) return { kind: "hold", units: o.units, since: o.since };
    return { kind: "garrison", units: o.units, x: to.x, y: to.y, city: to.id, since: turn, ...(to === seat ? { home: true } : {}) };
  });
  const keep = (orders) => orders.filter((o) => o.kind === "march" || o.kind === "garrison" || (o.kind === "hold" && o.siege != null)).flatMap((o) => o.units);
  const freed = (meta.hostsHeld ?? []).filter((id) => !keep(meta.hostOrders ?? []).includes(id));
  if (freed.length) send(`lua cmd ${Lua.homewardRelease(freed)}`);
  meta.hostsHeld = (meta.hostsHeld ?? []).filter((id) => !freed.includes(id));
  if (!(meta.hostOrders ?? []).length) { if (freed.length) chron.saveMeta(meta); return; }
  const crown = crownOf(world);
  const next = [];
  for (const o of meta.hostOrders) {
    // The King's hosts, or (homeward) a house's men going home: each walks among its own side's men.
    const side = o.owner ?? crown?.id;
    const byId = new Map(soldiersOf(world, side).map((u) => [u.id, u]));
    const shut = new Set([...(world.cities ?? []), ...(world.units ?? [])].filter((x) => x.owner !== side).map((x) => `${x.x},${x.y}`));
    const units = o.units.filter((id) => byId.has(id));
    // The host is no more (a host raised this season may not be in the world yet: it waits a season for it).
    if (!units.length) { if (o.raised && turn <= (o.since ?? 0) + 1) next.push(o); continue; }
    if (o.kind === "homeward") {
      const seat = world.cities.find((c) => c.id === o.city && c.owner === o.owner);
      // Home (or the seat lost): the men disband into its work, or stand where they are, free again.
      if (!seat || units.every((id) => cheb(byId.get(id), o) === 0)) {
        if (seat) for (const id of units) send(`lua cmd ${Lua.disbandHome(id, seat.id)}`);
        else send(`lua cmd ${Lua.homewardRelease(units)}`);
        continue;
      }
      const steps = stepsTo(o, new Set([...shut].filter((k) => k !== `${o.x},${o.y}`))) ?? stepsTo(o);
      const far = units.reduce((t, id) => t + (steps && steps.at(byId.get(id)) >= 0 ? steps.at(byId.get(id)) : cheb(byId.get(id), o)), 0);
      if (o.far != null && far >= o.far) {  // no nearer: they stay where they are, free again
        send(`lua cmd ${Lua.homewardRelease(units)}`);
        continue;
      }
      for (const id of units) send(`lua cmd ${Lua.homewardStep(id, steps ? wayOn(steps, byId.get(id), HOSTS.speed) : [])}`);
      next.push({ ...o, units, far });
      continue;
    }
    if (o.kind === "warpath") {
      const goal = world.cities.find((c) => c.id === o.city);
      const free = () => send(`lua cmd ${Lua.homewardRelease(units)}`);
      if (!goal || goal.owner === o.owner) { free(); continue; }
      if (units.every((id) => cheb(byId.get(id), goal) <= 1)) {
        if (o.join) {
          send(`lua cmd ${Lua.bannersJoin(units, goal.id)}`);
          record?.({ turn, kind: "decree", text: `${houseName(world, o.owner)}'s men reach ${cityName(goal.id)} and join the royal host.`, city: goal.id });
        } else {
          record?.({ turn, kind: "rebellion", text: `${houseName(world, o.owner)}'s host reaches the walls of ${cityName(goal.id)}.`, city: goal.id });
          free();
        }
        continue;
      }
      const steps = stepsTo(goal, new Set([...shut].filter((k) => k !== `${goal.x},${goal.y}`))) ?? stepsTo(goal);
      const far = units.reduce((t, id) => t + (steps && steps.at(byId.get(id)) >= 0 ? steps.at(byId.get(id)) : cheb(byId.get(id), goal)), 0);
      if (o.far != null && far >= o.far) { free(); continue; }  // no nearer: the AI takes them from here
      for (const id of units) send(`lua cmd ${Lua.homewardStep(id, steps ? wayOn(steps, byId.get(id), HOSTS.speed, 1) : [])}`);
      next.push({ ...o, units, far });
      continue;
    }
    const stepped = stepOrder(ctx, o, turn, units, byId, shut);
    next.push(...stepped);
  }
  const held = keep(next).filter((id) => !meta.hostsHeld.includes(id));
  if (held.length) send(`lua cmd ${Lua.homewardHold(held)}`);
  meta.hostsHeld.push(...held);
  save(meta, next);
}
