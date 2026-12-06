// Chronicles: each simulation lives in its own folder with its own Freeciv saves,
// chronicle, ledger history and generated world, so many realms can be kept,
// switched between and scored.
//
//   chronicles/<id>/meta.json        name, scenario, length, status, score
//   chronicles/<id>/saves/           Freeciv's own saves (the authoritative state)
//   chronicles/<id>/state/           world/map snapshots, chronicle, history, scars
//   chronicles/<id>/world_setup.lua  the generated continent and house seats
//   chronicles/<id>/data/nation/     this realm's house temperaments
//   chronicles/<id>/realm.serv       the Freeciv start script

import { ECONOMY } from "./crown.js";
// How long a season lasts, one place (data/pace.json): every realm's pace, and the speed buttons' bounds.
export const PACE = JSON.parse(fs.readFileSync(new URL("./data/pace.json", import.meta.url), "utf8"));
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { freshStart } from "./fresh.js";

const DIR = path.dirname(fileURLToPath(import.meta.url));
// Where realms are kept: beside the bridge when run from the repo, in
// ~/Library/Application Support/Game of Crowns when run from the app (GOC_HOME).
export const HOME = process.env.GOC_HOME || DIR;
export const ROOT = path.join(HOME, "chronicles");
const ACTIVE = path.join(ROOT, "active");
const RECORDS = path.join(HOME, "records.json");

fs.mkdirSync(ROOT, { recursive: true });

export function readJson(file, fallback = null) {
  try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return fallback; }
}

export function paths(id) {
  const base = path.join(ROOT, id);
  return {
    base, meta: path.join(base, "meta.json"), saves: path.join(base, "saves"), state: path.join(base, "state"),
    serv: path.join(base, "realm.serv"), setup: path.join(base, "world_setup.lua"), data: path.join(base, "data"),
  };
}

// A reign started by our own runs (tests, film, checks, measures), not a player: the one rule. The player's
// lists never show one, and the view never shows its name (the professional audit: no dev save in his face).
export const isTest = (m) => /test|film|check|proof|measured|batch|probe|gate/i.test(String(m?.name ?? ""));

export function list() {
  return fs.readdirSync(ROOT)
    .filter((d) => fs.existsSync(path.join(ROOT, d, "meta.json")))
    .map((d) => readJson(path.join(ROOT, d, "meta.json")))
    .sort((a, b) => (b.save?.playedAt ?? b.created) - (a.save?.playedAt ?? a.created));  // the last played first, as a load list
}

// A reign the player deletes from the list: moved out of the chronicles (HOME/chronicles-deleted/<id>), not erased,
// so a slip of the hand can be undone by hand. Never the reign in play.
export function remove(id) {
  if (!/^[a-z0-9-]{1,80}$/.test(String(id ?? "")) || id === activeId() || !fs.existsSync(paths(id).meta)) return false;
  const away = path.join(HOME, "chronicles-deleted");
  fs.mkdirSync(away, { recursive: true });
  fs.renameSync(paths(id).base, path.join(away, `${id}-${Date.now()}`));
  return true;
}

export function activeId() {
  try { return fs.readFileSync(ACTIVE, "utf8").trim() || null; } catch { return null; }
}

export function setActive(id) {
  fs.writeFileSync(ACTIVE, id);
}

export function saveMeta(meta) {
  fs.writeFileSync(paths(meta.id).meta, JSON.stringify(meta, null, 1));
}

export function records() {
  return readJson(RECORDS, []);
}

export function addRecord(entry) {
  const all = records();
  all.push(entry);
  fs.writeFileSync(RECORDS, JSON.stringify(all, null, 1));
}

