// Everything that happens in the realm, told once (duplication REPORT M2). happen() is the one emit point on the
// bridge: a chronicle line, a town falling into riot or hunger, what the 3D town's folk saw (POST /minds/witness),
// a ruling's echo, a death in a household, a tithe raised. One vocabulary, realm/data/happenings.json, which the
// realm's happen.gd reads too: what a kind moves in a mind, how far it is seen, whether word of it travels.
//
// And who learns of it, and when (perception; the one place it is decided): those who saw it at once; the rest of
// their town a little after; then word travels the country by distance, faster along a trade road and between one
// lord's towns, weaker the further it goes, until it is too faint for common folk to hear. Minds change only when
// they perceive (onPerceive); nobody knows of a thing the moment it happens across the realm.
//
//   happen(ev)                 post a happening: {kind, text, city | at:{x,y}, who:[mind ids], turn, cast, by, on,
//                              spread (false: its town only), everywhere ("here"|"lands"|"realm": the whole realm at
//                              once, e.g. the tithe), folkOnly, hereSuffix, source}. Returns the happening.
//   on(key, fn)                the raw stream: fn(happening) for every one, as it happens (keyed: re-registering a key
//                              replaces it, so a new realm's listener never doubles the old one's)
//   onPerceive(key, fn)        perception: fn(happening, [{city, near, strength, who?}]) when word reaches people
//   pump()                     deliver the word that has arrived by now (happen() and the minds' season call it)
//   watchTowns(world)          the one detector of a town falling into riot, hunger, feast, siege or levy
//   use({world, roads, now})   what perception reads; open(dir) / flush() keep word in flight across a restart
//   catchUp(chronicle)         the chronicle lines since the one high-water mark (chronicleSeq), never replayed

import fs from "node:fs";
import path from "node:path";
import { cityName, houseFor } from "./narrator.js";

export const H = JSON.parse(fs.readFileSync(new URL("../realm/data/happenings.json", import.meta.url), "utf8"));
export const KINDS = H.kinds;
export const WORD = H.word;
const PACE = (() => { try { return JSON.parse(fs.readFileSync(new URL("./data/pace.json", import.meta.url), "utf8")); } catch { return {}; } })();

// A kind's row ({reach_m, spreads, moves, remember, weight, group, onset}); a kind the table lacks is the default's.
export const spec = (kind) => KINDS[kind] ?? H.default;
const group = (kind) => spec(kind).group ?? kind;

// The one classifier: an old stream's kind (and a chronicle line's words) onto the vocabulary.
export function kindOf(e) {
  const raw = typeof e === "string" ? e : String(e?.kind ?? "");
  const text = typeof e === "string" ? "" : String(e?.text ?? "");
  for (const r of H.classify ?? []) {
    if (r.kind && r.kind !== raw) continue;
    if (r.not?.includes(raw)) continue;
    if (r.ends && !(typeof e === "object" && e?.ends)) continue;
    if (r.text && !new RegExp(r.text, "i").test(text)) continue;
    return r.becomes;
  }
  return H.aliases?.[raw] ?? raw;
}

// --- state --------------------------------------------------------------------------------------------------------

// chronicleSeq: the high-water mark of chronicle lines (server.js writeRecord seq) that have entered the stream, the
// one mark (minds.js keeps none): a restart never replays a chronicle line into happen (catchUp, happen).
const fresh = () => ({ seq: 0, recent: [], pending: [], events: {}, seen: {}, looked: {}, chronicleSeq: null });
let S = fresh();
let file = null;
let dirty = false;
let markDue = false;  // the chronicle mark moved: written before happen() returns (a crash never replays the line)
const subs = new Map();
const perceivers = new Map();
let cfg = { world: () => null, roads: () => [], now: null };
let clock = { turn: null, since: 0 };

// A realm opened: its word still on the roads, its towns' last seen states (state/happen.json).
export function open(dir) {
  file = dir ? path.join(dir, "happen.json") : null;
  S = fresh();
  clock = { turn: null, since: 0 };
  if (file && fs.existsSync(file)) {
    try { Object.assign(S, JSON.parse(fs.readFileSync(file, "utf8")), { recent: [] }); } catch { /* a broken file: word in flight is lost, nothing else */ }
  }
}

