// Minds: every person in Aldmere remembers, wants, feels and makes a plan for
// the day (docs/MINDS.md is the contract). Commoners become lasting minds,
// seeded from townsfolk.js, their tale and what they have said to you; the
// named keep their Court record and gain mood, beliefs, bonds and a plan here.
// The chronicle and what the 3D town shows become their memories; attention
// decides who thinks with the model and who goes by rules.
//
// One owner each (duplication REPORT M2, M3, M4, M9): what happens reaches a mind only through happen.js (perceive:
// who saw it, who heard and when; the moves are realm/data/happenings.json's); how a mind regards anyone is
// regard.js (bonds are a view of it); a named person's memory is here and nowhere else (characters.js reads it:
// note, recall); a town's grief is the mean of its folk's (townGrief, mourning: view.js reads them).

import fs from "node:fs";
import path from "node:path";
import { townsfolk } from "./townsfolk.js";
import { cityName, houseFor } from "./narrator.js";
import { calendar } from "./calendar.js";
import { readJson } from "./chronicles.js";
import { modelQueue } from "./claude.js";
import * as Happen from "./happen.js";
import * as Regard from "./regard.js";

const FEELINGS = ["fear", "anger", "joy", "grief", "faith", "hunger"];
const CALM = { fear: 0.2, anger: 0.15, joy: 0.4, grief: 0.1, faith: 0.4, hunger: 0.2 };
// Each nature (a commoner's) or trait (the named's) leans the resting mood its own way (data/nature.json feelings).
const NATURE_MOOD = JSON.parse(fs.readFileSync(new URL("./data/nature.json", import.meta.url), "utf8")).feelings;
const WHY = {
  "a good harvest": "a thin harvest means a hungry winter",
  "to pay off the debt": "the miller's man comes every quarter day",
  "a warm winter": "the last one took the old ones",
  "peace, and the tithe lowered": "the lord's men take more each year",
  "to be left alone": "people only come with trouble",
  "a strip of land of her own": "she has worked other folk's land all her life",
  "a strip of land of his own": "he has worked other folk's land all his life",
  "to see the sea once": "everyone speaks of it and it can't be all lies",
  "revenge on the bailiff": "the bailiff shamed the family before the whole town",
};
const TRADE_WANT = {
  farmer: ["to bring the harvest in dry", "a wet harvest rots in the stook"], shepherd: ["to keep the flock from the wolves", "every ewe lost is a winter's wool gone"],
  smith: ["iron that doesn't crack", "a bad blade is a dead customer"], baker: ["flour enough for the week", "an empty oven is an empty purse"],
  priest: ["to keep the flock in faith", "the sept is emptier every year"], prioress: ["to keep the flock in faith", "the sept is emptier every year"],
  innkeeper: ["full benches every night", "an empty tavern pays no rent"], alewife: ["a good brew for the feast day", "sour ale is talked of for a year"],
  beggar: ["a warm place to sleep", "the cold kills more than hunger"], fisher: ["calm water and full nets", "the sea takes what it likes"],
};

// Where each trade works, and what it looks like to someone passing.
const WORK = {
  farmer: ["field", "working the strip"], shepherd: ["field", "minding the flock"], swineherd: ["field", "driving the pigs to the wood"],
  woodcutter: ["field", "cutting wood"], fisher: ["field", "mending nets by the water"], thatcher: ["home", "thatching a roof"],
  miller: ["home", "at the mill"], baker: ["home", "baking"], brewer: ["tavern", "brewing"], smith: ["home", "at the forge"],
  carpenter: ["home", "at the bench, planing"], weaver: ["home", "at the loom"], tanner: ["home", "scraping hides"], potter: ["home", "at the wheel"],
  cooper: ["home", "hooping barrels"], fuller: ["well", "fulling cloth"], washerwoman: ["well", "washing linen"], carter: ["market", "loading the cart"],
  midwife: ["home", "seeing to a birth"], barber: ["market", "pulling teeth"], "hedge witch": ["home", "brewing simples"], "cunning man": ["home", "brewing simples"],
  alewife: ["tavern", "serving ale"], innkeeper: ["tavern", "keeping the inn"], "tavern girl": ["tavern", "carrying cups"], potboy: ["tavern", "carrying cups"],
  priest: ["sept", "keeping the sept"], prioress: ["sept", "keeping the sept"], friar: ["market", "preaching"], anchoress: ["sept", "at prayer"],
  beggar: ["market", "begging"],
};
const SOCIAL = new Set(["well", "market", "tavern", "bench", "sept"]);
const BONDS = [
  ["neighbour", 0.3, 0.35], ["drinks with them", 0.2, 0.5], ["owes them money", -0.2, -0.1], ["old quarrel over a boundary", -0.4, -0.5],
  ["sweet on them", 0.3, 0.7], ["cousin", 0.5, 0.4], ["works beside them", 0.4, 0.3], ["thinks them a fool", -0.1, -0.3],
];
const BELIEFS = {
  superstitious: "a hare crossing the road means a death in the house", pious: "the Seven hear every prayer said in the sept",
  "a gossip": "the reeve's wife is not as faithful as she looks", "a miser": "a penny spent is a penny the bailiff can't take",
};