// Everything the King chooses when a chronicle begins, with its default. Each
// one drives the simulation: Freeciv's settings, the houses' AI traits, the
// stakes, the court, or a one-time act when the realm first stirs.
export const OPTION_DEFAULTS = {
  pace: PACE.season,     // seconds a season lasts, with a court at each (data/pace.json)
  disasters: "normal",   // floods, fires, famine: none | gentle | normal | cruel
  raiders: "normal",     // barbarians from the wilds: none | normal | hordes
  dead: "normal",        // the dead beyond the wall: off | late | normal | soon
  usurper: true,         // can a disaffected house claim the throne?
  temper: "mixed",       // the great houses: peaceful | mixed | warlike
  cunning: "hard",       // how well the houses' AI plays: easy | normal | hard
  houseWealth: "asis",   // poor | asis | rich
  trust: "wary",         // the houses' faith in the crown at the start: loyal | wary | resentful
  host: "standard",      // the royal host at the start: small | standard | strong
  petitions: "normal",   // lords at court each season: rare | normal | often
  intrigue: "normal",    // bold moves by the court each season: quiet | normal | scheming
  skip: [],              // great houses left out of a fresh realm (by house name)
  language: "en",        // the tongue people speak to you in: en | de | es | fr | it | pt | hi
};
const CHOICES = {
  disasters: ["none", "gentle", "normal", "cruel"], raiders: ["none", "normal", "hordes"], dead: ["off", "late", "normal", "soon"],
  temper: ["peaceful", "mixed", "warlike"], cunning: ["easy", "normal", "hard"], houseWealth: ["poor", "asis", "rich"],
  trust: ["loyal", "wary", "resentful"], host: ["small", "standard", "strong"], petitions: ["rare", "normal", "often"], intrigue: ["quiet", "normal", "scheming"],
  language: ["en", "de", "es", "fr", "it", "pt", "hi"],
};
// What kind of king you'd be (data/king_types.json; title.gd's first page): each type steps some of the reign's own
// choices one place up or down their ladder, after the player's other choices (stepKing), and sets the first King's
// traits and focus (royals.js crown, at routes_realm.js createChronicle).
export const KING_TYPES = JSON.parse(fs.readFileSync(new URL("./data/king_types.json", import.meta.url), "utf8"));
const LADDERS = { host: CHOICES.host, trust: ["resentful", "wary", "loyal"], petitions: CHOICES.petitions, wealth: ["poor", "comfortable", "rich"] };
function stepKing(opt, wealth) {
  const steps = KING_TYPES.types[opt.kingType]?.steps ?? {};
  const step = (ladder, v, by) => ladder[Math.max(0, Math.min(ladder.length - 1, Math.max(0, ladder.indexOf(v)) + Math.round(Number(by) || 0)))];
  for (const [k, by] of Object.entries(steps)) if (k !== "wealth" && LADDERS[k]) opt[k] = step(LADDERS[k], opt[k], by);
  return steps.wealth ? step(LADDERS.wealth, wealth, steps.wealth) : wealth;
}
export const HOUSE_NATIONS = { Wolfholt: "scottish", Goldcrest: "english", Ironreach: "norwegian", Thornvale: "french", Stormhold: "welsh", Sunspire: "castilian", Highfell: "irish" };

// The old single "fate" choice still works: it presets the new ones.
export function cleanOptions(o = {}, fate) {
  const preset = { gentle: { disasters: "gentle", raiders: "none", dead: "late" }, cruel: { disasters: "cruel", raiders: "hordes", dead: "soon" } }[fate] ?? {};
  const out = { ...OPTION_DEFAULTS, ...preset };
  for (const [k, v] of Object.entries(o ?? {})) {
    if (k in CHOICES && CHOICES[k].includes(v)) out[k] = v;
  }
  out.pace = PACE.season;  // one pace for every realm (data/pace.json)
  // The reign's story: an arc id, or "random" (from the tags, if any), or none.
  out.story = typeof o?.story === "string" && /^[a-z0-9-]{1,60}$/.test(o.story) ? o.story : null;
  out.storyTags = (Array.isArray(o?.storyTags) ? o.storyTags : []).filter((t) => typeof t === "string" && /^[a-z-]{1,24}$/.test(t)).slice(0, 6);
  out.usurper = o?.usurper === undefined ? true : Boolean(o.usurper);
  if (o?.seals !== undefined) out.seals = Boolean(o.seals);  // the royal seal (seals.js); unset, the reign follows data/seals.json
  if (o?.events !== undefined) out.events = Boolean(o.events);  // event cards (events.js); unset, the reign follows data/events.json
  if (o?.oneAtATime !== undefined) out.oneAtATime = Boolean(o.oneAtATime);  // one court matter at a time (court.js); unset, data/court.json one.on
  if (o?.opening === "v2") out.opening = "v2";  // the v2 opening (court.js: the first court waits for the King in his realm)
  out.kingType = typeof o?.kingType === "string" && o.kingType !== "_" && o.kingType in KING_TYPES.types ? o.kingType : null;  // data/king_types.json
  out.skip = (Array.isArray(o?.skip) ? o.skip : []).filter((h) => h in HOUSE_NATIONS).slice(0, 5);
  return out;
}

// The raiders choice as Freeciv's barbarians level. "Some" is huts only: no wild hordes rise on their own,
// but raids (realm_raid in the ruleset's Lua: a paid raid, a story's) bring Freeciv's barbarians from the
// first turn (game.ruleset onsetbarbs 1). "None" stops those raids too. One table: new realms and live changes.
export const BARBARIANS = { none: "disabled", normal: "huts_only", hordes: "hordes" };

// Freeciv's own settings for the chosen fate, AI skill and pace.
function servFor(text, opt) {
  return text
    .replace(/^set timeout \d+$/m, `set timeout ${opt.pace}`)
    .replace(/^set disasters \d+$/m, `set disasters ${{ none: 0, gentle: 5, normal: 25, cruel: 70 }[opt.disasters]}`)
    .replace(/^set barbarians \w+$/m, `set barbarians ${BARBARIANS[opt.raiders]}`)
    .replace(/^(hard|normal|easy|novice|cheating)$/m, opt.cunning);
}

