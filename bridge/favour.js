import fs from "node:fs";
// What a house's favour toward the crown means, defined once (consolidation-plan
// B2; duplication REPORT M5). Every threshold and every word the bridge (and, through /world, the view) uses is
// here: band() names the band, word() says it. No other file compares favour to a number of its own.
// The numbers are data (data/favour.json: loyal, sworn, steady, cooling, words), read once here.
const _bands = JSON.parse(fs.readFileSync(new URL("./data/favour.json", import.meta.url), "utf8"));
// The band words ride with the numbers (/world bands.words), so the realm says the same word and never re-derives it.
export const WORDS = Object.fromEntries(Object.entries(_bands.words).filter(([k]) => k !== "_"));
export const BANDS = { loyal: _bands.loyal, sworn: _bands.sworn, steady: _bands.steady, cooling: _bands.cooling, words: WORDS };
// A house with no favour on the books yet: neither warm nor cold (regard.js: warmth 0).
export const UNSET = _bands.unset;
// Where favour settles when the King leaves a house be, by the realm's trust at the crowning (favourbook.js).
export const RESTING = Object.fromEntries(Object.entries(_bands.resting).filter(([k]) => k !== "_"));
// The one relation store's rules (regard.js): the trust-warmth gap, the heir's share, happenings between houses.
export const REGARD = _bands.regard;
// Where a new reign's houses may start (no house begins under the floor; a resentful realm's is lower),
// and what an idle King costs (data/favour.json startFloor, startFloorResentful, idle).
export const START = { floor: _bands.startFloor ?? 35, resentful: _bands.startFloorResentful ?? 26, cap: _bands.startCap ?? 45, foe: _bands.startFoe ?? 18 };
export const IDLE = { seasons: _bands.idle?.seasons ?? 3, cool: _bands.idle?.cool ?? 2 };
// How a cold house turns against the King (data/favour.json turning: seasons to its ultimatum, riseIn to its host).
export const TURN = _bands.turning;
// A grudge carried into the next reign (data/favour.json grudge.carry): how much colder its house starts.
// A rebel lord's own host (data/favour.json rebel): its size and its kinds.
export const REBEL = _bands.rebel;
export const GRUDGE = { carry: _bands.grudge?.carry ?? 12 };

// The band a favour falls in: "loyal", "sworn", "steady", "cooling" or "angry".
export function band(f) {
  const v = Number(f ?? UNSET);
  return v >= BANDS.loyal ? "loyal" : v >= BANDS.sworn ? "sworn" : v >= BANDS.steady ? "steady" : v >= BANDS.cooling ? "cooling" : "angry";
}

// The band's one word ("Loyal", "Sworn", "Content", "Cold", "Angry"): the strip, the tooltip and the royal sheet say it alike.
export const word = (f) => WORDS[band(f)];

export const isLoyal = (f) => Number(f) >= BANDS.loyal;
export const isSworn = (f) => Number(f) >= BANDS.sworn;  // trusts the crown enough to swear to it
export const isSteady = (f) => Number(f) >= BANDS.steady;  // keeps its oath and answers the banners
export const mayRiseAt = (f) => Number(f) < BANDS.cooling;
