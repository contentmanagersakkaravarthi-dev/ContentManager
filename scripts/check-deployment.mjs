import assert from "node:assert/strict";

const base = new URL(process.argv[2]);
assert.ok(base.protocol === "https:" && !base.username && !base.password && base.href === base.origin + "/",
  "Pass the canonical production HTTPS origin as the only argument.");

async function request(path, options = {}) {
  try {
    return await fetch(new URL(path, base), { ...options, redirect: "error", signal: AbortSignal.timeout(15000) });
  } catch {
    throw new Error("Could not reach the deployed service.");
  }
}

async function mcp(path, method, params) {
  return request(path, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
}

const live = await request("/health");
assert.equal(live.status, 200, "Public health");
assert.equal((await live.json()).service, "content-manager");
for (const path of ["/privacy", "/support"]) {
  const page = await request(path);
  assert.equal(page.status, 200, path);
  assert.match(page.headers.get("content-type") || "", /text\/html/, path);
}

assert.equal((await request("/api/profiles")).status, 401, "The profile list requires a client key");
const invalidPath = "/api/mcp/cm_mcp_invalid/mcp";
assert.equal((await mcp(invalidPath, "tools/list", {})).status, 404, "An invalid private MCP URL must be rejected");
console.log("Public pages and unauthenticated access checks passed.");

if (process.env.APP_API_KEY) {
  const profiles = await request("/api/profiles", { headers: { Authorization: `Bearer ${process.env.APP_API_KEY}` } });
  assert.equal(profiles.status, 200, "The iPhone app key must open the profile list");
  assert.ok(Array.isArray((await profiles.json()).profiles), "The app returns a list of profiles");
  console.log("iPhone app key passed.");
}

if (process.env.MCP_SECRET) {
  assert.ok(/^cm_mcp_[\w-]{43}$/.test(process.env.MCP_SECRET), "Expected a Content Manager MCP key");
  const path = `/api/mcp/${process.env.MCP_SECRET}/mcp`;
  const discovery = await mcp(path, "tools/list", {});
  assert.equal(discovery.status, 200, "Private MCP tools must be discoverable");
  const tools = (await discovery.json()).result?.tools;
  assert.ok(tools?.some(tool => tool.name === "list_profiles"), "MCP must expose the profile list tool");
  const read = await mcp(path, "tools/call", { name: "list_profiles", arguments: {} });
  assert.equal(read.status, 200, "Private MCP must accept a profile list call");
  const result = (await read.json()).result;
  assert.ok(!result?.isError && Array.isArray(result?.structuredContent?.profiles), "Private MCP must list profiles successfully");
  console.log("Private MCP discovery and profile read passed.");
}

if (!process.env.APP_API_KEY || !process.env.MCP_SECRET) {
  console.log("Set both client keys in the environment to verify private access end to end.");
}
