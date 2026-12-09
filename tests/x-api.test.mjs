import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { connectX, createXPost, refreshX, uploadXImage, XAPIError } from "../browser/x-publisher/x-api.mjs";

const redirectUri = "https://extensionid.chromiumapp.org/x";
const clientId = "test-public-client";
const account = {
  id: "12345",
  username: "content_manager",
  accessToken: "mock-access-token",
  refreshToken: "mock-refresh-token",
  expiresAt: 0,
};

function assertRequestSafety(options) {
  assert.equal(options.redirect, "error");
  assert.equal(options.credentials, "omit");
  assert.ok(options.signal instanceof AbortSignal);
}

test("connects a public client with PKCE and resolves the X user identity", async () => {
  let requestedChallenge;
  const launchAuth = async (url) => {
    const authorize = new URL(url);
    const params = authorize.searchParams;
    assert.equal(authorize.origin + authorize.pathname, "https://x.com/i/oauth2/authorize");
    assert.equal(params.get("response_type"), "code");
    assert.equal(params.get("client_id"), clientId);
    assert.equal(params.get("redirect_uri"), redirectUri);
    assert.equal(params.get("code_challenge_method"), "S256");
    assert.equal(params.get("scope"), "tweet.read tweet.write users.read media offline.access");
    assert.match(params.get("state"), /^[A-Za-z0-9_-]{43}$/);
    requestedChallenge = params.get("code_challenge");
    return redirectUri + "?code=authorized%2Bcode&state=" + params.get("state");
  };
  const requests = [];
  const mockFetch = async (url, options) => {
    assertRequestSafety(options);
    requests.push(url);
    if (url === "https://api.x.com/2/oauth2/token") {
      const body = options.body;
      assert.equal(options.method, "POST");
      assert.equal(options.headers["Content-Type"], "application/x-www-form-urlencoded");
      assert.equal(options.headers.Authorization, undefined);
      assert.equal(body.get("grant_type"), "authorization_code");
      assert.equal(body.get("client_id"), clientId);
      assert.equal(body.get("redirect_uri"), redirectUri);
      assert.equal(body.get("code"), "authorized+code");
      assert.equal(body.has("client_secret"), false);
      assert.equal(createHash("sha256").update(body.get("code_verifier")).digest("base64url"), requestedChallenge);
      return Response.json({ access_token: account.accessToken, refresh_token: account.refreshToken, expires_in: 7200 });
    }
    assert.equal(url, "https://api.x.com/2/users/me");
    assert.equal(options.headers.Authorization, "Bearer " + account.accessToken);
    return Response.json({ data: { id: account.id, username: account.username } });
  };
  const started = Date.now();
  const connected = await connectX({ clientId, redirectUri, launchAuth }, mockFetch);
  assert.deepEqual(connected, { ...account, expiresAt: connected.expiresAt });
  assert.ok(connected.expiresAt >= started + 7_200_000);
  assert.ok(connected.expiresAt <= Date.now() + 7_200_000);
  assert.equal(requests.length, 2);
});

test("rejects unexpected OAuth state or callback before exchanging the code", async () => {
  const callbacks = [
    () => redirectUri + "?code=authorized-code&state=wrong",
    state => redirectUri + "?code=authorized-code&state=" + state + "&state=" + state,
    state => "https://wrong.chromiumapp.org/x?code=authorized-code&state=" + state,
    state => redirectUri + "/wrong?code=authorized-code&state=" + state,
  ];
  for (const callback of callbacks) {
    const launchAuth = async (url) => callback(new URL(url).searchParams.get("state"));
    let contactedX = false;
    await assert.rejects(connectX({ clientId, redirectUri, launchAuth }, async () => {
      contactedX = true;
    }), /Could not verify/);
    assert.equal(contactedX, false);
  }
});

test("refreshes a token using a public-client exchange and keeps the rotation", async () => {
  const refreshed = await refreshX(clientId, account, async (url, options) => {
    assertRequestSafety(options);
    assert.equal(url, "https://api.x.com/2/oauth2/token");
    assert.equal(options.body.get("grant_type"), "refresh_token");
    assert.equal(options.body.get("refresh_token"), account.refreshToken);
    assert.equal(options.body.get("client_id"), clientId);
    return Response.json({ access_token: "replacement", refresh_token: "rotated", expires_in: 7200 });
  });
  assert.equal(refreshed.id, account.id);
  assert.equal(refreshed.username, account.username);
  assert.equal(refreshed.accessToken, "replacement");
  assert.equal(refreshed.refreshToken, "rotated");
  assert.ok(refreshed.expiresAt > Date.now());
  await assert.rejects(refreshX(clientId, account, async () => Response.json({
    access_token: "replacement",
    expires_in: 7200,
    scope: "tweet.read users.read",
  })), /did not grant all the permissions/);
});

test("uploads image bytes as multipart form data and attaches the confirmed media ID", async () => {
  const image = new Blob([new Uint8Array([0x89, 0x50, 0x4e, 0x47])], { type: "image/png" });
  const mediaId = await uploadXImage(account, image, async (url, options) => {
    assertRequestSafety(options);
    assert.equal(url, "https://api.x.com/2/media/upload");
    assert.equal(options.method, "POST");
    assert.equal(options.headers.Authorization, "Bearer " + account.accessToken);
    assert.equal(options.headers["Content-Type"], undefined);
    assert.equal(options.body.get("media_category"), "tweet_image");
    assert.equal(options.body.get("media").type, "image/png");
    assert.deepEqual(await options.body.get("media").arrayBuffer(), await image.arrayBuffer());
    return Response.json({ data: { id: "87654" } });
  });
  assert.equal(mediaId, "87654");
  const caption = "An example with a source link.\nhttps://example.org/article";
  const postId = await createXPost(account, caption, mediaId, async (url, options) => {
    assertRequestSafety(options);
    assert.equal(url, "https://api.x.com/2/tweets");
    assert.equal(options.method, "POST");
    assert.equal(options.headers.Authorization, "Bearer " + account.accessToken);
    assert.equal(options.headers["Content-Type"], "application/json");
    assert.deepEqual(JSON.parse(options.body), { text: caption, media: { media_ids: [mediaId] } });
    return Response.json({ data: { id: "98765" } }, { status: 201 });
  });
  assert.equal(postId, "98765");
});

test("identifies definitive rejections while treating other post outcomes as uncertain", async () => {
  for (const status of [400, 401, 403, 429]) {
    await assert.rejects(createXPost(account, "caption", null, async () => new Response("", { status })),
      error => error instanceof XAPIError && error.status === status);
  }
  for (const mockFetch of [
    async () => { throw new TypeError("Network failed"); },
    async () => new Response("", { status: 408 }),
    async () => new Response("", { status: 502 }),
    async () => new Response("not JSON", { status: 201 }),
    async () => Response.json({ data: {} }, { status: 201 }),
  ]) {
    await assert.rejects(createXPost(account, "caption", null, mockFetch),
      error => error instanceof Error && !(error instanceof XAPIError));
  }
});
