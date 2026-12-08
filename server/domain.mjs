export class AppError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export function invalid(message) {
  throw new AppError(400, "invalid_input", message);
}

export function object(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) invalid("A JSON object is required.");
  return value;
}

function string(value, field, max, allowEmpty = false) {
  if (typeof value !== "string") invalid(`${field} must be text.`);
  const text = value.trim();
  if ((!allowEmpty && !text) || [...text].length > max || text.includes("\0")) {
    invalid(`${field} must contain ${allowEmpty ? 0 : 1} to ${max} characters.`);
  }
  return text;
}

export function uuid(value, field = "id") {
  if (typeof value !== "string" || !/^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i.test(value)) {
    invalid(`${field} must be a UUID.`);
  }
  return value.toLowerCase();
}

export function emailAddress(value) {
  const email = string(value, "email", 254).toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) invalid("Enter a valid email address.");
  return email;
}

export function statusValue(value) {
  if (!["ready", "shared", "archived"].includes(value)) invalid("Unknown draft status.");
  return value;
}

export function normalizeProfile(input) {
  object(input);
  const platform = string(input.platform, "platform", 32).toLowerCase();
  if (!/^[a-z0-9][a-z0-9_-]*$/.test(platform)) invalid("Invalid platform identifier.");
  return { name: string(input.name, "name", 100), platform, handle: string(input.handle ?? "", "handle", 150, true) };
}

function optionalUrl(value, field) {
  if (value == null) return null;
  const text = string(value, field, 2048);
  let url;
  try { url = new URL(text); } catch { invalid(`${field} must be an HTTPS URL.`); }
  if (url.protocol !== "https:" || !url.hostname || url.username || url.password) {
    invalid(`${field} must be an HTTPS URL without credentials.`);
  }
  return text;
}

export function normalizeDraft(input) {
  object(input);
  return {
    profile_id: uuid(input.profile_id, "profile_id"),
    title: string(input.title, "title", 180),
    body: string(input.body, "body", 15000),
    source_url: optionalUrl(input.source_url, "source_url"),
    image_url: optionalUrl(input.image_url, "image_url"),
    request_id: string(input.request_id, "request_id", 160),
  };
}

export function normalizeList(input = {}) {
  object(input);
  const params = {};
  if (input.profile_id != null) params.profile_id = uuid(input.profile_id, "profile_id");
  if (input.status != null) params.status = statusValue(input.status);
  params.order = input.order ?? "newest";
  if (!["newest", "oldest"].includes(params.order)) invalid("order must be newest or oldest.");
  const raw = input.limit;
  if (raw != null && !/^(?:[1-9]\d?|100)$/.test(String(raw))) invalid("limit must be an integer from 1 to 100.");
  params.limit = Number(raw ?? 50);
  if (input.before != null) {
    const cursor = typeof input.before === "string" && /^[\w-]{1,180}$/.test(input.before)
      ? Buffer.from(input.before, "base64url").toString("utf8")
      : "";
    const match = /^([0-9T:.+Z-]+)~([\da-f-]+)$/i.exec(cursor);
    if (!match || !Number.isFinite(Date.parse(match[1]))) invalid("Invalid draft cursor.");
    params.before = { date: match[1], id: uuid(match[2], "cursor") };
  }
  return params;
}
