import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { createServices } from "../server/services.mjs";

export const config = {
  PUBLIC_BASE_URL: "https://workspace.example.invalid",
  SUPABASE_URL: "https://database.example.invalid",
  SUPABASE_ANON_KEY: "sb_publishable_fixture",
  OWNER_EMAIL: "owner@example.invalid",
  MCP_CLIENT_ID: "fea8b81a-fd97-4906-87f1-6ef76e9a209e",
};
const owner = { id: "cf276f86-6ebc-4dcd-a934-7d6b199e8996", email: config.OWNER_EMAIL };
const protocol = "2025-11-25";
export const samplePost = {
  request_id: "ai-desk/2026-12-01T09",
  title: "Research desk update",
  body: "A new research note is ready. Here is the team's original write-up.",
  source_url: "https://research.example.invalid/releases/december",
  image_url: "https://research.example.invalid/assets/figure.png",
};

// Only the external Supabase HTTP boundary is replaced. The caller, MCP adapter,
// OAuth claim checks, mobile REST adapter and data-access code run together.
export function supabaseFixture() {
  const profiles = [];
  const drafts = [];
  const deliveries = [];
  const issuer = config.SUPABASE_URL + "/auth/v1";
  const token = (claims) => {
    const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
    // This stand-in for GoTrue accepts only the exact issued tokens below.
    return [encode({ alg: "RS256", typ: "JWT" }), encode({
      sub: owner.id, iss: issuer, exp: Math.floor(Date.now() / 1000) + 3600,
      role: "authenticated", scope: "openid email profile", ...claims,
    }), "fixture"].join(".");
  };
  const mcpToken = token({ client_id: config.MCP_CLIENT_ID, aud: config.PUBLIC_BASE_URL + "/mcp" });
  const mobileToken = token({ aud: "authenticated" });
  const session = { access_token: mobileToken, refresh_token: "fixture-refresh", expires_in: 3600, user: owner };
  const ok = (data, status = 200) => Response.json(data, { status });
  const unauthorized = () => ok({ code: "unauthorized" }, 401);
  let sentCode = false;
  async function fetchImpl(target, init = {}) {
    const url = new URL(target);
    assert.equal(url.origin, config.SUPABASE_URL);
    const method = init.method || "GET";
    const headers = new Headers(init.headers);
    const payload = init.body ? JSON.parse(init.body) : {};
    assert.equal(headers.get("apikey"), config.SUPABASE_ANON_KEY);
    if (url.pathname === "/auth/v1/otp" && method === "POST") {
      assert.deepEqual(payload, { email: owner.email, create_user: false });
      deliveries.push(payload.email);
      sentCode = true;
      return ok({});
    }
    if (url.pathname === "/auth/v1/verify" && method === "POST") {
      if (!sentCode || payload.email !== owner.email || payload.type !== "email" || payload.token !== "123456") return unauthorized();
      sentCode = false;
      return ok(session);
    }
    if (url.pathname === "/auth/v1/token" && method === "POST") {
      assert.equal(url.searchParams.get("grant_type"), "refresh_token");
      return payload.refresh_token === session.refresh_token ? ok(session) : unauthorized();
    }
    const bearer = headers.get("authorization");
    if (!["Bearer " + mcpToken, "Bearer " + mobileToken].includes(bearer)) return unauthorized();
    if (url.pathname === "/auth/v1/user") return ok(owner);

    const table = url.pathname === "/rest/v1/profiles" ? profiles : drafts;
    assert.ok(["/rest/v1/profiles", "/rest/v1/drafts"].includes(url.pathname));
    const select = (row) => Object.fromEntries(
      url.searchParams.get("select").split(",").map(field => [field, row[field]])
    );
    const rows = table.filter(row => [...url.searchParams].every(([name, value]) =>
      !value.startsWith("eq.") || value.slice(3) === row[name]
    ));
    if (method === "GET") return ok(rows.map(select));
    if (method === "PATCH") {
      for (const row of rows) Object.assign(row, payload);
      return ok(rows.map(select));
    }
    assert.equal(method, "POST");
    assert.ok(headers.get("prefer").includes("resolution=ignore-duplicates"));
    const unique = url.searchParams.get("on_conflict").split(",").filter(name => name !== "owner_id");
    if (table.some(row => unique.every(name => row[name] === payload[name]))) return ok([], 201);
    if (table === drafts && !profiles.some(profile => profile.id === payload.profile_id)) return ok({ code: "23503" }, 409);
    const now = new Date().toISOString();
    const row = { ...payload, id: randomUUID(), status: "ready", created_at: now, updated_at: now };
    table.push(row);
    return ok([select(row)], 201);
  }
  return { services: createServices(config, { fetchImpl }), mcpToken, mobileToken, deliveries, fetchImpl };
}

