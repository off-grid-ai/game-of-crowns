// The bridge's data files, read one way (duplication audit E5): data/<name>.json parsed once, and the keys a module
// leans on checked as it loads, so a missing or renamed key is said at startup instead of a code fallback silently
// swapping in a different tuning. A module reads its numbers off the object it gets here, with no `?? literal`
// of its own; the json is the one source.
import fs from "node:fs";

const cache = new Map();

// data/<name>.json, parsed (cached). `need`: dotted paths that must be present; each missing one is warned once.
export function load(name, need = []) {
  if (!cache.has(name)) cache.set(name, JSON.parse(fs.readFileSync(new URL(`./data/${name}.json`, import.meta.url), "utf8")));
  const d = cache.get(name);
  const missing = need.filter((p) => get(d, p) === undefined);
  if (missing.length) console.warn(`data/${name}.json is missing ${missing.join(", ")}`);
  return d;
}

// A dotted path into an object, or undefined.
export function get(obj, path) {
  return String(path).split(".").reduce((o, k) => (o == null ? undefined : o[k]), obj);
}
