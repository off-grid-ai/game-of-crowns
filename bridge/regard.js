// How anyone feels about anyone, one store (duplication REPORT M3). Every who-to-whom feeling in the realm is one
// directed edge {trust, warmth} in -1..1: a townsman's bond to his neighbour, a lord's opinion of another, a
// bannerman's loyalty to his liege, a house's favour toward the crown, a house's grudge against another house. The
// old scales are views of it, never numbers of their own:
//
//   opinion(a, b)   -100..100  = 100 x warmth            (characters.js relationships[b].opinion)
//   loyalty(a, l)   0..100     = 50 + 50 x trust          (characters.js c.loyalty, toward his liege or the King)
//   favour(pid)     0..100     = 50 + 50 x warmth of the house toward the crown (the favour book's numbers)
//   bond(a, b)      {trust, warmth, note}                 (minds.js bonds)
//
// Two rules keep the views from contradicting each other:
// - A great lord speaks for his house (resolver): his regard of the King is his house's favour, and his regard of
//   another great lord is his house's of that house. A lord who loathes the King cannot sit in a house at favour 70.
// - Trust never strays further than data/favour.json regard.gap from warmth: nobody is loyal to a man they hate.
//   Warmth leads; on the house-to-crown edge it is the favour itself, so loyalty bends to favour, never the reverse.
//
// The house-to-crown warmth is kept in the favour book's own table (bindFavour: state/favour.json, written by
// favourbook.js shiftFavour, the one writer of favour); every other edge in state's regard.json.
// Houses' regard of each other moves with what passes between them: a happening with by (the doer's house id) and
// on (the sufferer's) moves the sufferer's regard of the doer by data/favour.json regard.between (happen.js).

import fs from "node:fs";
import path from "node:path";
import { REGARD, UNSET } from "./favour.js";
import * as Happen from "./happen.js";

export const KING = "king";
export const houseKey = (pid) => `house:${pid}`;
const clamp = (v, lo = -1, hi = 1) => Math.max(lo, Math.min(hi, v));
const r2 = (v) => Math.round(v * 1000) / 1000;

let S = { edges: {}, adopted: {} };
let file = null;
let timer = null;
let favourMap = null;
let resolve = (id) => String(id);

// A realm opened: its edges (state regard.json), and nothing of the realm before.
export function open(dir) {
  file = dir ? path.join(dir, "regard.json") : null;
  S = { edges: {}, adopted: {} };
  favourMap = null;
  resolve = (id) => String(id);
  if (file && fs.existsSync(file)) {
    try { const saved = JSON.parse(fs.readFileSync(file, "utf8")); S = { edges: saved.edges ?? {}, adopted: saved.adopted ?? {} }; } catch { /* unreadable: starts empty, migrated again from the people's files */ }
  }
}

export function save() {
  if (!file || timer) return;
  timer = setTimeout(flush, 5000);
  timer.unref?.();
}

export function flush() {
  clearTimeout(timer);
  timer = null;
  if (file) fs.writeFileSync(file, JSON.stringify(S));
}

// The favour book's table: house id -> 0..100 (server.js `favour`). It is the house-to-crown warmth's own storage.
export function bindFavour(map) {
  if (map) favourMap = map;
}

// Who an id stands for: the Court maps a living great lord to his house (`house:<pid>`); anyone else is themself.
export function resolver(fn) {
  resolve = fn ? (id) => String(fn(String(id)) ?? id) : (id) => String(id);
}
export const who = (id) => resolve(id);

// What the store last wrote to (or read from) a person's own file (characters.js): {s: loyalty and opinions, m:
// memories}. A file that no longer matches was edited by hand, by fresh.js or a baseline copy: it is read again.
export const adopted = (id) => (typeof S.adopted[id] === "object" ? S.adopted[id] : null);
export function markAdopted(id, sig) { S.adopted[id] = { ...(adopted(id) ?? {}), ...sig }; save(); }

const isFavourEdge = (A, B) => B === KING && A.startsWith("house:");
const favourWarmth = (A) => {
  const pid = A.slice(6);
  const f = favourMap?.[pid];
  return f == null ? null : clamp((Number(f) - 50) / 50);
};
const couple = (t, w) => clamp(t, w - REGARD.gap, w + REGARD.gap);

// The edge a to b, as stored (resolved), or null.
function stored(A, B) {
  return S.edges[A]?.[B] ?? null;
}

// a's regard of b: {trust, warmth, note}; nobody's regard of a stranger is 0, 0.
export function of(a, b) {
  const A = resolve(a), B = resolve(b);
  const e = stored(A, B);
  let warmth = e?.warmth ?? 0;
  if (isFavourEdge(A, B)) warmth = favourWarmth(A) ?? clamp((UNSET - 50) / 50);
  return { trust: couple(e?.trust ?? 0, warmth), warmth, note: e?.note ?? "" };
}

