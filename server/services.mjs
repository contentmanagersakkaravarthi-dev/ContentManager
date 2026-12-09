import { AppError, emailAddress, invalid, normalizeDraft, normalizeList, normalizeProfile, statusValue, uuid } from "./domain.mjs";
import { publishableKey } from "./access.mjs";

const profileFields = "id,name,platform,handle";
const draftFields = "id,profile_id,title,body,source_url,image_url,status,created_at,updated_at";
const denied = () => new AppError(403, "forbidden", "This account does not have access to Content Manager.");
const noDraft = () => new AppError(404, "not_found", "Draft not found.");
const unauthorized = () => new AppError(401, "unauthorized", "The app access key or session is invalid.");

function tokenClaims(token) {
  try {
    const claims = JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8"));
    if (claims && typeof claims === "object" && !Array.isArray(claims)) return claims;
  } catch { /* Malformed credentials are rejected below. */ }
  throw unauthorized();
}

export async function draftPage(store, actor, input = {}) {
  const { limit } = normalizeList(input);
  const rows = await store.listDrafts(actor, input, { lookahead: true });
  if (rows.length <= limit) return { drafts: rows, next_cursor: null };
  const drafts = rows.slice(0, limit);
  const last = drafts.at(-1);
  const next_cursor = Buffer.from(`${last.created_at}~${last.id}`).toString("base64url");
  return { drafts, next_cursor };
}