// How much a kind of happening matters and how it moves a mind: realm/data/happenings.json (happen.js spec), the
// one vocabulary both sides read. Named people's court memories last like talk (characters.js note).
const CAP = 16;
const { court_weight: COURT_WEIGHT, court_keep: COURT_KEEP } = Happen.H.memory;
const HOT_MS = 60000;
const SPOKEN_MS = 5 * 60000;

function hash(s) {
  let h = 2166136261;
  for (const ch of String(s)) h = Math.imul(h ^ ch.charCodeAt(0), 16777619) >>> 0;
  return h;
}
const clamp = (v, lo = 0, hi = 1) => Math.max(lo, Math.min(hi, v));
const round = (m) => Object.fromEntries(FEELINGS.map((k) => [k, Math.round(m[k] * 100) / 100]));
const firstSentence = (t) => (String(t).match(/^[^.!?]+[.!?]?/)?.[0] ?? String(t)).trim();

// The day's parts, one table for the town and its minds: realm/data/town_scenes.json `day` (rows of from, to, part;
// a row whose from is past its to runs over midnight).
const DAY = readJson(new URL("../realm/data/town_scenes.json", import.meta.url), {}).day ?? [];
// The part of the day an hour falls in, and the hour it ends (past 24 when it ends tomorrow).
export function block(h) {
  const row = DAY.find((r) => (r.from < r.to ? h >= r.from && h < r.to : h >= r.from || h < r.to));
  return [row?.part, row && row.from > row.to && h >= row.from ? row.to + 24 : row?.to];
}

// Their past, as townsfolk.js tells it of them, in their own mouth.
function mine(past) {
  return past
    .replace(/^is /, "am ").replace(/^has /, "have ").replace(/^(?!was )(\w+?)s /, "$1 ")
    .replace(/ and (is|gives) /, (_, v) => ` and ${v === "is" ? "am" : "give"} `)
    .replace(/\b(his|her)\b/g, "my").replace(/\b(he|she)\b/g, "I");
}

// Without an hour from the town, a day of the 3D town's length (240 s) on the clock.
const clockHour = () => ((Date.now() / 1000) % 240) / 240 * 24;

const NOT_IDS = new Set(["toJSON", "then", "constructor", "toString", "valueOf", "inspect", "length"]);
// m.bonds as a view of regard.js: bonds[other] -> {trust, warmth, note}, live; assigning one sets the edge.
function bondsView(m) {
  if (Object.getOwnPropertyDescriptor(m, "bonds")?.get) return;
  const edge = (b) => {
    const o = {};
    for (const k of ["trust", "warmth", "note"]) Object.defineProperty(o, k, { enumerable: true, get: () => (Regard.has(m.id, b) ? Regard.of(m.id, b)[k] : k === "note" ? "" : 0), set: (v) => { Regard.set(m.id, b, { [k]: v }); } });
    return o;
  };
  Object.defineProperty(m, "bonds", { enumerable: false, configurable: true, get: () => new Proxy({}, {
    // Any id gives its edge (0, 0 for a stranger), so `m.bonds[x] ??= {...}` then writing to it moves regard.
    get: (_, b) => (typeof b === "string" && !NOT_IDS.has(b) ? edge(b) : undefined),
    set: (_, b, v) => { Regard.set(m.id, b, { trust: v?.trust ?? 0, warmth: v?.warmth ?? 0, note: v?.note }); return true; },
    has: (_, b) => Regard.has(m.id, b),
    ownKeys: () => Object.keys(Regard.ties(m.id)),
    getOwnPropertyDescriptor: (_, b) => (Regard.has(m.id, b) ? { value: edge(b), enumerable: true, configurable: true, writable: true } : undefined),
  }) });
}

export class Minds {
  // `realm` gives the live realm: world(), court(), chronicle(), tithe(), town(id) -> { plague, famine }.
  constructor(stateDir, realm) {
    this.file = path.join(stateDir, "minds.json");
    this.dir = stateDir;
    this.realm = realm;
    const saved = fs.existsSync(this.file) ? JSON.parse(fs.readFileSync(this.file, "utf8")) : {};
    this.minds = saved.minds ?? {};
    this.seen = saved.seen ?? { tithe: null, turn: 0 };
    this.hot = {};      // id -> until (ms)
    this.warm = {};     // city -> until (ms)
    this.hours = {};    // city -> { hour, at } as the town last told us
    this.timer = null;
    this.index = { n: -1, byTown: new Map() };
    // Bonds kept in each mind (an older minds.json) move into the one relation store (regard.js), once; every mind
    // then carries `bonds` as a view of it (unsaved), so whoever reads or writes m.bonds (arcs.js) moves regard.
    for (const m of Object.values(this.minds)) {
      for (const [other, b] of Object.entries(m.bonds ?? {})) if (!Regard.has(m.id, other)) Regard.set(m.id, other, { trust: b.trust ?? 0, warmth: b.warmth ?? 0, note: b.note });
      delete m.bonds;
      bondsView(m);
    }
    this.minds = new Proxy(this.minds, { set: (t, k, v) => { if (v && typeof v === "object") { delete v.bonds; bondsView(v); } t[k] = v; return true; } });
    // What happens reaches minds only as it is perceived (happen.js): its word on the roads is this realm's.
    Happen.open(stateDir);
    Happen.use({ world: () => this.realm.world() });
    // The chronicle's high-water mark is happen.js's alone (catchUp): an older minds.json's seen.seq is handed over once.
    if (this.seen.seq != null) Happen.adoptChronicleMark(this.seen.seq);
    delete this.seen.seq;
    Happen.onPerceive("minds", (ev, list) => this.perceived(ev, list));
    // The court's named people remember here (characters.js note/recall): one memory for court and street.
    this.realm.court?.()?.useMinds?.(this);
  }

