#!/usr/bin/env node
// Usage: node tools/run-cases.mjs <problem-dir> <solution.js>
//   <problem-dir>  contains cases.json: {"cases":[{"input":[...args],"output":<json>}, ...]}
//   <solution.js>  a file holding one expression that evaluates to a function, e.g. x=>x*2
// Prints one line per case and the byte score. Exit code 1 if any case fails.
//
// Runs each case in a fresh `vm` context with a timeout. That's enough for the
// trusted solutions the authoring skill writes; it is not a security boundary,
// so don't point it at untrusted code.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import vm from "node:vm";
import { format } from "node:util";
import { DEFAULT_LIMITS, byteLength, callSource, checkOutput } from "../judge.mjs";

const [dir, solutionPath] = process.argv.slice(2);
if (!dir || !solutionPath) {
  console.error("usage: node tools/run-cases.mjs <problem-dir> <solution.js>");
  process.exit(2);
}

const { cases } = JSON.parse(readFileSync(join(dir, "cases.json"), "utf8"));
const src = readFileSync(solutionPath, "utf8");

function runCase(c) {
  const start = Date.now();
  const logs = [];
  const print = (...args) => logs.push(format(...args));
  const sandbox = { console: { log: print, info: print, warn: print, error: print, debug: print } };
  let result;
  try {
    const json = vm.runInNewContext(callSource(src, c.input), sandbox, {
      timeout: DEFAULT_LIMITS.timeoutMs,
    });
    result = checkOutput(json, c.output);
  } catch (e) {
    const timedOut = e && e.code === "ERR_SCRIPT_EXECUTION_TIMEOUT";
    result = { ok: false, error: timedOut ? "Time limit exceeded" : String((e && e.message) || e) };
  }
  result.ms = Date.now() - start;
  result.logs = logs;
  return result;
}

const results = cases.map(runCase);
results.forEach((r, i) => {
  const detail = r.ok ? "" : r.error ? `  error: ${r.error}` : `  got ${JSON.stringify(r.actual)}, want ${JSON.stringify(cases[i].output)}`;
  console.log(`${r.ok ? "PASS" : "FAIL"} #${i + 1} (${r.ms} ms)${detail}`);
  for (const line of r.logs) console.log(`      console: ${line}`);
});
const passed = results.filter((r) => r.ok).length;
console.log(`${passed}/${results.length} passed, ${byteLength(src)} bytes`);
process.exit(passed === results.length ? 0 : 1);
