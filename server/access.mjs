import { createHash, timingSafeEqual } from "node:crypto";
import { AppError } from "./domain.mjs";

const appKey = /^cm_app_[A-Za-z0-9_-]{43}$/;
const mcpKey = /^cm_mcp_[A-Za-z0-9_-]{43}$/;

function matches(presented, expected, format) {
  if (typeof presented !== "string" || typeof expected !== "string" ||
      !format.test(presented) || !format.test(expected)) return false;
  const digest = value => createHash("sha256").update(value).digest();
  return timingSafeEqual(digest(presented), digest(expected));
}

export function matchesMcpKey(presented, env) {
  return matches(presented, env.MCP_SECRET, mcpKey);
}

export function matchesAppKey(presented, env) {
  return matches(presented, env.APP_API_KEY, appKey);
}

export function publishableKey(value) {
  if (typeof value !== "string") return false;
  if (value.startsWith("sb_publishable_")) return true;
  try {
    const parts = value.split(".");
    return parts.length === 3 && JSON.parse(Buffer.from(parts[1], "base64url").toString()).role === "anon";
  } catch {
    return false;
  }
}

export async function authenticateMobile(auth, token, env) {
  if (matchesAppKey(token, env)) return auth.authenticateOwner();
  const actor = await auth.authenticate(token);
  if (actor.clientId != null) throw new AppError(403, "forbidden", "This endpoint is reserved for the iPhone app.");
  return actor;
}
