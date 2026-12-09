import { draftPage } from "./services.mjs";
import { AppError, invalid, object, statusValue, uuid } from "./domain.mjs";
import { authenticateMobile, matchesAppKey } from "./access.mjs";

function json(value, status = 200, extraHeaders = {}) {
  return Response.json(value, { status, headers: { "Cache-Control": "no-store", ...extraHeaders } });
}

async function input(request) {
  if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get("content-type") ?? "")) {
    throw new AppError(415, "unsupported_media_type", "Send a JSON request body.");
  }
  const limit = 128 * 1024;
  if (Number(request.headers.get("content-length")) > limit) throw new AppError(413, "too_large", "The request is too large.");
  const reader = request.body?.getReader();
  if (!reader) invalid("A JSON request body is required.");
  const chunks = [];
  let total = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > limit) {
      await reader.cancel();
      throw new AppError(413, "too_large", "The request is too large.");
    }
    chunks.push(value);
  }
  try { return object(JSON.parse(Buffer.concat(chunks).toString("utf8"))); }
  catch (error) {
    if (error instanceof AppError) throw error;
    invalid("The request body must be valid JSON.");
  }
}

function token(request) {
  const match = /^Bearer ([^\s,]+)$/i.exec(request.headers.get("authorization") ?? "");
  if (!match) throw new AppError(401, "unauthorized", "Connect Content Manager with your app access key.");
  return match[1];
}

function methods(allowed) {
  return json({ error: { code: "method_not_allowed", message: "This method is unavailable for this endpoint." } }, 405, { Allow: allowed });
}

export async function handleRest(request, { auth, store }, env = process.env) {
  try {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/$/, "");
    if (["/api/auth/start", "/api/auth/verify", "/api/auth/refresh"].includes(path)) {
      if (request.method !== "POST") return methods("POST");
      const data = await input(request);
      if (path === "/api/auth/start") {
        await auth.start(data.email);
        return json({ ok: true });
      }
      return json(path === "/api/auth/verify" ? await auth.verify(data.email, data.code) : await auth.refresh(data.refresh_token));
    }

    const draftPath = /^\/api\/drafts\/([^/]+)$/.exec(path);
    const profileDraftsPath = /^\/api\/profiles\/([^/]+)\/drafts(\/archive)?$/.exec(path);
    const pushDevicePath = /^\/api\/push\/devices\/([^/]+)$/.exec(path);
    const pendingWidget = path === "/api/widget/pending";
    if (path !== "/api/profiles" && path !== "/api/drafts" && !draftPath && !profileDraftsPath && !pushDevicePath && !pendingWidget) {
      throw new AppError(404, "not_found", "Endpoint not found.");
    }
    if (pushDevicePath) {
      if (!matchesAppKey(token(request), env)) {
        throw new AppError(401, "unauthorized", "Connect Content Manager with your app access key.");
      }
      if (!["PUT", "DELETE"].includes(request.method)) return methods("PUT, DELETE");
      const deviceID = uuid(pushDevicePath[1], "device_id");
      const actor = await auth.authenticateOwner();
      if (request.method === "PUT") {
        const data = await input(request);
        await store.registerPushDevice(actor, deviceID, data.token);
      } else {
        await store.removePushDevice(actor, deviceID);
      }
      return json({ ok: true });
    }
    const actor = await authenticateMobile(auth, token(request), env);
    if (pendingWidget) {
      if (request.method !== "GET") return methods("GET");
      return json(await store.pendingWidget(actor));
    }
    if (path === "/api/profiles") {
      if (request.method === "GET") return json({ profiles: await store.listProfiles(actor) });
      if (request.method === "POST") return json({ profile: await store.createProfile(actor, await input(request)) }, 201);
      return methods("GET, POST");
    }
    if (profileDraftsPath) {
      const archive = Boolean(profileDraftsPath[2]);
      const method = archive ? "POST" : "DELETE";
      if (request.method !== method) return methods(method);
      const profileID = uuid(profileDraftsPath[1], "profile_id");
      const count = await store.manageProfileDrafts(actor, profileID, archive ? "archive" : "delete");
      return json({ count });
    }
    if (draftPath) {
      const id = uuid(draftPath[1]);
      if (request.method === "GET") return json({ draft: await store.getDraft(actor, id) });
      if (request.method !== "PATCH") return methods("GET, PATCH");
      const data = await input(request);
      return json({ draft: await store.setDraftStatus(actor, id, statusValue(data.status)) });
    }
    if (request.method !== "GET") return methods("GET");
    const filters = Object.fromEntries(url.searchParams);
    return json(await draftPage(store, actor, filters));
  } catch (error) {
    const known = error instanceof AppError || (Number.isInteger(error?.status) && typeof error?.code === "string" && typeof error?.message === "string");
    return json({ error: known ? { code: error.code, message: error.message } : { code: "internal_error", message: "The request could not be completed." } }, known ? error.status : 500);
  }
}
