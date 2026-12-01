import { randomBytes } from "node:crypto";

// Called in the browser. Tokens exist only in this page's memory during consent.
function initializeConsent(config) {
  const get = id => document.getElementById(id);
  const output = get("status");
  const authorizationId = new URL(location.href).searchParams.get("authorization_id");
  if (!/^[a-zA-Z0-9_-]{12,160}$/.test(authorizationId ?? "")) {
    output.textContent = "Open the connection from ChatGPT to begin authorization.";
    return;
  }
  const endpoint = config.issuer + "/oauth/authorizations/" + encodeURIComponent(authorizationId);
  let token;
  let email;
  let returnUri;
  let busy = false;
  function show(id) {
    for (const section of document.querySelectorAll("[data-step]")) section.hidden = section.id !== id;
    get(id).querySelector("input, button")?.focus();
  }
  function redirect(raw) {
    const url = new URL(raw);
    const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
    if ((url.protocol !== "https:" && !(loopback && url.protocol === "http:")) || url.username || url.password ||
        (returnUri && (url.origin !== returnUri.origin || url.pathname !== returnUri.pathname))) {
      throw new Error("The return address is invalid. Start the connection again.");
    }
    token = undefined;
    location.replace(url.href);
  }
  async function json(url, options) {
    const response = await fetch(url, { ...options, cache: "no-store", credentials: "omit", redirect: "error" });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data.error?.message || data.msg || (response.status === 429 ?
      "Too many attempts. Try again later." : "This request could not be completed. Restart the connection if your code has expired."));
    return data;
  }
  function post(url, body) {
    return json(url, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  }
  function consentHeaders() {
    return { Authorization: "Bearer " + token, apikey: config.anonKey, "Content-Type": "application/json" };
  }
  async function details() {
    const data = await json(endpoint, { headers: consentHeaders() });
    if (data.redirect_url) { redirect(data.redirect_url); return; }
    if (data.client?.id !== config.clientId || !data.redirect_uri) {
      throw new Error("This OAuth client is not registered for this Content Manager.");
    }
    returnUri = new URL(data.redirect_uri);
    get("client").textContent = data.client.name || data.client.id;
    get("destination").textContent = returnUri.origin;
    get("scopes").textContent = data.scope || "email";
    show("review");
  }
  function action(id, handler, event = "click") {
    get(id).addEventListener(event, async e => {
      e.preventDefault();
      if (busy) return;
      busy = true;
      output.textContent = "Please wait…";
      const buttons = [...document.querySelectorAll("button")];
      buttons.forEach(button => { button.disabled = true; });
      try { await handler(); output.textContent = ""; }
      catch (error) { output.textContent = error.message; }
      finally { busy = false; buttons.forEach(button => { button.disabled = false; }); }
    });
  }
  show("login");
  action("login", async () => {
    email = get("email").value.trim();
    await post("/api/auth/start", { email });
    get("delivery").textContent = "Enter the email code for " + email + ".";
    show("verify");
  }, "submit");
  action("verify", async () => {
    if (!token) {
      const session = await post("/api/auth/verify", { email, code: get("code").value.trim() });
      token = session.access_token;
      get("code").value = "";
      if (!token) throw new Error("The workspace did not issue a session.");
    }
    await details();
  }, "submit");
  action("restart", async () => { token = undefined; show("login"); });
  for (const choice of ["approve", "deny"]) {
    action(choice, async () => {
      const data = await json(endpoint + "/consent", {
        method: "POST", headers: consentHeaders(), body: JSON.stringify({ action: choice }),
      });
      redirect(data.redirect_url);
    });
  }
}

export function consentPage({ issuer, clientId, anonKey }) {
  const nonce = randomBytes(18).toString("base64");
  const config = JSON.stringify({ issuer, clientId, anonKey }).replaceAll("<", "\\u003c");
  const markup = `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Connect Content Manager</title>
<style nonce="${nonce}">*{box-sizing:border-box}body{margin:0;min-height:100svh;background:#171728;color:#faf7f4;font:17px/1.5 system-ui,sans-serif;display:grid;place-items:center;padding:24px}main{width:min(100%,450px)}h1{font-size:clamp(2rem,7vw,2.9rem);line-height:1.08;letter-spacing:-.055em;margin:12px 0 30px}label{display:block;font-weight:600;font-size:1rem}input,button{font:inherit;border-radius:12px;width:100%;padding:13px 15px;margin-top:8px}input{background:#222239;border:1px solid #75718b;color:#fff}button{background:#ffa35b;color:#23172b;border:0;font-weight:650;cursor:pointer}button.secondary{background:#343148;color:#faf7f4}button:disabled{opacity:.65}input:focus,button:focus-visible{outline:3px solid #b6b1ff;outline-offset:2px}p,dd{color:#cac4d1}dt{font-weight:600}dd{margin:0 0 12px;overflow-wrap:anywhere}[hidden]{display:none}#status{min-height:1.5em}strong{color:#fffaf5}</style>
</head><body><main><h1>Connect Content Manager</h1>
<form data-step id="login" hidden><label for="email">Workspace email</label><input id="email" type="email" autocomplete="email" required><button>Send sign-in code</button></form>
<form data-step id="verify" hidden><p id="delivery"></p><label for="code">Sign-in code</label><input id="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6,10}"><button>Continue</button><button type="button" class="secondary" id="restart">Use another email or send a new code</button></form>
<section data-step id="review" hidden><p><strong id="client"></strong> is requesting access to read and create social profiles and drafts in your workspace. You decide what to publish on your phone.</p><dl><dt>Sign-in permissions</dt><dd id="scopes"></dd><dt>Return to</dt><dd id="destination"></dd></dl><button id="approve">Allow access</button><button id="deny" class="secondary">Decline</button></section>
<p id="status" role="status" aria-live="polite"></p><noscript>Enable JavaScript to connect this workspace.</noscript></main>
<script nonce="${nonce}">(${initializeConsent.toString()})(${config})</script></body></html>`;
  return new Response(markup, { headers: {
    "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY",
    "Content-Security-Policy": "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; connect-src 'self' " +
      new URL(issuer).origin + "; script-src 'nonce-" + nonce + "'; style-src 'nonce-" + nonce + "'",
  } });
}
