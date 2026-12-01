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

function fixture(callback) {
  const calls = [];
  const services = createServices(env, { fetchImpl: async (url, init) => {
    const record = { url, method: init.method, headers: init.headers, body: init.body && JSON.parse(init.body) };
    calls.push(record);
    return callback(record, calls.length);
  } });
  return { ...services, calls };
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

test("a verified OAuth access token cannot be used with the mobile REST surface", async () => {
  const { auth, store, calls } = fixture(() => Response.json(owner));
  const res = await handleRest(new Request("https://app.example.test/api/profiles", { headers: {
    authorization: "Bearer " + token({client_id: "other-client"}),
  }}), { auth, store });
  assert.equal(res.status, 403);
  assert.equal(calls.length, 1);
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
  for (const query of [{limit:"0"}, {status:"published"}, {before:"invalid"}, {profile_id:"abc"}]) {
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