export function flush() {
  if (!file || !dirty) return;
  dirty = false;
  fs.writeFileSync(file, JSON.stringify({ seq: S.seq, pending: S.pending, events: S.events, seen: S.seen, looked: S.looked, chronicleSeq: S.chronicleSeq }));
}

// --- the chronicle's high-water mark ------------------------------------------------------------------------------

export const chronicleMark = () => S.chronicleSeq;

// A realm whose happen.json predates the mark (minds.json kept it as seen.seq): adopt that once, never lowering ours.
export function adoptChronicleMark(seq) {
  if (seq == null || !Number.isFinite(Number(seq))) return;
  if (S.chronicleSeq == null || Number(seq) > S.chronicleSeq) { S.chronicleSeq = Number(seq); dirty = true; }
}

// On opening a realm: the chronicle lines written since the stream last took one, each a happening; a realm new to
// the stream starts with its last `fresh` lines (a few seasons' news). Lines at or under the mark are never replayed.
export function catchUp(chronicle, freshLines = 30) {
  const last = chronicle?.[chronicle.length - 1]?.seq ?? 0;
  if (S.chronicleSeq == null) S.chronicleSeq = Math.max(0, last - freshLines);
  for (const e of chronicle ?? []) if (e?.text && e.seq > S.chronicleSeq) happen({ ...e, source: "chronicle" });
  if (last > (S.chronicleSeq ?? 0)) S.chronicleSeq = last;
  dirty = true;
  flush();
}

export function use(c) {
  cfg = { ...cfg, ...c };
}

export function on(key, fn) {
  if (fn) subs.set(key, fn); else subs.delete(key);
}

export function onPerceive(key, fn) {
  if (fn) perceivers.set(key, fn); else perceivers.delete(key);
}

// The day the realm stands at: the season's start, and how far through it the realm has run on the wall clock
// (a season lasts data/pace.json season seconds), so word travels within a season, not only between them.
export function now() {
  if (cfg.now) return cfg.now();
  const D = WORD.days_per_season;
  const turn = Number(cfg.world()?.turn ?? 0) || 0;
  const t = Date.now();
  if (clock.turn !== turn) clock = { turn, since: t };
  const into = Math.min(0.999, (t - clock.since) / 1000 / Math.max(1, cfg.seasonSeconds ?? PACE.season ?? 40));
  return turn * D + into * D;
}

export const recent = (n = 20) => S.recent.slice(-n);

// --- the one emit -------------------------------------------------------------------------------------------------

// Where a happening is: its town, the town nearest the spot it names, or a town named in its words; else the house
// its words name (placeless news: their lord's lands hear it closer).
function placeOf(ev, world) {
  const cities = world?.cities ?? [];
  if (ev.city != null && cities.some((c) => c.id === Number(ev.city))) return { city: Number(ev.city) };
  if (ev.city != null && !cities.length) return { city: Number(ev.city) };
  if (ev.at && Number.isFinite(ev.at.x) && cities.length) {
    const near = [...cities].sort((a, b) => Math.hypot(a.x - ev.at.x, a.y - ev.at.y) - Math.hypot(b.x - ev.at.x, b.y - ev.at.y))[0];
    return { city: near.id };
  }
  const text = String(ev.text ?? "");
  const named = cities.find((c) => { const n = cityName(c.id); return n && text.includes(n); });
  if (named) return { city: named.id };
  const house = (world?.players ?? []).find((p) => { const h = houseFor(p)?.name; return h && text.includes(h.replace("House ", "")); });
  return { city: null, house: house?.id ?? null };
}

export function happen(input) {
  const ev = take(input);
  if (markDue) { markDue = false; flush(); }  // the mark is on disk with the chronicle line (server.js appends it first)
  return ev;
}

