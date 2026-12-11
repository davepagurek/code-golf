#!/usr/bin/env node
// Checks a problem directory before it is committed. Used by the golf-problem-author skill.
//
//   node tools/validate-problem.mjs <problem-dir> [--reference reference.js] [--alt alt.js]
//
// Always: problem.md (frontmatter, statement, parseable examples) and cases.json (shape, JSON-safe
// values, no duplicates, sizes). With --reference: the reference passes every case, every worked
// example in problem.md, runs fast, is deterministic, and trivial answers don't pass. With --alt: a
// second, independently written solution agrees with the reference on every case.
// Prints each problem found; exits 1 if there are any errors (warnings don't fail).
//
// Solutions are run in a Node `vm` with a timeout. That is not a security boundary: use it on the
// solutions you wrote, not on strangers' code (tools/verify.mjs is for that).
import { readFileSync } from "node:fs";
import { join } from "node:path";
import vm from "node:vm";
import { callSource, canonical, checkOutput } from "../judge.mjs";

const SLOW_WARN_MS = 100;
const SLOW_ERROR_MS = 500;

// ---- small helpers ---------------------------------------------------------------------------

export function parseArgs(argv) {
  const opts = { dir: null, reference: null, alt: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--reference") opts.reference = argv[++i];
    else if (argv[i] === "--alt") opts.alt = argv[++i];
    else if (!opts.dir) opts.dir = argv[i];
    else throw new Error(`unexpected argument ${argv[i]}`);
  }
  return opts;
}

// "---\ntitle: X\ntags: [a, b]\n---\nbody" -> { meta: { title, tags: ["a","b"] }, body }
export function parseProblemMarkdown(text) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n/.exec(text);
  const meta = {};
  let body = text;
  if (match) {
    body = text.slice(match[0].length);
    for (const line of match[1].split(/\r?\n/)) {
      const m = /^(\w+):\s*(.*?)\s*$/.exec(line);
      if (m) meta[m[1]] = m[2];
    }
  }
  if (typeof meta.tags === "string") {
    const list = /^\[(.*)\]$/.exec(meta.tags);
    meta.tags = list ? list[1].split(",").map((t) => t.trim()).filter(Boolean) : null;
  }
  return { meta, body: body.replace(/^(?:\r?\n)+/, "") };
}

// The JSON value at the start of `text`, ignoring whatever commentary follows it.
export function readJsonPrefix(text) {
  const s = text.trimStart();
  let end = 0;
  if (s[0] === '"') {
    for (end = 1; end < s.length; end++) {
      if (s[end] === "\\") end++;
      else if (s[end] === '"') break;
    }
    end++;
  } else if (s[0] === "[" || s[0] === "{") {
    let depth = 0, inString = false;
    for (end = 0; end < s.length; end++) {
      const c = s[end];
      if (inString) {
        if (c === "\\") end++;
        else if (c === '"') inString = false;
      } else if (c === '"') inString = true;
      else if (c === "[" || c === "{") depth++;
      else if (c === "]" || c === "}") {
        depth--;
        if (depth === 0) { end++; break; }
      }
    }
  } else {
    end = (/^[^\s,;]+/.exec(s) || [""])[0].length;
  }
  return JSON.parse(s.slice(0, end));
}

// Worked examples written as `f(<args>)   // <expected>` on one line of a fenced code block.
// Lines that don't parse as JSON (pictures, prose) are skipped. -> [{ input, output, line }]
export function parseExamples(body) {
  const examples = [];
  let fenced = false;
  for (const line of body.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) { fenced = !fenced; continue; }
    if (!fenced) continue;
    const m = /^\s*f\((.*)\)\s+\/\/\s*(.+)$/.exec(line);
    if (!m) continue;
    try {
      examples.push({ input: JSON.parse(`[${m[1]}]`), output: readJsonPrefix(m[2]), line: line.trim() });
    } catch { /* not an example we can check */ }
  }
  return examples;
}

function hasBadNumber(value) {
  if (typeof value === "number") return Object.is(value, -0) || !Number.isFinite(value);
  if (Array.isArray(value)) return value.some(hasBadNumber);
  if (value && typeof value === "object") return Object.values(value).some(hasBadNumber);
  return false;
}
function hasUnsafeInteger(value) {
  if (typeof value === "number") return Number.isInteger(value) && !Number.isSafeInteger(value);
  if (Array.isArray(value)) return value.some(hasUnsafeInteger);
  if (value && typeof value === "object") return Object.values(value).some(hasUnsafeInteger);
  return false;
}
function hasBadString(value) {
  if (typeof value === "string") return !value.isWellFormed();
  if (Array.isArray(value)) return value.some(hasBadString);
  if (value && typeof value === "object") return Object.values(value).some(hasBadString);
  return false;
}

