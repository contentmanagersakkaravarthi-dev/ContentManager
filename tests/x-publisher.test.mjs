import assert from "node:assert/strict";
import test from "node:test";
import { createPublisher } from "../browser/x-publisher/publisher.mjs";

const appKey = "cm_app_" + "a".repeat(43);
const clientId = "test-public-client";
const redirectUrl = "https://extensionid.chromiumapp.org/x";
const profileId = "93b33573-cacf-42df-93d8-ec8dd0d4a390";
const draftId = "e181a9ab-5fc2-4a8c-ab08-60bd4a89784c";
const now = 1_800_000_000_000;
const account = {
  id: "12345",
  username: "content_manager",
  accessToken: "mock-access-token",
  refreshToken: "mock-refresh-token",
  expiresAt: now + 7_200_000,
};
const startMessage = { action: "start", consent: true, profileId, intervalMinutes: 60 };

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

function publisherFixture() {
  const draft = {
    id: draftId,
    profile_id: profileId,
    title: "A ready post",
    body: "The draft caption.",
    image_url: "https://content-manager.example/api/images/" + "a".repeat(64),
    source_url: "https://example.org/source",
    status: "ready",
  };
  const image = new Blob(["draft-image"], { type: "image/png" });
  const events = [];
  let stored = {
    appKey,
    clientId,
    profiles: [{ id: profileId, name: "My X drafts" }],
    xAccount: account,
  };
  const content = {
    async oldestReady(key, profile) {
      assert.equal(key, appKey);
      assert.equal(profile, profileId);
      events.push("oldestReady");
      return draft.status === "ready" ? { id: draft.id } : null;
    },
    async draft(key, id) {
      assert.equal(key, appKey);
      assert.equal(id, draft.id);
      return structuredClone(draft);
    },
    async image(key, url) {
      assert.equal(key, appKey);
      assert.equal(url, draft.image_url);
      events.push("getImage");
      return image;
    },
    async markShared(key, id) {
      assert.equal(key, appKey);
      assert.equal(id, draft.id);
      assert.deepEqual(stored.pending, { phase: "posted", draftId, title: draft.title, postId: "67890" });
      events.push("markShared");
      draft.status = "shared";
    },
  };
  const x = {
    async uploadImage(activeAccount, attachment) {
      assert.deepEqual(activeAccount, account);
      assert.equal(attachment, image);
      events.push("uploadImage");
      return "43210";
    },
    async createPost(activeAccount, caption, mediaId) {
      assert.deepEqual(activeAccount, account);
      assert.equal(caption, draft.body + "\n\n" + draft.source_url);
      assert.equal(mediaId, "43210");
      assert.deepEqual(stored.pending, { phase: "sending", draftId, title: draft.title });
      events.push("createPost");
      return "67890";
    },
  };
  function newWorker(overrides = {}) {
    return createPublisher({
      read: async () => structuredClone(stored),
      write: async state => { stored = structuredClone(state); },
      schedule: async (interval, reset) => { events.push(["schedule", interval, reset]); },
      cancel: async () => { events.push("cancel"); },
      content,
      x,
      redirectUrl,
      now: () => now,
      ...overrides,
    });
  }
  return { content, draft, events, newWorker, x };
}

test("uploads the draft image, records the X post ID, then marks the draft Shared", async () => {
  const fixture = publisherFixture();
  const worker = fixture.newWorker();
  await worker.dispatch(startMessage);
  const published = await worker.dispatch({ action: "alarm" });
  assert.deepEqual(fixture.events, [
    ["schedule", 60, true], "oldestReady", "getImage", "uploadImage", "createPost", "markShared",
  ]);
  assert.equal(fixture.draft.status, "shared");
  assert.equal(published.pending, null);
  assert.equal(published.lastPostUrl, "https://x.com/content_manager/status/67890");
  assert.equal(published.hasAppKey, true);
  assert.equal(Object.hasOwn(published, "appKey"), false);
  assert.deepEqual(published.xAccount, { id: account.id, username: account.username });
});

test("clears confirmed status sync when the draft was deleted after publishing", async () => {
  const fixture = publisherFixture();
  const createPost = fixture.x.createPost;
  fixture.x.createPost = async (...args) => {
    const postId = await createPost(...args);
    fixture.content.draft = async () => null;
    return postId;
  };
  const worker = fixture.newWorker();
  await worker.dispatch(startMessage);
  const result = await worker.dispatch({ action: "alarm" });
  assert.equal(result.pending, null);
  assert.match(result.status, /draft was deleted/);
  assert.equal(fixture.events.filter(event => event === "createPost").length, 1);
  assert.equal(fixture.events.includes("markShared"), false);
});