export async function runWorkflow(send, fixture) {
  let seq = 0;
  const http = (path, method = "GET", body, token, more = {}) => send(path, {
    method,
    headers: {
      ...(body !== undefined && { "content-type": "application/json" }),
      ...(token && { authorization: "Bearer " + token }),
      ...more,
    },
    ...(body !== undefined && { body: JSON.stringify(body) }),
  });
  async function rpc(method, params, { token = fixture.mcpToken, expectError = false } = {}) {
    const id = ++seq;
    const reply = await http("/mcp", "POST", { jsonrpc: "2.0", id, method, params }, token, {
      accept: "application/json, text/event-stream",
      ...(method !== "initialize" && { "mcp-protocol-version": protocol }),
    });
    const value = await reply.json();
    assert.equal(reply.status, 200, JSON.stringify(value));
    assert.equal(value.id, id);
    if (!expectError) {
      assert.equal(value.error, undefined, JSON.stringify(value));
      assert.ok(value.result);
      assert.notEqual(value.result.isError, true, JSON.stringify(value));
    }
    return value;
  }
  const tool = async (name, args, options) =>
    rpc("tools/call", { name, arguments: args }, options);

  assert.equal((await http("/api/drafts")).status, 401);
  const denied = await http("/mcp", "POST", { jsonrpc: "2.0", id: 1, method: "tools/list" }, undefined, {
    accept: "application/json, text/event-stream",
  });
  assert.equal(denied.status, 401);
  assert.match(denied.headers.get("www-authenticate"), /resource_metadata/);
  const initialize = await rpc("initialize", {
    protocolVersion: protocol, capabilities: {}, clientInfo: { name: "workflow-fixture", version: "1" },
  });
  assert.equal(initialize.result.protocolVersion, protocol);
  assert.ok(initialize.result.capabilities.tools);
  const tools = (await rpc("tools/list", {})).result.tools.map(entry => entry.name);
  for (const name of ["list_profiles", "create_profile", "create_draft", "list_drafts", "get_draft"]) assert.ok(tools.includes(name));
  const profile = (await tool("create_profile", {
    name: "AI research desk", platform: "x", handle: "@example",
  })).result.structuredContent.profile;
  const input = { ...samplePost, profile_id: profile.id };
  const draft = (await tool("create_draft", input)).result.structuredContent.draft;
  assert.equal(draft.status, "ready");
  assert.equal((await tool("create_draft", input)).result.structuredContent.draft.id, draft.id);
  const collision = await tool("create_draft", { ...input, body: "A different subject." }, { expectError: true });
  assert.ok(collision.result?.isError || collision.error, "Conflicting retry must fail");

  // Start and finish the same passwordless authentication sequence used by iOS.
  assert.ok((await http("/api/auth/start", "POST", { email: "other@example.invalid" })).ok);
  assert.deepEqual(fixture.deliveries, []);
  assert.ok((await http("/api/auth/start", "POST", { email: owner.email })).ok);
  assert.deepEqual(fixture.deliveries, [owner.email]);
  assert.equal((await http("/api/auth/verify", "POST", { email: owner.email, code: "000000" })).status, 401);
  const verify = await http("/api/auth/verify", "POST", { email: owner.email, code: "123456" });
  assert.ok(verify.ok);
  const session = await verify.json();
  const refresh = await http("/api/auth/refresh", "POST", { refresh_token: session.refresh_token });
  assert.ok(refresh.ok);
  const access = (await refresh.json()).access_token;
  assert.equal(access, fixture.mobileToken);

  const mobileProfiles = await http("/api/profiles", "GET", undefined, access);
  assert.deepEqual((await mobileProfiles.json()).profiles, [profile]);
  const list = (status) => http("/api/drafts?" + new URLSearchParams({ profile_id: profile.id, status }), "GET", undefined, access);
  const inbox = await list("ready");
  assert.ok(inbox.ok);
  assert.match(inbox.headers.get("cache-control"), /no-store/);
  const inboxJSON = await inbox.text();
  const ready = JSON.parse(inboxJSON).drafts;
  assert.deepEqual(ready, [draft]);
  assert.equal(ready[0].body, input.body);
  assert.equal(ready[0].image_url, input.image_url);
  assert.equal(ready[0].source_url, input.source_url);
  const invalid = await http("/api/drafts/" + draft.id, "PATCH", { status: "published" }, access);
  assert.equal(invalid.status, 400);
  const lookedUp = (await tool("get_draft", { id: draft.id })).result.structuredContent.draft;
  assert.equal(lookedUp.status, "ready", "Reading a draft must preserve the manual share decision");
  assert.ok((await http("/api/drafts/" + draft.id, "PATCH", { status: "shared" }, access)).ok);
  assert.deepEqual((await (await list("ready")).json()).drafts, []);
  const shared = (await (await list("shared")).json()).drafts;
  assert.deepEqual(shared.map(row => row.id), [draft.id]);
  const replay = (await tool("create_draft", input)).result.structuredContent.draft;
  assert.equal(replay.id, draft.id);
  assert.equal(replay.status, "shared", "A scheduler retry must preserve the user's decision");

  const wrongAudience = await http("/mcp", "POST", { jsonrpc: "2.0", id: ++seq, method: "tools/list", params: {} }, access, {
    accept: "application/json, text/event-stream", "mcp-protocol-version": protocol,
  });
  assert.ok([401, 403].includes(wrongAudience.status), "A regular mobile session cannot act as the MCP client");
  return inboxJSON;
}