// Whether a holds any regard of b at all (a bond, a grudge).
export const has = (a, b) => Boolean(stored(resolve(a), resolve(b)));

function write(A, B, { trust, warmth, note }) {
  if (A === B) return;
  const row = (S.edges[A] ??= {});
  const e = (row[B] ??= { trust: 0, warmth: 0 });
  if (warmth != null && !isFavourEdge(A, B)) e.warmth = r2(clamp(warmth));
  if (trust != null) e.trust = r2(clamp(trust));
  if (note) e.note = String(note).slice(0, 120);
  save();
}

// Moves a's regard of b. Warmth leads: trust is pulled along to stay within the gap. On a house's edge to the crown
// warmth is favour, which only the favour book moves (favourbook.js shiftFavour): here only its trust moves.
export function shift(a, b, { trust = 0, warmth = 0, note } = {}) {
  const A = resolve(a), B = resolve(b);
  if (A === B) return of(a, b);
  const cur = of(a, b);
  const w = isFavourEdge(A, B) ? cur.warmth : clamp(cur.warmth + warmth);
  // A trust moved past the gap drags warmth with it (a regent who owes the King everything comes to like him),
  // except where warmth is favour: there trust stops at the gap.
  let t = clamp(cur.trust + trust);
  let w2 = w;
  if (!isFavourEdge(A, B) && trust && Math.abs(t - w) > REGARD.gap) w2 = clamp(t - Math.sign(t - w) * REGARD.gap);
  // (On the house-to-crown edge before the favour book is bound, trust is kept as given; reading couples it.)
  if (!(isFavourEdge(A, B) && !favourMap)) t = couple(t, w2);
  write(A, B, { trust: t, warmth: w2, note });
  return of(a, b);
}

// Sets a's regard of b outright (a value given whole: a fresh realm's old quarrel, the King rewriting a man).
export function set(a, b, { trust, warmth, note } = {}) {
  const cur = of(a, b);
  return shift(a, b, { trust: trust == null ? 0 : trust - cur.trust, warmth: warmth == null ? 0 : warmth - cur.warmth, note });
}

// --- the old scales, as views -------------------------------------------------------------------------------------

export const opinion = (a, b) => Math.round(of(a, b).warmth * 100);
export const setOpinion = (a, b, v) => set(a, b, { warmth: clamp(Number(v) / 100) });
export const loyalty = (a, liege = KING) => Math.round(50 + 50 * of(a, liege).trust);
export const setLoyalty = (a, liege, v) => set(a, liege ?? KING, { trust: clamp((Number(v) - 50) / 50) });
export function favour(pid) {
  const f = favourMap?.[pid];
  return f != null ? Number(f) : Math.round(50 + 50 * of(houseKey(pid), KING).warmth);
}
// Favour's warmth for a number on the favour scale (favourbook.js: the one writer of the house-to-crown edge).
export const warmthOfFavour = (f) => clamp((Number(f) - 50) / 50);

// Everyone a holds regard of: {id: {trust, warmth, note}} (minds.js bonds; who a mind is tied to).
export function ties(a) {
  const A = resolve(a);
  const out = {};
  for (const [B, e] of Object.entries(S.edges[A] ?? {})) out[B] = { trust: couple(e.trust, e.warmth), warmth: e.warmth, note: e.note ?? "" };
  return out;
}

// A seat passes (characters.js die): a lord's heir carries his house's grudges at the heir's share; anyone else's
// heir takes the dead one's own ties at that share.
export function inherit(from, to) {
  const F = String(from), T = resolve(to);
  const k = REGARD.heir;
  if (T.startsWith("house:")) {
    for (const [B, e] of Object.entries(S.edges[T] ?? {})) if (!isFavourEdge(T, B)) { e.warmth = r2(e.warmth * k); e.trust = r2(couple(e.trust * k, e.warmth)); }
  }
  for (const [B, e] of Object.entries(S.edges[F] ?? {})) if (B !== T && !stored(T, B)) write(T, B, { trust: e.trust * k, warmth: e.warmth * k });
  save();
}

// What passes between two houses moves the one it was done to (and, for a kind deed both ways, the doer too).
export function between(kind, by, on) {
  const m = REGARD.between?.[kind];
  if (!m || by == null || on == null || Number(by) === Number(on)) return false;
  shift(houseKey(on), houseKey(by), { trust: m.trust ?? 0, warmth: m.warmth ?? 0 });
  if (m.both) shift(houseKey(by), houseKey(on), { trust: m.trust ?? 0, warmth: m.warmth ?? 0 });
  return true;
}

// The one stream: a happening between two houses (by, on) moves their regard.
Happen.on("regard", (ev) => { if (ev.by != null && ev.on != null) between(ev.kind, ev.by, ev.on); });
