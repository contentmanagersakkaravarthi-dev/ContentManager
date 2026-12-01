import assert from "node:assert/strict";
import vm from "node:vm";
import test from "node:test";
import { handleMcp } from "../server/mcp.mjs";

const origin = "https://studio.example.test";
const supabase = "https://database.example.test";
const clientId = "6430e3f4-68f5-43a9-bb60-0f1d1b8c5061";
const owner = "0c3b8d85-ca40-470d-980c-c39c990c7cc5";
const env = { PUBLIC_BASE_URL: origin, SUPABASE_URL: supabase, SUPABASE_ANON_KEY: "sb_publishable_fixture", MCP_CLIENT_ID: clientId };
const claims = { sub: owner, iss: supabase + "/auth/v1", aud: origin + "/mcp", client_id: clientId, exp: Math.floor(Date.now()/1000) + 900 };
const encode = data => Buffer.from(JSON.stringify(data)).toString("base64url");
const token = (overrides = {}) => encode({alg:"fixture"}) + "." + encode({ ...claims, ...overrides }) + ".local";
const fakeServices = {
  auth: { authenticate: async access => ({ id: owner, token: access, clientId }) },
  store: { listProfiles: async () => [{name:"AI desk",platform:"x"}] },
};
function request(path, options, config = env) {
  return handleMcp(new Request(origin + path, options), fakeServices, config);
}
function rpc(message, extraHeaders, bearer = token()) {
  return request("/mcp", {
    method:"POST", body:JSON.stringify(message),
    headers:{ authorization:"Bearer " + bearer, "content-type":"application/json",
      accept:"application/json, text/event-stream", ...extraHeaders },
  });
}
function legacy(method, params = {}) { return { jsonrpc:"2.0", id:1, method, params }; }
function modern(method, params = {}) {
  const version = "2026-07-28";
  const _meta = { "io.modelcontextprotocol/protocolVersion":version, "io.modelcontextprotocol/clientInfo":{name:"test", version:"1"}, "io.modelcontextprotocol/clientCapabilities":{} };
  return [legacy(method,{...params,_meta}), { "mcp-method":method, "mcp-protocol-version":version, ...(method === "tools/call" && {"mcp-name":params.name}) }];
}

test("resource discovery and a Bearer challenge work before OAuth client registration", async () => {
  const conf = { ...env, MCP_CLIENT_ID:"" };
  const response = await request("/mcp", {method:"POST"}, conf);
  assert.equal(response.status,401);
  assert.match(response.headers.get("www-authenticate"),/resource_metadata="https:\/\/studio.example.test\/.well-known\/oauth-protected-resource\/mcp"/);
  const resource = await (await request("/.well-known/oauth-protected-resource/mcp", {}, conf)).json();
  assert.equal(resource.resource, origin + "/mcp");
  assert.deepEqual(resource.authorization_servers,[supabase + "/auth/v1"]);
  assert.equal((await request("/mcp",{method:"GET"})).status,405);
  assert.equal((await rpc(legacy("ping"),{origin:"https://unknown.example.test"})).status,403);
});

test("consent refuses to render a privileged or unrecognized server-side key", async () => {
  for (const key of ["sb_secret_fixture", encode({alg:"fixture"}) + "." + encode({role:"service_role"}) + ".fixture"]) {
    const response = await request("/oauth/consent", {}, { ...env, SUPABASE_ANON_KEY:key });
    assert.equal(response.status,503);
    assert.ok(!(await response.text()).includes(key));
  }
});

test("owner verification and signed token claims must agree on resource and identity", async () => {
  for (const change of [{aud:"authenticated"},{iss:"https://other.test/auth/v1"},{client_id:"other"},{exp:1},{sub:"other"}]) {
    const denied = await rpc(legacy("ping"),{},token(change));
    assert.equal(denied.status,401);
    assert.match(denied.headers.get("www-authenticate"),/invalid_token/);
  }
  const response = await rpc(legacy("ping"));
  assert.equal(response.status,200);
  assert.deepEqual((await response.json()).result,{});
});

