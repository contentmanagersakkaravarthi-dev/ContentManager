import assert from "node:assert/strict";
import test from "node:test";
import { createServices, draftPage } from "../server/services.mjs";
import { handleRest } from "../server/rest.mjs";

const ownerId = "11111111-1111-4111-8111-111111111111";
const profileId = "33333333-3333-4333-8333-333333333333";
const env = { SUPABASE_URL: "https://database.example.test", SUPABASE_ANON_KEY: "public-key", OWNER_EMAIL: "Desk@Example.test" };
const owner = { id: ownerId, email: "desk@example.test" };
const token = claims => "header." + Buffer.from(JSON.stringify({ sub: ownerId, ...claims })).toString("base64url") + ".signature";
const actor = { ...owner, token: token({}) };

function fixture(callback, config = env, options = {}) {
  const calls = [];
  const services = createServices(config, { ...options, fetchImpl: async (url, init) => {
    const record = { url, method: init.method, headers: init.headers, body: init.body && JSON.parse(init.body) };
    calls.push(record);
    return callback(record, calls.length);
  } });
  return { ...services, calls };
}

function pushFixture(callback, options) {
  const appKey = "cm_app_" + "A".repeat(43);
  const config = { ...env, SUPABASE_ANON_KEY: "sb_publishable_fixture", APP_API_KEY: appKey,
    CONTENT_OWNER_PASSWORD: "fixture-owner-password-not-used-outside-tests" };
  const ownerToken = token({ role: "authenticated", aud: "authenticated", iss: config.SUPABASE_URL + "/auth/v1",
    amr: [{ method: "password" }], exp: Math.floor(Date.now() / 1000) + 300 });
  const services = fixture(record => record.url.pathname === "/auth/v1/token"
    ? Response.json({ user: owner, access_token: ownerToken }) : callback(record), config, options);
  return { ...services, appKey, config, ownerToken };
}

test("OTP sign-in suppresses non-owner emails, disables signup and returns a minimal verified owner session", async () => {
  const { auth, calls } = fixture(({ url }) => Response.json(url.pathname.endsWith("otp") ? {} :
    { access_token: actor.token, refresh_token: "refresh", expires_in: 3600, user: owner, unused: "private" }));
  await auth.start("other@example.test");
  assert.equal(calls.length, 0);
  await auth.start("DESK@example.test");
  assert.deepEqual(calls[0].body, { email: owner.email, create_user: false });
  const session = await auth.verify(owner.email, "123456");
  assert.deepEqual(session, { access_token: actor.token, refresh_token: "refresh", expires_in: 3600 });
  assert.deepEqual(calls[1].body, { email: owner.email, token: "123456", type: "email" });
  await auth.refresh("refresh");
  assert.equal(calls[2].url.searchParams.get("grant_type"), "refresh_token");
  assert.deepEqual(calls[2].body, { refresh_token: "refresh" });
});

test("authentication verifies bearer at Supabase and rejects another user and expired sessions", async () => {
  const { auth, calls } = fixture((_record, count) => count === 1 ?
    Response.json({ ...owner, email: "someone@example.test" }) : Response.json({code:"bad_jwt"}, {status:403}));
  await assert.rejects(() => auth.authenticate(actor.token), { status: 403 });
  assert.equal(calls[0].url.pathname, "/auth/v1/user");
  assert.equal(calls[0].headers.Authorization, "Bearer " + actor.token);
  await assert.rejects(() => auth.authenticate(actor.token), { status: 401 });
});

test("key access rejects a password grant for the wrong identity and retries on the next request", async () => {
  const config = { ...env, SUPABASE_ANON_KEY: "sb_publishable_fixture", CONTENT_OWNER_PASSWORD: "fixture-owner-password-not-used-outside-tests" };
  const claims = { role: "authenticated", aud: "authenticated", iss: config.SUPABASE_URL + "/auth/v1",
    amr: [{ method: "password" }], exp: Math.floor(Date.now() / 1000) + 300 };
  const { auth, calls } = fixture((_record, count) => Response.json({
    user: owner, access_token: token(count === 1 ? { ...claims, sub: profileId } : claims),
  }), config);
  await assert.rejects(() => auth.authenticateOwner(), { status: 503 });
  assert.equal((await auth.authenticateOwner()).id, ownerId);
  assert.equal(calls.length, 2);
});

