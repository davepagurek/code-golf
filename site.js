// Shared by every page: the header's login state, the API helper, and the pieces of
// rendering that more than one page needs. Everything dynamic goes in through textContent.

import { diffChars, oneLine } from "./diff.js";

export async function api(path, { method = "GET", body, keepalive = false } = {}) {
  try {
    const res = await fetch(`api/${path}`, {
      method,
      keepalive,
      credentials: "same-origin",
      headers: body === undefined ? {} : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    // A body that can't be read as JSON (a cut-off response, an error page) is a failure whatever the status
    // says. A body that is the JSON `null` is fine: that is what /me returns when nobody is signed in.
    let data;
    try {
      data = await res.json();
    } catch {
      return { ok: false, status: res.status, data: { error: "Unexpected response from the server." } };
    }
    return { ok: res.ok, status: res.status, data };
  } catch {
    return { ok: false, status: 0, data: { error: "Couldn't reach the server." } };
  }
}

// The signed-in user ({ email, name, handle, display_name }) or null.
export const me = api("me").then((res) => (res.ok ? res.data : null));

me.then((user) => {
  if (!user) return;
  const link = document.getElementById("auth-link");
  link.textContent = "Logout";
  link.href = "api/logout";
  document.getElementById("account-link").hidden = false;
});

export function element(tag, text) {
  const el = document.createElement(tag);
  if (text !== undefined) el.textContent = text;
  return el;
}

export function formatTime(unixSeconds) {
  return new Date(unixSeconds * 1000).toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" });
}

// Fenced js blocks come out of marked as <code class="language-js">; colour them with the JS mode
// the editor already loads.
export function highlightCode(code, text) {
  code.textContent = text;
  if (typeof CodeMirror === "undefined") return;
  code.textContent = "";
  code.classList.add("cm-s-default");
  CodeMirror.runMode(text, "javascript", code);
}

// --- Formatting ---------------------------------------------------------------
// Prettier is about 590 KB, so it is only fetched the first time someone clicks Format. jsDelivr is used because
// cdnjs doesn't carry Prettier's plugins. Pinned to one version, with integrity hashes.
const PRETTIER = [
  ["https://cdn.jsdelivr.net/npm/prettier@3.3.3/standalone.js", "sha384-92h6ALm8/lHpNGn6MfGlgZ+I8c/4yn/nSN8dV9ZmDxqbP9L93gk/Jj2i0LtV+AVd"],
  ["https://cdn.jsdelivr.net/npm/prettier@3.3.3/plugins/babel.js", "sha384-LVGbDV/P7cLtPieWR5eaG37eUXcUZWd+WiDayBt6n6/teTUJlQngL9TYCOVT3ZRj"],
  ["https://cdn.jsdelivr.net/npm/prettier@3.3.3/plugins/estree.js", "sha384-mNSKm0X7oH5iPYdbWeG0lmp0/RQ9VlHbsLaVbkkCPFep276FSXr8YrErabQmjcIJ"],
];
let prettierLoaded = null;

function loadPrettier() {
  if (!prettierLoaded) {
    prettierLoaded = Promise.all(
      PRETTIER.map(
        ([src, integrity]) =>
          new Promise((resolve, reject) => {
            const script = document.createElement("script");
            script.src = src;
            script.integrity = integrity;
            script.crossOrigin = "anonymous";
            script.onload = resolve;
            script.onerror = () => reject(new Error("couldn't load the formatter"));
            document.head.append(script);
          }),
      ),
    ).catch((error) => {
      prettierLoaded = null; // let the next click try again
      throw error;
    });
  }
  return prettierLoaded;
}

// A submission is an expression (`s=>...`), so it goes through Prettier's expression-only parser
// (pinned version, so relying on that parser is safe). Comments stay where the author put them.
// -> the formatted source, or throws an Error whose message is one short line
export async function formatCode(code) {
  if (!code.trim()) throw new Error("there is nothing to format");
  await loadPrettier();
  try {
    const out = await prettier.format(code, { parser: "__js_expression", plugins: [prettierPlugins.babel, prettierPlugins.estree], printWidth: 72 });
    return out.replace(/\s+$/, "");
  } catch (error) {
    throw new Error(String(error.message || error).split("\n")[0]);
  }
}

// problem = { title, statement } where statement is Markdown from the repo (not user input).
export function renderProblem(container, problem) {
  const body = element("div");
  body.innerHTML = marked.parse(problem.statement);
  for (const code of body.querySelectorAll("pre code.language-js, pre code.language-javascript")) {
    highlightCode(code, code.textContent);
  }
  container.replaceChildren(element("h1", problem.title), body);
}

// One side of a diff as a line of highlighted code, with the changed characters in <del> or <ins>.
function diffLine(parts, tag) {
  const line = element("code");
  line.className = `diff-${tag}`;
  let part = 0;
  let used = 0;   // how much of parts[part] has been written
  const write = (text, style) => {
    while (text) {
      const { text: whole, changed } = parts[part];
      const piece = text.slice(0, whole.length - used);
      const span = element("span", piece);
      if (style) span.className = style.replace(/\S+/g, "cm-$&");
      if (changed) {
        const mark = element(tag);
        mark.append(span);
        line.append(mark);
      } else {
        line.append(span);
      }
      text = text.slice(piece.length);
      used += piece.length;
      if (used === whole.length) part++, used = 0;
    }
  };
  const source = parts.map((p) => p.text).join("");
  if (typeof CodeMirror === "undefined") {
    write(source);
  } else {
    line.classList.add("cm-s-default");
    CodeMirror.runMode(source, "javascript", write);
  }
  return line;
}

// Every version someone submitted on the way to their best, oldest first, as a numbered list. Each one
// after the first is a diff against the version before it. Code is shown on one line.
function renderRevisions(revisions) {
  const list = element("ol");
  list.className = "revisions";
  revisions.forEach((revision, i) => {
    const previous = revisions[i - 1];
    const saved = previous ? ` (−${previous.bytes - revision.bytes})` : "";
    const pre = element("pre");
    if (previous && oneLine(previous.code) !== oneLine(revision.code)) {
      const diff = diffChars(oneLine(previous.code), oneLine(revision.code));
      pre.append(diffLine(diff.before, "del"), diffLine(diff.after, "ins"));
    } else {
      const code = element("code");
      highlightCode(code, oneLine(revision.code));
      pre.append(code);
    }
    const item = element("li");
    item.append(element("p", `${revision.bytes} bytes${saved}, ${formatTime(revision.submitted_at)}`), pre);
    list.append(item);
  });
  return list;
}

// board = the leaderboard endpoint's response. Entries that carry `code` get a Show/Hide button in a
// "Code" column (unless showCode is false); it opens the code in a full-width row directly below the
// entry, on one line (display only) that wraps. If `rerun` is given, that row also gets a Re-run button that calls
// rerun(code, resultElement, button). Entries with more than one revision get a Show revisions button there.
export function renderLeaderboard(container, board, { rerun, showCode = true } = {}) {
  if (!board.entries.length) {
    container.replaceChildren(element("p", "No submissions yet."));
    return;
  }
  const withCode = showCode && board.entries.some((entry) => entry.code !== undefined);
  const columns = withCode ? 5 : 4;
  const table = element("table");
  table.className = "leaderboard";
  const head = element("tr");
  for (const label of ["#", "Name", "Bytes", "Submitted", ...(withCode ? ["Code"] : [])]) head.append(element("th", label));
  const thead = element("thead");
  thead.append(head);
  table.append(thead);

  const tbody = element("tbody");
  board.entries.forEach((entry, i) => {
    const row = element("tr");
    row.className = "entry";
    row.append(
      element("td", String(entry.rank)),
      element("td", entry.mine ? `${entry.name} (you)` : entry.name),
      element("td", String(entry.bytes)),
      element("td", formatTime(entry.submitted_at)),
    );
    const codeRow = element("tr");
    if (withCode) {
      const cell = element("td");
      if (entry.code !== undefined) {
        const toggle = element("button", "Show");
        toggle.type = "button";
        toggle.className = "code-toggle";
        toggle.setAttribute("aria-expanded", "false");
        toggle.setAttribute("aria-controls", `code-row-${i}`);
        cell.append(toggle);

        codeRow.id = `code-row-${i}`;
        codeRow.className = "code-row";
        codeRow.hidden = true;
        const codeCell = element("td");
        codeCell.colSpan = columns;
        const pre = element("pre");
        const code = element("code");
        highlightCode(code, oneLine(entry.code));
        pre.append(code);
        codeCell.append(pre);

        // Format swaps the block between the code as submitted and a prettified copy (display only).
        const format = element("button", "Format");
        format.type = "button";
        const note = element("p");
        note.hidden = true;
        note.setAttribute("role", "status");
        let formatted = null;
        let showingFormatted = false;
        format.addEventListener("click", async () => {
          if (showingFormatted) {
            highlightCode(code, oneLine(entry.code));
            showingFormatted = false;
            format.textContent = "Format";
            note.hidden = true;
            return;
          }
          if (formatted === null) {
            format.disabled = true;
            format.textContent = "Formatting…";
            try {
              formatted = await formatCode(entry.code);
            } catch (error) {
              format.textContent = "Format";
              format.disabled = false;
              note.textContent = `Couldn't format this code: ${error.message}`;
              note.hidden = false;
              return;
            }
            format.disabled = false;
          }
          highlightCode(code, formatted);
          showingFormatted = true;
          format.textContent = "Original";
          note.textContent = `Formatted preview, for reading only. The score counts the original ${entry.bytes} bytes.`;
          note.hidden = false;
        });
        const actions = element("p");
        actions.className = "actions";
        actions.append(format);
        if (rerun) {
          const button = element("button", "Re-run");
          button.type = "button";
          const result = element("span");
          result.className = "result";
          button.addEventListener("click", () => rerun(entry.code, result, button));
          actions.append(" ", button, " ", result);
        }
        codeCell.append(actions, note);
        if (entry.revisions && entry.revisions.length > 1) {
          const list = element("div");
          list.id = `revisions-${i}`;
          list.hidden = true;
          const button = element("button", "Show revisions");
          button.type = "button";
          button.setAttribute("aria-expanded", "false");
          button.setAttribute("aria-controls", list.id);
          button.addEventListener("click", () => {
            if (!list.firstChild) list.append(renderRevisions(entry.revisions));
            list.hidden = !list.hidden;
            button.textContent = list.hidden ? "Show revisions" : "Hide revisions";
            button.setAttribute("aria-expanded", String(!list.hidden));
          });
          format.after(" ", button);
          codeCell.append(list);
        }
        codeRow.append(codeCell);

        toggle.addEventListener("click", () => {
          const open = codeRow.hidden;
          codeRow.hidden = !open;
          toggle.textContent = open ? "Hide" : "Show";
          toggle.setAttribute("aria-expanded", String(open));
        });
      }
      row.append(cell);
    }
    tbody.append(row);
    if (codeRow.id) tbody.append(codeRow);
  });
  table.append(tbody);
  const parts = [table];
  if (board.total > board.entries.length) parts.push(element("p", `Showing the top ${board.entries.length} of ${board.total}.`));
  container.replaceChildren(...parts);
}
