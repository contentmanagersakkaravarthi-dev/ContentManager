import test from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import next from "next";
import { transportForTest } from "./http-transport.mjs";
import { config, runKeyWorkflow, runWorkflow, supabaseFixture } from "./workflow-fixture.mjs";

test("built Next.js serves public pages, static assets, discovery and private route challenges", async t => {
  const origin = config.PUBLIC_BASE_URL;
  Object.assign(process.env, config);
  const fixture = supabaseFixture();
  const nativeFetch = globalThis.fetch;
  // Route just the Supabase requests to the fixture. Next's real HTTP handler
  // and its production bundle process every incoming MCP and iPhone request.
  globalThis.fetch = async (target, init) => {
    const url = new URL(target.url || target);
    if (url.origin !== config.SUPABASE_URL) return nativeFetch(target, init);
    const req = new Request(target, init);
    return fixture.fetchImpl(url, { method: req.method, headers: req.headers, body: await req.text() });
  };
  const app = next({ dev: false, dir: process.cwd() });
  try {
    await app.prepare();
    const request = await transportForTest(createServer(app.getRequestHandler()), t);
    const get = path => request(path, { method: "GET" });
    const health = await get("/health");
    assert.equal(health.status, 200);
    assert.equal((await health.json()).service, "content-manager");
    for (const path of ["/", "/support", "/privacy", "/oauth/consent?authorization_id=example123456789"]) {
      const page = await get(path);
      assert.equal(page.status, 200, path);
      assert.match(page.headers.get("content-type"), /text\/html/);
      assert.ok(page.headers.get("content-security-policy"), path);
    }
    for (const path of ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"]) {
      const discovery = await get(path);
      assert.equal(discovery.status, 200, path);
      assert.equal((await discovery.json()).resource, origin + "/mcp");
    }
    const icon = await get("/icon.png");
    assert.equal(icon.status, 200);
    assert.match(icon.headers.get("content-type"), /image\/png/);
    const denied = await request("/mcp", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
    assert.equal(denied.status, 401);
    assert.match(denied.headers.get("www-authenticate"), /oauth-protected-resource/);
    assert.equal((await get("/api/drafts?status=ready")).status, 401);
    assert.equal((await get("/missing")).status, 404);
    await t.test("the compiled host completes the MCP-to-mobile workflow with simulated Supabase", async () => {
      await runWorkflow(request, fixture);
    });
    await t.test("the compiled host accepts app and private MCP keys with simulated Supabase", async () => {
      await runKeyWorkflow(request, fixture);
    });
  } finally {
    await app.close();
    globalThis.fetch = nativeFetch;
  }
});
