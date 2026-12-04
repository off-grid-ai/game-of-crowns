// Guards "undefined" in people's names in the chronicle (Mac 2026-12-04; "Kenric undefined", "Peverell undefined, 14,
// succeeds as lord of Highhall"): every bannerman's family comes from characters.js bannerSurname, a hash of the
// town's id taken modulo the sworn families; a signed hash went negative for about half the towns, the index read
// past the list and the bannerman, his wife and children were all named "<first> undefined". Checks: every town id
// gets a family; a person made without a surname is named by the first name alone, never "undefined". Exits 1 on a fail.
//   node tools/surname_probe.mjs        (from bridge/)
import { checker } from "./fc_probe_lib.mjs";
import { bannerSurname, Court } from "../characters.js";

const { check, done } = checker("SURNAME");
const missing = [];
for (let t = 0; t < 5000; t++) if (typeof bannerSurname(t) !== "string" || !bannerSurname(t)) missing.push(t);
check(missing.length === 0, `${missing.length} of 5000 towns get no family (bannerSurname undefined), e.g. towns ${missing.slice(0, 5).join(", ")}`);
const court = Object.assign(Object.create(Court.prototype), { people: {}, seq: 1 });
let s = 1;
const r = () => ((s = (s * 16807) % 2147483647) / 2147483647);
const bare = court.newPerson({ house: "the realm", rank: "sworn" }, r);
check(!/undefined|null/.test(bare.name) && bare.name.trim() !== "", `a person made without a surname is named "${bare.name}"`);
const kept = court.newPerson({ surname: "Thornvale", house: "House Thornvale", rank: "child" }, r);
check(/ Thornvale$/.test(kept.name), `a person with a surname is named "${kept.name}"`);
done();