test("both handshakes and modern discovery expose the tool definitions",async () => {
  for (const protocolVersion of ["2025-11-25","2025-06-18","2025-03-26","2099-01-01"]) {
    const reply = await (await rpc(legacy("initialize",{ protocolVersion,clientInfo:{name:"test",version:"1"},capabilities:{} }))).json();
    assert.equal(reply.result.protocolVersion,protocolVersion === "2099-01-01" ? "2025-11-25" : protocolVersion);
  }
  const ready = await rpc({jsonrpc:"2.0",method:"notifications/initialized"});
  assert.equal(ready.status,202);
  assert.equal(await ready.text(),"");
  const discover = await (await rpc(...modern("server/discover"))).json();
  assert.equal(discover.result.resultType,"complete");
  assert.ok(discover.result.supportedVersions.includes("2026-07-28"));
  const list = await (await rpc(...modern("tools/list"))).json();
  const byName = Object.fromEntries(list.result.tools.map(tool => [tool.name,tool]));
  assert.deepEqual(Object.keys(byName).sort(),["create_draft","create_profile","get_draft","import_image","list_drafts","list_profiles"]);
  assert.deepEqual(byName.import_image._meta["openai/fileParams"],["file"]);
  const read = await (await rpc(...modern("tools/call",{name:"list_profiles",arguments:{}}))).json();
  assert.equal(read.result.structuredContent.profiles[0].platform,"x");
});

test("malformed RPC metadata, unknown tools and unexpected fields return errors",async () => {
  const [message,headers] = modern("tools/call",{name:"list_profiles",arguments:{}});
  const mismatch = await rpc(message,{...headers,"mcp-name":"create_draft"});
  assert.equal(mismatch.status,400);
  assert.equal((await mismatch.json()).error.code,-32020);
  const unsupported = await rpc(legacy("ping"),{"mcp-protocol-version":"2027-01-01"});
  assert.equal(unsupported.status,400);
  assert.equal((await unsupported.json()).error.code,-32022);
  const unknown = await (await rpc(legacy("tools/call",{name:"publish",arguments:{}}))).json();
  assert.equal(unknown.error.code,-32602);
  const extraneous = await (await rpc(legacy("tools/call",{name:"list_profiles",arguments:{owner_id:"other"}}))).json();
  assert.ok(extraneous.result.isError);
  assert.equal((await rpc([])).status,400);
  const badFile = await (await rpc(legacy("tools/call",{name:"import_image",arguments:{file:{}}}))).json();
  assert.ok(badFile.result.isError);
});

// Execute the actual inline consent script against a minimal DOM with mocked HTTP.
// This covers page transitions, ephemeral OTP login and the GoTrue wire contract.
async function exerciseConsent(choice) {
  const response = await request("/oauth/consent",{});
  assert.match(response.headers.get("content-security-policy"),/frame-ancestors 'none'/);
  const page = await response.text();
  const script = /<script nonce="[^"]+">([\s\S]+)<\/script>/.exec(page)[1];
  const elements = new Map();
  const get = id => {
    if (!elements.has(id)) elements.set(id, {
      id, hidden:false, value:"", events:{}, addEventListener(type,handler){this.events[type]=handler;},
      querySelector(){return null;}, focus(){},
    });
    return elements.get(id);
  };
  const log = [];
  const callback = "https://chatgpt.com/connector/oauth/example";
  let redirected;
  const document = {getElementById:get,querySelectorAll: selector => selector === "[data-step]" ? ["login","verify","review"].map(get) : []};
  const location = {href:origin + "/oauth/consent?authorization_id=1df6aefc-92f1-48c1-a73f-360d4bd0ddd2",replace:url=>{redirected=url;}};
  const fetch = async (url,options) => {
    log.push([url,options]);
    if (url === "/api/auth/start") return Response.json({ok:true});
    if (url === "/api/auth/verify") return Response.json({access_token:"private-session"});
    assert.equal(options.headers.Authorization,"Bearer private-session");
    assert.equal(options.headers.apikey,env.SUPABASE_ANON_KEY);
    if (url.endsWith("/consent")) return Response.json({redirect_url:callback + "?decision=" + choice});
    return Response.json({client:{id:clientId,name:"ChatGPT"},scope:"email",redirect_uri:callback});
  };
  vm.runInNewContext(script,{document,location,fetch,URL});
  get("email").value = "owner@example.test";
  await get("login").events.submit({preventDefault(){}});
  assert.equal(get("verify").hidden,false);
  get("code").value = "123456";
  await get("verify").events.submit({preventDefault(){}});
  assert.equal(get("review").hidden,false);
  assert.equal(get("client").textContent,"ChatGPT");
  await get(choice).events.click({preventDefault(){}});
  assert.deepEqual(JSON.parse(log[3][1].body),{action:choice});
  assert.equal(redirected,callback + "?decision=" + choice);
}
test("consent uses the owner's OTP and sends explicit approval or denial", async () => {
  await exerciseConsent("approve");
  await exerciseConsent("deny");
});
