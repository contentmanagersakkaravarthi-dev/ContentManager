const byId = id => document.getElementById(id);
const connectionForm = byId("connection-form");
const queueForm = byId("queue-form");
const appKey = connectionForm.elements.namedItem("appKey");
const clientId = connectionForm.elements.namedItem("clientId");
const profileId = queueForm.elements.namedItem("profileId");
const intervalMinutes = queueForm.elements.namedItem("intervalMinutes");
const consent = queueForm.elements.namedItem("consent");
const checkedX = byId("checked-x");

let state;
let inFlight;

function showMessage(id, message) {
  const element = byId(id);
  element.textContent = message;
  element.hidden = !message;
}

function updateControls() {
  const busy = Boolean(inFlight);
  const unavailable = busy || !state;
  const editingConnection = !unavailable && !state.enabled && !state.pending;
  appKey.disabled = !editingConnection;
  clientId.disabled = !editingConnection;
  byId("save").disabled = !editingConnection;
  byId("connect-x").disabled = !editingConnection || !state.hasAppKey || !state.clientId;
  byId("disconnect-x").disabled = unavailable || Boolean(state.pending);
  byId("copy-redirect").disabled = unavailable || !state.redirectUrl;
  byId("retry").disabled = busy;

  const editingQueue = !unavailable && !state.enabled && !state.pending;
  profileId.disabled = !editingQueue || profileId.options.length < 2;
  intervalMinutes.disabled = !editingQueue;
  consent.disabled = !editingQueue;
  byId("start").disabled = !editingQueue || !profileId.value || !intervalMinutes.validity.valid || !consent.checked;
  byId("pause").disabled = !state?.enabled || (busy && inFlight.action !== "runNow");
  byId("pause").textContent = inFlight?.action === "pause" ? "Pausing…" : "Pause publishing";
  byId("run-now").disabled = unavailable || !state.enabled || Boolean(state.pending);
  const reviewingAttempt = !unavailable && !state.enabled && state.hasAppKey;
  checkedX.disabled = !reviewingAttempt;
  byId("check-status").disabled = !reviewingAttempt;
  byId("resolve-attempt").disabled = !reviewingAttempt || !checkedX.checked;
  byId("sync-shared").disabled = unavailable || !state.hasAppKey;
}

function setXLink(id, destination) {
  const link = byId(id);
  let url;
  try { url = new URL(destination); } catch { /* Hide links until an X destination is available. */ }
  if (url?.protocol === "https:" && ["x.com", "www.x.com"].includes(url.host) && !url.username && !url.password) {
    link.href = url.href;
    link.hidden = false;
  } else {
    link.removeAttribute("href");
    link.hidden = true;
  }
}

function profileLabel(profile) {
  if (!profile.handle) return profile.name;
  const handle = `@${profile.handle.replace(/^@/, "")}`;
  return `${profile.name} · ${handle}`;
}

