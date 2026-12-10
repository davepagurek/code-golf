import { DEFAULT_LIMITS, byteLength, callSource, checkOutput } from "./judge.mjs";

const MAX_CODE_BYTES = 2048;
const PROBLEM = {
  title: "Double it",
  statement: [
    "Write a function that takes a number and returns twice its value.",
    "",
    "```js",
    "f(2)  // 4",
    "f(-3) // -6",
    "```",
  ].join("\n"),
  cases: [
    { input: [2], output: 4 },
    { input: [0], output: 0 },
    { input: [-3], output: -6 },
    { input: [1.5], output: 3 },
    { input: [1000000], output: 2000000 },
  ],
};

const cases = PROBLEM.cases;

// --- Problem statement ------------------------------------------------------
// The statement is Markdown from the repo (problems/NNN/problem.md), not user input.
const problemEl = document.getElementById("problem");
problemEl.innerHTML = `<h1></h1>${marked.parse(PROBLEM.statement)}`;
problemEl.querySelector("h1").textContent = PROBLEM.title;
// marked only tags fenced blocks (class="language-js"); highlight those with CodeMirror's JS mode.
for (const code of problemEl.querySelectorAll("pre code.language-js, pre code.language-javascript")) {
  const text = code.textContent;
  code.textContent = "";
  code.classList.add("cm-s-default");
  CodeMirror.runMode(text, "javascript", code);
}

// --- Sandbox client ---------------------------------------------------------
// The iframe has an opaque origin, so messages are posted to "*" and trusted
// only by checking e.source.
const frame = document.getElementById("sandbox");
const ready = new Promise((resolve) => {
  const onMessage = (e) => {
    if (e.source === frame.contentWindow && e.data && e.data.ready) {
      removeEventListener("message", onMessage);
      resolve();
    }
  };
  addEventListener("message", onMessage);
});
// The iframe may have announced itself before this module ran; ask again.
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

// --- Editor -----------------------------------------------------------------
const editor = CodeMirror.fromTextArea(document.getElementById("code"), {
  mode: "javascript",
  matchBrackets: true,
  autoCloseBrackets: true,
  viewportMargin: Infinity,
  indentUnit: 2,
});
editor.setValue("x=>x");

const bytesEl = document.getElementById("bytes");
const limitNote = document.getElementById("limit-note");
function updateBytes() {
  const n = byteLength(editor.getValue());
  bytesEl.textContent = `${n} bytes`;
  const over = n > MAX_CODE_BYTES;
  bytesEl.classList.toggle("over", over);
  limitNote.hidden = !over;
  limitNote.textContent = over ? `over the ${MAX_CODE_BYTES} byte limit` : "";
}
editor.on("change", updateBytes);
updateBytes();

// --- Test cases -------------------------------------------------------------
const casesEl = document.getElementById("cases");
const detailEl = document.getElementById("detail");
const buttons = cases.map((_, i) => {
  const b = document.createElement("button");
  b.type = "button";
  b.setAttribute("aria-pressed", "false");
  b.addEventListener("click", () => select(i));
  casesEl.append(b);
  return b;
});

let results = cases.map(() => null);
let selected = null;

function show(v) {
  return v === undefined ? "undefined" : JSON.stringify(v);
}

function render() {
  buttons.forEach((b, i) => {
    const r = results[i];
    const mark = r === null ? "" : r.ok ? " ✓" : " ✗";
    b.textContent = `${i + 1}${mark}`;
    b.setAttribute("aria-pressed", String(i === selected));
  });
  if (selected === null) {
    detailEl.hidden = true;
    return;
  }
  const c = cases[selected];
  const r = results[selected];
  const lines = [`Input:    ${show(c.input)}`, `Expected: ${show(c.output)}`];
  if (r) lines.push(r.error ? `Error:    ${r.error}` : `Actual:   ${show(r.actual)}`);
  detailEl.textContent = lines.join("\n");
  detailEl.hidden = false;
}

function select(i) {
  selected = selected === i ? null : i;
  render();
}

const runBtn = document.getElementById("run");
runBtn.addEventListener("click", async () => {
  runBtn.disabled = true;
  results = cases.map(() => null);
  render();
  const src = editor.getValue();
  let timedOut = false;
  for (let i = 0; i < cases.length; i++) {
    if (timedOut) {
      results[i] = { ok: false, error: "Skipped after a time limit" };
    } else {
      const res = await runInSandbox(callSource(src, cases[i].input));
      results[i] = res.error ? { ok: false, error: res.error } : checkOutput(res.json, cases[i].output);
      timedOut = res.error === "Time limit exceeded";
    }
    render();
  }
  runBtn.disabled = false;
});

render();