function take(input) {
  if (!input || (!input.kind && !input.text)) return null;
  const kind = kindOf(input);
  const sp = spec(kind);
  if (sp.ignore) return null;
  const world = cfg.world();
  const turn = Number(input.turn ?? world?.turn ?? 0) || 0;
  const { city, house } = placeOf(input, world);
  const who = (input.who ?? []).map((x) => (typeof x === "number" || /^\d+$/.test(String(x)) ? (city != null ? `folk:${city}:${x}` : String(x)) : String(x)));
  const source = input.source ?? "bridge";
  // A chronicle line enters once: at or under the mark it already has (a restart, a replay), it is not news again.
  if (source === "chronicle" && input.seq != null && Number.isFinite(Number(input.seq))) {
    if (S.chronicleSeq != null && Number(input.seq) <= S.chronicleSeq) return null;
    S.chronicleSeq = Number(input.seq);
    dirty = true;
    markDue = true;
  }
  // One happening, however many streams tell it: the chronicle's line, the town's state and what the folk saw.
  if (input.seq != null) { const same = S.recent.find((e) => e.seq === input.seq); if (same) return same; }
  // Two chronicle lines of one kind in one town and season are two happenings (two battles); anything else told of
  // the same kind, town and season (the town's state, what the folk saw, a line about it) is the same one.
  const twin = city == null ? null : S.recent.find((e) => e.city === city && e.turn === turn && group(e.kind) === group(kind)
    && (e.text === input.text || source !== "chronicle" || e.sources.some((x) => x !== "chronicle")));
  if (twin) {
    if (!twin.sources.includes(source)) twin.sources.push(source);
    if (!twin.text && input.text) twin.text = input.text;
    if (input.seq != null && twin.seq == null) twin.seq = input.seq;
    if (who.length) {
      const fresh = who.filter((id) => !twin.who.includes(id));
      twin.who.push(...fresh);
      if (fresh.length) deliver(twin, [{ city, near: "saw", who: fresh, strength: strengthOf(twin, "saw") }]);
    }
    return twin;
  }
  const ev = {
    id: `h${++S.seq}`, kind, raw: input.kind ?? null, text: String(input.text ?? ""), city, house: house ?? null,
    turn, day: now(), who, cast: (input.cast ?? []).map(String), by: input.by ?? null, on: input.on ?? null,
    spreads: input.spread ?? sp.spreads, everywhere: input.everywhere ?? null, folkOnly: Boolean(input.folkOnly),
    hereSuffix: input.hereSuffix ?? null, power: input.power ?? 1, seq: input.seq ?? null, source, sources: [source], reached: 0,
  };
  S.recent.push(ev);
  if (S.recent.length > 200) S.recent.shift();
  for (const fn of subs.values()) { try { fn(ev); } catch (err) { console.error("happen listener:", err.message); } }
  const { atOnce, later } = audience(ev, world);
  if (atOnce.length) deliver(ev, atOnce);
  if (later.length) {
    S.events[ev.id] = slim(ev);
    for (const a of later) S.pending.push({ id: ev.id, ...a });
    dirty = true;
  }
  pump();
  return ev;
}

const slim = (ev) => ({ id: ev.id, kind: ev.kind, text: ev.text, city: ev.city, house: ev.house, turn: ev.turn, day: ev.day, cast: ev.cast, folkOnly: ev.folkOnly, power: ev.power, source: ev.source, reached: 0 });

// --- perception ---------------------------------------------------------------------------------------------------

export function strengthOf(ev, near, dist = 0) {
  const fade = Math.max(WORD.fade_floor, 1 - dist * WORD.fade_per_tile);
  return (spec(ev.kind).weight ?? 0) * (ev.power ?? 1) * (WORD.near[near] ?? 0) * (near === "saw" || near === "here" ? 1 : fade);
}

