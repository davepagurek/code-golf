import { byteLength } from "./judge.mjs";
import { createJudge } from "./judge-client.js";
import { api, element, formatCode, highlightCode, me, renderLeaderboard, renderProblem } from "./site.js";

const notice = document.getElementById("notice");
const title = document.getElementById("title");

function login() {
  const link = element("a", "Log in");
  link.href = "api/login";
  return link;
}

async function refreshLeaderboard(week) {
  const board = await api(`leaderboard?week=${week}`);
  if (board.ok) renderLeaderboard(document.getElementById("leaderboard"), board.data);
}

async function main() {
  const user = await me;
  const current = (await api("current")).data;
  if (!current) {
    notice.textContent = "Couldn't reach the server.";
    return;
  }
  if (current.state === "none") {
    notice.textContent = "There's no problem this week. Check back on Monday.";
    return;
  }

  const week = current.week;
  title.textContent = current.title;
  title.hidden = false;
  document.getElementById("leaderboard-section").hidden = false;
  refreshLeaderboard(week);

  if (!user) {
    notice.replaceChildren(login(), " to play.");
    return;
  }
  const open = current.state === "open";
  if (!open) {
    const archive = element("a", "the archive");
    archive.href = `archive.html?week=${week}`;
    notice.replaceChildren("This week is over, so submissions are closed. You can still try the problem here. Solutions are in ", archive, ".");
  }

  const problem = await api(`problem?week=${week}`);
  if (!problem.ok) {
    notice.textContent = problem.data && problem.data.error ? problem.data.error : "Couldn't load the problem.";
    return;
  }
  setUpGame({ week, open, problem: problem.data, entry: (await api(`entry?week=${week}`)).data });
}