test("a verified OAuth access token cannot be used with the mobile REST surface", async () => {
  const { auth, store, calls } = fixture(() => Response.json(owner));
  const res = await handleRest(new Request("https://app.example.test/api/profiles", { headers: {
    authorization: "Bearer " + token({client_id: "other-client"}),
  }}), { auth, store });
  assert.equal(res.status, 403);
  assert.equal(calls.length, 1);
});

test("the widget summary requires the app key and reads private summaries through a single GET RPC", async () => {
  const appKey = "cm_app_" + "A".repeat(43);
  const mcpKey = "cm_mcp_" + "B".repeat(43);
  const config = { ...env, SUPABASE_ANON_KEY: "sb_publishable_fixture", APP_API_KEY: appKey, MCP_SECRET: mcpKey,
    CONTENT_OWNER_PASSWORD: "fixture-owner-password-not-used-outside-tests" };
  const ownerToken = token({ role: "authenticated", aud: "authenticated", iss: config.SUPABASE_URL + "/auth/v1",
    amr: [{ method: "password" }], exp: Math.floor(Date.now() / 1000) + 300 });
  const pending = { profiles: [{ id: profileId, name: "Private research desk", platform: "x", pending_count: 3,
    drafts: [{ id: ownerId, title: "Private draft headline" }] }] };
  const services = fixture(({ url, method, headers }) => {
    if (url.pathname === "/auth/v1/token") return Response.json({ user: owner, access_token: ownerToken });
    if (url.pathname === "/auth/v1/user") return Response.json(owner);
    assert.equal(method, "GET");
    assert.equal(url.pathname, "/rest/v1/rpc/cm_widget_pending");
    assert.equal(url.search, "");
    assert.equal(headers.Authorization, "Bearer " + ownerToken);
    return Response.json(pending);
  }, config);
  const send = (accessKey, method = "GET") => handleRest(new Request("https://app.example.test/api/widget/pending?status=shared", {
    method, headers: accessKey ? { Authorization: "Bearer " + accessKey } : {},
  }), services, config);

  for (const key of [undefined, mcpKey]) {
    const response = await send(key);
    assert.equal(response.status, 401);
    assert.equal(response.headers.get("cache-control"), "no-store");
    const body = await response.json();
    assert.deepEqual(Object.keys(body), ["error"]);
    assert.equal(body.error.code, "unauthorized");
    assert.doesNotMatch(JSON.stringify(body), /Private research desk|Private draft headline|desk@example.test/);
  }
  assert.equal(services.calls.length, 0);
  assert.equal((await send(token({ client_id: "mcp-client" }))).status, 403);

  const response = await send(appKey);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.deepEqual(await response.json(), pending);
  const mutation = await send(appKey, "POST");
  assert.equal(mutation.status, 405);
  assert.equal(mutation.headers.get("allow"), "GET");
  assert.deepEqual(services.calls.map(({ url }) => url.pathname), ["/auth/v1/user", "/auth/v1/token", "/rest/v1/rpc/cm_widget_pending"]);
});

test("retrying profile creation compares metadata on the unique owner/platform/handle key", async () => {
  const data = { name: "AI Desk", platform: "x", handle: "@desk" };
  const { store, calls } = fixture(({ method }) => Response.json(method === "POST" ? [] : [{ id: profileId, ...data }]));
  assert.equal((await store.createProfile(actor, data)).id, profileId);
  assert.equal(calls[0].headers.Prefer, "resolution=ignore-duplicates,return=representation");
  assert.equal(calls[0].url.searchParams.get("on_conflict"), "owner_id,platform,handle");
  await assert.rejects(() => store.createProfile(actor, {...data, name:"Different"}), { status: 409, code:"profile_conflict" });
});

