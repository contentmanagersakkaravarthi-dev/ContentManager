import { handleMcp } from "./mcp.mjs";
import { handleRest } from "./rest.mjs";
import { createServices } from "./services.mjs";
import { publicPage } from "./pages.mjs";
import { serveImage } from "./media.mjs";
import { AppError } from "./domain.mjs";

const mcpPaths = new Set(["/mcp", "/oauth/consent", "/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"]);

export async function handleRequest(request, services = null, env = process.env) {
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
    const dependencies = services ?? createServices(env);
    if (mcpPaths.has(path)) return await handleMcp(request, dependencies, env);
    if (path.startsWith("/api/images/")) return await serveImage(request, dependencies, env);
    return await handleRest(request, dependencies);
  } catch (error) {
    const known = error instanceof AppError;
    return Response.json({ error: {
      code: known ? error.code : "internal_error",
      message: known ? error.message : "The workspace could not complete the request.",
    }}, { status: known ? error.status : 500, headers: { "Cache-Control":"no-store" } });
  }
}