function compile(path) {
  const source = readFileSync(path, "utf8");
  const noop = () => {};
  const sandbox = { console: { log: noop, info: noop, warn: noop, error: noop, debug: noop } };
  return { source, fn: vm.runInNewContext(`(${source}\n)`, sandbox) };
}

// Runs one case the way the site does (fresh context, JSON in and out). -> { json, ms } | { error, ms }
function runOnce(source, input) {
  const start = process.hrtime.bigint();
  const sandbox = { console: { log() {}, info() {}, warn() {}, error() {}, debug() {} } };
  try {
    const json = vm.runInNewContext(callSource(source, input), sandbox, { timeout: 2000 });
    return { json, ms: Number(process.hrtime.bigint() - start) / 1e6 };
  } catch (e) {
    return { error: e && e.code === "ERR_SCRIPT_EXECUTION_TIMEOUT" ? "timed out" : String((e && e.message) || e), ms: Number(process.hrtime.bigint() - start) / 1e6 };
  }
}

// ---- the checks -------------------------------------------------------------------------------

export function validate({ dir, reference = null, alt = null }) {
  const errors = [];
  const warnings = [];
  const notes = [];
  const error = (m) => errors.push(m);
  const warn = (m) => warnings.push(m);

  // problem.md
  let md = null;
  try { md = readFileSync(join(dir, "problem.md"), "utf8"); } catch { error("problem.md is missing"); }
  let examples = [];
  if (md !== null) {
    const { meta, body } = parseProblemMarkdown(md);
    if (!meta.title) error("problem.md frontmatter needs a title");
    else if (meta.title.length > 60) warn("the title is long (over 60 characters)");
    if (!Array.isArray(meta.tags) || meta.tags.length === 0) error("problem.md frontmatter needs tags: [a, b]");
    if (body.length < 300) warn("the statement is very short; is every rule written down?");
    if (!/function expression/i.test(body)) warn('the statement should end with the line about the answer being "a single JavaScript function expression"');
    if (!/```/.test(body)) error("the statement needs a fenced code block with worked examples");
    examples = parseExamples(body);
    if (examples.length === 0) error("no checkable examples: put lines like `f(\"abc\")   // \"cba\"` in a fenced block");
    else if (examples.length < 2) warn("only one checkable example; aim for 3-5");
    notes.push(`${examples.length} checkable example${examples.length === 1 ? "" : "s"} in problem.md`);
  }

  // cases.json
  let cases = null;
  try {
    const parsed = JSON.parse(readFileSync(join(dir, "cases.json"), "utf8"));
    if (!parsed || !Array.isArray(parsed.cases)) error('cases.json must be {"cases": [...]}');
    else cases = parsed.cases;
    if (parsed && Object.keys(parsed).some((k) => k !== "cases")) error("cases.json has keys other than cases");
  } catch (e) {
    error(`cases.json can't be read: ${e.message}`);
  }
  if (cases) {
    if (cases.length < 10 || cases.length > 40) error(`${cases.length} cases; use between 10 and 40 (aim for about 20)`);
    else if (cases.length < 15 || cases.length > 30) warn(`${cases.length} cases; about 20 is the target`);
    const seen = new Set();
    let total = 0;
    cases.forEach((c, i) => {
      const where = `case ${i + 1}`;
      if (!c || typeof c !== "object" || Array.isArray(c)) return error(`${where} must be an object`);
      if (Object.keys(c).some((k) => k !== "input" && k !== "output")) error(`${where} has keys other than input and output`);
      if (!Array.isArray(c.input) || c.input.length === 0) error(`${where}: input must be a non-empty array of arguments`);
      if (!("output" in c)) error(`${where}: output is missing`);
      if (c.output === null) warn(`${where}: output is null (can a submission tell "nothing" from null?)`);
      for (const [label, value] of [["input", c.input], ["output", c.output]]) {
        if (hasBadNumber(value)) error(`${where}: ${label} has -0, NaN or Infinity, which don't survive JSON`);
        if (hasUnsafeInteger(value)) warn(`${where}: ${label} has an integer beyond 2^53`);
        if (hasBadString(value)) error(`${where}: ${label} has a string with a lone surrogate`);
      }
      const key = JSON.stringify(c.input);
      if (seen.has(key)) error(`${where}: duplicate input ${key.slice(0, 60)}`);
      seen.add(key);
      const size = JSON.stringify(c).length;
      total += size;
      if (size > 10000) error(`${where} is ${size} characters; keep each case under 10,000`);
      else if (size > 3000) warn(`${where} is ${size} characters`);
    });
    if (total > 100000) error(`cases.json is ${total} characters; it is sent to every player's browser, keep it under 100,000`);
    notes.push(`${cases.length} cases, ${total} characters`);
    if (cases.length > 1 && new Set(cases.map((c) => canonical(c.output))).size === 1) error("every case has the same output");
  }

  // reference
  let ref = null;
  if (reference) {
    try { ref = compile(reference); } catch (e) { error(`reference.js doesn't evaluate to a function: ${e.message}`); }
    if (ref && typeof ref.fn !== "function") { error("reference.js must be a single expression that is a function"); ref = null; }
  }
  if (ref && cases && errors.length === 0) {
    const lines = ref.source.split("\n").filter((l) => l.trim() && !/^\s*\/\//.test(l)).length;
    notes.push(`reference: ${lines} lines of code`);
    if (lines < 15) warn(`the reference is only ${lines} lines; aim for about 25 un-golfed so the problem isn't trivial`);

    const runs = [];
    for (const pass of [1, 2]) {
      runs.push(cases.map((c) => runOnce(ref.source, c.input)));
    }
    let worst = 0;
    cases.forEach((c, i) => {
      const r = runs[0][i];
      worst = Math.max(worst, r.ms, runs[1][i].ms);
      if (r.error) return error(`case ${i + 1}: the reference failed: ${r.error}`);
      const result = checkOutput(r.json, c.output);
      if (!result.ok) error(`case ${i + 1}: reference gave ${JSON.stringify(result.actual).slice(0, 80)}, cases.json says ${JSON.stringify(c.output).slice(0, 80)}`);
      if (r.json !== runs[1][i].json) error(`case ${i + 1}: the reference gave different answers on two runs (is it using Math.random or Date?)`);
      if (r.ms > SLOW_ERROR_MS) error(`case ${i + 1}: the reference took ${r.ms.toFixed(0)} ms`);
      else if (r.ms > SLOW_WARN_MS) warn(`case ${i + 1}: the reference took ${r.ms.toFixed(0)} ms`);
    });
    notes.push(`reference passes ${cases.filter((c, i) => !runs[0][i].error && checkOutput(runs[0][i].json, c.output).ok).length}/${cases.length}, slowest case ${worst.toFixed(1)} ms, same answers on a second run`);

    // The worked examples in problem.md must be what the reference really does.
    for (const ex of examples) {
      const r = runOnce(ref.source, ex.input);
      if (r.error) error(`example \`${ex.line}\`: the reference failed: ${r.error}`);
      else if (!checkOutput(r.json, ex.output).ok) error(`example \`${ex.line}\` is wrong: the reference returns ${r.json.slice(0, 80)}`);
    }

    // Answers that ignore the problem must not pass.
    const trivial = { "return the first argument": "(...a)=>a[0]", "return 0": "()=>0", "return an empty string": "()=>''", "return the arguments": "(...a)=>a" };
    for (const [what, src] of Object.entries(trivial)) {
      const passes = cases.every((c) => { const r = runOnce(src, c.input); return !r.error && checkOutput(r.json, c.output).ok; });
      if (passes) error(`a solution that does nothing but ${what} passes every case`);
    }
  }

  // alt
  if (alt) {
    let other = null;
    try { other = compile(alt); } catch (e) { error(`alt.js doesn't evaluate to a function: ${e.message}`); }
    if (other && typeof other.fn !== "function") { error("alt.js must be a single expression that is a function"); other = null; }
    if (other && !ref) error("--alt needs --reference to compare against");
    if (other && ref && cases) {
      if (other.source.trim() === ref.source.trim()) error("alt.js is the same text as the reference; write an independent implementation");
      let agree = 0;
      cases.forEach((c, i) => {
        const r = runOnce(other.source, c.input);
        if (r.error) return error(`case ${i + 1}: alt failed: ${r.error}`);
        const result = checkOutput(r.json, c.output);
        if (result.ok) agree++;
        else error(`case ${i + 1}: alt gave ${JSON.stringify(result.actual).slice(0, 80)} but the reference gave ${JSON.stringify(c.output).slice(0, 80)}`);
      });
      notes.push(`alt agrees with the reference on ${agree}/${cases.length}`);
    }
  }

  return { errors, warnings, notes };
}

// ---- command line -----------------------------------------------------------------------------

if (import.meta.url === `file://${process.argv[1]}`) {
  let opts;
  try { opts = parseArgs(process.argv.slice(2)); } catch (e) { console.error(e.message); process.exit(2); }
  if (!opts.dir) {
    console.error("usage: node tools/validate-problem.mjs <problem-dir> [--reference reference.js] [--alt alt.js]");
    process.exit(2);
  }
  const { errors, warnings, notes } = validate({ dir: opts.dir, reference: opts.reference, alt: opts.alt });
  for (const n of notes) console.log(`  ${n}`);
  for (const w of warnings) console.log(`WARN  ${w}`);
  for (const e of errors) console.log(`ERROR ${e}`);
  console.log(errors.length ? `${errors.length} error${errors.length === 1 ? "" : "s"}, ${warnings.length} warning${warnings.length === 1 ? "" : "s"}` : `ok (${warnings.length} warning${warnings.length === 1 ? "" : "s"})`);
  process.exit(errors.length ? 1 : 0);
}
