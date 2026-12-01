import assert from "node:assert/strict";

const base = new URL(process.argv[2]);
assert.ok(base.protocol === "https:" && !base.username && !base.password && base.href === base.origin + "/",
  "Pass the canonical production HTTPS origin as the only argument.");
const request = (path, init = {}) => fetch(new URL(path, base), { ...init, redirect: "error", signal: AbortSignal.timeout(15000) });

const live = await request("/health");
assert.equal(live.status, 200);
assert.equal((await live.json()).service, "content-manager");
for (const path of ["/privacy", "/support", "/oauth/consent"]) {
  const page = await request(path);
  assert.equal(page.status, 200, path);
  assert.match(page.headers.get("content-type") || "", /text\/html/, path);
}
const metadata = await request("/.well-known/oauth-protected-resource/mcp");
assert.equal(metadata.status, 200);
const document = await metadata.json();
assert.equal(document.resource, new URL("/mcp", base).href);
assert.ok(document.authorization_servers.length === 1);
const denied = await request("/mcp", {
  method: "POST", headers: { "Content-Type":"application/json", Accept:"application/json, text/event-stream" },
  body: JSON.stringify({ jsonrpc:"2.0", id:1, method:"tools/list" }),
});
assert.equal(denied.status, 401);
assert.ok(denied.headers.get("www-authenticate")?.includes(new URL("/.well-known/oauth-protected-resource/mcp", base).href));
assert.equal((await request("/api/drafts")).status, 401);
const issuer = new URL(document.authorization_servers[0]);
assert.equal(issuer.protocol, "https:");
const discovery = await fetch(issuer.href.replace(/\/$/, "") + "/.well-known/openid-configuration", {
  redirect: "error", signal: AbortSignal.timeout(10000),
});
assert.equal(discovery.status, 200);
const oauth = await discovery.json();
assert.equal(oauth.issuer, issuer.href);
for (const key of ["authorization_endpoint","token_endpoint","jwks_uri"]) assert.equal(new URL(oauth[key]).protocol, "https:");
console.log("Public pages, private API challenge, MCP resource and OAuth issuer discovery passed.");
