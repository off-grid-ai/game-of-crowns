// Where two houses stand with each other, decided once (duplication audit M8). Before this, four places each read
// "at war" their own way: Freeciv's raw atWarWith (town atWar, war-join odds, campaigns, the goal's count), the
// reign's ambitions (atWarWith less the court's truce), the King's wars (meta.wars) and the houses panel. A truce
// counted as war everywhere but the ambitions. Now every caller asks stance(ctx, a, b).
//
// stance(ctx, a, b) -> "war" | "truce" | "peace" | "allied", by this precedence:
//   1. truce   a truce the court keeps between the two houses (court.truces: the house key, or their lords' key;
//              season.js houseTruce and characters.js makeTruce write it) or Freeciv's armistice between them.
//              A truce is never war: the court's truce is written to Freeciv only at the next sitting, so until then
//              Freeciv still says War and the truce must win.
//   2. war     the King's declared war (meta.wars), a pretender on the march against the crown (stakes usurper), or
//              Freeciv's War, except the crown's old diplomacy with a house warm to it (favour at steady or more and
//              no war the King declared: not a cause, the same reading the houses' wars always gave).
//   3. allied  Freeciv's alliance, or a house sworn to the crown by oath (meta.alliances, until its turn).
//   4. peace   anything else (Freeciv's peace, cease-fire, no contact).
// atWar(ctx, a, b) is stance(...) === "war". endTruce is the one way a declared war breaks a standing truce.
// engineWar(ctx, a, b) is Freeciv's raw record, only for diplomacy writers deciding whether Freeciv needs telling.
//
// ctx: { world, meta, court, detail (a function or the detail itself), favourOf?, stakes? }: the realm's context
// (server.js realmCtx) or any context carrying those. Without court, only Freeciv's armistice counts as a truce.
import { crownOf } from "./realm.js";
import { BANDS } from "./favour.js";

export const STANCES = ["war", "truce", "peace", "allied"];

const detailOf = (ctx) => (typeof ctx?.detail === "function" ? ctx.detail() : ctx?.detail) ?? null;
const rowOf = (d, pid) => d?.players?.find?.((p) => p.slot === pid) ?? d?.players?.[pid] ?? null;
const turnOf = (ctx) => ctx?.world?.turn ?? ctx?.court?.turnNow ?? 0;

// The court's truce between two houses: the house key (a commanded peace binds the houses, whoever leads them) or
// their lords' own key (court.truce reads both when both houses have a lord).
export function courtTruce(ctx, a, b) {
  const court = ctx?.court;
  if (!court) return false;
  const until = court.truces?.[`h:${Math.min(a, b)}:${Math.max(a, b)}`];
  if (until != null && until > turnOf(ctx)) return true;
  const la = court.lordOfHouse?.(a), lb = court.lordOfHouse?.(b);
  return !!(la && lb && court.truce?.(la.id, lb.id));
}

// Freeciv's own record of war between a and b: what a diplomacy writer checks before it writes a war (so it doesn't
// reload Freeciv for a war it already has). Never the realm's answer to "are they at war": that is atWar.
export function engineWar(ctx, a, b) {
  const d = detailOf(ctx);
  return (rowOf(d, a)?.atWarWith ?? []).includes(b) || (rowOf(d, b)?.atWarWith ?? []).includes(a);
}

// The King's declared war between a and b (one of them the crown), from war.js's store (meta.wars).
const kingsWar = (ctx, a, b, crownId) => crownId != null && (a === crownId || b === crownId)
  && (ctx?.meta?.wars ?? []).some((w) => Number(w.house) === (a === crownId ? b : a));

export function stance(ctx, a, b) {
  a = Number(a); b = Number(b);
  if (!Number.isFinite(a) || !Number.isFinite(b) || a === b) return "peace";
  const d = detailOf(ctx);
  const ra = rowOf(d, a), rb = rowOf(d, b);
  // 1. A truce, the court's or Freeciv's armistice.
  if (courtTruce(ctx, a, b)) return "truce";
  if ((ra?.truces ?? []).some((t) => t.with === b) || (rb?.truces ?? []).some((t) => t.with === a)) return "truce";
  // 2. War.
  const crownId = crownOf(ctx?.world)?.id ?? null;
  if (kingsWar(ctx, a, b, crownId)) return "war";
  const u = ctx?.stakes?.s?.usurper;
  if (u?.stage === "march" && crownId != null && ((a === crownId && b === u.house) || (b === crownId && a === u.house))) return "war";
  if (engineWar(ctx, a, b)) {
    const other = a === crownId ? b : b === crownId ? a : null;
    const warm = other != null && typeof ctx?.favourOf === "function" && (ctx.favourOf(other) ?? 0) >= BANDS.steady;
    if (!warm) return "war";
  }
  // 3. Allied.
  if ((ra?.allies ?? []).includes(b) || (rb?.allies ?? []).includes(a)) return "allied";
  if (crownId != null && (a === crownId || b === crownId)) {
    const other = a === crownId ? b : a;
    if ((ctx?.meta?.alliances?.[other] ?? -1) > turnOf(ctx)) return "allied";  // as campaigns.js sworn
  }
  return "peace";
}

export const atWar = (ctx, a, b) => stance(ctx, a, b) === "war";

// Every house `a` is at war with, among `ids` (default: every player).
export function foesOf(ctx, a, ids = (ctx?.world?.players ?? []).map((p) => p.id)) {
  return ids.filter((b) => b !== a && atWar(ctx, a, b));
}

// Each player's stance toward every other, {pid: {otherPid: stance}} (for /world players[].stance).
export function table(ctx) {
  const ids = (ctx?.world?.players ?? []).map((p) => p.id);
  return Object.fromEntries(ids.map((a) => [a, Object.fromEntries(ids.filter((b) => b !== a).map((b) => [b, stance(ctx, a, b)]))]));
}

// A war declared on a house the court holds a truce with breaks the truce (the King broke his word): the house key
// and their lords' key go, so stance reads war from then on. The one truce breaker; the truce writers stay
// season.js houseTruce and characters.js makeTruce. people: the two named people who made the war, when they are not
// (or not only) their houses' lords (characters.js: a story's attacker and defender), whose own truce goes too.
// Returns true when a truce stood.
export function endTruce(ctx, a, b, people = null) {
  const court = ctx?.court;
  if (!court?.truces) return false;
  const keys = [`h:${Math.min(a, b)}:${Math.max(a, b)}`];
  const la = court.lordOfHouse?.(a), lb = court.lordOfHouse?.(b);
  if (la && lb) keys.push([la.id, lb.id].sort().join(":"));
  if (people?.[0] != null && people?.[1] != null) keys.push([people[0], people[1]].sort().join(":"));
  let stood = false;
  for (const k of keys) if (k in court.truces) { stood = true; delete court.truces[k]; }
  if (stood) court.saveCourt?.();
  return stood;
}
