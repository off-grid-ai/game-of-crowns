// A new chronicle opens on the baked baseline and plays no turn until the King is in his realm (Mac 2026-12-04: "your
// pre-bake isn't working and it's playing the game": a raid fought and called "Glorious victory" under the loading
// card). The realm runs only while a window watches it (claude.js watched, a /world poll without ?peek); the title menu
// and the loading card only peek. A window that watched the last realm (the menu, a moment before Begin) is not
// watching the new one: switching realms forgets the watcher, so the new realm's first clock (server.js startFreeciv,
// timeoutNow) is held at 0 and the 5 s round (Raids.first, Reign.tick) waits, until the King's own poll comes.
// Counts the turns and rounds a new realm would play between Begin and the card closing: must be 0.
// server.js is never imported (it would take the main Freeciv): its wiring is read as text.
//   node tools/held_load_probe.mjs        (from bridge/)
import fs from "node:fs";
import { checker } from "./fc_probe_lib.mjs";
import * as watch from "../claude.js";

const { check, done } = checker("HELD LOAD");
const server = fs.readFileSync(new URL("../server.js", import.meta.url), "utf8");
const TURN = 30;
check(typeof watch.forget === "function" && typeof watch.turnClock === "function", "claude.js has no forget/turnClock: the new realm inherits the last window's watch");
if (typeof watch.forget === "function" && typeof watch.turnClock === "function") {
  // The menu watched the old realm a moment before Begin.
  watch.watched();
  check(watch.turnClock(false, TURN) === TURN, "a watched realm doesn't run its clock");
  // Begin: the bridge switches realms (server.js switchTo), then the menu's forging card and the loading card only peek.
  watch.forget();
  let turns = 0, rounds = 0;
  for (let s = 0; s < 120; s++) {  // two minutes under the card: no non-peek poll comes
    if (watch.turnClock(false, TURN) > 0 && s % TURN === 0) turns++;
    if (watch.isWatched() && s % 5 === 0) rounds++;
  }
  check(turns === 0 && rounds === 0, `${turns} turns and ${rounds} rounds played under the loading card`);
  watch.watched();  // the card closes: the King's own poll
  check(watch.turnClock(false, TURN) === TURN && watch.turnClock(true, TURN) === 0, "the realm doesn't run once the King is in, or runs while paused");
}
const sw = server.match(/async function switchTo[\s\S]*?\n}\n/)?.[0] ?? "";
check(/\bforget\(\)/.test(sw), "server.js switchTo doesn't forget the last realm's watcher");
check(/const timeoutNow = \(\) => turnClock\(/.test(server), "server.js timeoutNow doesn't ask turnClock (a stale watch runs the new realm's first turns)");
done();