test("draft retries preserve prior status and existing content, and reject reuse with a changed prompt result", async () => {
  const input = { title: "News", body: "The article", profile_id: profileId, request_id: "x:2026-12-01-15", source_url: null, image_url: null };
  const { store, calls } = fixture(({method}) => Response.json(method === "POST" ? [] : [{ ...input, status: "shared" }]));
  assert.equal((await store.createDraft(actor, input)).status, "shared");
  assert.equal(calls[0].headers.Authorization, "Bearer " + actor.token);
  assert.equal(calls[0].url.searchParams.get("on_conflict"), "owner_id,request_id");
  assert.deepEqual(calls[0].body, input);
  await assert.rejects(() => store.createDraft(actor, {...input,body:"New body"}), { status: 409, code: "request_conflict" });
});

test("draft links require HTTPS, reject credentials, and never trigger a server-side link fetch", async () => {
  const { store, calls } = fixture(() => Response.json([{}]));
  const base = { title: "News", body: "The article", profile_id: profileId, request_id: "1" };
  for (const image_url of ["file:///etc/passwd", "https://me:password@example.test", "http://example.test", "javascript:1"]) {
    await assert.rejects(() => store.createDraft(actor, { ...base, image_url }), { status:400 });
  }
  assert.equal(calls.length, 0);
});

test("list pagination stabilizes ties using the UUID and validates filters before querying", async () => {
  const { store, calls } = fixture(() => Response.json([]));
  const date = "2026-12-01T00:00:00.000+00:00";
  await store.listDrafts(actor, { before: Buffer.from(date + "~" + profileId).toString("base64url"), status:"ready", profile_id:profileId, limit:2 });
  const params = calls[0].url.searchParams;
  assert.equal(params.get("order"), "created_at.desc,id.desc");
  assert.equal(params.get("or"), `(created_at.lt.${date},and(created_at.eq.${date},id.lt.${profileId}))`);
  for (const query of [{limit:"0"}, {status:"published"}, {before:"invalid"}, {profile_id:"abc"}, {order:"asc"}]) {
    assert.throws(() => store.listDrafts(actor,query), {status:400});
  }
  assert.equal(calls.length, 1);
});

test("REST limits request bodies and reports invalid JSON without disclosing credentials", async () => {
  const { auth, store, calls } = fixture(() => { throw Error("unexpected"); });
  const request = body => new Request("https://app.example.test/api/auth/start", {method:"POST",headers:{"Content-Type":"application/json"},body});
  for (const [body,status] of [["{",400],["x".repeat(131073),413]]) {
    const res = await handleRest(request(body), {auth,store});
    assert.equal(res.status, status);
    assert.equal(res.headers.get("cache-control"), "no-store");
    assert.ok((await res.json()).error.message);
  }
  assert.equal(calls.length, 0);
});

test("page cursors are URL-safe, preserve fractional timestamps and stop on the last full page", async () => {
  const row = { id: profileId, created_at: "2026-12-01T01:00:00.000032+00:00" };
  const next = { id: ownerId, created_at: row.created_at };
  const { store, calls } = fixture((_call, index) => Response.json(index === 1 ? [row, next] : [next]));
  const first = await draftPage(store, actor, { limit: 1 });
  assert.deepEqual(first.drafts, [row]);
  assert.match(first.next_cursor, /^[a-zA-Z0-9_-]+$/);
  const second = await draftPage(store, actor, { limit: 1, before: first.next_cursor });
  assert.deepEqual(second, { drafts: [next], next_cursor: null });
  assert.equal(calls[0].url.searchParams.get("limit"), "2");
  assert.ok(calls[1].url.searchParams.get("or").includes(row.created_at));
});

