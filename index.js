import { api, element, formatTime, renderLeaderboard } from "./site.js";

const title = document.getElementById("title");
const status = document.getElementById("status");

const current = (await api("current")).data;
if (!current || current.state === "none") {
  status.textContent = current ? "There's no problem this week. Check back on Monday." : "Couldn't reach the server.";
} else {
  title.textContent = current.title;
  if (current.state === "open") {
    status.textContent = `This week's problem is open until ${formatTime(current.closes_at)}.`;
    document.getElementById("play-form").hidden = false;
  } else {
    const link = element("a", "See the solutions");
    link.href = `archive.html?week=${current.week}`;
    status.replaceChildren("This week is over. ", link, ".");
  }

  const board = await api(`leaderboard?week=${current.week}&limit=5`);
  if (board.ok) {
    document.getElementById("top-section").hidden = false;
    renderLeaderboard(document.getElementById("top"), board.data, { showCode: false });
  }
}
