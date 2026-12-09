import assert from "node:assert/strict";
import test from "node:test";
import { generateKeyPairSync, verify } from "node:crypto";
import { EventEmitter } from "node:events";
import { createReadyPushSender, readyPushConfigured } from "../server/apns.mjs";

const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
const env = {
  APNS_TEAM_ID: "FIXTURETW0",
  APNS_KEY_ID: "FIXTUREONE",
  APNS_TOPIC: "com.example.contentmanager",
  APNS_PRIVATE_KEY: privateKey.export({ type: "pkcs8", format: "pem" }).replaceAll("\n", "\\n"),
};
const now = 1_800_000_000_000;
const token = "a".repeat(64);
const deviceID = "fe11bfe7-2b75-434d-86b1-2a97f011e332";
const draft = {
  id: "b47aa231-5d37-4f35-b9b1-6e58761586f9",
  profile_id: "8c16f6b9-5d7d-433a-b7ef-75acf6e545bc",
  title: "Private title",
  body: "Private draft text",
  image_url: "https://example.test/private-image",
};

function transport(replyStatus, reason) {
  const requests = [];
  const session = new EventEmitter();
  Object.assign(session, {
    setTimeout() {}, unref() {},
    request(headers) {
      const stream = new EventEmitter();
      stream.setEncoding = () => {};
      stream.end = body => {
        requests.push({ headers, payload: JSON.parse(body) });
        queueMicrotask(() => {
          stream.emit("response", { ":status": replyStatus });
          if (reason) stream.emit("data", JSON.stringify({ reason }));
          stream.emit("end");
          stream.emit("close");
        });
      };
      return stream;
    },
  });
  let connections = 0;
  const send = createReadyPushSender(env, { now: () => now, connectSession(endpoint) {
    assert.equal(endpoint, "https://api.push.apple.com");
    connections++;
    return session;
  } });
  return { send, requests, connections: () => connections };
}

test("sends the profile and draft title with a device-bound deep link and signed Apple provider token", async () => {
  assert.equal(readyPushConfigured(env), true);
  const { send, requests, connections } = transport(200);
  const message = { token, deviceID, draft, profileName: "  AI Trend\nNews  " };
  assert.equal(await send(message), "sent");
  assert.equal(await send(message), "sent");
  assert.equal(connections(), 1);
  const { headers, payload } = requests[0];
  assert.equal(headers[":method"], "POST");
  assert.equal(headers[":path"], "/3/device/" + token);
  assert.equal(headers["apns-topic"], env.APNS_TOPIC);
  assert.equal(headers["apns-push-type"], "alert");
  assert.equal(headers["apns-collapse-id"], draft.id);
  assert.equal(headers.authorization, requests[1].headers.authorization);
  assert.deepEqual(payload, {
    aps: { alert: { title: "New draft in AI Trend News", body: "Private title" }, sound: "default" },
    url: `contentmanager://pending/${draft.profile_id}/${draft.id}`,
    device_id: deviceID,
  });
  const [header, claims, signature] = headers.authorization.slice("bearer ".length).split(".");
  assert.deepEqual(JSON.parse(Buffer.from(header, "base64url")), { alg: "ES256", kid: env.APNS_KEY_ID });
  assert.deepEqual(JSON.parse(Buffer.from(claims, "base64url")), { iss: env.APNS_TEAM_ID, iat: now / 1000 });
  assert.equal(verify("sha256", Buffer.from(header + "." + claims),
    { key: publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url")), true);
});

test("keeps the draft title when the profile name is unavailable and handles blank text", async () => {
  const { send, requests } = transport(200);
  await send({ token, deviceID, draft: { ...draft, title: " How do\nweights change? " } });
  assert.deepEqual(requests[0].payload.aps.alert, {
    title: "New draft ready", body: "How do weights change?",
  });
  await send({ token, deviceID, draft: { ...draft, title: "   " }, profileName: "  " });
  assert.deepEqual(requests[1].payload.aps.alert, {
    title: "New draft ready", body: "Open Content Manager to review it.",
  });
});

test("only prunes tokens Apple explicitly reports as expired or unregistered", async () => {
  const message = { token, deviceID, draft };
  assert.equal(await transport(410, "Unregistered").send(message), "invalid-token");
  assert.equal(await transport(410, "ExpiredToken").send(message), "invalid-token");
  await assert.rejects(transport(400, "BadDeviceToken").send(message), /HTTP 400/);
  await assert.rejects(transport(503, "Shutdown").send(message), /HTTP 503/);
});

test("skips optional configuration and refuses unsafe tokens before connecting to Apple", async () => {
  const skip = createReadyPushSender({}, { connectSession() { assert.fail("No connection expected."); } });
  assert.equal(await skip({ token, deviceID, draft }), "skipped");
  const { connections, send } = transport(200);
  assert.equal(await send({ token: "../bad", deviceID, draft }), "skipped");
  assert.equal(await send({ token, deviceID: "bad", draft }), "skipped");
  assert.equal(connections(), 0);
});
