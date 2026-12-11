// The child process for tools/verify.mjs: judges ONE submission against all the cases and prints the verdict.
// It is started with `node --permission`, so it cannot write files, open sockets or start processes, and with a
// small memory cap. Input on stdin: {"src": "...", "cases": [...]}. Output: one line starting with RESULT.
import vm from "node:vm";
import { DEFAULT_LIMITS, callSource, checkOutput } from "../judge.mjs";

let input = "";
for await (const chunk of process.stdin) input += chunk;
const { src, cases } = JSON.parse(input);

// The submission only ever sees plain data and an empty console: no host objects are handed in.
const PRELUDE = "var console={log(){},info(){},warn(){},error(){},debug(){}};\n";
// After one case times out the rest are skipped, as on the site, so an infinite loop costs 2 s, not 2 s per case.
let timedOut = false;
const results = cases.map((c) => {
  if (timedOut) return { ok: false, error: "skipped after a time limit" };
  try {
    const json = vm.runInNewContext(PRELUDE + callSource(src, c.input), Object.create(null), { timeout: DEFAULT_LIMITS.timeoutMs });
    const r = checkOutput(json, c.output);
    return r.ok ? { ok: true } : { ok: false, error: `wrong answer (case input ${JSON.stringify(c.input).slice(0, 60)})` };
  } catch (e) {
    timedOut = Boolean(e && e.code === "ERR_SCRIPT_EXECUTION_TIMEOUT");
    return { ok: false, error: timedOut ? "time limit exceeded" : String((e && e.message) || e).slice(0, 100) };
  }
});
console.log("RESULT " + JSON.stringify(results));
