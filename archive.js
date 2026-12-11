import { createJudge } from "./judge-client.js";
import { api, element, me, renderLeaderboard, renderProblem } from "./site.js";

const notice = document.getElementById("notice");

function loginLink() {
  const link = element("a", "Log in");
  link.href = "api/login";
  return link;
}

async function showList() {
  const res = await api("archive");
  if (!res.ok) {
    notice.textContent = "Couldn't reach the server.";
    return;
  }
  if (!res.data.weeks.length) {
    notice.textContent = "No finished weeks yet.";
    return;
  }
  const list = element("ul");
  for (const week of res.data.weeks) {
    const link = element("a", `Week ${week.week}: ${week.title}`);
    link.href = `archive.html?week=${week.week}`;
    const item = element("li");
    item.append(link);
    item.append(week.winner ? ` – won by ${week.winner.name} with ${week.winner.bytes} bytes` : " – no submissions");
    list.append(item);
  }
  document.getElementById("list").append(list);
}

async function showWeek(week) {
  document.getElementById("back").hidden = false;
  const [user, board] = await Promise.all([me, api(`leaderboard?week=${week}`)]);
  if (!board.ok) {
    notice.textContent = board.data && board.data.error ? board.data.error : "Couldn't load that week.";
    return;
  }
  const weekEl = document.getElementById("week");
  const leaderboard = document.getElementById("leaderboard");
  const problemEl = document.getElementById("problem");

  if (!user) {
    const finished = (await api("archive")).data;
    const entry = finished && finished.weeks.find((w) => w.week === week);
    problemEl.replaceChildren(element("h1", entry ? entry.title : `Week ${week}`));
    notice.replaceChildren(loginLink(), " to see the problem and the solutions.");
    renderLeaderboard(leaderboard, board.data);
    weekEl.hidden = false;
    return;
  }

  const problem = await api(`problem?week=${week}`);
  if (!problem.ok) {
    notice.textContent = problem.data && problem.data.error ? problem.data.error : "Couldn't load the problem.";
    return;
  }
  renderProblem(problemEl, problem.data);
  if (board.data.state !== "revealed") {
    notice.textContent = "Solutions are shown once the week is over.";
  }

  const judge = createJudge(document.getElementById("sandbox"));
  async function rerun(code, resultEl, button) {
    button.disabled = true;
    resultEl.textContent = "Running…";
    const results = await judge.runCases(code, problem.data.cases);
    const passed = results.filter((r) => r.ok).length;
    resultEl.textContent = passed === results.length ? `Passes all ${passed} cases.` : `Fails ${results.length - passed} of ${results.length} cases.`;
    button.disabled = false;
  }
  renderLeaderboard(leaderboard, board.data, { rerun });
  weekEl.hidden = false;
}

const requested = new URLSearchParams(location.search).get("week");
if (requested !== null && /^\d{1,4}$/.test(requested)) {
  await showWeek(Number(requested));
} else {
  await showList();
}
