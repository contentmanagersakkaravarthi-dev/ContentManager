import { createPrivateKey, sign } from "node:crypto";
import { connect, constants, sensitiveHeaders } from "node:http2";

const productionEndpoint = "https://api.push.apple.com";
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const deviceToken = /^(?:[0-9a-f]{2}){1,256}$/i;
const providers = new WeakMap();
const requestTimeout = 4_000;

export function readyPushConfigured(env) {
  return /^[A-Z0-9]{10}$/.test(env.APNS_TEAM_ID ?? "") &&
    /^[A-Z0-9]{10}$/.test(env.APNS_KEY_ID ?? "") &&
    /^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(env.APNS_TOPIC ?? "") &&
    Boolean(env.APNS_PRIVATE_KEY?.trim());
}

function encode(value) {
  return Buffer.from(JSON.stringify(value)).toString("base64url");
}

function alertText(value) {
  return typeof value === "string" ? value.replace(/\s+/gu, " ").trim() : "";
}

export function createReadyPushSender(env, { connectSession = connect, now = Date.now } = {}) {
  if (!readyPushConfigured(env)) return async () => "skipped";

  const key = createPrivateKey(env.APNS_PRIVATE_KEY.trim().replaceAll("\\n", "\n"));
  if (key.asymmetricKeyType !== "ec" || key.asymmetricKeyDetails?.namedCurve !== "prime256v1") {
    throw new Error("Apple push notifications require a P-256 signing key.");
  }
  const topic = env.APNS_TOPIC;
  const jwtHeader = encode({ alg: "ES256", kid: env.APNS_KEY_ID });
  const issuer = env.APNS_TEAM_ID;
  let providerToken, issuedAt, connection;

  function jwt(seconds) {
    if (providerToken && seconds >= issuedAt && seconds - issuedAt < 45 * 60) return providerToken;
    const input = jwtHeader + "." + encode({ iss: issuer, iat: seconds });
    const signature = sign("sha256", Buffer.from(input), { key, dsaEncoding: "ieee-p1363" });
    providerToken = input + "." + signature.toString("base64url");
    issuedAt = seconds;
    return providerToken;
  }

  function session() {
    if (connection && !connection.closed && !connection.destroyed) return connection;
    const next = connectSession(productionEndpoint);
    const clear = () => { if (connection === next) connection = undefined; };
    next.on("error", clear);
    next.once("close", clear);
    next.once("goaway", clear);
    next.setTimeout(30_000, () => next.close());
    next.unref();
    connection = next;
    return next;
  }

  return async ({ token, deviceID, draft, profileName }) => {
    if (!deviceToken.test(token) || !uuid.test(deviceID) ||
        !uuid.test(draft?.id) || !uuid.test(draft?.profile_id)) return "skipped";
    const seconds = Math.floor(now() / 1000);
    const profile = alertText(profileName);
    const payload = {
      aps: {
        alert: {
          title: profile ? `New draft in ${profile}` : "New draft ready",
          body: alertText(draft.title) || "Open Content Manager to review it.",
        },
        sound: "default",
      },
      url: `contentmanager://pending/${draft.profile_id}/${draft.id}`,
      device_id: deviceID,
    };
    const request = session().request({
      ":method": "POST",
      ":path": "/3/device/" + token,
      authorization: "bearer " + jwt(seconds),
      "content-type": "application/json",
      "apns-topic": topic,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": String(seconds + 3600),
      "apns-collapse-id": draft.id,
      [sensitiveHeaders]: ["authorization"],
    });
    const { status, reason } = await responseFor(request, payload);
    if (status === 200) return "sent";
    if (status === 410 && ["ExpiredToken", "Unregistered"].includes(reason)) return "invalid-token";
    throw new Error(`Apple rejected the push notification (HTTP ${status || "unknown"}).`);
  };
}

function responseFor(request, payload) {
  return new Promise((resolve, reject) => {
    let status;
    let body = "";
    const timer = setTimeout(() => {
      reject(new Error("The Apple push request timed out."));
      request.close(constants.NGHTTP2_CANCEL);
    }, requestTimeout);
    const fail = () => {
      clearTimeout(timer);
      reject(new Error("Could not complete the Apple push request."));
    };
    request.once("error", fail);
    request.once("close", fail);
    request.once("response", headers => { status = headers[":status"]; });
    request.setEncoding("utf8");
    request.on("data", chunk => { if (body.length < 4096) body += chunk.slice(0, 4096 - body.length); });
    request.once("end", () => {
      clearTimeout(timer);
      let reason;
      try { if (body) reason = JSON.parse(body).reason; } catch { /* Treat invalid replies as generic errors. */ }
      resolve({ status, reason });
    });
    request.end(JSON.stringify(payload));
  });
}

export async function sendReadyNotification({ env, ...notification }) {
  let sender = providers.get(env);
  if (!sender) {
    sender = createReadyPushSender(env);
    providers.set(env, sender);
  }
  return sender(notification);
}