// House temperaments: Aldmere's from the world bible, or rolled for random realms.
const TEMPERAMENT = {
  scottish: [70, 30, 35, 70], english: [50, 90, 25, 60], norwegian: [60, 20, 95, 25], french: [55, 75, 30, 85],
  // The Crown (norman) defends and builds but never goes conquering on its own:
  // the King, not the engine, decides when the royal host marches.
  welsh: [55, 30, 85, 40], castilian: [40, 50, 40, 80], irish: [30, 40, 15, 75], norman: [1, 50, 1, 75],
};

function writeNations(dir, random, temper = "mixed") {
  fs.mkdirSync(dir, { recursive: true });
  for (const [nation, base] of Object.entries(TEMPERAMENT)) {
    const vals = random && nation !== "norman" ? base.map(() => 10 + Math.floor(Math.random() * 85)) : [...base];
    // The realm's temper bends every house's aggression (index 2) the same way.
    if (nation !== "norman") vals[2] = Math.round(Math.max(5, Math.min(95, { peaceful: vals[2] * 0.35, mixed: vals[2], warlike: 55 + vals[2] * 0.45 }[temper])));
    const src = fs.readFileSync(path.join(DIR, "data", "nation", `${nation}.ruleset`), "utf8");
    let i = 0;
    const out = src.replace(/^(trait_(expansionist|trader|aggressive|builder)_(min|max|default)) = \d+$/gm, (_m, key, trait) => {
      const v = vals[["expansionist", "trader", "aggressive", "builder"].indexOf(trait)];
      i++;
      return `${key} = ${v}`;
    });
    fs.writeFileSync(path.join(dir, `${nation}.ruleset`), out);
  }
}

function slug(name) {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 32) || "realm";
}

// The fixed starts, each the whole realm snapshotted once by tools/make-baseline.sh as one chain: the founding (the
// world built, turn 1), year one run on from it (spring of year one, turn 5), and nine years in run on from year one
// (turn 38). A new chronicle of a fixed start copies its snapshot; only a random realm (and the chain's own founding)
// is built live. baseline/<dir>/baseline.json says which snapshot each came from and its seed.
export const BASELINES = { aldmere: "aldmere", aldmere_fresh: "aldmere_year_one", aldmere_founding: "aldmere_founding" };
export const baselineDir = (scenario) => path.join(DIR, "baseline", BASELINES[scenario]);
// Nine years in: the start most reigns take (the Lore's cast as written, the title's map).
export const BASELINE = baselineDir("aldmere");

function fromBaseline(p, from) {
  for (const part of ["saves", "state", "characters", "data"]) {
    const src = path.join(from, part);
    if (fs.existsSync(src)) fs.cpSync(src, path.join(p.base, part), { recursive: true });
  }
  for (const f of ["realm.serv", "world_setup.lua", "court.json", "mood.json"]) {
    const src = path.join(from, f);
    if (fs.existsSync(src)) fs.copyFileSync(src, path.join(p.base, f));
  }
  return readJson(path.join(from, "baseline.json"), {});
}