  // Everyone's minds run to many megabytes: written at most every half minute
  // (and on shutdown), not on every change, so the realm never stalls to save.
  save() {
    if (this.timer) return;
    this.timer = setTimeout(() => this.flush(), 30000);
  }

  flush() {
    clearTimeout(this.timer);
    this.timer = null;
    fs.writeFileSync(this.file, JSON.stringify({ minds: this.minds, seen: this.seen }));
    Happen.flush();
    Regard.flush();
  }

  now() {
    return this.realm.world()?.turn ?? 0;
  }

  // --- the store ---------------------------------------------------------------

  // Every commoner of a town as a mind, made the first time it's needed.
  town(cityId) {
    const city = this.realm.world()?.cities?.find((c) => c.id === Number(cityId));
    if (!city) return null;
    const folk = townsfolk(city, this.now());
    // A person's place in town closes up over the dead and departed (households.js): their mind moves with them,
    // and someone new to a place gets a mind of their own.
    const out = folk.map((p) => {
      const key = `folk:${city.id}:${p.i}`;
      if (this.minds[key]?.pid === p.id) return this.minds[key];
      const was = Object.keys(this.minds).find((k) => k.startsWith(`folk:${city.id}:`) && this.minds[k].pid === p.id);
      if (!was) return this.seedFolk(city, p, folk);
      const m = { ...this.minds[was], id: key, i: p.i };
      delete this.minds[was];
      this.minds[key] = m;
      this.save();
      return m;
    });
    return { city, folk, minds: out };
  }

  // Minds for the whole realm's commoners, so news reaches towns nobody has opened.
  everyone() {
    for (const c of this.realm.world()?.cities ?? []) this.town(c.id);
  }

  seedFolk(city, p, folk) {
    const id = `folk:${city.id}:${p.i}`;
    const base = { ...CALM, ...(NATURE_MOOD[p.nature] ?? {}) };
    const r = hash(id);
    const tradeWant = TRADE_WANT[p.trade];
    const wants = [{ text: p.wants, why: WHY[p.wants] ?? "it's all I've ever asked for" }];
    if (tradeWant && tradeWant[0] !== p.wants) wants.push({ text: tradeWant[0], why: tradeWant[1] });
    // Two or three people in town they are bound to, for better or worse (regard.js, the one relation store).
    for (let k = 0; k < 2 + (r % 2); k++) {
      // (folk is by place in town, which outlives the dead: a bond is to the one standing that many along)
      const q = folk[(folk.indexOf(p) + 1 + ((r >>> (k * 5)) % Math.max(1, folk.length - 1))) % folk.length];
      const [note, trust, warmth] = BONDS[(r >>> (k * 3 + 1)) % BONDS.length];
      const other = q ? `folk:${city.id}:${q.i}` : null;
      if (q && q.i !== p.i && !Regard.has(id, other)) Regard.set(id, other, { trust, warmth, note });
    }
    const m = {
      id, pid: p.id, name: p.name, town: city.id, station: p.trade, sex: p.woman ? "female" : "male", age: p.age, i: p.i,
      nature: [p.nature], wants, base, mood: { ...base }, memories: [], life: "",
      beliefs: BELIEFS[p.nature] ? [BELIEFS[p.nature]] : [], plan: null, reverie: 0, born: this.now(),
    };
    m.memories.push({ turn: 0, text: `I ${mine(p.past)}.`, about: [], weight: 0.6, kind: "past" });
    // Their tale, once the model wrote it, is their life so far.
    const tales = this.read("folk-tales.json");
    const talks = this.read("talks.json");
    const key = `v2:${city.id}:${p.i}:${p.name}`;
    if (tales[key]?.story) m.life = tales[key].story;
    for (let k = 0; k + 1 < (talks[key] ?? []).length; k += 2) {
      const [said, reply] = [talks[key][k], talks[key][k + 1]];
      m.memories.push({ turn: m.born, text: `${said.who} said to me: "${said.text.slice(0, 100)}" I told them: "${reply.text.slice(0, 80)}"`, about: [said.who], weight: 0.65, kind: "talk" });
    }
    this.minds[id] = m;
    this.save();
    return m;
  }

  read(name) {
    try {
      return JSON.parse(fs.readFileSync(path.join(this.dir, name), "utf8"));
    } catch {
      return {};
    }
  }

  // A named person's mind: their Court record stays the source of who they are.
  named(courtId) {
    const c = this.realm.court()?.people?.[courtId];
    if (!c) return null;
    if (!this.minds[courtId]) {
      const base = { ...CALM };
      for (const t of c.traits ?? []) Object.assign(base, NATURE_MOOD[t] ?? {});
      this.minds[courtId] = {
        id: courtId, name: c.name, town: c.seat ?? null, station: c.rank, sex: c.gender, age: c.age, nature: c.traits ?? [],
        wants: (c.goals ?? []).slice(0, 3).map((g) => ({ text: g.text, why: g.why ?? "" })), base, mood: { ...base },
        memories: [], life: "", beliefs: [], plan: null, reverie: 0, born: this.now(),
      };
      // What the Court kept of them before (characters.js's memories) becomes their memory here, once.
      for (const text of this.realm.court()?.storedMemories?.(courtId) ?? []) this.minds[courtId].memories.push({ turn: this.now(), text, about: [], weight: COURT_WEIGHT, kind: "court" });
      this.save();
    }
    return this.minds[courtId];
  }