// Who learns of it and when: [{city, near, strength, who?}] now, and the same with a due day for word on its way.
export function audience(ev, world) {
  const atOnce = [], later = [];
  const heard = (a) => a.near === "saw" || a.strength >= WORD.hear_below;
  if (ev.everywhere) {
    const a = { city: null, near: ev.everywhere, strength: strengthOf(ev, ev.everywhere) };
    if (heard(a)) atOnce.push(a);
    return { atOnce, later };
  }
  const cities = world?.cities ?? [];
  const src = cities.find((c) => c.id === ev.city) ?? (ev.city != null ? { id: ev.city, x: 0, y: 0, owner: null } : null);
  if (!src) {
    // Placeless news (a death at court, a house's quarrel): its house's lands hear it closer, the rest as a rumour.
    for (const c of cities) {
      const near = ev.house != null && c.owner === ev.house ? "lands" : "realm";
      const a = { city: c.id, near, strength: strengthOf(ev, near) };
      if (heard(a)) atOnce.push(a);
    }
    return { atOnce, later };
  }
  if (ev.who.length) atOnce.push({ city: src.id, near: "saw", who: ev.who, strength: strengthOf(ev, "saw") });
  if (spec(ev.kind).private) return { atOnce, later };  // a grief of their own: only those it befell know it
  const town = { city: src.id, near: "here", strength: strengthOf(ev, "here") };
  if (heard(town)) (ev.who.length ? later.push({ ...town, due: ev.day + WORD.same_town_days }) : atOnce.push(town));
  if (!ev.spreads) return { atOnce, later };
  const roads = new Set((cfg.roads?.() ?? []).map((r) => `${Math.min(r.from, r.to)}-${Math.max(r.from, r.to)}`));
  for (const c of cities) {
    if (c.id === src.id) continue;
    const dist = Math.hypot((c.x ?? 0) - (src.x ?? 0), (c.y ?? 0) - (src.y ?? 0));
    const lands = src.owner != null && c.owner === src.owner;
    const near = lands ? "lands" : "realm";
    const strength = strengthOf(ev, near, dist);
    if (strength < WORD.hear_below) continue;
    const road = roads.has(`${Math.min(c.id, src.id)}-${Math.max(c.id, src.id)}`);
    const days = dist * WORD.days_per_tile * (road ? WORD.road : 1) * (lands ? WORD.house : 1);
    later.push({ city: c.id, near, strength, due: ev.day + days });
  }
  return { atOnce, later };
}

function deliver(ev, list) {
  for (const fn of perceivers.values()) {
    try { ev.reached = (ev.reached ?? 0) + (Number(fn(ev, list)) || 0); } catch (err) { console.error("happen perceiver:", err.message); }
  }
}

// The word that has arrived by now, delivered, each happening's arrivals together.
export function pump() {
  if (!S.pending.length) return 0;
  const t = now();
  const due = S.pending.filter((p) => p.due <= t);
  const stale = S.pending.filter((p) => p.due > t && t - (S.events[p.id]?.day ?? t) > WORD.keep_days);
  if (!due.length && !stale.length) return 0;
  S.pending = S.pending.filter((p) => p.due > t && !stale.includes(p));
  const by = new Map();
  for (const p of due) (by.get(p.id) ?? by.set(p.id, []).get(p.id)).push({ city: p.city, near: p.near, strength: p.strength });
  for (const [id, list] of by) { const ev = S.events[id]; if (ev) deliver(ev, list); }
  const live = new Set(S.pending.map((p) => p.id));
  for (const id of Object.keys(S.events)) if (!live.has(id)) delete S.events[id];
  dirty = true;
  return due.length;
}

// Word still on its way: [{id, kind, city, near, due}] (probes and the debug route).
export const inFlight = () => S.pending.map((p) => ({ ...p, kind: S.events[p.id]?.kind }));

// --- town states: the one detector of a town falling into something -----------------------------------------------

const flag = (c, f) => Boolean(f.split(".").reduce((o, k) => (o == null ? o : o[k]), c));

// A town's first look sets what it simply is; after that, each rise of riot, hunger, feast, siege or levy (onsets in
// happenings.json) is a happening, once per spell. Safe to call from anywhere and as often as liked.
export function watchTowns(world) {
  for (const c of world?.cities ?? []) {
    const first = !S.looked[c.id];
    for (const [kind, flags] of Object.entries(H.onsets ?? {})) {
      const key = `${c.id}:${kind}`;
      const isOn = flags.some((f) => flag(c, f));
      if (isOn && !S.seen[key] && !first) happen({ kind, city: c.id, turn: world.turn, source: "state", text: String(spec(kind).onset ?? "").replace("{town}", cityName(c.id) ?? "the town") });
      if (isOn !== Boolean(S.seen[key])) { S.seen[key] = isOn; dirty = true; }
    }
    if (first) { S.looked[c.id] = true; dirty = true; }
  }
}
