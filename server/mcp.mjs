import { AppError } from "./domain.mjs";
import { consentPage } from "./oauth-consent.mjs";
import { importImage } from "./media.mjs";
import { draftPage } from "./services.mjs";
import { publishableKey } from "./access.mjs";

const modernVersion = "2026-07-28";
const handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26"];
const versions = [modernVersion, ...handshakeVersions];
const serverInfo = { name: "content-manager", version: "1.0.0" };
const jsonObject = value => value !== null && typeof value === "object" && !Array.isArray(value);
const metaKey = name => "io.modelcontextprotocol/" + name;
const textField = (maxLength, description) => ({ type: "string", maxLength, description });
const uuidField = { type: "string", format: "uuid" };
const optionalUrl = { type: ["string", "null"], format: "uri", maxLength: 2048 };

function tool(name, title, description, readOnlyHint, properties, required, run) {
  return {
    definition: {
      name, title, description, inputSchema: { type: "object", properties, required, additionalProperties: false },
      annotations: { readOnlyHint, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      _meta: { securitySchemes: [{ type: "oauth2", scopes: ["email"] }] },
    },
    run,
  };
}

const tools = [
  tool("list_profiles", "List profiles", "Find the owner's saved social profiles and their IDs.", true, {}, [],
    async (s, a) => ({ profiles: await s.listProfiles(a) })),
  tool("create_profile", "Create profile", "Save a destination in the owner's workspace. Its handle is a label for manual sharing.", false,
    { name: textField(100, "Profile display name"), platform: textField(32, "Lowercase platform, such as x or linkedin"), handle: textField(150, "Destination handle") },
    ["name", "platform"], async (s, a, p) => ({ profile: await s.createProfile(a, p) })),
  tool("create_draft", "Save a draft", "Save a draft for the owner's mobile inbox. Supply a stable request_id for the same scheduled slot and reuse identical content on retries. The owner reviews and shares from the phone.", false,
    { profile_id: uuidField, title: textField(180, "Internal inbox title"), body: textField(15000, "Exact copy to share"), source_url: { ...optionalUrl, description: "Public HTTPS link to the primary source" }, image_url: { ...optionalUrl, description: "A workspace image_url returned by import_image, or a durable public HTTPS image URL" }, request_id: textField(160, "Stable action key, e.g. profile ID plus scheduled UTC hour") },
    ["profile_id", "title", "body", "request_id"], async (s, a, p) => ({ draft: await s.createDraft(a, p) })),
  tool("list_drafts", "List drafts", "Read recent drafts newest first. Filter by profile or status, or use next_cursor to read older drafts.", true,
    { profile_id: uuidField, status: { type: "string", enum: ["ready", "shared", "archived"] }, limit: { type: "integer", minimum: 1, maximum: 100 }, before: { type: "string", description: "The next_cursor from a previous page" } },
    [], (s, a, p) => draftPage(s, a, { ...p, limit: p.limit ?? 10 })),
  {
    definition: {
      name: "import_image", title: "Save a draft image",
      description: "Import a generated or attached ChatGPT image into the workspace. Pass the returned image_url to create_draft.",
      inputSchema: {
        type: "object", required: ["file"], additionalProperties: false,
        properties: { file: {
          type: "object", required: ["download_url", "file_id"],
          properties: { download_url: { type: "string", format: "uri" }, file_id: { type: "string" },
            mime_type: { type: "string" }, file_name: { type: "string" } },
        } },
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true },
      _meta: { "openai/fileParams": ["file"], securitySchemes: [{ type: "oauth2", scopes: ["email"] }] },
    },
    run: (_store, actor, args, env) => importImage(actor, args.file, env),
  },
  tool("get_draft", "Read a draft", "Get one saved draft by its ID.", true,
    { id: uuidField }, ["id"], async (s, a, p) => ({ draft: await s.getDraft(a, p.id) })),
];

const noAuth = [{ type: "noauth" }];
const keyedTools = tools.map(({ definition }) => ({
  ...definition, securitySchemes: noAuth, _meta: { ...definition._meta, securitySchemes: noAuth },
}));

function respond(body, status = 200, headers = {}) {
  return Response.json(body, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

function rpcError(id, code, message, status = 200, data) {
  return respond({ jsonrpc: "2.0", id, error: { code, message, ...(data && { data }) } }, status);
}

function httpsOrigin(value) {
  const url = new URL(value);
  const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
  if ((url.protocol !== "https:" && !(local && url.protocol === "http:")) ||
      url.username || url.password || url.pathname !== "/" || url.search || url.hash) {
    throw new Error("Invalid configured origin");
  }
  return url.origin;
}

function challenge(resource, invalid = false) {
  const metadata = new URL("/.well-known/oauth-protected-resource/mcp", resource).href;
  const error = invalid ? ', error="invalid_token"' : "";
  return respond({ error: invalid ? "invalid_token" : "authentication_required" }, 401,
    { "WWW-Authenticate": 'Bearer resource_metadata="' + metadata + '", scope="email"' + error });
}

// Supabase has already authenticated the signature and owner of these exact bytes.
function hasBinding(token, actor, config) {
  try {
    const parts = token.split(".");
    if (parts.length !== 3) return false;
    const claims = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
    const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    return claims.sub === actor.id && claims.iss === config.issuer && audiences.includes(config.resource) &&
      claims.client_id === config.clientId && typeof claims.exp === "number" && claims.exp > Date.now() / 1000;
  } catch {
    return false;
  }
}

function validateArguments(schema, args) {
  if (!jsonObject(args)) return "Tool arguments must be a JSON object.";
  if (schema.required.some(key => !Object.hasOwn(args, key))) return "A required argument is missing.";
  for (const [key, value] of Object.entries(args)) {
    if (!Object.hasOwn(schema.properties, key)) return "Unknown tool argument: " + key;
    const rule = schema.properties[key];
    const type = value === null ? "null" : Number.isInteger(value) ? "integer" : typeof value;
    if (![rule.type].flat().includes(type)) return "Invalid argument type: " + key;
  }
  return null;
}

function readNameHeader(value) {
  const encoded = /^=\?base64\?([A-Za-z0-9+/]+=*)\?=$/.exec(value ?? "");
  return encoded ? Buffer.from(encoded[1], "base64").toString("utf8") : value;
}

async function dispatch(request, message, store, actor, env) {
  if (!jsonObject(message) || message.jsonrpc !== "2.0" || typeof message.method !== "string" ||
      (Object.hasOwn(message, "id") && typeof message.id !== "string" && !Number.isSafeInteger(message.id)) ||
      (message.params !== undefined && !jsonObject(message.params))) {
    return rpcError(null, -32600, "Invalid JSON-RPC request", 400);
  }
  const { method, id, params = {} } = message;
  const headerVersion = request.headers.get("mcp-protocol-version");
  const bodyVersion = params._meta?.[metaKey("protocolVersion")];
  const modern = bodyVersion !== undefined || headerVersion === modernVersion;
  if (modern) {
    if (bodyVersion !== headerVersion || request.headers.get("mcp-method") !== method ||
        (method === "tools/call" && readNameHeader(request.headers.get("mcp-name")) !== params.name)) {
      return rpcError(id ?? null, -32020, "MCP headers must match the request body", 400);
    }
  }
  if (headerVersion && !versions.includes(headerVersion)) {
    return rpcError(id ?? null, -32022, "Unsupported protocol version", 400, { requested: headerVersion, supported: versions });
  }
  if (modern && (bodyVersion !== modernVersion ||
      !jsonObject(params._meta?.[metaKey("clientCapabilities")]) ||
      typeof params._meta?.[metaKey("clientInfo")]?.name !== "string" ||
      typeof params._meta?.[metaKey("clientInfo")]?.version !== "string")) {
    return rpcError(id ?? null, -32602, "Invalid per-request MCP metadata", 400);
  }
  if (id === undefined) {
    if (!method.startsWith("notifications/")) return rpcError(null, -32600, "An RPC request requires an ID", 400);
    return new Response(null, { status: 202 });
  }
  const result = fields => respond({ jsonrpc: "2.0", id, result: { ...(modern && { resultType: "complete" }), ...fields } });
  if (!modern && method === "initialize") {
    if (typeof params.protocolVersion !== "string" || !jsonObject(params.capabilities) ||
        typeof params.clientInfo?.name !== "string" || typeof params.clientInfo?.version !== "string") {
      return rpcError(id, -32602, "Invalid initialization parameters");
    }
    const protocolVersion = handshakeVersions.includes(params.protocolVersion) ? params.protocolVersion : handshakeVersions[0];
    return result({ protocolVersion, capabilities: { tools: {} }, serverInfo });
  }
  if (modern && method === "server/discover") {
    return result({ supportedVersions: versions, capabilities: { tools: {} }, _meta: { [metaKey("serverInfo")]: serverInfo } });
  }
  if (method === "ping") return result({});
  if (method === "tools/list") return result({ tools: actor.access === "keyed-mcp" ? keyedTools : tools.map(t => t.definition) });
  if (method !== "tools/call") return rpcError(id, -32601, "Method not found", modern ? 404 : 200);
  const entry = tools.find(t => t.definition.name === params.name);
  if (!entry) return rpcError(id, -32602, "Unknown tool");
  const args = params.arguments === undefined ? {} : params.arguments;
  const invalid = validateArguments(entry.definition.inputSchema, args);
  const failure = text => result({ isError: true, content: [{ type: "text", text }] });
  if (invalid) return failure(invalid);
  try {
    const output = await entry.run(store, actor, args, env);
    return result({ structuredContent: output, content: [{ type: "text", text: JSON.stringify(output) }] });
  } catch (error) {
    if (error instanceof AppError || (Number.isInteger(error.status) && error.status < 500)) {
      return failure(error.message);
    }
    return failure("The workspace could not complete the request. Retry with the same request ID.");
  }
}

function transportError(request, expectedOrigin) {
  const origin = request.headers.get("origin");
  if (origin !== null && ![expectedOrigin, "https://chatgpt.com"].includes(origin)) return respond({ error: "Origin denied" }, 403);
  if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST", "Cache-Control": "no-store" } });
  return null;
}

export async function handleKeyedMcp(request, { auth, store }, env) {
  let origin;
  try { origin = httpsOrigin(env.PUBLIC_BASE_URL); }
  catch { return respond({ error: "MCP connection settings are incomplete" }, 503); }
  const rejected = transportError(request, origin);
  if (rejected) return rejected;
  const actor = { ...await auth.authenticateOwner(), access: "keyed-mcp" };
  return handleRpc(request, store, actor, env);
}

export async function handleMcp(request, { auth, store }, env) {
  let config;
  try {
    const origin = httpsOrigin(env.PUBLIC_BASE_URL);
    const supabase = httpsOrigin(env.SUPABASE_URL);
    config = { origin, issuer: supabase + "/auth/v1", resource: origin + "/mcp",
      clientId: env.MCP_CLIENT_ID, anonKey: env.SUPABASE_ANON_KEY };
  } catch {
    return respond({ error: "MCP connection settings are incomplete" }, 503);
  }

  const path = new URL(request.url).pathname.replace(/\/$/, "");
  if (["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"].includes(path)) {
    if (request.method !== "GET") return new Response(null, { status: 405, headers: { Allow: "GET" } });
    return respond({ resource: config.resource, resource_name: "Content Manager", authorization_servers: [config.issuer],
      scopes_supported: ["email"], bearer_methods_supported: ["header"] });
  }
  if (path === "/oauth/consent") {
    if (request.method !== "GET") return new Response(null, { status: 405, headers: { Allow: "GET" } });
    if (!publishableKey(config.anonKey) || !config.clientId) return respond({ error: "Consent configuration is incomplete" }, 503);
    return consentPage(config);
  }
  if (path !== "/mcp") return respond({ error: "Not found" }, 404);
  const rejected = transportError(request, config.origin);
  if (rejected) return rejected;
  const bearer = /^Bearer ([^\s]+)$/i.exec(request.headers.get("authorization") ?? "");
  if (!bearer) return challenge(config.resource);
  if (!config.clientId) return respond({ error: "Register the workspace OAuth client" }, 503);
  let actor;
  try {
    actor = await auth.authenticate(bearer[1]);
  } catch (error) {
    if (error.status === 401) return challenge(config.resource, true);
    if (error.status === 403) return respond({ error: "Forbidden" }, 403);
    return respond({ error: "The identity provider is unavailable" }, 503);
  }
  if (!hasBinding(bearer[1], actor, config)) return challenge(config.resource, true);
  return handleRpc(request, store, actor, env);
}

async function handleRpc(request, store, actor, env) {
  if (request.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json") {
    return respond({ error: "Send application/json" }, 415);
  }
  const accept = request.headers.get("accept");
  if (accept && !accept.includes("application/json") && !accept.includes("*/*")) return respond({ error: "Accept application/json" }, 406);
  const maxBody = 128 * 1024;
  if (Number(request.headers.get("content-length")) > maxBody) return respond({ error: "Request too large" }, 413);
  let message;
  try {
    const reader = request.body?.getReader();
    if (!reader) return rpcError(null, -32700, "Missing JSON body", 400);
    const chunks = [];
    let size = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > maxBody) {
        await reader.cancel();
        return respond({ error: "Request too large" }, 413);
      }
      chunks.push(value);
    }
    message = JSON.parse(Buffer.concat(chunks, size).toString("utf8"));
  } catch {
    return rpcError(null, -32700, "Invalid JSON", 400);
  }
  return dispatch(request, message, store, actor, env);
}