  get(id) {
    id = String(id);
    if (this.minds[id]) return this.minds[id];
    const folk = id.match(/^folk:(\d+):(\d+)$/);
    if (folk) return this.town(folk[1])?.minds.find((m) => m.i === Number(folk[2])) ?? null;
    return this.named(id);
  }

  // --- memory and mood ---------------------------------------------------------

  // A memory, weighted; the faintest old ones fold into their life so far.
  // hid: the happening it is of (happen.js): seen after being heard of, the memory grows stronger, never doubles.
  remember(m, text, { about = [], weight = 0.5, kind = "", moves = null, turn = this.now(), hid = null } = {}) {
    if (typeof m === "string") m = this.get(m);
    if (!m) return false;
    const had = hid ? m.memories.find((x) => x.hid === hid) : null;
    if (had) {
      if (weight <= had.weight) return false;
      if (moves) this.feel(m, moves, weight - had.weight);
      Object.assign(had, { text, weight: Math.round(clamp(weight) * 100) / 100 });
      this.save();
      return true;
    }
    if (m.memories.some((x) => x.text === text)) return false;
    m.memories.push({ turn, text, about, weight: Math.round(clamp(weight) * 100) / 100, kind, ...(hid ? { hid } : {}) });
    if (moves) this.feel(m, moves, weight);
    // Something terrible leaves a mark: they rest a little more afraid, or grieving, ever after.
    if (moves && weight >= 0.5) for (const [k, v] of Object.entries(moves)) if (v > 0 && ["fear", "grief", "anger"].includes(k)) m.base[k] = clamp(m.base[k] + v * weight * 0.25, 0, 0.6);
    m.reverie = clamp(m.reverie + weight * 0.01);
    while (m.memories.length > CAP) this.fold(m);
    this.save();
    return true;
  }

  // Strength now: weight fading with the seasons, talk with you (and the court's own record) fading slowest.
  strength(x, turn) {
    const age = Math.max(0, turn - x.turn);
    return x.weight * Math.pow(x.kind === "talk" || x.kind === "past" || x.kind === "court" ? 0.995 : 0.97, age);
  }

  // --- the court's memory (characters.js reads and writes a named person's memories here) ---------------------

  // Something a named person will bring up at court: the same thing again moves to the newest, never doubles.
  note(id, text, { about = [] } = {}) {
    const m = this.get(id);
    if (!m || !text) return false;
    m.memories = m.memories.filter((x) => x.text !== text);
    m.memories.push({ turn: this.now(), text: String(text), about, weight: COURT_WEIGHT, kind: "court" });
    while (m.memories.length > CAP) this.fold(m);
    this.save();
    return true;
  }

  // What they remember, oldest first, as plain words (the court's prompts, its petitions, arcs' remembers).
  recall(id, n = COURT_KEEP) {
    const m = this.minds[String(id)] ?? this.get(id);
    return m ? m.memories.map((x) => x.text).slice(-n) : [];
  }

  // The court's memories given whole (the King rewrites a man; a fresh realm's old quarrel): what is new is
  // remembered, what is gone is forgotten.
  setRecall(id, texts) {
    const m = this.get(id);
    if (!m) return;
    const want = (texts ?? []).map(String);
    m.memories = m.memories.filter((x) => want.includes(x.text));
    for (const t of want) if (!m.memories.some((x) => x.text === t)) m.memories.push({ turn: this.now(), text: t, about: [], weight: COURT_WEIGHT, kind: "court" });
    while (m.memories.length > CAP) this.fold(m);
    this.save();
  }

  fold(m) {
    const turn = this.now();
    let low = 0;
    for (let k = 1; k < m.memories.length; k++) if (this.strength(m.memories[k], turn) < this.strength(m.memories[low], turn)) low = k;
    const [gone] = m.memories.splice(low, 1);
    const bit = firstSentence(gone.text).replace(/[.!?]$/, "").slice(0, 70);
    const parts = m.life ? m.life.split(" · ") : [];
    // The model-told tale stays first; folded memories follow, the newest five.
    const tale = parts.length && parts[0].length > 90 ? [parts.shift()] : [];
    m.life = [...tale, ...[...parts, bit].slice(-5)].join(" · ");
    m.reverie = clamp(m.reverie + 0.005);
  }

  // Each new blow moves them less the further it already has: fear on fear saturates.
  feel(m, moves, weight = 1) {
    for (const [k, v] of Object.entries(moves)) if (k in m.mood) m.mood[k] = clamp(m.mood[k] + v * weight * (v > 0 ? 1 - m.mood[k] : m.mood[k]));
  }

