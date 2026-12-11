import { api, element, me } from "./site.js";

const notice = document.getElementById("notice");

async function main() {
  const user = await me;
  if (!user) {
    const link = element("a", "Log in");
    link.href = "api/login";
    notice.replaceChildren(link, " to manage your account.");
    return;
  }
  const account = (await api("account")).data;
  if (!account) {
    notice.textContent = "Couldn't load your account.";
    return;
  }
  document.getElementById("account").hidden = false;
  document.getElementById("email").textContent = account.email;
  document.getElementById("google-name").textContent = account.google_name;

  // --- Public name --------------------------------------------------------------
  const handle = document.getElementById("handle");
  const handleResult = document.getElementById("handle-result");
  handle.value = account.handle || "";
  document.getElementById("handle-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const res = await api("account", { method: "POST", body: { handle: handle.value } });
    if (res.ok) {
      handle.value = res.data.handle || "";
      handleResult.textContent = `Saved. The leaderboard shows you as ${res.data.display_name}.`;
    } else {
      handleResult.textContent = res.data && res.data.error ? res.data.error : "Couldn't save.";
    }
  });

  // --- Delete my data -------------------------------------------------------------
  const confirm = document.getElementById("confirm");
  const deleteButton = document.getElementById("delete");
  const deleteResult = document.getElementById("delete-result");
  confirm.addEventListener("input", () => {
    deleteButton.disabled = confirm.value.trim().toLowerCase() !== account.email.toLowerCase();
  });
  document.getElementById("delete-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    deleteButton.disabled = true;
    const res = await api("account/delete", { method: "POST", body: { confirm_email: confirm.value } });
    if (res.ok) {
      location.href = "index.html";
    } else {
      deleteResult.textContent = res.data && res.data.error ? res.data.error : "Couldn't delete.";
    }
  });
}

main();
