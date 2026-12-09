import { validAppKey } from "./content-api.mjs";
import { XAPIError } from "./x-api.mjs";

const initial = {
  appKey: "", clientId: "", profiles: [], profileId: "", intervalMinutes: 60,
  enabled: false, xAccount: null, status: "Paused", pending: null, lastPostUrl: null,
};
const uncertain = "X may have published this draft. Check the connected X account before trying it again.";

function postText(draft) {
  if (typeof draft.body !== "string" || !draft.body.trim()) throw new Error("This draft has no post text.");
  if (!draft.source_url || draft.body.includes(draft.source_url)) return draft.body;
  return draft.body + "\n\n" + draft.source_url;
}

function publicState(state, redirectUrl) {
  const { appKey, xAccount, ...details } = state;
  return {
    ...details, redirectUrl, hasAppKey: Boolean(appKey),
    xAccount: xAccount && { id: xAccount.id, username: xAccount.username },
  };
}

export function createPublisher({ read, write, schedule, cancel, content, x, redirectUrl, now = Date.now }) {
  let queue = Promise.resolve();
  let pauseRequested = false;
  let pauseRevision = 0;

  function serial(operation) {
    const task = queue.then(operation);
    queue = task.catch(() => {});
    return task;
  }

  async function stop(state, message) {
    state.enabled = false;
    state.status = message;
    await write(state);
    await cancel();
  }

  async function syncShared(state) {
    const pending = state.pending;
    if (pending?.phase !== "posted") return;
    const draft = await content.draft(state.appKey, pending.draftId);
    if (draft?.status === "ready") await content.markShared(state.appKey, pending.draftId);
    else if (draft && !["shared", "archived"].includes(draft.status)) throw new Error("Couldn’t verify the draft status.");
    state.pending = null;
    if (!draft) state.status = "Posted to X. The Content Manager draft was deleted.";
    else if (draft.status === "archived") state.status = "Posted to X. The Content Manager draft was archived.";
    else state.status = "Posted to X and marked Shared.";
    await write(state);
  }

  async function run(state) {
    if (state.pending?.phase === "sending") {
      await stop(state, uncertain);
      return;
    }
    if (state.pending?.phase === "posted") {
      try { await syncShared(state); }
      catch { await stop(state, "Posted to X. Use Sync Shared to update Content Manager."); }
      return;
    }
    if (!state.enabled || pauseRequested) return;

    try {
      const candidate = await content.oldestReady(state.appKey, state.profileId);
      if (!candidate) {
        state.status = "Running. No Ready drafts in this queue.";
        await write(state);
        return;
      }
      let account = state.xAccount;
      if (account.expiresAt <= now() + 60_000) {
        account = await x.refresh(state.clientId, account);
        state.xAccount = account;
        await write(state);
      }
      const draft = await content.draft(state.appKey, candidate.id);
      if (draft?.profile_id !== state.profileId || draft.status !== "ready" || pauseRequested) return;
      const text = postText(draft);
      const image = draft.image_url && await content.image(state.appKey, draft.image_url);
      if (pauseRequested) return;
      const mediaId = image && await x.uploadImage(account, image);
      if (image && (await content.draft(state.appKey, draft.id))?.status !== "ready") return;
      if (pauseRequested) return;

      state.pending = { phase: "sending", draftId: draft.id, title: draft.title };
      await write(state);
      if (pauseRequested) {
        state.pending = null;
        await write(state);
        return;
      }

      let postId;
      try {
        postId = await x.createPost(account, text, mediaId);
      } catch (error) {
        const rejected = error instanceof XAPIError && [400, 401, 403, 404, 405, 422, 429].includes(error.status);
        if (rejected) state.pending = null;
        await stop(state, rejected ? error.message : uncertain);
        return;
      }
      state.pending = { ...state.pending, phase: "posted", postId };
      state.lastPostUrl = `https://x.com/${account.username}/status/${postId}`;
      await write(state);
      await syncShared(state);
    } catch (error) {
      const status = state.pending?.phase === "posted" ? "Posted to X. Use Sync Shared to update Content Manager."
        : state.pending?.phase === "sending" ? uncertain
        : error.message || "Couldn’t prepare the next draft.";
      await stop(state, status);
    }
  }

  return {
    dispatch(message = {}) {
      const { action } = message;
      if (action === "getState") {
        return Promise.resolve().then(async () => publicState({ ...initial, ...await read() }, redirectUrl));
      }
      const requestedAt = pauseRevision;
      if (action === "pause") {
        pauseRequested = true;
        pauseRevision += 1;
      }
      return serial(async () => {
        const state = { ...initial, ...await read() };
        switch (action) {
          case "restore":
            if (state.enabled && state.pending?.phase === "sending") await stop(state, uncertain);
            else if (state.enabled) await schedule(state.intervalMinutes, false);
            break;
          case "setConnection": {
            if (state.pending) throw new Error("Resolve the pending draft before changing the connection.");
            const key = message.appKey?.trim() || state.appKey;
            const clientId = message.clientId?.trim();
            if (!validAppKey(key)) throw new Error("Enter a Content Manager application API key.");
            if (!clientId || !/^[A-Za-z0-9._~-]{1,256}$/.test(clientId)) {
              throw new Error("Enter the public OAuth 2.0 client ID from X Developer Console.");
            }
            const profiles = await content.profiles(key);
            if (clientId !== state.clientId) state.xAccount = null;
            if (key !== state.appKey || !profiles.some(profile => profile.id === state.profileId)) state.profileId = "";
            Object.assign(state, { appKey: key, clientId, profiles });
            await stop(state, "Connection saved. Publishing is paused.");
            break;
          }
          case "connectX":
            if (!state.clientId || state.pending) throw new Error("Save your connection and resolve any pending draft first.");
            await stop(state, "Waiting for X authorization.");
            try {
              state.xAccount = await x.connect(state.clientId);
              state.status = "X connected. Choose a Ready queue to start.";
            } catch (error) {
              state.status = error.message || "X authorization did not complete.";
            }
            await write(state);
            break;
          case "start": {
            const { profileId, intervalMinutes, consent } = message;
            if (!state.xAccount) throw new Error("Connect your X account first.");
            if (state.pending) throw new Error("Resolve the pending draft before starting.");
            if (!state.profiles.some(profile => profile.id === profileId)) throw new Error("Choose an X profile.");
            if (!Number.isInteger(intervalMinutes) || intervalMinutes < 1 || intervalMinutes > 1440) {
              throw new Error("Enter an interval from 1 to 1,440 minutes.");
            }
            if (consent !== true) throw new Error("Confirm automatic posting before enabling it.");
            await schedule(intervalMinutes, true);
            if (requestedAt !== pauseRevision) {
              await stop(state, "Paused");
              break;
            }
            pauseRequested = false;
            Object.assign(state, { profileId, intervalMinutes, enabled: true, status: "Running." });
            await write(state);
            break;
          }
          case "pause":
            await stop(state, state.pending?.phase === "sending" ? uncertain : "Paused");
            break;
          case "alarm":
          case "runNow":
            if (state.enabled) await run(state);
            break;
          case "syncShared":
            await syncShared(state);
            break;
          case "resolveAttempt": {
            if (state.pending?.phase !== "sending" || state.enabled) {
              throw new Error("No paused posting attempt needs review.");
            }
            const draft = await content.draft(state.appKey, state.pending.draftId);
            if (draft?.status === "ready" && message.confirmedNotPosted !== true) {
              throw new Error("The draft is still Ready. Verify the result on X before clearing the hold.");
            }
            state.pending = null;
            state.status = "Hold cleared. Publishing is paused.";
            await write(state);
            break;
          }
          case "disconnectX":
            if (state.pending) throw new Error("Resolve the pending draft before disconnecting X.");
            state.xAccount = null;
            await stop(state, "X disconnected. Publishing is paused.");
            break;
          default:
            throw new Error("Unknown publisher action.");
        }
        return publicState(state, redirectUrl);
      });
    },
  };
}
