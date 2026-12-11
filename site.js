// Shared by every page: the header's login state, the API helper, and the pieces of
// rendering that more than one page needs. Everything dynamic goes in through textContent.

export async function api(path, { method = "GET", body, keepalive = false } = {}) {
  try {
    const res = await fetch(`api/${path}`, {
      method,
      keepalive,
      credentials: "same-origin",
      headers: body === undefined ? {} : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const data = await res.json().catch(() => null);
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

// problem = { title, statement } where statement is Markdown from the repo (not user input).
export function renderProblem(container, problem) {
  const body = element("div");
  body.innerHTML = marked.parse(problem.statement);
  for (const code of body.querySelectorAll("pre code.language-js, pre code.language-javascript")) {
    highlightCode(code, code.textContent);
  }
  container.replaceChildren(element("h1", problem.title), body);
}

// board = the leaderboard endpoint's response. Entries that carry `code` get a collapsed
// "Code" cell (unless showCode is false); if `rerun` is given, each also gets a button that
// calls rerun(code, resultElement, button).
export function renderLeaderboard(container, board, { rerun, showCode = true } = {}) {
  if (!board.entries.length) {
    container.replaceChildren(element("p", "No submissions yet."));
    return;
  }
  const withCode = showCode && board.entries.some((entry) => entry.code !== undefined);
  const table = element("table");
  const head = element("tr");
  for (const label of ["#", "Name", "Bytes", "Submitted", ...(withCode ? ["Code"] : [])]) head.append(element("th", label));
  const thead = element("thead");
  thead.append(head);
  table.append(thead);

  const tbody = element("tbody");
  for (const entry of board.entries) {
    const row = element("tr");
    row.append(
      element("td", String(entry.rank)),
      element("td", entry.mine ? `${entry.name} (you)` : entry.name),
      element("td", String(entry.bytes)),
      element("td", formatTime(entry.submitted_at)),
    );
    if (withCode) {
      const cell = element("td");
      if (entry.code !== undefined) {
        const details = element("details");
        const pre = element("pre");
        const code = element("code");
        highlightCode(code, entry.code);
        pre.append(code);
        details.append(element("summary", "Show"), pre);
        if (rerun) {
          const button = element("button", "Re-run");
          button.type = "button";
          const result = element("span");
          result.className = "result";
          button.addEventListener("click", () => rerun(entry.code, result, button));
          details.append(button, " ", result);
        }
        cell.append(details);
      }
      row.append(cell);
    }
    tbody.append(row);
  }
  table.append(tbody);
  const parts = [table];
  if (board.total > board.entries.length) parts.push(element("p", `Showing the top ${board.entries.length} of ${board.total}.`));
  container.replaceChildren(...parts);
}
