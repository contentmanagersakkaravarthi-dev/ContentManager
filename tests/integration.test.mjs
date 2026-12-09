import { transportForTest } from "./http-transport.mjs";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { spawnSync } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { handleRequest } from "../server/app.mjs";
import { config, runKeyWorkflow, runWorkflow, samplePost, supabaseFixture } from "./workflow-fixture.mjs";

test("MCP creates one durable draft, iPhone OTP reads it, and only an explicit status update marks it shared", async (t) => {
  const fixture = supabaseFixture();
  const inboxJSON = await runWorkflow((path, init) => handleRequest(new Request(config.PUBLIC_BASE_URL + path, init), fixture.services, config), fixture);
  await t.test("the native Swift model decodes the API's JSON and builds the X and system share payloads", async (t) => {
    if (spawnSync("swiftc", ["--version"]).error?.code === "ENOENT") {
      t.skip("Swift compiler unavailable on this host");
      return;
    }
    const temp = await mkdtemp(join(tmpdir(), "content-manager-swift-"));
    t.after(() => rm(temp, { recursive: true, force: true }));
    const executable = join(temp, "share-contract");
    const model = fileURLToPath(new URL("../ios/ContentManager/DraftModels.swift", import.meta.url));
    const consumer = fileURLToPath(new URL("./share-contract.swift", import.meta.url));
    const build = spawnSync("swiftc", ["-module-cache-path", join(temp, "modules"), model, consumer, "-o", executable], { encoding: "utf8" });
    assert.equal(build.status, 0, build.stderr);
    const run = spawnSync(executable, [], { input: inboxJSON, encoding: "utf8" });
    assert.equal(run.status, 0, run.stderr);
    const share = JSON.parse(run.stdout);
    const intent = new URL(share.composer);
    assert.equal(intent.origin, "https://x.com");
    assert.equal(intent.pathname, "/intent/tweet");
    assert.equal(intent.searchParams.get("text"), samplePost.body);
    assert.equal(intent.searchParams.get("url"), samplePost.source_url);
    assert.equal(share.text, samplePost.body + "\n\n" + samplePost.source_url);
    assert.equal(share.image, samplePost.image_url);
  });
});

test("the workflow crosses an HTTP socket using the MCP and mobile endpoints", async (t) => {
  const fixture = supabaseFixture();
  const server = createServer(async (incoming, outgoing) => {
    try {
      const buffers = [];
      for await (const chunk of incoming) buffers.push(chunk);
      const request = new Request(new URL(incoming.url, config.PUBLIC_BASE_URL), {
        method: incoming.method, headers: incoming.headers,
        ...(buffers.length > 0 && { body: Buffer.concat(buffers) }),
      });
      const response = await handleRequest(request, fixture.services, config);
      outgoing.writeHead(response.status, Object.fromEntries(response.headers));
      outgoing.end(Buffer.from(await response.arrayBuffer()));
    } catch (error) {
      outgoing.writeHead(500);
      outgoing.end(String(error));
    }
  });
  await runWorkflow(await transportForTest(server, t), fixture);
});

test("iPhone and private MCP keys share owner data without email or MCP OAuth configuration", async () => {
  const fixture = supabaseFixture();
  const env = { ...config, MCP_CLIENT_ID: undefined };
  await runKeyWorkflow((path, init) => handleRequest(new Request(config.PUBLIC_BASE_URL + path, init), fixture.services, env), fixture);
});
