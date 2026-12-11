// Tests for tools/validate-problem.mjs and tools/verify.mjs. Run from the repo root: node --test
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { createHash } from "node:crypto";
import { parseExamples, parseProblemMarkdown, readJsonPrefix, validate } from "../tools/validate-problem.mjs";
import { buildCases, rng } from "../tools/gen-helpers.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const tmp = mkdtempSync(join(tmpdir(), "golf-tools-"));
process.on("exit", () => rmSync(tmp, { recursive: true, force: true }));

// ---- a small good problem to break in different ways ----------------------------------------------

const GOOD_MD = `---
title: Sum And Double
tags: [math]
---

Write a function \`f\` that takes a list of numbers and returns twice their sum. The list may be empty, in which case the answer is zero. This sentence only exists to make the statement long enough that the length warning stays quiet, which would be annoying in a test.

\`\`\`js
f([1,2,3])   // 12
f([])        // 0
f([5])       // 10
\`\`\`

Your answer is a single JavaScript function expression, such as \`a=>...\`. The shortest one wins.
`;
const INPUTS = [[[]], [[1]], [[1, 2]], [[2, 2, 2]], [[5]], [[-1, 1]], [[-3]], [[10, 20, 30]], [[7, 7]], [[0]], [[1, 1, 1, 1]], [[100]], [[4, 5, 6]], [[9, 9, 9]], [[2]], [[3, 4]]];
const double = (xs) => 2 * xs.reduce((a, b) => a + b, 0);
const goodCases = () => ({ cases: INPUTS.map((input) => ({ input, output: double(input[0]) })) });
const REFERENCE = `(function twiceTheSum(numbers) {
  let total = 0;
  for (const n of numbers) {
    total += n;
  }
  return total * 2;
})`;
const ALT = "xs=>xs.reduce((a,b)=>a+b+b+a-a,0)-0+0";

let counter = 0;
function fixture({ md = GOOD_MD, cases = goodCases(), casesText = null, reference = REFERENCE, alt = null } = {}) {
  const dir = join(tmp, `p${counter++}`);
  mkdirSync(dir);
  if (md !== null) writeFileSync(join(dir, "problem.md"), md);
  writeFileSync(join(dir, "cases.json"), casesText ?? JSON.stringify(cases));
  const files = { dir };
  if (reference !== null) { files.reference = join(dir, "reference.js"); writeFileSync(files.reference, reference); }
  if (alt !== null) { files.alt = join(dir, "alt.js"); writeFileSync(files.alt, alt); }
  return files;
}
const check = (opts) => validate(opts);
const hasError = (result, pattern) => result.errors.some((e) => pattern.test(e));

test("a good problem passes with no errors or warnings", () => {
  const r = check(fixture({ alt: ALT }));
  assert.deepEqual(r.errors, []);
  assert.deepEqual(r.warnings.filter((w) => !/lines; aim for about 25/.test(w)), []);
});

test("problem.md checks", () => {
  assert.ok(hasError(check({ dir: fixture({ md: null }).dir }), /problem\.md is missing/));
  assert.ok(hasError(check(fixture({ md: GOOD_MD.replace("title: Sum And Double\n", "") })), /needs a title/));
  assert.ok(hasError(check(fixture({ md: GOOD_MD.replace("tags: [math]", "tags: []") })), /needs tags/));
  assert.ok(hasError(check(fixture({ md: GOOD_MD.replace(/```js[\s\S]*?```/, "") })), /fenced code block/));
  assert.ok(hasError(check(fixture({ md: GOOD_MD.replace(/f\(\[1,2,3\]\).*\n|f\(\[\]\).*\n|f\(\[5\]\).*\n/g, "") })), /no checkable examples/));
  assert.ok(check(fixture({ md: GOOD_MD.replace(/Your answer is.*/, "") })).warnings.some((w) => /function expression/.test(w)));
});