  // Each season: mood drifts back toward their nature, and the town's state weighs on it.
  season(m, place) {
    for (const k of FEELINGS) m.mood[k] += (m.base[k] - m.mood[k]) * 0.15;
    if (place?.famine) m.mood.hunger = clamp(Math.max(m.mood.hunger, 0.7));
    if (place?.plague) m.mood.fear = clamp(Math.max(m.mood.fear, 0.6));
    // The town's mood and danger (the bridge's one definitions) weigh on everyone in it.
    if (place?.mood === "riot") m.mood.anger = clamp(Math.max(m.mood.anger, 0.6));
    if (place?.mood === "feast") m.mood.joy = clamp(Math.max(m.mood.joy, 0.7));
    if (place?.besieged) m.mood.fear = clamp(Math.max(m.mood.fear, 0.6));
    // New wants rise from what they've lived through lately.
    const recent = m.memories.filter((x) => this.now() - x.turn <= 8 && x.weight >= 0.4);
    const need = recent.some((x) => x.kind === "plague") ? { text: "to keep the sickness from my door", why: "I saw the carts go by" }
      : recent.some((x) => x.kind === "famine") || m.mood.hunger > 0.65 ? { text: "bread enough for the winter", why: "the stores are near empty" }
      : recent.some((x) => x.kind === "tithe") ? { text: "to keep back enough of the harvest", why: "the crown takes more than it did" } : null;
    if (need && !m.wants.some((w) => w.text === need.text)) m.wants = [need, ...m.wants].slice(0, 3);
  }

  tick(turn) {
    Happen.watchTowns(this.realm.world());
    Happen.pump();
    if (turn === this.seen.turn) return;
    this.everyone();
    // A change in the King's tithe is felt in every house in the realm.
    const tithe = this.realm.tithe();
    if (this.seen.tithe !== null && tithe > this.seen.tithe + 0.001) {
      this.hearRealm({ kind: "tithe", text: `The crown has raised the tithe to ${Math.round(tithe * 100)} in the hundred.` }, "here");
    } else if (this.seen.tithe !== null && tithe < this.seen.tithe - 0.001) {
      this.hearRealm({ kind: "peace", text: `The crown has eased the tithe to ${Math.round(tithe * 100)} in the hundred.` }, "lands");
    }
    this.seen.tithe = tithe;
    const steps = this.seen.turn ? Math.min(8, Math.max(1, turn - this.seen.turn)) : 1;
    for (let s = 0; s < steps; s++) for (const m of Object.values(this.minds)) if (!m.gone) this.season(m, m.town != null ? this.realm.town(m.town) : null);
    this.seen.turn = turn;
    this.save();
  }

  // --- perception --------------------------------------------------------------------------------------------

  // The chronicle reaches minds only through happen.js (server.js writeRecord, Happen.catchUp on opening a realm),
  // which keeps the one high-water mark against replay; minds keep no mark of their own.

  // Minds by the town they live in, built once per change in who has a mind.
  byTown(city) {
    const n = Object.keys(this.minds).length;
    if (this.index.n !== n) {
      const byTown = new Map();
      for (const m of Object.values(this.minds)) (byTown.get(m.town) ?? byTown.set(m.town, []).get(m.town)).push(m.id);
      this.index = { n, byTown };
    }
    return (this.index.byTown.get(city) ?? []).map((id) => this.minds[id]).filter(Boolean);
  }

  // Word of a happening reaches people (happen.js perception): [{city, near, strength, who?}]. near: "saw" (with
  // their own eyes: only `who`), "here" (their own town), "lands" (their lord's other towns), "realm" (anywhere
  // else); city null: everyone at once. Returns how many it reached.
  perceived(ev, list) {
    const sp = Happen.spec(ev.kind);
    const cast = new Set((ev.cast ?? []).map(String));
    const court = this.realm.court?.();
    const turn = Number(ev.turn) || this.now();
    const said = firstSentence(ev.text);
    const where = ev.city != null ? cityName(ev.city) : null;
    let reached = 0;
    for (const a of list) {
      let folk;
      if (a.near === "saw") folk = (a.who ?? []).map((id) => this.get(id)).filter(Boolean);
      else if (a.city == null) { this.everyone(); folk = Object.values(this.minds); }
      else { this.town(a.city); folk = this.byTown(a.city); }
      const text = a.near === "saw" ? `I saw it myself: ${ev.text}`
        : ev.everywhere || a.city == null ? (a.near === "here" && ev.hereSuffix ? `${ev.text} ${ev.hereSuffix}` : ev.text)
        : a.near === "here" ? `I was in ${where ?? "town"} when it happened. ${ev.text}`
        : a.near === "lands" ? `Word came from ${where ?? "our lord's lands"}: ${said}` : `They say in the market: ${said}`;
      for (const m of folk) {
        if (!m || m.gone || cast.has(String(m.id))) continue;
        const folkMind = String(m.id).startsWith("folk:");
        if (!folkMind && (ev.folkOnly || !court?.people?.[m.id]?.alive)) continue;
        if (sp.remember === false) this.feel(m, sp.moves ?? {}, a.strength);
        else if (!this.remember(m, text, { weight: a.strength, kind: ev.kind, moves: sp.moves, turn, hid: ev.id })) continue;
        this.believeOf(m, ev.kind, a.near === "saw" ? "here" : a.near);
        reached++;
      }
    }
    if (reached) this.save();
    return reached;
  }

