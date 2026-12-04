// Guards the crown's purse against the wars it can't pay (Mac 2026-12-04: "TREASURY 0 · ▲30k a season" in a new reign,
// every card's order greyed). The crown's wars cost gold each season (war.js upkeep: 4 wars, 300 gold); with too little
// in the purse Freeciv takes only what is there (edit.change_gold stops at 0), but the books (realmrules/script.lua
// realm_gold) wrote the whole 300 as dealt, so next season the towns' row read 300 gold richer than they were and the
// top bar said "▲30k a season" over an empty treasury. Checks:
//   1. the books keep what the purse really gave (a levy of 300 from a purse of 50 is booked -50, not -300), and the
//      towns' row stays what the towns did;
//   2. the top bar's season (treasury.js income -> lastSeason.net, /world crown.perSeason) is the crown's income less
//      what its wars cost each season, so a crown at war reads "▼" while its wars outrun the tithe.
// Bare Freeciv on the baseline, our ruleset, no bridge. Exits 1 on a failure.   node tools/war_purse_probe.mjs   (from bridge/)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { bareFreeciv, checker } from "./fc_probe_lib.mjs";
import * as Lua from "../lua.js";
import * as Treasury from "../treasury.js";
import * as War from "../war.js";
import { crownOf, greatHouses } from "../realm.js";

const BRIDGE = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const { check, done } = checker("WAR PURSE");
const SAVES = path.join(BRIDGE, "baseline/aldmere/saves");
const save = fs.readdirSync(SAVES).find((f) => /^realm-T0038-.*\.sav/.test(f));
check(!!save, "no turn-38 baseline save");

// --- 1. the books, in Freeciv -----------------------------------------------------------------------------------
const LEVY = 300;  // four wars (data/war.json upkeep: 30 + 60 + 90 + 120)
const b = await bareFreeciv({ port: 5591, save: path.join(SAVES, save), serv: ["set timeout -1", 'aitoggle "The King"'] });
check(await b.until(/Now accepting new client connections/, 30000), "the baseline didn't load");
// The crown's purse made thin (50) before the season, then, after the turn-39 books close, its wars' levy taken as
// war.js takes it (Lua.gold through realm_gold), with the purse read on either side.
const hook = path.join(b.dir, "war_purse_hook.lua");
fs.writeFileSync(hook, `local function crown() for p in players_iterate() do if p.nation and p.nation:rule_name() == "Norman" then return p end end end
local c = crown()
if c then edit.change_gold(c, 50 - c:gold()) end
function probe_levy(turn)
  local k = crown()
  if not k then return end
  if turn == 39 then
    local before = k:gold()
    realm_gold(k.id, -${LEVY})  -- as war.js sends it (Lua.gold)
    log.normal("LEVY %d %d %d", k.id, before, k:gold())
  end
  log.normal("GOLD %d %d", turn, k:gold())
end
signal.connect("turn_begin", "probe_levy")
log.normal("HOOKED")`);
await b.cmd(`lua file ${hook}`, /HOOKED/);
await b.cmd(`lua cmd ${Lua.titheRate(0.1)}`);
const from = b.lines.length;
b.send("set endturn 40");
b.send("start");
check(await b.until(/GOLD 40 /, 180000, from), "two seasons didn't turn");
await b.until(/Game ended as the turn limit/, 60000, from);
await b.quit();

const lines = b.lines.slice(from);
const levy = lines.find((l) => /LEVY /.test(l))?.match(/LEVY (\d+) (-?\d+) (-?\d+)/);
check(!!levy, "the levy never ran");
const [crownId, before, after] = levy ? levy.slice(1).map(Number) : [-1, 0, 0];
const income = b.events("income").map((l) => JSON.parse(l.replace(/^.*?EVENT /, "")));
const ev = income.at(-1) ?? { by: "" };
const row = String(ev.by).split(";").map((r) => r.split(":").map(Number)).find((r) => r[0] === crownId) ?? [];
const [, towns, mines, tithe, court, dealings, purse] = row;
check(before < LEVY, `the purse wasn't thin before the levy (${before})`);
check(dealings === after - before, `the books say the wars took ${-dealings} gold; the purse gave ${before - after}`);
check(towns + mines + tithe + court + dealings === purse - before, `the crown's sources (${row.join(":")}) don't add up to its purse's move (${before} at the books' close -> ${purse})`);
check(towns < LEVY - before, `the towns' row reads ${towns}: the unpaid levy (${LEVY - (before - after)}) came back as town income`);
console.log(`  levy ${LEVY} from a purse of ${before} -> ${after}; books: towns ${towns}, mines ${mines}, tithe ${tithe}, court ${court}, dealings ${dealings}`);

// --- 2. the top bar's season, in the bridge ---------------------------------------------------------------------
// The baseline's realm with the crown at war on two houses (war.js upkeep: 30 + 60): the season reads 90 lower.
const world = JSON.parse(fs.readFileSync(path.join(BRIDGE, "baseline/aldmere/state/world.json"), "utf8"));
const kingId = crownOf(world)?.id;
const foes = greatHouses(world).slice(0, 2).map((p) => p.id);
const meta = { wars: foes.map((house) => ({ house })) };
const ctx = { world, meta, lastSeason: { net: 0 }, detail: () => null, favourOf: () => 50 };
const due = War.upkeepNow(ctx).gold;
check(due === 90, `two wars should cost 90 a season, war.js says ${due}`);
const books = { kind: "income", crown: kingId, by: `${kingId}:12:0:30:-8:-90:500` };
Treasury.income(ctx, books);
check(ctx.lastSeason.net === 12 + 0 + 30 - 8 - due, `the top bar's season reads ${ctx.lastSeason.net}; the crown's income (34) less its wars (${due}) is ${34 - due}`);
meta.wars = [];
Treasury.income(ctx, books);
check(ctx.lastSeason.net === 34, `at peace the top bar's season reads ${ctx.lastSeason.net}, not the crown's income (34)`);
console.log(`  top bar at war on two houses: ${34 - due} a season (income 34, wars ${due})`);
done();
