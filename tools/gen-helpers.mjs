// Helpers for a problem's case generator (.work/NNN/gen.mjs). See .claude/skills/golf-problem-author.
//
//   import { rng, buildCases } from "../../tools/gen-helpers.mjs";
//   const r = rng(20261217);
//   const inputs = [[...args], ...];          // one array of arguments per case
//   buildCases({ problem: "problems/002", reference: "reference.js", inputs });
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

// A seeded random source, so a generator always produces the same cases.
//   r() -> [0,1)   r.int(lo, hi) -> integer in lo..hi inclusive   r.pick(list)   r.chance(p)   r.shuffle(list)
export function rng(seed) {
  let state = seed | 0;
  const next = () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  next.int = (lo, hi) => lo + Math.floor(next() * (hi - lo + 1));
  next.pick = (list) => list[Math.floor(next() * list.length)];
  next.chance = (p) => next() < p;
  next.shuffle = (list) => {
    const out = [...list];
    for (let i = out.length - 1; i > 0; i--) {
      const j = Math.floor(next() * (i + 1));
      [out[i], out[j]] = [out[j], out[i]];
    }
    return out;
  };
  return next;
}

// Evaluates a file that holds one expression evaluating to a function (the same shape as a submission).
export function loadFunction(path) {
  return vm.runInNewContext(`(${readFileSync(path, "utf8")}\n)`, { console: { log() {}, error() {}, warn() {}, info() {}, debug() {} } });
}

// One case per line keeps cases.json readable and its diffs small.
export function formatCases(cases) {
  return '{"cases":[\n' + cases.map((c) => JSON.stringify(c)).join(",\n") + "\n]}\n";
}

// Computes each output with the reference and writes <problem>/cases.json.
//   problem    the problem directory, relative to the repo root (or absolute)
//   reference  path to the reference solution, relative to the calling generator's directory
//   inputs     [[arg, arg, ...], ...]
export function buildCases({ problem, reference, inputs }) {
  const here = dirname(fileURLToPath(import.meta.url));
  const callerDir = process.argv[1] ? dirname(resolve(process.argv[1])) : process.cwd();
  const f = loadFunction(resolve(callerDir, reference));
  const cases = inputs.map((input) => ({ input, output: f(...structuredClone(input)) }));
  const out = resolve(here, "..", problem, "cases.json");
  writeFileSync(out, formatCases(cases));
  console.log(`wrote ${cases.length} cases to ${out}`);
  return cases;
}