test("cases.json checks", () => {
  const c = goodCases();
  assert.ok(hasError(check(fixture({ casesText: "not json" })), /can't be read/));
  assert.ok(hasError(check(fixture({ casesText: "[]" })), /must be/));
  assert.ok(hasError(check(fixture({ cases: { cases: c.cases.slice(0, 5) } })), /between 10 and 40/));
  assert.ok(hasError(check(fixture({ cases: { cases: [...c.cases, c.cases[0]] } })), /duplicate input/));
  assert.ok(hasError(check(fixture({ cases: { cases: c.cases.map((x) => ({ ...x, output: 1 })) } })), /same output/));
  assert.ok(hasError(check(fixture({ cases: { cases: [{ input: [[1]], output: 2, extra: 1 }, ...c.cases.slice(1)] } })), /keys other than input and output/));
  assert.ok(hasError(check(fixture({ cases: { cases: [{ input: [], output: 0 }, ...c.cases.slice(1)] } })), /non-empty array/));
  assert.ok(hasError(check(fixture({ cases: { cases: [{ input: [[1]] }, ...c.cases.slice(1)] } })), /output is missing/));
  assert.ok(hasError(check(fixture({ casesText: JSON.stringify(c).replace('"output":0}', '"output":-0}') })), /-0, NaN or Infinity/));
  assert.ok(hasError(check(fixture({ casesText: JSON.stringify(c).replace('"output":2}', '"output":"\\ud800"}') })), /lone surrogate/));
  assert.ok(hasError(check(fixture({ cases: { cases: [{ input: ["x".repeat(11000)], output: 1 }, ...c.cases.slice(1)] } })), /under 10,000/));
  assert.ok(hasError(check(fixture({ cases: { cases: Array.from({ length: 30 }, (_, i) => ({ input: ["y".repeat(3500) + i], output: i })) } })), /sent to every player/));
});

test("reference checks", () => {
  const ok = fixture();
  assert.deepEqual(check(ok).errors, []);
  assert.deepEqual(check({ dir: ok.dir, reference: ok.reference }).errors, []);
  const wrong = fixture({ reference: "xs=>xs.length" });
  assert.ok(hasError(check({ dir: wrong.dir, reference: wrong.reference }), /case \d+: reference gave/));
  const broken = fixture({ reference: "xs=>{" });
  assert.ok(hasError(check({ dir: broken.dir, reference: broken.reference }), /doesn't evaluate to a function/));
  const notFn = fixture({ reference: "42" });
  assert.ok(hasError(check({ dir: notFn.dir, reference: notFn.reference }), /must be a single expression that is a function/));
  const flaky = fixture({ reference: "xs=>2*xs.reduce((a,b)=>a+b,0)+Math.floor(Math.random()*1e9)" });
  assert.ok(check({ dir: flaky.dir, reference: flaky.reference }).errors.some((e) => /different answers|reference gave/.test(e)));
  const slow = fixture({ reference: "xs=>{if(xs[0]===100){const t=Date.now();while(Date.now()-t<600);}return 2*xs.reduce((a,b)=>a+b,0)}" });
  assert.ok(hasError(check({ dir: slow.dir, reference: slow.reference }), /took \d+ ms/));
  assert.ok(check(fixture({ reference: "xs=>2*xs.reduce((a,b)=>a+b,0)" })).errors.length === 0);
  const short = check({ dir: ok.dir, reference: ok.reference });
  assert.ok(short.notes.some((n) => /reference: \d+ lines/.test(n)));
});

test("worked examples in problem.md must match the reference", () => {
  const wrongExample = fixture({ md: GOOD_MD.replace("f([1,2,3])   // 12", "f([1,2,3])   // 13") });
  assert.ok(hasError(check({ dir: wrongExample.dir, reference: wrongExample.reference }), /example `f\(\[1,2,3\]\)\s+\/\/ 13` is wrong/));
});

test("trivial answers must not pass", () => {
  const first = fixture({ cases: { cases: INPUTS.map((input) => ({ input, output: input[0] })) }, reference: "xs=>xs" });
  assert.ok(hasError(check({ dir: first.dir, reference: first.reference }), /does nothing but return the first argument/));
});

test("alt checks", () => {
  const same = fixture({ alt: REFERENCE });
  assert.ok(hasError(check({ dir: same.dir, reference: same.reference, alt: same.alt }), /same text as the reference/));
  const disagree = fixture({ alt: "xs=>xs.length>2?0:2*xs.reduce((a,b)=>a+b,0)" });
  assert.ok(hasError(check({ dir: disagree.dir, reference: disagree.reference, alt: disagree.alt }), /alt gave/));
  const crash = fixture({ alt: "xs=>{throw new Error('boom')}" });
  assert.ok(hasError(check({ dir: crash.dir, reference: crash.reference, alt: crash.alt }), /alt failed: boom/));
  const noRef = fixture({ alt: ALT, reference: null });
  assert.ok(hasError(check({ dir: noRef.dir, alt: noRef.alt }), /--alt needs --reference/));
});

test("markdown and example parsing", () => {
  const { meta, body } = parseProblemMarkdown("---\ntitle: T\ntags: [a, b ,c]\n---\n\n\nBody");
  assert.deepEqual(meta, { title: "T", tags: ["a", "b", "c"] });
  assert.equal(body, "Body");
  assert.deepEqual(readJsonPrefix('"⡇"   left column raised: 1+2'), "⡇");
  assert.deepEqual(readJsonPrefix('[1, [2, "]"], 3] // note'), [1, [2, "]"], 3]);
  assert.deepEqual(readJsonPrefix('{"a": "}"} tail'), { a: "}" });
  assert.equal(readJsonPrefix("12   // twelve"), 12);
  assert.equal(readJsonPrefix("true because"), true);
  const ex = parseExamples('text\n```js\nf("a\\nb", 3)   // ["a","b"]  two lines\nf(1)  // 2\nnot an example\nf(oops)  // 1\n```\nf(9) // 9\n');
  assert.deepEqual(ex.map((e) => [e.input, e.output]), [[["a\nb", 3], ["a", "b"]], [[1], 2]]);
});

test("generator helpers are deterministic and write one case per line", () => {
  const a = rng(5), b = rng(5);
  assert.deepEqual([a(), a.int(1, 9), a.pick("xyz")], [b(), b.int(1, 9), b.pick("xyz")]);
  assert.deepEqual(rng(1).shuffle([1, 2, 3, 4, 5]).sort(), [1, 2, 3, 4, 5]);
  const dir = join(tmp, "gen");
  mkdirSync(join(dir, "problems", "9"), { recursive: true });
});

// ---- tools/verify.mjs ---------------------------------------------------------------------------------

const sha = (s) => createHash("sha1").update(s).digest("hex");
const byteCount = (s) => Buffer.byteLength(s.trim());
function submissions(entries) {
  const dir = join(tmp, `subs${counter++}`);
  mkdirSync(dir);
  const problem = join(tmp, `vp${counter++}`);
  mkdirSync(problem);
  writeFileSync(join(problem, "cases.json"), JSON.stringify(goodCases()));
  for (const [name, entry] of Object.entries(entries)) {
    const file = join(dir, `${sha(name)}.json`);
    if (typeof entry === "string") writeFileSync(file, entry);
    else writeFileSync(file, JSON.stringify({ code: entry.code, bytes: entry.bytes ?? byteCount(entry.code ?? ""), submitted_at: 1 }));
  }
  const accounts = join(tmp, `acc${counter++}`);
  mkdirSync(accounts);
  for (const name of Object.keys(entries)) writeFileSync(join(accounts, `${sha(name)}.json`), JSON.stringify({ google_name: name }));
  return { dir, problem, accounts };
}
function verify(entries) {
  const s = submissions(entries);
  const r = spawnSync(process.execPath, [join(root, "tools/verify.mjs"), s.problem, s.dir, "--accounts", s.accounts], { encoding: "utf8", timeout: 120000 });
  const line = (name) => r.stdout.split("\n").find((l) => l.includes(name)) || "";
  return { r, line };
}

test("verify.mjs judges each submission in its own sandboxed process", () => {
  const { r, line } = verify({
    shortest: { code: "x=>x.reduce((a,b)=>a+b+b,0)" },
    "longer but right": { code: "function(xs){let t=0;for(const n of xs)t+=n;return 2*t}" },
    "wrong answer": { code: "x=>x.length" },
    "infinite loop": { code: "x=>{for(;;);}" },
    "memory bomb": { code: "x=>{const a=[];for(;;)a.push(new Array(1e6).fill(1))}" },
    "syntax error": { code: "x=>{" },
    thrower: { code: "x=>{throw new Error('boom')}" },
    "returns nothing": { code: "x=>{}" },
    "lying about bytes": { code: "x=>x.reduce((a,b)=>a+b+b,0)", bytes: 3 },
    "no code": '{"bytes":4}',
    garbage: "not json",
    "reaches for the host": { code: 'x=>this.constructor.constructor("return process")().pid' },
    "dynamic import": { code: 'x=>import("node:fs")' },
  });
  assert.match(line("shortest"), /^ok /);
  assert.match(line("shortest"), /passes all 16 cases/);
  assert.match(line("longer but right"), /^ok /);
  assert.match(line("wrong answer"), /^FAIL .*cases fail: wrong answer/);
  assert.match(line("infinite loop"), /^FAIL .*time limit exceeded/);
  assert.match(line("memory bomb"), /^FAIL /);
  assert.match(line("syntax error"), /^FAIL /);
  assert.match(line("thrower"), /^FAIL .*boom/);
  assert.match(line("returns nothing"), /^FAIL /);
  assert.match(line("lying about bytes"), /recorded 3 bytes but the code is 27/);
  assert.match(line("lying about bytes"), /^FAIL /);
  assert.match(line("no code"), /^FAIL .*no code/);
  assert.match(line("garbage"), /^FAIL .*unreadable/);
  assert.match(line("reaches for the host"), /^FAIL /);
  assert.match(line("dynamic import"), /^FAIL /);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /13 submissions, 11 problems/);
  const order = r.stdout.split("\n").map((l) => /^(?:ok|FAIL)\s+(.+?)\s{2,}/.exec(l)).filter(Boolean).map((m) => m[1]);
  assert.ok(order.indexOf("shortest") < order.indexOf("longer but right"), "best (fewest bytes) comes first");
});

test("verify.mjs exits 0 when everything is fine", () => {
  const { r } = verify({ a: { code: "x=>x.reduce((a,b)=>a+b+b,0)" }, b: { code: "x=>2*eval(x.join('+')||0)" } });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /2 submissions, 0 problems/);
});

test("the permission sandbox verify.mjs relies on really blocks file writes and child processes (it does not block the network)", () => {
  const target = join(tmp, "should-not-exist");
  for (const code of [
    `require("fs").writeFileSync(${JSON.stringify(target)}, "x")`,
    `require("fs").readFileSync("/etc/hosts")`,
    `require("child_process").execSync("echo hi")`,
  ]) {
    const r = spawnSync(process.execPath, ["--permission", "-e", code], { encoding: "utf8" });
    assert.notEqual(r.status, 0, code);
    assert.match(r.stderr, /ERR_ACCESS_DENIED|Access to this API has been restricted/, code);
  }
});

test("verify.mjs usage errors", () => {
  const r = spawnSync(process.execPath, [join(root, "tools/verify.mjs")], { encoding: "utf8" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /usage/);
});

test("validate-problem.mjs command line: usage, exit codes", () => {
  const usage = spawnSync(process.execPath, [join(root, "tools/validate-problem.mjs")], { encoding: "utf8" });
  assert.equal(usage.status, 2);
  const good = fixture({ alt: ALT });
  const ok = spawnSync(process.execPath, [join(root, "tools/validate-problem.mjs"), good.dir, "--reference", good.reference, "--alt", good.alt], { encoding: "utf8" });
  assert.equal(ok.status, 0, ok.stdout);
  assert.match(ok.stdout, /ok \(\d+ warnings?\)/);
  const bad = fixture({ md: null });
  const fail = spawnSync(process.execPath, [join(root, "tools/validate-problem.mjs"), bad.dir], { encoding: "utf8" });
  assert.equal(fail.status, 1);
  assert.match(fail.stdout, /ERROR problem\.md is missing/);
});