function render(nextState) {
  const changedAccount = !state || state.xAccount?.id !== nextState.xAccount?.id;
  state = nextState;

  const { xAccount, pending, enabled, profiles } = state;
  const account = xAccount?.username ? `@${xAccount.username}` : "X disconnected";
  byId("account").textContent = account;
  byId("connect-x").hidden = Boolean(xAccount);
  byId("disconnect-x").hidden = !xAccount;
  if (changedAccount) byId("connection").open = !xAccount;

  appKey.required = !state.hasAppKey;
  byId("key-hint").textContent = state.hasAppKey
    ? "Key saved. Leave this field empty to keep it."
    : "Use the application key from Content Manager.";
  clientId.value = state.clientId ?? "";
  byId("redirect").hidden = !state.redirectUrl;
  byId("redirect-url").textContent = state.redirectUrl ?? "";

  const needsAttention = !enabled && Boolean(pending);
  const mode = byId("mode");
  mode.dataset.mode = needsAttention ? "pending" : enabled ? "running" : "idle";
  mode.textContent = needsAttention ? "Needs attention" : enabled ? "Running" : "Paused";
  const detail = state.status?.replace(/\.$/, "") === mode.textContent ? "" : state.status;
  const progress = enabled && pending ? "Finishing a posting attempt…" : "";
  showMessage("status", progress || detail || (xAccount ? "" : "Save your connection to get started."));
  setXLink("last-post", state.lastPostUrl);

  const unknownAttempt = needsAttention && pending.phase === "sending";
  const postedAttempt = needsAttention && pending.phase === "posted";
  byId("recovery").hidden = !unknownAttempt && !postedAttempt;
  byId("recovery-heading").textContent = unknownAttempt ? "Check the last attempt" : "Shared status needs syncing";
  showMessage("pending-title", pending?.title || "");
  byId("unknown-attempt").hidden = !unknownAttempt;
  byId("posted-attempt").hidden = !postedAttempt;
  checkedX.checked = false;

  byId("queue").hidden = !xAccount || !state.hasAppKey;
  profileId.replaceChildren(new Option("Choose a profile", ""), ...profiles.map(profile => new Option(profileLabel(profile), profile.id)));
  profileId.value = profiles.find(profile => profile.id === state.profileId)?.id || (profiles.length === 1 ? profiles[0].id : "");
  intervalMinutes.value = state.intervalMinutes ?? 60;
  consent.checked = false;
  byId("no-profiles").hidden = profiles.length > 0;
  byId("start-controls").hidden = enabled || Boolean(pending);
  byId("run-controls").hidden = !enabled;
}

async function send(action, input = {}, successMessage = "") {
  if (inFlight && (action !== "pause" || inFlight.action !== "runNow")) return;
  const request = { action };
  inFlight = request;
  updateControls();
  showMessage("error", "");
  showMessage("feedback", "");
  try {
    const result = await chrome.runtime.sendMessage({ action, ...input });
    if (inFlight !== request) return;
    if (!result?.ok) throw new Error(result?.error || "Content Manager could not complete the request.");
    render(result.data);
    showMessage("feedback", successMessage);
  } catch (error) {
    if (inFlight !== request) return;
    const message = String(error?.message || "Content Manager could not complete the request.");
    showMessage("error", message.replace(/cm_app_[a-z\d_-]{43}/gi, "[app key]"));
    if (action !== "getState" && action !== "setConnection") {
      try {
        const latest = await chrome.runtime.sendMessage({ action: "getState" });
        if (inFlight === request && latest?.ok) render(latest.data);
      } catch { /* Preserve the action error if refreshing settings also fails. */ }
    }
  } finally {
    if (inFlight === request) {
      inFlight = undefined;
      byId("retry").hidden = Boolean(state);
      updateControls();
    }
  }
}

connectionForm.addEventListener("submit", event => {
  event.preventDefault();
  const value = appKey.value.trim();
  appKey.value = "";
  void send("setConnection", { appKey: value, clientId: clientId.value.trim() }, "Connection saved.");
});

queueForm.addEventListener("input", updateControls);
queueForm.addEventListener("submit", event => {
  event.preventDefault();
  if (!consent.checked || !queueForm.reportValidity()) return;
  void send("start", { profileId: profileId.value, intervalMinutes: intervalMinutes.valueAsNumber, consent: true });
});

byId("retry").addEventListener("click", () => send("getState"));
byId("connect-x").addEventListener("click", () => send("connectX"));
byId("disconnect-x").addEventListener("click", () => send("disconnectX"));
byId("pause").addEventListener("click", () => send("pause"));
byId("run-now").addEventListener("click", () => send("runNow"));
byId("sync-shared").addEventListener("click", () => send("syncShared"));
byId("check-status").addEventListener("click", () => send("resolveAttempt", { confirmedNotPosted: false }));

checkedX.addEventListener("input", updateControls);
byId("resolve-attempt").addEventListener("click", () => {
  if (checkedX.checked) void send("resolveAttempt", { confirmedNotPosted: true });
});

byId("copy-redirect").addEventListener("click", async () => {
  if (!state?.redirectUrl) return;
  try {
    await navigator.clipboard.writeText(state.redirectUrl);
    showMessage("error", "");
    showMessage("feedback", "Redirect URI copied.");
  } catch {
    showMessage("feedback", "");
    showMessage("error", "Couldn’t copy the redirect URI. Select and copy it from the connection settings.");
  }
});

void send("getState");
