import { handleKeyedMcp, handleMcp } from "./mcp.mjs";
import { handleRest } from "./rest.mjs";
import { createServices } from "./services.mjs";
import { publicPage } from "./pages.mjs";
import { serveImage } from "./media.mjs";
import { AppError } from "./domain.mjs";
import { matchesMcpKey } from "./access.mjs";
import { readyPushConfigured, sendReadyNotification } from "./apns.mjs";

const mcpPaths = new Set(["/mcp", "/oauth/consent", "/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"]);
let productionServices;

export async function handleRequest(request, services = null, env = process.env, { deferNotification } = {}) {
  const path = new URL(request.url).pathname.replace(/\/$/, "") || "/";
  try {
    if (["/", "/health", "/support", "/privacy"].includes(path)) {
      if (!["GET", "HEAD"].includes(request.method)) return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
      const response = path === "/health"
        ? Response.json({ service: "content-manager", status: "up" }, { headers: { "Cache-Control": "no-store" } })
        : publicPage(path, env);
      return request.method === "HEAD" ? new Response(null, { headers: response.headers }) : response;
    }
    if (!path.startsWith("/api/") && !mcpPaths.has(path)) return new Response("Not found", { status: 404 });
    const keyedMcp = path === "/api/mcp" || path.startsWith("/api/mcp/");
    if (keyedMcp && !matchesMcpKey(/^\/api\/mcp\/([^/]+)\/mcp$/.exec(path)?.[1], env)) {
      return new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store" } });
    }
    const options = readyPushConfigured(env) ? { sendNotification: sendReadyNotification, deferNotification } : undefined;
    const dependencies = services ?? (env === process.env ? (productionServices ??= createServices(env, options)) : createServices(env, options));
    if (keyedMcp) return await handleKeyedMcp(request, dependencies, env);
    if (mcpPaths.has(path)) return await handleMcp(request, dependencies, env);
    if (path.startsWith("/api/images/")) return await serveImage(request, dependencies, env);
    return await handleRest(request, dependencies, env);
  } catch (error) {
    const known = error instanceof AppError;
    return Response.json({ error: {
      code: known ? error.code : "internal_error",
      message: known ? error.message : "Content Manager could not complete the request.",
    }}, { status: known ? error.status : 500, headers: { "Cache-Control":"no-store" } });
  }
}