  // What one town hears (rulings.js echo, promises.js): its folk, and word of it stays in the town.
  hearTown(cityId, text, kind) {
    Happen.happen({ kind, city: Number(cityId), text, spread: false, folkOnly: true, source: "word" });
  }

  // What the realm as a whole hears at once, at one closeness ("here", "lands", "realm") for every commoner.
  hearRealm(ev, near) {
    Happen.happen({ ...ev, everywhere: near, folkOnly: true, hereSuffix: ev.kind === "tithe" ? "We can scarce feed ourselves as it is." : null, source: "crown" });
  }

  // --- grief: a town's is its folk's ----------------------------------------------------------------------------

  // The mean grief of a town's folk (0..1), from the minds it already has (none made for asking); null if none.
  townGrief(cityId) {
    const folk = this.byTown(Number(cityId)).filter((m) => !m.gone && String(m.id).startsWith("folk:"));
    return folk.length ? Math.round(folk.reduce((n, m) => n + m.mood.grief, 0) / folk.length * 100) / 100 : null;
  }

  // Whether the town mourns (view.js c.grief): its folk's grief at or over happenings.json grief.town_mourns.
  mourning(cityId) {
    const g = this.townGrief(cityId);
    return g != null && g >= Happen.H.grief.town_mourns;
  }

  believeOf(m, kind, near) {
    const nature = m.nature.join(" ");
    const b = kind === "plague" && near === "here" ? (/superstitious|pious/.test(nature) ? "the sickness is a judgement on the lord's sins" : "the sickness came in on the traders' carts")
      : kind === "tithe" ? (m.mood.anger > 0.45 ? "the crown cares nothing for common folk" : "the King must need the coin for a war")
      : kind === "razed" || kind === "sack" ? "no lord can keep us safe" : null;
    if (b && !m.beliefs.includes(b)) m.beliefs = [...m.beliefs, b].slice(-5);
  }

  // What the 3D world showed them (POST /minds/witness; realm happen.gd seen): a riot, a man struck down, a feast.
  // Those who saw it remember it at once; the rest of the town and the country hear of it later (happen.js).
  witness({ city, kind = "", text = "", who = [], at } = {}) {
    if (!text) return { error: "nothing to remember" };
    const t = this.town(city);
    if (!t) return { error: "no such town" };
    const ids = (who ?? []).map((x) => (typeof x === "number" || /^\d+$/.test(x) ? `folk:${t.city.id}:${x}` : String(x)));
    const ev = Happen.happen({ kind, city: t.city.id, text, who: ids, source: "realm" });
    return { remembered: ev?.reached ?? 0, at: at ?? this.now(), happening: ev?.id ?? null };
  }

  // What others change in a mind (chatter.js, arcs): a bond nudged (regard.js, the one relation store).
  bond(id, other, { trust = 0, warmth = 0, note } = {}) {
    if (!this.get(id)) return;
    Regard.shift(id, other, { trust, warmth, note });
  }

  // Their bonds: who they are tied to and how (a view of regard.js).
  bonds(id) {
    return Regard.ties(id);
  }

  believe(id, { text, from } = {}) {
    const m = this.get(id);
    if (!m || !text || m.beliefs.includes(text)) return;
    m.beliefs = [...m.beliefs, text].slice(-5);
    if (from) this.remember(m, `${this.get(from)?.name ?? "Someone"} told me ${text}.`, { about: [from], weight: 0.35, kind: "gossip" });
    this.save();
  }

  // --- talk ----------------------------------------------------------------------

  // What a mind brings to a talk with you: how they feel, what they recall of you.
  forTalk(id, you) {
    const m = this.get(id);
    if (!m) return "";
    const of = m.memories.filter((x) => x.about.includes(you.id ?? you.name) || x.about.includes(you.name));
    const bond = Regard.has(m.id, you.id ?? you.name) ? Regard.of(m.id, you.id ?? you.name) : null;
    const feel = this.feeling(m);
    const ago = of.length ? Math.max(0, this.now() - of[of.length - 1].turn) : null;
    return [
      `You feel ${feel} these days.`,
      m.memories.filter((x) => x.kind !== "talk").slice(-3).map((x) => x.text).join(" "),
      of.length ? `You have met ${you.name} before, ${ago < 1 ? "earlier this season" : ago === 1 ? "last season" : `${ago} seasons ago`}: ${of[of.length - 1].text}` : `You have never met ${you.name} before.`,
      bond ? `You ${bond.warmth > 0.2 ? "like" : bond.warmth < -0.2 ? "dislike" : "are wary of"} them${bond.trust < -0.2 ? " and don't trust them" : ""}.` : "",
      m.beliefs.length ? `You believe ${m.beliefs[m.beliefs.length - 1]}.` : "",
    ].filter(Boolean).join(" ");
  }

