import assert from "node:assert/strict";
import test from "node:test";
import { handleRequest } from "../server/app.mjs";

test("a visitor can find the configured support address without exposing the private owner login", async () => {
  const env = { SUPPORT_EMAIL: "help@example.test", OWNER_EMAIL: "private@example.test" };
  for (const path of ["/support", "/privacy"]) {
    const response = await handleRequest(new Request("https://workspace.example.test" + path), null, env);
    assert.equal(response.status, 200);
    const html = await response.text();
    assert.match(html, /mailto:help@example.test/);
    assert.ok(!html.includes(env.OWNER_EMAIL));
  }
});

test("public pages keep the owner login private without a support address", async () => {
  const env = { OWNER_EMAIL: "private-owner@example.test" };
  for (const path of ["/support", "/privacy"]) {
    const response = await handleRequest(new Request("https://workspace.example.test" + path), null, env);
    assert.equal(response.status, 200);
    const html = await response.text();
    assert.ok(!html.includes(env.OWNER_EMAIL));
    assert.doesNotMatch(html, /mailto:/);
    assert.match(html, /your Content Manager administrator/);
    assert.doesNotMatch(html, /workspace|verification email|sign-in codes/i);
  }
});

test("liveness is available before configuration and protected data routes fail closed", async () => {
  const call = path => handleRequest(new Request("https://workspace.example.test" + path), null, {});
  assert.equal((await (await call("/health")).json()).status, "up");
  assert.equal((await call("/api/drafts")).status, 503);
  assert.equal((await call("/unknown")).status, 404);
});