test("retains an uncertain publish attempt after restart and blocks another send", async () => {
  const fixture = publisherFixture();
  fixture.x.createPost = async () => {
    fixture.events.push("createPost");
    throw new Error("Network disconnected before X confirmed publication.");
  };
  const worker = fixture.newWorker();
  await worker.dispatch(startMessage);
  await worker.dispatch({ action: "alarm" });
  const restarted = fixture.newWorker();
  const restored = await restarted.dispatch({ action: "restore" });
  assert.equal(restored.enabled, false);
  assert.deepEqual(restored.pending, { phase: "sending", draftId, title: fixture.draft.title });
  assert.match(restored.status, /may have published/);
  assert.equal(fixture.draft.status, "ready");
  await restarted.dispatch({ action: "alarm" });
  await restarted.dispatch({ action: "runNow" });
  await assert.rejects(restarted.dispatch(startMessage), /pending draft/);
  assert.equal(fixture.events.filter(event => event === "createPost").length, 1);
  assert.equal(fixture.events.includes("markShared"), false);
});

test("retries only the Shared status when X already confirmed the post", async () => {
  const fixture = publisherFixture();
  const markShared = fixture.content.markShared;
  fixture.content.markShared = async () => {
    fixture.events.push("failedStatusSync");
    throw new Error("Content Manager is temporarily unavailable.");
  };
  const worker = fixture.newWorker();
  await worker.dispatch(startMessage);
  const posted = await worker.dispatch({ action: "alarm" });
  assert.equal(posted.enabled, false);
  assert.equal(posted.pending?.phase, "posted");
  assert.equal(posted.pending?.postId, "67890");
  assert.equal(fixture.draft.status, "ready");
  const restarted = fixture.newWorker();
  await restarted.dispatch({ action: "restore" });
  await restarted.dispatch({ action: "alarm" });
  fixture.content.markShared = markShared;
  const synced = await restarted.dispatch({ action: "syncShared" });
  assert.equal(synced.pending, null);
  assert.equal(fixture.draft.status, "shared");
  assert.equal(fixture.events.filter(event => event === "createPost").length, 1);
});

test("pausing during image upload prevents the post request", async () => {
  const fixture = publisherFixture();
  const uploadStarted = deferred();
  const upload = deferred();
  fixture.x.uploadImage = () => {
    uploadStarted.resolve();
    return upload.promise;
  };
  const worker = fixture.newWorker();
  await worker.dispatch(startMessage);
  const processing = worker.dispatch({ action: "alarm" });
  await uploadStarted.promise;
  const pausing = worker.dispatch({ action: "pause" });
  upload.resolve("43210");
  await processing;
  const paused = await pausing;
  assert.equal(paused.enabled, false);
  assert.equal(paused.pending, null);
  assert.equal(fixture.draft.status, "ready");
  assert.equal(fixture.events.includes("createPost"), false);
  assert.equal(fixture.events.includes("markShared"), false);
});

test("only an explicit true consent starts automatic posting", async () => {
  const fixture = publisherFixture();
  const worker = fixture.newWorker();
  for (const consent of [undefined, false, "true"]) {
    await assert.rejects(worker.dispatch({ ...startMessage, consent }), /Confirm automatic posting/);
  }
  const paused = await worker.dispatch({ action: "alarm" });
  assert.equal(paused.enabled, false);
  assert.deepEqual(fixture.events, []);
  const started = await worker.dispatch(startMessage);
  assert.equal(started.enabled, true);
  assert.deepEqual(fixture.events, [["schedule", 60, true]]);
});

test("a pause during Start stops an already queued run", async () => {
  const fixture = publisherFixture();
  const scheduling = deferred();
  const scheduled = deferred();
  const worker = fixture.newWorker({
    schedule() {
      scheduling.resolve();
      return scheduled.promise;
    },
  });
  const starting = worker.dispatch(startMessage);
  await scheduling.promise;
  const queuedRun = worker.dispatch({ action: "runNow" });
  const pausing = worker.dispatch({ action: "pause" });
  scheduled.resolve();
  await starting;
  await queuedRun;
  const paused = await pausing;
  assert.equal(paused.enabled, false);
  assert.equal(fixture.draft.status, "ready");
  assert.equal(fixture.events.includes("createPost"), false);
});
