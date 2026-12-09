import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import dns from "node:dns/promises";
import https from "node:https";
import { EventEmitter } from "node:events";
import { Readable } from "node:stream";
import { openImageSource } from "../server/media-source.mjs";
import { importImage, serveImage } from "../server/media.mjs";

const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/xcAAv8B9yj0ImkAAAAASUVORK5CYII=", "base64");
const sha = createHash("sha256").update(png).digest("hex");
const file = { file_id: "file-1", download_url: "https://sdmntprindiasocentral.oaiusercontent.com/download?sig=temporary" };
const env = { SUPABASE_URL: "https://project.supabase.co", SUPABASE_ANON_KEY: "public-fixture", PUBLIC_BASE_URL: "https://content.example", MCP_CLIENT_ID: "registered-client" };
const actor = { id: "7fed1a6c-0049-4ace-938a-f66260c9c080", token: "token-for-test", clientId: env.MCP_CLIENT_ID };
const objectPath = "/storage/v1/object/content-manager-images/" + actor.id + "/" + sha;
const served = env.PUBLIC_BASE_URL + "/api/images/" + sha;
const services = { auth: { authenticate: async token => ({ ...actor, token, clientId: null }) } };
const source = () => new Response(png, { headers: { "content-type": "application/octet-stream" } });
const matches = code => error => error.code === code;
const phoneRequest = () => new Request(served, { headers: { Authorization: "Bearer phone-token" } });

// Replace DNS and sockets separately so tests exercise the production URL checks,
// DNS validation and TLS request options without making a network request.
function stubDownload(t, {
  resolve = async () => [{ address: "8.8.8.8", family: 4 }],
  respond = source,
} = {}) {
  const lookup = t.mock.method(dns, "lookup", resolve);
  const request = t.mock.method(https, "request", (_url, _options, receive) => {
    const req = new EventEmitter();
    req.end = () => {
      const supplied = respond();
      const stream = supplied.body ? Readable.fromWeb(supplied.body) : Readable.from([]);
      stream.headers = Object.fromEntries(supplied.headers);
      stream.statusCode = supplied.status;
      receive(stream);
    };
    return req;
  });
  return { lookup, request };
}

test("ChatGPT file descriptor persists as a private content-addressed image; repeated imports preserve bytes", async (t) => {
  const { request } = stubDownload(t);
  let count = 0;
  const fetchImpl = async (url, init) => {
    const headers = new Headers(init.headers);
    assert.equal(url.origin, env.SUPABASE_URL);
    assert.equal(url.pathname, objectPath);
    assert.equal(init.method, "POST");
    assert.deepEqual(init.body, png);
    assert.equal(headers.get("x-upsert"), "false");
    assert.equal(headers.get("content-type"), "image/png");
    assert.equal(headers.get("authorization"), "Bearer " + actor.token);
    assert.equal(init.redirect, "error");
    return ++count === 1 ? Response.json({}) : Response.json({ error: "Duplicate", message: "The resource already exists" }, { status: 400 });
  };
  const first = await importImage(actor, file, env, { fetchImpl });
  assert.equal(first.image_url, served);
  assert.equal(first.sha256, sha);
  assert.equal(first.byte_length, png.length);
  assert.deepEqual(await importImage(actor, file, env, { fetchImpl }), first);
  const opts = request.mock.calls[0].arguments[1];
  assert.deepEqual(Object.keys(opts.headers).sort(), ["Accept", "Accept-Encoding"]);
});

test("regional and other public HTTPS file hosts use only validated socket addresses with original TLS hostname", async (t) => {
  for (const record of [{ address: "8.8.8.8", family: 4 }, { address: "2606:4700::1111", family: 6 }]) {
    await t.test("IPv" + record.family, async (t) => {
      const { lookup, request } = stubDownload(t, { resolve: async () => [record] });
      const raw = "https://new-region.storage.example/a?sig=private";
      const result = await openImageSource(raw, AbortSignal.timeout(1000));
      assert.deepEqual(Buffer.from(await result.arrayBuffer()), png);
      assert.equal(lookup.mock.callCount(), 1);
      assert.deepEqual(lookup.mock.calls[0].arguments, ["new-region.storage.example", { all: true, verbatim: true }]);
      const opts = request.mock.calls[0].arguments[1];
      assert.equal(opts.family, record.family);
      assert.equal(opts.agent, false);
      assert.equal(opts.servername, "new-region.storage.example");
      assert.equal(opts.headers["Accept-Encoding"], "identity");
      opts.lookup(opts.servername, {}, (err, ip, family) => {
        assert.equal(err, null);
        assert.equal(ip, record.address);
        assert.equal(family, record.family);
      });
      opts.lookup(opts.servername, { all: true }, (err, records) => {
        assert.equal(err, null);
        assert.deepEqual(records, [record]);
      });
      assert.equal(lookup.mock.callCount(), 1);
    });
  }
});

