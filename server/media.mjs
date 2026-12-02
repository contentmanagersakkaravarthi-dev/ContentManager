import { createHash } from "node:crypto";
import { openImageSource } from "./media-source.mjs";
import { AppError, uuid } from "./domain.mjs";
import { authenticateMobile } from "./access.mjs";

const maxBytes = 4 * 1024 * 1024;
const bucket = "content-manager-images";
const mimeTypes = ["image/png", "image/jpeg", "image/webp"];
const invalidImage = () => new AppError(415, "invalid_image", "Use a PNG, JPEG or WebP image with a matching file type.");
const tooLarge = () => new AppError(413, "image_too_large", "Choose an image of 4 MiB or less.");
const unavailable = () => new AppError(502, "image_unavailable", "The image could not be transferred. Retry with a current file attachment.");
const digest = bytes => createHash("sha256").update(bytes).digest("hex");

async function boundedBytes(response) {
  if (Number(response.headers.get("content-length")) > maxBytes) {
    await response.body?.cancel();
    throw tooLarge();
  }
  const reader = response.body?.getReader();
  if (!reader) throw invalidImage();
  const chunks = [];
  let size = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel();
      throw tooLarge();
    }
    chunks.push(value);
  }
  return Buffer.concat(chunks, size);
}

function identify(bytes, ...types) {
  let mime;
  if (bytes.length >= 45 && bytes.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex")) &&
      bytes.readUInt32BE(8) === 13 && bytes.toString("ascii", 12, 16) === "IHDR" &&
      bytes.toString("ascii", bytes.length - 8, bytes.length - 4) === "IEND") mime = "image/png";
  else if (bytes.length >= 12 && bytes.readUInt16BE(0) === 0xffd8 && bytes[2] === 255 &&
      bytes.readUInt16BE(bytes.length - 2) === 0xffd9) mime = "image/jpeg";
  else if (bytes.length >= 24 && bytes.toString("ascii", 0, 4) === "RIFF" && bytes.readUInt32LE(4) + 8 === bytes.length &&
      bytes.toString("ascii", 8, 12) === "WEBP" && ["VP8 ", "VP8L", "VP8X"].includes(bytes.toString("ascii", 12, 16))) mime = "image/webp";
  if (!mime || types.some(type => type && ![mime, "application/octet-stream", "binary/octet-stream"].includes(type.split(";")[0].trim().toLowerCase()))) throw invalidImage();
  return mime;
}

async function fetchImage(file) {
  if (!file || typeof file.file_id !== "string" || !file.file_id.trim() || file.file_id.length > 512 ||
      (file.mime_type != null && typeof file.mime_type !== "string")) {
    throw new AppError(400, "invalid_file", "Attach an image using ChatGPT's file picker.");
  }
  const response = await openImageSource(file.download_url, AbortSignal.timeout(15000));
  const bytes = await boundedBytes(response);
  return { bytes, mime: identify(bytes, file.mime_type, response.headers.get("content-type")) };
}

function objectUrl(actor, hash, env, { read = false } = {}) {
  const endpoint = new URL(env.SUPABASE_URL);
  const local = endpoint.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(endpoint.hostname);
  if ((!local && endpoint.protocol !== "https:") || endpoint.username || endpoint.password || !env.SUPABASE_ANON_KEY) {
    throw new AppError(503, "not_configured", "Image storage is not configured.");
  }
  return new URL("/storage/v1/object/" + (read ? "authenticated/" : "") + bucket + "/" + uuid(actor.id) + "/" + hash, endpoint);
}

function storageHeaders(actor, env) {
  return { apikey: env.SUPABASE_ANON_KEY, Authorization: "Bearer " + actor.token };
}

async function duplicate(response) {
  if (![400, 409].includes(response.status)) return false;
  const data = await response.json().catch(() => ({}));
  return ["ResourceAlreadyExists", "KeyAlreadyExists", "Duplicate"].includes(data.code ?? data.error) ||
    /^the resource already exists\.?$|^asset already exists\.?$/i.test(data.message ?? "");
}

export async function importImage(actor, file, env, { fetchImpl = fetch } = {}) {
  if (actor?.access !== "keyed-mcp" && (!actor?.clientId || actor.clientId !== env.MCP_CLIENT_ID)) {
    throw new AppError(403, "forbidden", "A connected Content Manager client is required.");
  }
  try {
    const base = new URL(env.PUBLIC_BASE_URL);
    if (base.protocol !== "https:" || base.username || base.password) throw new AppError(503, "not_configured", "Set the production HTTPS URL for image imports.");
    const { bytes, mime } = await fetchImage(file);
    const hash = digest(bytes);
    const response = await fetchImpl(objectUrl(actor, hash, env), {
      method: "POST", redirect: "error", signal: AbortSignal.timeout(15000), body: bytes,
      headers: { ...storageHeaders(actor, env), "Content-Type": mime, "x-upsert": "false" },
    });
    if (!response.ok && !await duplicate(response)) throw unavailable();
    return { image_url: new URL("/api/images/" + hash, base).href, sha256: hash, mime_type: mime, byte_length: bytes.length };
  } catch (error) {
    throw error instanceof AppError ? error : unavailable();
  }
}

export async function serveImage(request, services, env, { fetchImpl = fetch } = {}) {
  const headers = { "Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff" };
  try {
    const hash = /^\/api\/images\/([a-f0-9]{64})$/.exec(new URL(request.url).pathname)?.[1];
    if (!hash) throw new AppError(404, "not_found", "Image not found.");
    if (request.method !== "GET") {
      return new Response(null, { status: 405, headers: { ...headers, Allow: "GET" } });
    }
    const token = /^Bearer ([^\s,]+)$/i.exec(request.headers.get("Authorization") || "")?.[1];
    if (!token) throw new AppError(401, "unauthorized", "Connect Content Manager to view this image.");
    const actor = await authenticateMobile(services.auth, token, env);
    const upstream = await fetchImpl(objectUrl(actor, hash, env, { read: true }), {
      method: "GET", redirect: "error", signal: AbortSignal.timeout(15000), headers: storageHeaders(actor, env),
    });
    if (!upstream.ok) {
      await upstream.body?.cancel();
      if ([400, 404].includes(upstream.status)) throw new AppError(404, "not_found", "Image not found.");
      throw unavailable();
    }
    const bytes = await boundedBytes(upstream);
    const mime = identify(bytes, upstream.headers.get("content-type"));
    if (digest(bytes) !== hash) throw unavailable();
    return new Response(bytes, { headers: { ...headers, "Content-Type": mime, "Content-Length": String(bytes.length) } });
  } catch (error) {
    const safe = error instanceof AppError ? error : unavailable();
    return Response.json({ error: { code: safe.code, message: safe.message } }, { status: safe.status, headers });
  }
}