// Creates a chronicle folder ready for Freeciv to start. scenario: a fixed start (BASELINES), "random", or "founding"
// (Aldmere built live from the founding files: tools/make-baseline.sh's first link only).
export function create({ name, scenario = "aldmere", minutes = 0, pace, fate = "normal", wealth = "comfortable", mood = "", options }) {
  const id = `${slug(name)}-${Date.now().toString(36)}`;
  const p = paths(id);
  const opt = cleanOptions({ pace, ...options }, fate);
  pace = opt.pace;
  wealth = stepKing(opt, wealth);  // what kind of king: a step along host, trust, petitions or the purse (KING_TYPES)
  if (BASELINES[scenario]) {
    const from = baselineDir(scenario);
    if (!fs.existsSync(path.join(from, "saves"))) throw new Error(`no ${scenario} snapshot at ${from}: run bridge/tools/make-baseline.sh`);
    fs.mkdirSync(p.base, { recursive: true });
    const base = fromBaseline(p, from);
    // The baseline's history is shared; the hardships ahead are the player's choice.
    if (fs.existsSync(p.serv)) fs.writeFileSync(p.serv, servFor(fs.readFileSync(p.serv, "utf8"), opt));
    writeNations(path.join(p.data, "nation"), false, opt.temper);
    // Test, film and check reigns keep the baseline exactly, so proofs repeat. Every real reign opens on the same
    // world too (Mac 2026-12-04: "I want the same map every time... same place, same number of people, same
    // profession"): one fixed deal of tensions and the foe (fresh.js, seed 1066), so the baked realm (tools/bake.gd)
    // is the realm every reign loads. The story runs its own way from the first turn on.
    const test = isTest({ name });
    const seed = 1066;
    const opening = test ? null : freshStart(p.base, seed);
    // The last reign's grudge (reign.js grudgeOf, in the Hall of Records): a real reign inherits the last real one's.
    const last = test ? null : [...records()].filter((r) => !isTest(r)).sort((a, b) => (b.ended ?? 0) - (a.ended ?? 0))[0];
    const grudge = last?.grudge ?? null;
    // And its blood (reign.js dynastyOf): the last King's heir takes this crown (royals.js of).
    const dynasty = last?.dynasty ?? null;
    const meta = {
      id, name, scenario, seed, opening, grudge, dynasty, land: base.land ?? null, minutes: Number(minutes) || 0, pace, created: Date.now(), fate, wealth, options: opt,
      openingMood: String(mood || "").slice(0, 300), elapsedMs: 0, status: "running", score: null, verdict: null, fromBaseline: base.turn ?? true,
    };
    saveMeta(meta);
    return meta;
  }
  if (scenario !== "random" && scenario !== "founding") throw new Error(`no such start: ${scenario}`);
  fs.mkdirSync(p.saves, { recursive: true });
  fs.mkdirSync(p.state, { recursive: true });
  const random = scenario === "random";
  scenario = random ? "random" : "aldmere";
  const seed = random ? Math.floor(Math.random() * 1e6) : 1066;
  // The realm's own continent comes from an Azgaar map (tools/azgaar_world.py);
  // a random realm is still drawn by worldgen.py.
  let land = null;
  if (random) {
    execFileSync("python3", [path.join(DIR, "tools", "worldgen.py"), "--out", p.setup, "--seed", String(seed), "--random"]);
  } else {
    fs.copyFileSync(path.join(DIR, "lua", "world_setup_azgaar.lua"), p.setup);
    land = { file: path.join(DIR, "data", "belia-land.f32"), w: 896, h: 1408, perUnit: 4 };
  }
  const [, mapW, mapH] = fs.readFileSync(p.setup, "utf8").match(/local W, H = (\d+), (\d+)/);
  writeNations(path.join(p.data, "nation"), random, opt.temper);
  // The crown's starting treasury: the founding file's own 500 becomes the reign's (the file is copied, not sent).
  const gold = ECONOMY.start[wealth] ?? ECONOMY.start.comfortable;
  fs.writeFileSync(p.setup, fs.readFileSync(p.setup, "utf8").replace(/(change_gold\(p, )500\)/, `$1${Number(gold)})`));
  let serv = fs.readFileSync(path.join(DIR, "realm.serv"), "utf8")
    .replace("lua file lua/world_setup.lua", `lua file ${p.setup}`)
    .replace(/^set xsize \d+$/m, `set xsize ${mapW}`)
    .replace(/^set ysize \d+$/m, `set ysize ${mapH}`);
  serv = servFor(serv, opt);
  // Houses left out never take a seat: no player, so the founding passes them by.
  for (const h of opt.skip) serv = serv.replace(new RegExp(`^(create|playernation) ${h}\\b.*\n`, "gm"), "");
  fs.writeFileSync(p.serv, serv);
  const meta = {
    id, name, scenario, seed, land, minutes: Number(minutes) || 0, pace, created: Date.now(), fate, wealth, options: opt, openingMood: String(mood || "").slice(0, 300),
    elapsedMs: 0, status: "running", score: null, verdict: null,
  };
  saveMeta(meta);
  return meta;
}

// One-time move of the original single realm (bridge/saves + bridge/state) into a chronicle.
export function adoptLegacy() {
  const legacySaves = path.join(DIR, "saves");
  if (list().length || !fs.existsSync(legacySaves) || !fs.readdirSync(legacySaves).some((f) => f.startsWith("realm"))) return null;
  const id = `aldmere-i-${Date.now().toString(36)}`;
  const p = paths(id);
  fs.mkdirSync(p.base, { recursive: true });
  fs.renameSync(legacySaves, p.saves);
  fs.renameSync(path.join(DIR, "state"), p.state);
  fs.copyFileSync(path.join(DIR, "lua", "world_setup.lua"), p.setup);
  fs.cpSync(path.join(DIR, "data", "nation"), path.join(p.data, "nation"), { recursive: true });
  fs.writeFileSync(p.serv, fs.readFileSync(path.join(DIR, "realm.serv"), "utf8"));
  const meta = {
    id, name: "Aldmere I", scenario: "aldmere", seed: 1066, minutes: 0, pace: PACE.season, created: Date.now(),
    elapsedMs: 0, status: "running", score: null, verdict: null,
  };
  saveMeta(meta);
  setActive(id);
  return meta;
}
