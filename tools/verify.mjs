#!/usr/bin/env node
// Re-checks a week's stored submissions offline, before the Friday reveal. The site can't run code on the server,
// so it trusts what the browser said; this is the check that doesn't.
//
//   node tools/verify.mjs <problem-dir> <submissions-dir> [--accounts <dir>] [--unsafe-no-sandbox]
//
//   <problem-dir>      e.g. problems/003 (uses its cases.json)
//   <submissions-dir>  a copy of the droplet's data/submissions/003 (the <id>.json files; drafts are ignored)
//   --accounts         a copy of data/accounts, to show names instead of ids
//
// Each submission is other people's code, so it runs in its own child process with: Node's `--permission` model
// (it can read only the two files it needs, and can't write files, start processes or load workers or addons),
// an empty environment (no tokens to leak), a 128 MB memory cap, a 2 s limit per case and 60 s overall, inside a
// `vm` context that is handed no objects from this process. Node 24's permission model does NOT restrict the
// network, so that is not blocked. Prints one line per submission, best first, and exits 1 if any fail or if a
// recorded byte count is wrong.
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";
import { byteLength } from "../judge.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const flag = (name) => { const i = args.indexOf(name); if (i < 0) return null; args.splice(i, 1); return true; };
const option = (name) => { const i = args.indexOf(name); if (i < 0) return null; const [, v] = args.splice(i, 2); return v; };
const unsafe = flag("--unsafe-no-sandbox");
const accountsDir = option("--accounts");
const [problemDir, submissionsDir] = args;
if (!problemDir || !submissionsDir) {
  console.error("usage: node tools/verify.mjs <problem-dir> <submissions-dir> [--accounts <dir>] [--unsafe-no-sandbox]");
  process.exit(2);
}

const cases = JSON.parse(readFileSync(join(problemDir, "cases.json"), "utf8")).cases;

const runner = resolve(here, "verify-runner.mjs");
const judge = resolve(here, "..", "judge.mjs");
const sandboxFlags = ["--permission", `--allow-fs-read=${runner}`, `--allow-fs-read=${judge}`, "--max-old-space-size=128"];
if (!unsafe) {
  const probe = spawnSync(process.execPath, ["--permission", "-e", "0"]);
  if (probe.status !== 0) {
    console.error("This version of Node has no --permission sandbox (needs Node 20+). Upgrade, or pass --unsafe-no-sandbox\nif you trust everything in the submissions directory.");
    process.exit(2);
  }
}

function judgeOne(src) {
  const child = spawnSync(process.execPath, [...(unsafe ? ["--max-old-space-size=128"] : sandboxFlags), runner], {
    input: JSON.stringify({ src, cases }),
    env: {},
    encoding: "utf8",
    timeout: 60000,
    maxBuffer: 1 << 20,
  });
  if (child.error && child.error.code === "ETIMEDOUT") return { error: "took too long (killed after 60 s)" };
  const line = (child.stdout || "").split("\n").find((l) => l.startsWith("RESULT "));
  if (!line) return { error: child.signal ? `killed (${child.signal})` : `crashed (exit ${child.status}), probably out of memory` };
  const results = JSON.parse(line.slice(7));
  const failed = results.filter((r) => !r.ok);
  return failed.length ? { error: `${failed.length} of ${results.length} cases fail: ${failed[0].error}` } : { passed: results.length };
}

const names = {};
if (accountsDir) {
  for (const f of readdirSync(accountsDir)) {
    if (!/^[0-9a-f]{40}\.json$/.test(f)) continue;
    try {
      const a = JSON.parse(readFileSync(join(accountsDir, f), "utf8"));
      names[f.slice(0, 40)] = a.handle || a.google_name;
    } catch { /* skip */ }
  }
}

const entries = [];
for (const f of readdirSync(submissionsDir)) {
  const m = /^([0-9a-f]{40})\.json$/.exec(f);
  if (!m) continue;
  let best;
  try { best = JSON.parse(readFileSync(join(submissionsDir, f), "utf8")); } catch { entries.push({ id: m[1], problem: "unreadable file" }); continue; }
  if (typeof best.code !== "string") { entries.push({ id: m[1], problem: "no code in the file" }); continue; }
  entries.push({ id: m[1], best });
}
entries.sort((a, b) => (a.best ? a.best.bytes : 1e9) - (b.best ? b.best.bytes : 1e9));

let bad = 0;
for (const e of entries) {
  const who = (names[e.id] || e.id.slice(0, 8)).padEnd(24);
  if (e.problem) { bad++; console.log(`FAIL  ${who} ${e.problem}`); continue; }
  const actual = byteLength(e.best.code);
  const notes = [];
  if (actual !== e.best.bytes) { bad++; notes.push(`recorded ${e.best.bytes} bytes but the code is ${actual}`); }
  const verdict = judgeOne(e.best.code);
  const failed = Boolean(verdict.error) || notes.length > 0;
  if (verdict.error) bad++;
  console.log(`${failed ? "FAIL" : "ok  "}  ${who} ${String(e.best.bytes).padStart(5)} bytes  ${verdict.error ? verdict.error : `passes all ${verdict.passed} cases`}${notes.length ? `  [${notes.join("; ")}]` : ""}`);
}
console.log(`${entries.length} submission${entries.length === 1 ? "" : "s"}, ${bad} problem${bad === 1 ? "" : "s"}`);
process.exit(bad ? 1 : 0);