test("private networks, literal addresses, credentials, fragments, nonstandard ports and insecure schemes are refused", async (t) => {
  let answers = [];
  const { lookup, request } = stubDownload(t, { resolve: async () => answers });
  const fetchImpl = () => assert.fail("Unexpected storage request");
  for (const url of ["https://127.0.0.1/image", "https://[::1]/image", "https://files.example:443/file#part",
    "https://files.example:8443/image", "https://owner@files.example/image", "http://files.example/image", "https://data.local/image", "file:///tmp/image"]) {
    await assert.rejects(importImage(actor, { ...file, download_url: url }, env, { fetchImpl }), matches("untrusted_image_host"));
  }
  assert.equal(lookup.mock.callCount(), 0);
  for (const list of [[], [{ address: "127.0.0.1", family: 4 }], [{ address: "169.254.169.254", family: 4 }],
    [{ address: "::ffff:10.0.0.1", family: 6 }], [{ address: "fc00::1", family: 6 }],
    [{ address: "8.8.8.8", family: 4 }, { address: "192.168.1.1", family: 4 }]]) {
    answers = list;
    await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("untrusted_image_host"));
  }
  assert.equal(request.mock.callCount(), 0);
  await assert.rejects(importImage({ ...actor, clientId: null }, file, env, { fetchImpl }), matches("forbidden"));
});

test("a stalled DNS lookup respects the deadline before opening a socket", async (t) => {
  let finish;
  const { request } = stubDownload(t, { resolve: () => new Promise(resolve => { finish = resolve; }) });
  const controller = new AbortController();
  const action = openImageSource(file.download_url, controller.signal);
  controller.abort();
  await assert.rejects(action, matches("image_unavailable"));
  finish([{ address: "8.8.8.8", family: 4 }]);
  assert.equal(request.mock.callCount(), 0);
});

test("redirects are never followed, signed locations stay private and compressed transfers are refused", async (t) => {
  const redirect = new Response(null, { status: 302, headers: { location: "https://files.example/new?token=secret" } });
  let source = redirect;
  const { lookup, request } = stubDownload(t, { respond: () => source });
  const fetchImpl = () => assert.fail("Unexpected storage request");
  await assert.rejects(importImage(actor, file, env, { fetchImpl }), e => e.code === "image_unavailable" && !e.message.includes("token=secret"));
  assert.equal(request.mock.callCount(), 1);
  assert.equal(lookup.mock.callCount(), 1);
  source = new Response(png, { headers: { "content-encoding": "gzip" } });
  await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("image_unavailable"));
});

test("an upstream streamed body or declared size over 4 MiB is rejected", async (t) => {
  let response;
  stubDownload(t, { respond: () => response });
  const fetchImpl = () => assert.fail("Unexpected storage request");
  response = new Response(new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(4 * 1024 * 1024));
      controller.enqueue(new Uint8Array([0]));
      controller.close();
    },
  }));
  await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("image_too_large"));
  response = new Response(null, { headers: { "content-length": "4194305" } });
  await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("image_too_large"));
});

test("HTML, SVG and conflicting MIME declarations cannot become attachments", async (t) => {
  let response;
  stubDownload(t, { respond: () => response });
  const fetchImpl = () => assert.fail("Unexpected storage request");
  for (const item of [new Response("<svg>"), new Response("<html>"), new Response(png, { headers: { "content-type": "image/jpeg" } })]) {
    response = item;
    await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("invalid_image"));
  }
  response = source();
  await assert.rejects(importImage(actor, { ...file, mime_type: "image/webp" }, env, { fetchImpl }), matches("invalid_image"));
});

test("storage conflict unrelated to an existing object is reported as failure", async (t) => {
  stubDownload(t);
  const fetchImpl = async () => Response.json({ error: "other_conflict" }, { status: 409 });
  await assert.rejects(importImage(actor, file, env, { fetchImpl }), matches("image_unavailable"));
});

test("private image route authenticates mobile session, verifies content and returns a private binary response", async () => {
  const fetchImpl = async (url, options) => {
    assert.equal(url.origin, env.SUPABASE_URL);
    assert.equal(url.pathname, objectPath.replace("/object/", "/object/authenticated/"));
    assert.equal(options.headers.Authorization, "Bearer phone-token");
    assert.equal(options.redirect, "error");
    return source();
  };
  const ok = await serveImage(phoneRequest(), services, env, { fetchImpl });
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.get("content-type"), "image/png");
  assert.equal(ok.headers.get("cache-control"), "private, no-store");
  assert.deepEqual(Buffer.from(await ok.arrayBuffer()), png);

  const never = () => assert.fail("Should not contact storage.");
  assert.equal((await serveImage(new Request(served), services, env, { fetchImpl: never })).status, 401);
  assert.equal((await serveImage(phoneRequest(), { auth: { authenticate: async () => actor } }, env, { fetchImpl: never })).status, 403);
  assert.equal((await serveImage(new Request(served, { method: "DELETE" }), services, env, { fetchImpl: never })).status, 405);
  const modified = Buffer.from(png);
  modified[25] ^= 1;
  const mismatch = await serveImage(phoneRequest(), services, env, { fetchImpl: async () => new Response(modified) });
  assert.equal(mismatch.status, 502);
});