  // After a talk: they remember it, think better or worse of you, and it shows in their mood.
  talked(id, you, said, reply) {
    const m = this.get(id);
    if (!m) return;
    const key = you.id ?? you.name;
    const kind = /thank|bless|friend|help|gift|coin|bread|safe|kind|good/i.test(said) ? 1 : /hang|burn|kill|whip|fool|liar|thief|tax|curse|traitor/i.test(said) ? -1 : 0;
    Regard.shift(m.id, key, { trust: 0.08 + kind * 0.1, warmth: 0.05 + kind * 0.15, note: Regard.has(m.id, key) ? undefined : `spoke with them in ${cityName(m.town) ?? "town"}` });
    this.feel(m, kind > 0 ? { joy: 0.15, fear: -0.05 } : kind < 0 ? { fear: 0.2, anger: 0.15 } : { joy: 0.05 });
    this.remember(m, `${you.name} spoke with me in ${cityName(m.town) ?? "town"}: "${String(said).slice(0, 100)}" I answered: "${String(reply).slice(0, 80)}"`, { about: [key, you.name], weight: Happen.spec("talk").weight, kind: "talk" });
    this.spoken(id);
  }

  feeling(m) {
    const top = FEELINGS.filter((k) => k !== "faith").sort((a, b) => (m.mood[b] - m.base[b] * 0.5) - (m.mood[a] - m.base[a] * 0.5))[0];
    const word = { fear: "afraid", anger: "angry", joy: "content", grief: "grieving", hunger: "hungry" }[top];
    return m.mood[top] > 0.55 ? `very ${word}` : m.mood[top] > 0.35 ? word : "much as ever";
  }

  // --- attention -----------------------------------------------------------------

  // The town tells us who is near the camera and who was spoken to: they are hot.
  attend({ city, near = [], spoken = [], cast = [], hour } = {}) {
    const now = Date.now();
    if (city != null) {
      this.warm[Number(city)] = now + HOT_MS;
      if (hour != null) this.hours[Number(city)] = { hour: Number(hour), at: now };
    }
    for (const i of near) this.hot[`folk:${Number(city)}:${Number(i)}`] = Math.max(this.hot[`folk:${Number(city)}:${Number(i)}`] ?? 0, now + HOT_MS);
    for (const id of [...spoken, ...cast]) this.spoken(String(id));
    // Minds plan by their rules (rulePlan), never the model (Mac 2026-11-15, the fps round: "remove all those calls").
    return { hot: this.tiers().hot.length, warm: this.tiers().warm.length };
  }

  spoken(id) {
    this.hot[id] = Math.max(this.hot[id] ?? 0, Date.now() + SPOKEN_MS);
  }

  tier(id, tied = null) {
    const now = Date.now();
    if ((this.hot[id] ?? 0) > now) return "hot";
    const m = this.minds[id];
    if (m && (this.warm[m.town] ?? 0) > now) return "warm";
    // Tied to a hot mind: warm.
    if (tied) return tied.has(id) ? "warm" : "cold";
    for (const h of Object.keys(this.hot)) if (this.hot[h] > now && Regard.has(h, id)) return "warm";
    return "cold";
  }

  tiers() {
    const out = { hot: [], warm: [], cold: 0 };
    // Who is tied to a hot mind, worked out once rather than once per mind.
    const now = Date.now();
    const tied = new Set();
    for (const h of Object.keys(this.hot)) if (this.hot[h] > now) for (const b of Object.keys(Regard.ties(h))) tied.add(b);
    for (const id of Object.keys(this.minds)) {
      const t = this.tier(id, tied);
      if (t === "cold") out.cold++;
      else out[t].push(id);
    }
    return out;
  }

  hour(city, asked) {
    if (asked != null && asked !== "" && !Number.isNaN(Number(asked))) return Number(asked);
    const told = this.hours[city];
    return told ? (told.hour + ((Date.now() - told.at) / 1000) * 24 / 240) % 24 : clockHour();
  }

  // --- the day's plan ------------------------------------------------------------

  // What each commoner of a town is doing at this hour, by villager index.
  plans(cityId, askedHour) {
    const t = this.town(cityId);
    if (!t) return null;
    Happen.pump();  // word that has reached the town by now
    const hour = this.hour(t.city.id, askedHour);
    const [part, until] = block(hour);
    const season = calendar(this.now()).season;
    const place = this.realm.town(t.city.id) ?? {};
    const out = t.minds.map((m) => {
      // Someone a story took (dead, left, gone into a lord's service) walks no more.
      if (m.gone) return { i: m.i, id: m.id, doing: m.gone, where: "gone", with: [], until: until % 24, mood: round(m.mood), feeling: this.feeling(m), tier: "cold", by: "story", bonds: {} };
      const p = { ...this.rulePlan(m, part, season, place, hour), by: "rules" };
      return { i: m.i, id: m.id, doing: p.doing, where: p.where, with: [], until: until % 24, mood: round(m.mood), feeling: this.feeling(m), tier: this.tier(m.id), by: p.by, bonds: Regard.ties(m.id) };
    });
    // Who they're with: those they're bound to at the same place, else whoever stands nearest.
    for (const p of out) {
      if (!SOCIAL.has(p.where)) continue;
      const there = out.filter((q) => q !== p && q.where === p.where);
      const friend = there.find((q) => (p.bonds[q.id]?.warmth ?? 0) > 0) ?? there.find((q) => p.bonds[q.id]);
      const other = friend ?? there.sort((a, b) => Math.abs(a.i - p.i) - Math.abs(b.i - p.i))[0];
      if (other && !p.with.includes(other.i)) p.with.push(other.i);
      if (other && !other.with.includes(p.i)) other.with.push(p.i);
    }
    for (const p of out) {
      delete p.bonds;
      this.minds[p.id].plan = { doing: p.doing, where: p.where, with: p.with.map((i) => `folk:${t.city.id}:${i}`), until: p.until, part, turn: this.now(), by: p.by };
    }
    this.save();
    return out;
  }