test("the mobile draft endpoint can page oldest first across equal creation timestamps", async () => {
  const date = "2026-12-01T01:00:00.000032+00:00";
  const first = { id: ownerId, created_at: date };
  const second = { id: profileId, created_at: date };
  const services = fixture(({ url }) => {
    if (url.pathname === "/auth/v1/user") return Response.json(owner);
    assert.equal(url.pathname, "/rest/v1/drafts");
    assert.equal(url.searchParams.get("order"), "created_at.asc,id.asc");
    assert.equal(url.searchParams.get("profile_id"), `eq.${profileId}`);
    assert.equal(url.searchParams.get("status"), "eq.ready");
    const cursor = url.searchParams.get("or");
    if (!cursor) return Response.json([first, second]);
    assert.equal(cursor, `(created_at.gt.${date},and(created_at.eq.${date},id.gt.${first.id}))`);
    return Response.json([second]);
  });
  const page = async before => {
    const query = new URLSearchParams({ profile_id: profileId, status: "ready", order: "oldest", limit: "1" });
    if (before) query.set("before", before);
    const response = await handleRest(new Request(`https://app.example.test/api/drafts?${query}`, {
      headers: { Authorization: `Bearer ${actor.token}` },
    }), services, {});
    assert.equal(response.status, 200);
    return response.json();
  };
  const start = await page();
  assert.deepEqual(start.drafts, [first]);
  assert.ok(start.next_cursor);
  assert.deepEqual(await page(start.next_cursor), { drafts: [second], next_cursor: null });
});

test("mobile bulk draft actions make one authenticated RPC call scoped to the selected profile", async () => {
  const appKey = "cm_app_" + "A".repeat(43);
  const config = { ...env, SUPABASE_ANON_KEY: "sb_publishable_fixture", APP_API_KEY: appKey,
    CONTENT_OWNER_PASSWORD: "fixture-owner-password-not-used-outside-tests" };
  const ownerToken = token({ role: "authenticated", aud: "authenticated", iss: config.SUPABASE_URL + "/auth/v1",
    amr: [{ method: "password" }], exp: Math.floor(Date.now() / 1000) + 300 });
  const responses = [4, 5, 0, null];
  const services = fixture(({ url }) => {
    if (url.pathname === "/auth/v1/user") return Response.json(owner);
    if (url.pathname === "/auth/v1/token") return Response.json({ user: owner, access_token: ownerToken });
    return Response.json(responses.shift());
  }, config);
  const send = (method, path, accessToken = appKey) => handleRest(new Request(`https://app.example.test${path}`, {
    method, headers: accessToken ? { Authorization: `Bearer ${accessToken}` } : {},
  }), services, config);
  const drafts = `/api/profiles/${profileId}/drafts`;
  const archive = await send("POST", `${drafts}/archive`);
  assert.equal(archive.status, 200);
  assert.deepEqual(await archive.json(), { count: 4 });
  const remove = await send("DELETE", drafts);
  assert.equal(remove.status, 200);
  assert.deepEqual(await remove.json(), { count: 5 });
  assert.deepEqual(await (await send("DELETE", drafts)).json(), { count: 0 });
  assert.equal((await send("DELETE", `/api/profiles/${ownerId}/drafts`)).status, 404);

  assert.equal((await send("DELETE", drafts, null)).status, 401);
  assert.equal((await send("POST", `${drafts}/archive`, token({ client_id: "connector" }))).status, 403);
  assert.equal((await send("DELETE", "/api/profiles//drafts")).status, 404);
  assert.equal((await send("DELETE", "/api/profiles/invalid/drafts")).status, 400);
  assert.equal((await send("DELETE", `/api/drafts?profile_id=${profileId}`)).status, 405);
  assert.equal((await send("GET", `${drafts}/archive`)).headers.get("allow"), "POST");
  assert.equal((await send("POST", drafts)).headers.get("allow"), "DELETE");

  const dataCalls = services.calls.filter(({ url }) => !url.pathname.startsWith("/auth/"));
  for (const { method, url, headers } of dataCalls) {
    assert.equal(method, "POST");
    assert.equal(url.pathname, "/rest/v1/rpc/cm_manage_profile_drafts");
    assert.equal(headers.Authorization, `Bearer ${ownerToken}`);
  }
  assert.deepEqual(dataCalls.map(({ body }) => body), [
    { target_profile_id: profileId, operation: "archive" },
    { target_profile_id: profileId, operation: "delete" },
    { target_profile_id: profileId, operation: "delete" },
    { target_profile_id: ownerId, operation: "delete" },
  ]);
});

