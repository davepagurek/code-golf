import { DEFAULT_LIMITS, callSource, checkOutput } from "./judge.mjs";

// Runs solutions inside sandbox.html (an iframe with an opaque origin: no network, no access to
// this page), one Worker per test case. Messages go to "*" because the origin is opaque, so replies
// are trusted only by checking e.source.
export function createJudge(frame) {
  const ready = new Promise((resolve) => {
    const onMessage = (e) => {
      if (e.source === frame.contentWindow && e.data && e.data.ready) {
        removeEventListener("message", onMessage);
        resolve();
      }
    };
    addEventListener("message", onMessage);
  });
  // The iframe may have announced itself before this ran; ask again.
  const ping = () => frame.contentWindow && frame.contentWindow.postMessage({ ping: true }, "*");
  ping();
  frame.addEventListener("load", ping);

  let nextId = 0;
  async function runInSandbox(program) {
    await ready;
    return new Promise((resolve) => {
      const id = ++nextId;
      const onMessage = (e) => {
        if (e.source !== frame.contentWindow || !e.data || e.data.id !== id) return;
        removeEventListener("message", onMessage);
        resolve(e.data);
      };
      addEventListener("message", onMessage);
      frame.contentWindow.postMessage({ id, program, timeoutMs: DEFAULT_LIMITS.timeoutMs }, "*");
    });
  }

  // Runs src against each case in order, calling onResult(i, result) as each finishes.
  // After one case hits the time limit the rest are skipped, so an infinite loop costs 2 s, not 2 s per case.
  // -> [{ ok, actual, logs, truncated } | { ok: false, error, logs, truncated }]  (logs = what console.* printed)
  async function runCases(src, cases, onResult = () => {}) {
    const results = [];
    let timedOut = false;
    for (let i = 0; i < cases.length; i++) {
      let result;
      if (timedOut) {
        result = { ok: false, error: "Skipped after a time limit" };
      } else {
        const res = await runInSandbox(callSource(src, cases[i].input));
        result = res.error ? { ok: false, error: res.error } : checkOutput(res.json, cases[i].output);
        result.logs = res.logs || [];
        result.truncated = !!res.truncated;
        timedOut = res.error === "Time limit exceeded";
      }
      results.push(result);
      onResult(i, result);
    }
    return results;
  }

  return { runCases };
}