  rulePlan(m, part, season, place, hour) {
    const mood = m.mood;
    const nature = m.nature.join(" ");
    const [workAt, work] = WORK[m.station] ?? ["home", "about the house"];
    const winter = season === "winter";
    const outdoors = workAt === "field" && winter ? ["home", "mending tools by the fire"] : [workAt, work];
    const r = hash(m.id + part + this.now()) % 100;
    if (part === "night") return mood.fear > 0.7 && r < 30 ? { doing: "lying awake, listening", where: "home" } : { doing: "asleep", where: "home" };
    // A sick town keeps indoors, and the frightened pray.
    if (place.plague || mood.fear > 0.65) {
      if (mood.faith > 0.45 && (part === "evening" || part === "dawn")) return { doing: "praying for the sickness to pass", where: "sept" };
      if (part !== "work" && part !== "work2") return { doing: mood.fear > 0.65 ? "keeping indoors, the door barred" : "keeping indoors", where: "home" };
    }
    if (mood.grief > 0.55 && r < 50) return { doing: "mourning", where: part === "evening" ? "sept" : "home" };
    if (mood.hunger > 0.65 && r < 45) return part === "work" || part === "work2" ? { doing: winter ? "begging bread" : "gleaning the stubble", where: winter ? "market" : "field" } : { doing: "queueing at the well for the dole", where: "well" };
    switch (part) {
      case "dawn":
        return /gossip|busybody/.test(nature) || r < 35 ? { doing: "drawing water and trading news", where: "well" } : { doing: "breaking fast", where: "home" };
      case "work":
        return { doing: outdoors[1], where: outdoors[0] };
      case "meal":
        return /drunkard/.test(nature) || r < 15 ? { doing: "a cup at midday", where: "tavern" } : r < 40 ? { doing: "eating on the bench", where: "bench" } : { doing: "eating at home", where: "home" };
      case "work2":
        if (m.wants.some((w) => /debt|penny|ox|land/.test(w.text)) && workAt === "home" && r < 50) return { doing: "selling at the market", where: "market" };
        if (/busybody|gossip/.test(nature) && r < 30) return { doing: "minding everyone's business", where: "market" };
        if (/lazy/.test(nature) && r < 40) return { doing: "dozing on the bench", where: "bench" };
        return { doing: outdoors[1], where: outdoors[0] };
      default: {
        if (m.station === "priest" || m.station === "prioress" || m.station === "anchoress") return { doing: "saying evensong", where: "sept" };
        if (workAt === "tavern") return { doing: "serving the evening crowd", where: "tavern" };
        if (mood.anger > 0.5) return { doing: "grumbling about the tithe over ale", where: "tavern" };
        if (/drunkard/.test(nature) || (mood.joy > 0.55 && r < 50)) return { doing: mood.joy > 0.6 ? "singing in the tavern" : "drinking", where: "tavern" };
        if (mood.faith > 0.6 && r < 50) return { doing: "at evening prayers", where: "sept" };
        return r < 45 ? { doing: "talking on the bench as the light goes", where: "bench" } : { doing: hour > 20 ? "banking the fire" : "supper at home", where: "home" };
      }
    }
  }

  // --- views ---------------------------------------------------------------------

  view(id) {
    const m = this.get(id);
    if (!m) return null;
    const c = this.realm.court()?.people?.[m.id];
    const turn = this.now();
    // One memory: the court's record is in it (note), not added beside it.
    const memories = m.memories.map((x) => ({ ...x, now: Math.round(this.strength(x, turn) * 100) / 100 }));
    return {
      ...m, bonds: Regard.ties(m.id), mood: round(m.mood), base: round(m.base), feeling: this.feeling(m), tier: this.tier(m.id), memories,
      ...(c ? { name: c.name, house: c.house, rank: c.rank, seat: c.seat, alive: c.alive } : { townName: cityName(m.town) }),
    };
  }

  queue() {
    return { tiers: (({ hot, warm, cold }) => ({ hot: hot.length, warm: warm.length, cold }))(this.tiers()), model: modelQueue() };
  }
}

// The routes: server.js hands requests here first.
export async function route(minds, url, req, body, reply, res) {
  if (!minds) return false;
  const json = (r, code, out) => (reply(r, code, out), true);
  if (url.pathname === "/minds/town" && req.method === "GET") {
    const out = minds.plans(url.searchParams.get("city"), url.searchParams.get("hour"));
    return out ? json(res, 200, out) : json(res, 404, { error: "no such town" });
  }
  if (url.pathname === "/mind" && req.method === "GET") {
    const out = minds.view(url.searchParams.get("id"));
    return out ? json(res, 200, out) : json(res, 404, { error: "no such person" });
  }
  if (url.pathname === "/minds/witness" && req.method === "POST") {
    const out = minds.witness(await body(req));
    return json(res, out.error ? 400 : 200, out);
  }
  if (url.pathname === "/minds/attention" && req.method === "POST") return json(res, 200, minds.attend(await body(req)));
  if (url.pathname === "/minds/queue" && req.method === "GET") return json(res, 200, minds.queue());
  return false;
}