test("push device registration requires the mobile app key and never returns the token", async () => {
  const services = pushFixture(() => new Response(null, { status: 204 }), { sendNotification: async () => "skipped" });
  const path = `/api/push/devices/${profileId}`;
  const deviceToken = "aB".repeat(32);
  const send = (method, { accessToken = services.appKey, tokenValue, devicePath = path } = {}) => handleRest(
    new Request(`https://app.example.test${devicePath}`, {
      method, headers: { ...(accessToken && { Authorization: `Bearer ${accessToken}` }),
        ...(method === "PUT" && { "Content-Type": "application/json" }) },
      ...(method === "PUT" && { body: JSON.stringify({ token: tokenValue }) }),
    }), services, services.config);

  for (const accessToken of [null, actor.token, token({ client_id: "connector" }), "cm_app_" + "B".repeat(43)]) {
    assert.equal((await send("PUT", { accessToken, tokenValue: deviceToken })).status, 401);
  }
  assert.equal((await send("GET")).headers.get("allow"), "PUT, DELETE");
  assert.equal((await send("PUT", { devicePath: "/api/push/devices/invalid", tokenValue: deviceToken })).status, 400);
  assert.equal(services.calls.length, 0);
  for (const tokenValue of [undefined, 23, "", "123", "AA\n", "ab".repeat(257)]) {
    assert.equal((await send("PUT", { tokenValue })).status, 400);
  }

  for (const response of [await send("PUT", { tokenValue: deviceToken }), await send("DELETE"), await send("DELETE")]) {
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("cache-control"), "no-store");
    assert.deepEqual(await response.json(), { ok: true });
  }
  const rpc = services.calls.filter(({ url }) => url.pathname.startsWith("/rest/"));
  assert.deepEqual(rpc.map(({ url, body }) => [url.pathname, body]), [
    ["/rest/v1/rpc/cm_register_push_device", { target_device_id: profileId, device_token: deviceToken.toLowerCase() }],
    ["/rest/v1/rpc/cm_remove_push_device", { target_device_id: profileId, expected_revision: null }],
    ["/rest/v1/rpc/cm_remove_push_device", { target_device_id: profileId, expected_revision: null }],
  ]);
  assert.ok(rpc.every(({ headers }) => headers.Authorization === `Bearer ${services.ownerToken}`));
});

test("unconfigured draft notifications reject registration and still let the app opt out", async () => {
  const services = pushFixture(() => new Response(null, { status: 204 }));
  const url = `https://app.example.test/api/push/devices/${profileId}`;
  const headers = { Authorization: `Bearer ${services.appKey}`, "Content-Type": "application/json" };
  const register = await handleRest(new Request(url, { method: "PUT", headers,
    body: JSON.stringify({ token: "ab".repeat(32) }) }), services, services.config);
  assert.equal(register.status, 503);
  assert.equal((await register.json()).error.code, "not_configured");
  assert.equal((await handleRest(new Request(url, { method: "DELETE", headers }), services, services.config)).status, 200);
  assert.deepEqual(services.calls.map(({ url }) => url.pathname), ["/auth/v1/token", "/rest/v1/rpc/cm_remove_push_device"]);
});