export function createServices(env, { fetchImpl = globalThis.fetch, sendNotification, deferNotification } = {}) {
  const { SUPABASE_URL: endpoint, SUPABASE_ANON_KEY: key, OWNER_EMAIL: configuredOwner } = env;
  if (!endpoint || !key || !configuredOwner) throw new AppError(503, "not_configured", "Content Manager is not configured.");
  const base = new URL(endpoint);
  if (base.username || base.password || base.search || base.hash ||
      (base.protocol !== "https:" && !(base.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(base.hostname)))) {
    throw new AppError(503, "not_configured", "Invalid data service URL.");
  }
  const owner = emailAddress(configuredOwner);
  let ownerSession;
  let ownerSignIn;

  async function call(path, { method = "GET", token, body, headers = {}, authRequest = false, timeoutMs = 12000 } = {}) {
    let res;
    try {
      res = await fetchImpl(new URL(path, base), {
        method, redirect: "error", signal: AbortSignal.timeout(timeoutMs),
        headers: {
          apikey: key, Accept: "application/json",
          ...(token && { Authorization: `Bearer ${token}` }),
          ...(body !== undefined && { "Content-Type": "application/json" }), ...headers,
        },
        ...(body !== undefined && { body: JSON.stringify(body) }),
      });
    } catch {
      throw new AppError(503, "service_unavailable", "The data service is unavailable. Try again.");
    }
    if (res.ok) {
      if (res.status === 204) return null;
      const text = await res.text();
      return text ? JSON.parse(text) : null;
    }
    let detail = {};
    try { detail = await res.json(); } catch { /* Some upstream errors are plain text. */ }
    if (res.status === 429) throw new AppError(429, "rate_limited", "Too many requests. Please try again later.");
    if (res.status === 401 || (authRequest && [400, 403, 422].includes(res.status))) {
      throw unauthorized();
    }
    if (res.status === 403 || detail.code === "42501") throw denied();
    if (detail.code === "23503") throw new AppError(404, "not_found", "Profile not found.");
    if (detail.code === "23505") throw new AppError(409, "conflict", "A conflicting item already exists.");
    if (["23514", "22P02", "22001"].includes(detail.code)) invalid("The item contains an invalid field.");
    throw new AppError(503, "service_unavailable", "The data service could not complete this request.");
  }

  function checkOwner(user, token, claims) {
    if (!user?.id || typeof user.email !== "string" || user.email.toLowerCase() !== owner) throw denied();
    claims ??= tokenClaims(token);
    return { id: uuid(user.id), email: owner, token, clientId: claims.client_id ?? null };
  }

  function session(data) {
    if (!data?.access_token || !data?.refresh_token || !Number.isFinite(data.expires_in)) {
      throw new AppError(503, "invalid_session", "The data service returned an incomplete session.");
    }
    checkOwner(data.user, data.access_token);
    return { access_token: data.access_token, refresh_token: data.refresh_token, expires_in: data.expires_in };
  }

  async function signInOwner() {
    const password = env.CONTENT_OWNER_PASSWORD;
    if (!publishableKey(key) || typeof password !== "string" || password.length < 32 ||
        password === env.APP_API_KEY || password === env.MCP_SECRET) {
      throw new AppError(503, "not_configured", "Key access is not configured.");
    }
    try {
      const data = await call("/auth/v1/token?grant_type=password", {
        method: "POST", body: { email: owner, password }, authRequest: true,
      });
      const token = data?.access_token;
      const claims = tokenClaims(token);
      const actor = checkOwner(data.user, token, claims);
      if (claims.sub !== actor.id || claims.role !== "authenticated" || claims.aud !== "authenticated" ||
          claims.iss !== new URL("/auth/v1", base).href || actor.clientId !== null ||
          !Array.isArray(claims.amr) || !claims.amr.some(entry => entry?.method === "password") ||
          !Number.isFinite(claims.exp) || claims.exp * 1000 <= Date.now()) throw unauthorized();
      ownerSession = { actor, expiresAt: claims.exp * 1000 };
      return actor;
    } catch {
      throw new AppError(503, "service_unavailable", "Content Manager could not connect to its data service. Try again.");
    }
  }

  const auth = {
    async authenticate(token) {
      if (typeof token !== "string" || token.length > 16384 || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(token)) throw unauthorized();
      return checkOwner(await call("/auth/v1/user", { token, authRequest: true }), token);
    },
    async authenticateOwner() {
      if (ownerSession?.expiresAt > Date.now() + 30_000) return ownerSession.actor;
      ownerSignIn ??= signInOwner().finally(() => { ownerSignIn = undefined; });
      return ownerSignIn;
    },
    async start(value) {
      const email = emailAddress(value);
      if (email !== owner) return; // Give all valid email addresses the same acknowledgement.
      await call("/auth/v1/otp", { method: "POST", body: { email, create_user: false }, authRequest: true });
    },
    async verify(value, code) {
      const email = emailAddress(value);
      if (typeof code !== "string" || !/^\d{6,10}$/.test(code)) invalid("Enter the verification code from your email.");
      if (email !== owner) throw new AppError(401, "unauthorized", "The session or verification code is invalid or expired.");
      return session(await call("/auth/v1/verify", { method: "POST", body: { email, token: code, type: "email" }, authRequest: true }));
    },
    async refresh(refresh_token) {
      if (typeof refresh_token !== "string" || !refresh_token || refresh_token.length > 8192) invalid("Invalid refresh token.");
      return session(await call("/auth/v1/token?grant_type=refresh_token", { method: "POST", body: { refresh_token }, authRequest: true }));
    },
  };

  function table(actor, name, params, options = {}) {
    return call(`/rest/v1/${name}?${new URLSearchParams(params)}`, { ...options, token: actor.token });
  }

  function removePushDevice(actor, deviceID, revision = null) {
    return call("/rest/v1/rpc/cm_remove_push_device", {
      method: "POST", token: actor.token, timeoutMs: 2500,
      body: { target_device_id: uuid(deviceID, "device_id"), expected_revision: revision },
    });
  }

  async function deliverReadyNotification(draft) {
    try {
      const actor = await auth.authenticateOwner();
      const devices = await call("/rest/v1/rpc/cm_push_targets", { token: actor.token, timeoutMs: 2500 });
      if (!devices.length) return;
      const profiles = await table(actor, "profiles", {
        select: "name", id: `eq.${draft.profile_id}`, owner_id: `eq.${actor.id}`,
      }, { timeoutMs: 2500 }).catch(() => []);
      const profileName = profiles?.[0]?.name;
      for (let offset = 0; offset < devices.length; offset += 4) {
        await Promise.allSettled(devices.slice(offset, offset + 4).map(async device => {
          const outcome = await sendNotification({ token: device.token, deviceID: device.device_id, draft, env, profileName });
          if (outcome === "invalid-token" && device.revision) {
            await removePushDevice(actor, device.device_id, device.revision);
          }
        }));
      }
    } catch { /* Device delivery is best effort after the draft has been saved. */ }
  }

  const store = {
    listProfiles(actor) {
      return table(actor, "profiles", { select: profileFields, order: "created_at.asc,id.asc" });
    },
    pendingWidget(actor) {
      return call("/rest/v1/rpc/cm_widget_pending", { token: actor.token });
    },
    async registerPushDevice(actor, deviceID, deviceToken) {
      if (typeof deviceToken !== "string" || deviceToken.length < 2 || deviceToken.length > 512 ||
          deviceToken.length % 2 !== 0 || /[^a-f\d]/i.test(deviceToken)) {
        invalid("Enter a valid push device token.");
      }
      if (!sendNotification) throw new AppError(503, "not_configured", "Draft notifications are unavailable.");
      await call("/rest/v1/rpc/cm_register_push_device", {
        method: "POST", token: actor.token,
        body: { target_device_id: uuid(deviceID, "device_id"), device_token: deviceToken.toLowerCase() },
      });
    },
    removePushDevice,
    async createProfile(actor, input) {
      const data = normalizeProfile(input);
      const rows = await table(actor, "profiles", { select: profileFields, on_conflict: "owner_id,platform,handle" }, {
        method: "POST", body: data, headers: { Prefer: "resolution=ignore-duplicates,return=representation" },
      });
      if (rows[0]) return rows[0];
      const [existing] = await table(actor, "profiles", {
        select: profileFields, platform: `eq.${data.platform}`, handle: `eq.${data.handle}`,
      });
      if (existing?.name === data.name) return existing;
      throw new AppError(409, "profile_conflict", "This platform and handle already belong to a different profile.");
    },
    async createDraft(actor, input) {
      const data = normalizeDraft(input);
      const rows = await table(actor, "drafts", { select: draftFields, on_conflict: "owner_id,request_id" }, {
        method: "POST", body: data, headers: { Prefer: "resolution=ignore-duplicates,return=representation" },
      });
      if (rows[0]) {
        const draft = rows[0];
        if (draft.status === "ready" && sendNotification) {
          const deliver = () => deliverReadyNotification(draft);
          if (deferNotification) {
            try { deferNotification(deliver); } catch { /* The draft has already been saved. */ }
          } else await deliver();
        }
        return draft;
      }
      const [existing] = await table(actor, "drafts", { select: draftFields, request_id: `eq.${data.request_id}` });
      const fields = ["profile_id", "title", "body", "source_url", "image_url"];
      if (existing && fields.every(field => existing[field] === data[field])) return existing;
      throw new AppError(409, "request_conflict", "This request_id was already used for different content.");
    },
    listDrafts(actor, input = {}, { lookahead = false } = {}) {
      const { profile_id, status, before, limit, order } = normalizeList(input);
      const direction = order === "oldest" ? "asc" : "desc";
      const params = { select: draftFields, order: `created_at.${direction},id.${direction}`, limit: limit + Number(lookahead) };
      if (profile_id) params.profile_id = `eq.${profile_id}`;
      if (status) params.status = `eq.${status}`;
      if (before) {
        const comparison = order === "oldest" ? "gt" : "lt";
        params.or = `(created_at.${comparison}.${before.date},and(created_at.eq.${before.date},id.${comparison}.${before.id}))`;
      }
      return table(actor, "drafts", params);
    },
    async getDraft(actor, id) {
      const [row] = await table(actor, "drafts", { select: draftFields, id: `eq.${uuid(id)}` });
      if (!row) throw noDraft();
      return row;
    },
    async setDraftStatus(actor, id, status) {
      const [row] = await table(actor, "drafts", { select: draftFields, id: `eq.${uuid(id)}` }, {
        method: "PATCH", body: { status: statusValue(status) }, headers: { Prefer: "return=representation" },
      });
      if (!row) throw noDraft();
      return row;
    },
    async manageProfileDrafts(actor, profileID, operation) {
      const count = await call("/rest/v1/rpc/cm_manage_profile_drafts", {
        method: "POST", token: actor.token, body: { target_profile_id: uuid(profileID, "profile_id"), operation },
      });
      if (count === null) throw new AppError(404, "not_found", "Profile not found.");
      if (!Number.isSafeInteger(count) || count < 0) {
        throw new AppError(503, "service_unavailable", "The data service returned an invalid draft count.");
      }
      return count;
    },
  };
  return { auth, store };
}