function setUpGame({ week, open, problem, entry }) {
  const cases = problem.cases;
  const maxBytes = problem.max_code_bytes;
  const judge = createJudge(document.getElementById("sandbox"));

  title.hidden = true; // the problem section has its own heading
  document.getElementById("game").hidden = false;
  document.getElementById("editor-pane").append(document.getElementById("leaderboard-section"));
  document.body.classList.add("two-pane");
  document.getElementById("problem").replaceChildren();
  renderProblem(document.getElementById("problem"), problem);

  // --- Editor ---------------------------------------------------------------
  const editor = CodeMirror.fromTextArea(document.getElementById("code"), {
    mode: "javascript",
    matchBrackets: true,
    autoCloseBrackets: true,
    lineWrapping: true,
    viewportMargin: Infinity,
    indentUnit: 2,
  });
  const saved = entry && (entry.draft || entry.best);
  editor.setValue(saved ? saved.code : "x=>x");

  const bytesEl = document.getElementById("bytes");
  const limitNote = document.getElementById("limit-note");
  function updateBytes() {
    const n = byteLength(editor.getValue());
    bytesEl.textContent = `${n} bytes`;
    const over = n > maxBytes;
    bytesEl.classList.toggle("over", over);
    limitNote.hidden = !over;
    limitNote.textContent = over ? `over the ${maxBytes} byte limit` : "";
  }

  // --- Formatted view -----------------------------------------------------------
  // A read-only, prettified copy of whatever is in the editor right now, laid over the editor until
  // closed. It never touches the editor's text, so there is nothing to undo.
  const viewEl = document.getElementById("format-view");
  const viewCode = document.getElementById("format-code");
  const viewNote = document.getElementById("format-note");
  const formatBtn = document.getElementById("format");
  const closeBtn = document.getElementById("format-close");
  let viewToken = 0; // a newer open or a close cancels a format that is still loading

  function closeView() {
    viewToken++;
    if (viewEl.hidden) return;
    const hadFocus = viewEl.contains(document.activeElement);
    viewEl.hidden = true;
    if (hadFocus) formatBtn.focus();
  }

  async function openView() {
    const code = editor.getValue();
    const token = ++viewToken;
    viewCode.textContent = "";
    viewNote.textContent = "Formatting…";
    viewEl.hidden = false;
    closeBtn.focus();
    try {
      const pretty = await formatCode(code);
      if (token !== viewToken) return;
      highlightCode(viewCode, pretty);
      viewNote.textContent = `Formatted copy for reading only. Your code is unchanged and still scores ${byteLength(code)} bytes.`;
    } catch (error) {
      if (token !== viewToken) return;
      viewCode.textContent = "";
      viewNote.textContent = `Couldn't format this code: ${error.message}`;
    }
  }

  const toggleView = () => (viewEl.hidden ? openView() : closeView());
  formatBtn.addEventListener("click", toggleView);
  closeBtn.addEventListener("click", closeView);
  // On the document, not the editor: opening the view moves focus to Close, and the same keys should close it.
  // (e.code, because Option+F on a Mac types a different character.)
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && !viewEl.hidden) {
      closeView();
    } else if (e.code === "KeyF" && e.shiftKey && e.altKey && !e.ctrlKey && !e.metaKey) {
      e.preventDefault();
      toggleView();
    }
  });

  // --- Test cases -----------------------------------------------------------
  const casesEl = document.getElementById("cases");
  const detailEl = document.getElementById("detail");
  const buttons = cases.map((_, i) => {
    const b = document.createElement("button");
    b.type = "button";
    b.setAttribute("aria-pressed", "false");
    b.addEventListener("click", () => {
      selected = selected === i ? null : i;
      render();
    });
    casesEl.append(b);
    return b;
  });

  let results = cases.map(() => null);
  let selected = null;
  let running = false;
  let passedSource = null; // the exact text that passed every case in the last run

  const show = (v) => (v === undefined ? "undefined" : JSON.stringify(v));
  function render() {
    buttons.forEach((b, i) => {
      const r = results[i];
      b.textContent = `${i + 1}${r === null ? "" : r.ok ? " ✓" : " ✗"}`;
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
    if (r && r.logs && r.logs.length) {
      lines.push("Console:");
      for (const line of r.logs) lines.push(...line.split("\n").map((part) => `  ${part}`));
      if (r.truncated) lines.push("  (output cut off)");
    }
    detailEl.textContent = lines.join("\n");
    detailEl.hidden = false;
  }

  // --- Run, submit ------------------------------------------------------------
  const runBtn = document.getElementById("run");
  const submitBtn = document.getElementById("submit");
  const submitResult = document.getElementById("submit-result");
  submitBtn.hidden = !open;

  // Submit is only available for code that has just passed every case, unchanged since.
  function updateSubmit() {
    const src = editor.getValue();
    submitBtn.disabled = !(open && !running && passedSource !== null && src === passedSource && byteLength(src) > 0 && byteLength(src) <= maxBytes);
  }

  async function runAll() {
    if (running) return;
    const src = editor.getValue();
    running = true;
    runBtn.disabled = true;
    passedSource = null;
    submitResult.textContent = "";
    results = cases.map(() => null);
    render();
    updateSubmit();
    const outcome = await judge.runCases(src, cases, (i, result) => {
      results[i] = result;
      render();
    });
    passedSource = outcome.every((r) => r.ok) ? src : null;
    running = false;
    runBtn.disabled = false;
    updateSubmit();
  }
  runBtn.addEventListener("click", runAll);

  // Ctrl+Enter or Cmd+Enter runs every test. The editor handles it while it has focus (so no newline
  // is typed); anywhere else on the page the document handler does.
  editor.addKeyMap({ "Ctrl-Enter": runAll, "Cmd-Enter": runAll });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && (e.ctrlKey || e.metaKey) && !e.defaultPrevented) {
      e.preventDefault();
      runAll();
    }
  });

  const bestEl = document.getElementById("best");
  function showBest(best) {
    bestEl.textContent = best ? `Your best: ${best.bytes} bytes (rank ${best.rank} of ${best.total}).` : open ? "You haven't submitted yet." : "";
  }
  showBest(entry && entry.best);

  submitBtn.addEventListener("click", async () => {
    submitBtn.disabled = true;
    const res = await api("submit", { method: "POST", body: { week, code: editor.getValue() } });
    if (!res.ok) {
      submitResult.textContent = res.data && res.data.error ? res.data.error : "Submit failed.";
    } else if (res.data.improved) {
      submitResult.textContent = `Submitted: ${res.data.bytes} bytes. Rank ${res.data.rank} of ${res.data.total}.`;
    } else {
      submitResult.textContent = `Not shorter than your best (${res.data.best_bytes} bytes), so your best is unchanged. Rank ${res.data.rank} of ${res.data.total}.`;
    }
    const fresh = await api(`entry?week=${week}`);
    if (fresh.ok) showBest(fresh.data.best);
    refreshLeaderboard(week);
    updateSubmit();
  });

  // --- Draft autosave: never runs the code, only stores the text ---------------
  const saveStatus = document.getElementById("save-status");
  let lastSaved = editor.getValue();
  let saveTimer = null;
  async function saveDraft({ keepalive = false } = {}) {
    clearTimeout(saveTimer);
    const code = editor.getValue();
    if (!open || code === lastSaved || byteLength(code) > maxBytes) return;
    lastSaved = code;
    const res = await api("draft", { method: "POST", body: { week, code }, keepalive });
    saveStatus.textContent = res.ok ? "Draft saved" : "Couldn't save draft";
  }

  editor.on("change", () => {
    updateBytes();
    if (!running) {
      results = cases.map(() => null);
      render();
    }
    updateSubmit();
    saveStatus.textContent = "";
    clearTimeout(saveTimer);
    saveTimer = setTimeout(saveDraft, 1000);
  });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") saveDraft({ keepalive: true });
  });

  updateBytes();
  render();
}

main();