test("only a brand-new Ready draft defers push delivery and invalid tokens are retired conditionally", async () => {
  const input = { title: "News", body: "An article", profile_id: profileId, request_id: "scheduled-once" };
  const draft = { ...input, id: ownerId, status: "ready", source_url: null, image_url: null };
  const devices = ["sent", "invalid-token", "skipped", "failure"].map((outcome, index) => ({
    outcome, token: String(index).repeat(64), device_id: `00000000-0000-4000-8000-00000000000${index}`,
    revision: `11111111-1111-4111-8111-11111111111${index}`,
  }));
  const scheduled = [];
  const delivered = [];
  let inserts = 0;
  const services = pushFixture(({ url, method }) => {
    if (url.pathname === "/rest/v1/drafts") return Response.json(method !== "POST" || ++inserts === 1 ? [draft] : []);
    if (url.pathname === "/rest/v1/rpc/cm_push_targets") return Response.json(devices);
    if (url.pathname === "/rest/v1/profiles") return Response.json([{ name: "The Research Desk" }]);
    return new Response(null, { status: 204 });
  }, {
    deferNotification: task => scheduled.push(task),
    async sendNotification({ token, deviceID, draft: ready, env, profileName }) {
      assert.deepEqual(ready, draft);
      assert.strictEqual(env, services.config);
      assert.equal(profileName, "The Research Desk");
      const device = devices.find(row => row.token === token && row.device_id === deviceID);
      assert.ok(device);
      delivered.push(deviceID);
      if (device.outcome === "failure") throw new Error("APNs unavailable");
      return device.outcome;
    },
  });
  const publisher = { ...actor, token: token({ client_id: "connector" }), clientId: "connector" };
  assert.deepEqual(await services.store.createDraft(publisher, input), draft);
  assert.deepEqual(services.calls.map(({ url }) => url.pathname), ["/rest/v1/drafts"]);
  assert.deepEqual(await services.store.createDraft(publisher, input), draft);
  assert.deepEqual(await services.store.setDraftStatus(actor, draft.id, "ready"), draft);
  assert.equal(scheduled.length, 1);
  await scheduled[0]();
  assert.deepEqual(delivered, devices.map(row => row.device_id));
  const targetLookup = services.calls.find(({ url }) => url.pathname === "/rest/v1/rpc/cm_push_targets");
  assert.equal(targetLookup.headers.Authorization, `Bearer ${services.ownerToken}`);
  const profileLookups = services.calls.filter(({ url }) => url.pathname === "/rest/v1/profiles");
  assert.equal(profileLookups.length, 1);
  assert.equal(profileLookups[0].headers.Authorization, `Bearer ${services.ownerToken}`);
  assert.deepEqual(Object.fromEntries(profileLookups[0].url.searchParams), {
    select: "name", id: `eq.${draft.profile_id}`, owner_id: `eq.${ownerId}`,
  });
  const removed = services.calls.filter(({ url }) => url.pathname === "/rest/v1/rpc/cm_remove_push_device");
  assert.deepEqual(removed.map(({ body }) => body), [{ target_device_id: devices[1].device_id, expected_revision: devices[1].revision }]);
});

test("profile enrichment is skipped without recipients and optional when the lookup fails", async () => {
  const input = { title: "News", body: "An article", profile_id: profileId, request_id: "new-draft" };
  const draft = { ...input, id: ownerId, status: "ready", source_url: null, image_url: null };
  const device = { token: "ab".repeat(32), device_id: profileId, revision: ownerId };

  for (const devices of [[], [device]]) {
    const deliveries = [];
    const services = pushFixture(({ url }) => {
      if (url.pathname === "/rest/v1/drafts") return Response.json([draft]);
      if (url.pathname === "/rest/v1/rpc/cm_push_targets") return Response.json(devices);
      return new Response(null, { status: 503 });
    }, {
      async sendNotification(notification) {
        deliveries.push(notification);
        return "sent";
      },
    });

    assert.deepEqual(await services.store.createDraft(actor, input), draft);
    assert.equal(services.calls.filter(({ url }) => url.pathname === "/rest/v1/profiles").length, devices.length);
    assert.deepEqual(deliveries.map(({ draft, profileName }) => ({ draft, profileName })),
      devices.map(() => ({ draft, profileName: undefined })));
  }
});