test("keyed MCP imports a private image that the app key can retrieve", async t => {
  stubDownload(t);
  const { handleRequest } = await import("../server/app.mjs");
  const config = { ...env, APP_API_KEY: "cm_app_" + "A".repeat(43), MCP_SECRET: "cm_mcp_" + "B".repeat(43), MCP_CLIENT_ID: undefined };
  const owner = { ...actor, clientId: null };
  const dependencies = { auth: { authenticateOwner: async () => owner } };
  t.mock.method(globalThis, "fetch", async (target, init) => {
    assert.equal(target.origin, env.SUPABASE_URL);
    assert.equal(init.headers.Authorization, "Bearer " + owner.token);
    if (init.method === "POST") {
      assert.equal(target.pathname, objectPath);
      assert.deepEqual(init.body, png);
      return Response.json({});
    }
    assert.equal(target.pathname, objectPath.replace("/object/", "/object/authenticated/"));
    return source();
  });
  const send = (path, init) => handleRequest(new Request(path, init), dependencies, config);
  const upload = await send(env.PUBLIC_BASE_URL + "/api/mcp/" + config.MCP_SECRET + "/mcp", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "import_image", arguments: { file } } }),
  });
  const imported = (await upload.json()).result.structuredContent;
  assert.equal(imported.image_url, served);
  const image = await send(imported.image_url, { headers: { Authorization: "Bearer " + config.APP_API_KEY } });
  assert.equal(image.status, 200);
  assert.deepEqual(Buffer.from(await image.arrayBuffer()), png);
});

test("a ChatGPT file tool call, draft write, mobile inbox and signed binary fetch use the same private URL", async (t) => {
  stubDownload(t);
  const { handleRequest } = await import("../server/app.mjs");
  const claims = {
    client_id: actor.clientId, sub: actor.id, iss: env.SUPABASE_URL + "/auth/v1",
    aud: env.PUBLIC_BASE_URL + "/mcp", exp: Math.floor(Date.now() / 1000) + 3600,
  };
  const mcpToken = ["test", Buffer.from(JSON.stringify(claims)).toString("base64url"), "test"].join(".");
  let storedBytes, draft;
  const services = {
    auth: { authenticate: async token => {
      assert.ok(token === mcpToken || token === "phone-token");
      return { ...actor, token, clientId: token === mcpToken ? actor.clientId : null };
    } },
    store: {
      createDraft: async (_actor, input) => (draft = { ...input, status: "ready" }),
      listDrafts: async () => [draft],
    },
  };
  t.mock.method(globalThis, "fetch", async (target, init) => {
    const url = new URL(target);
    assert.equal(url.origin, env.SUPABASE_URL);
    if (init.method === "POST") {
      assert.equal(init.headers.Authorization, "Bearer " + mcpToken);
      storedBytes = Buffer.from(init.body);
      return Response.json({});
    }
    assert.equal(init.headers.Authorization, "Bearer phone-token");
    return new Response(storedBytes, { headers: { "content-type": "image/png" } });
  });
  const run = async (name, args) => {
    const request = new Request(env.PUBLIC_BASE_URL + "/mcp", {
      method: "POST", headers: { "content-type": "application/json", authorization: "Bearer " + mcpToken,
        "mcp-protocol-version": "2025-11-25", accept: "application/json, text/event-stream" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
    });
    const response = await handleRequest(request, services, env);
    assert.equal(response.status, 200);
    const { result } = await response.json();
    assert.notEqual(result.isError, true, JSON.stringify(result));
    return result.structuredContent;
  };
  const image = await run("import_image", { file });
  await run("create_draft", { profile_id: actor.id, title: "Workspace test", body: "Artwork", image_url: image.image_url, request_id: "image/fixture" });
  const inbox = await handleRequest(new Request(env.PUBLIC_BASE_URL + "/api/drafts", { headers: { Authorization: "Bearer phone-token" } }), services, env);
  const { drafts } = await inbox.json();
  assert.equal(drafts[0].image_url, served);
  const downloaded = await handleRequest(new Request(drafts[0].image_url, { headers: { Authorization: "Bearer phone-token" } }), services, env);
  assert.equal(downloaded.status, 200);
  assert.deepEqual(Buffer.from(await downloaded.arrayBuffer()), png);
});
