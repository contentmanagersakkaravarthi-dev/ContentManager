const API_BASE = "https://api.x.com";
const SCOPES = ["tweet.read", "tweet.write", "users.read", "media", "offline.access"];
const REQUEST_TIMEOUT_MS = 24_000;
const MAX_IMAGE_BYTES = 5 * 1024 * 1024;

export class XAPIError extends Error {
  constructor(message, status) {
    super(message);
    this.name = "XAPIError";
    this.status = status;
  }
}

function base64url(bytes) {
  return btoa(String.fromCharCode(...bytes))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/, "");
}

function randomParameter() {
  return base64url(crypto.getRandomValues(new Uint8Array(32)));
}

async function requestJSON(fetchImpl, path, operation, options) {
  const signal = AbortSignal.timeout(REQUEST_TIMEOUT_MS);
  let response;
  try {
    response = await fetchImpl(API_BASE + path, {
      ...options,
      credentials: "omit",
      redirect: "error",
      signal,
    });
  } catch {
    throw new Error(signal.aborted
      ? `X timed out while trying to ${operation}.`
      : `Could not reach X to ${operation}.`);
  }

  if (!response.ok) {
    if (response.status >= 400 && response.status < 500 && response.status !== 408) {
      throw new XAPIError(`X declined the request to ${operation} (HTTP ${response.status}).`, response.status);
    }
    throw new Error(`X returned HTTP ${response.status} while trying to ${operation}.`);
  }

  try {
    return await response.json();
  } catch {
    throw new Error(`X returned an unreadable response after trying to ${operation}.`);
  }
}

async function exchangeToken(fetchImpl, parameters, previousRefreshToken) {
  const response = await requestJSON(fetchImpl, "/2/oauth2/token", "authorize the account", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(parameters),
  });
  const accessToken = response?.access_token;
  const refreshToken = response?.refresh_token ?? previousRefreshToken;
  const expiresIn = response?.expires_in;
  if (typeof accessToken !== "string" || !accessToken || typeof refreshToken !== "string" || !refreshToken ||
      !Number.isSafeInteger(expiresIn) || expiresIn <= 0) {
    throw new Error("X did not return a usable access token and refresh token.");
  }
  if (response.scope !== undefined) {
    const scopes = typeof response.scope === "string" ? response.scope.split(/\s+/) : [];
    if (!SCOPES.every(scope => scopes.includes(scope))) {
      throw new Error("X did not grant all the permissions needed for publishing.");
    }
  }
  return { accessToken, refreshToken, expiresAt: Date.now() + expiresIn * 1_000 };
}

function authorizeCallback(result, expected, state) {
  let callback;
  try {
    callback = new URL(result);
  } catch {
    throw new Error("X authorization did not finish.");
  }
  const states = callback.searchParams.getAll("state");
  if (callback.origin !== expected.origin || callback.pathname !== expected.pathname ||
      callback.username || callback.password || callback.hash || states.length !== 1 || states[0] !== state) {
    throw new Error("Could not verify the X authorization response.");
  }
  if (callback.searchParams.has("error")) {
    throw new Error("X authorization was declined.");
  }
  const codes = callback.searchParams.getAll("code");
  if (codes.length !== 1 || !codes[0]) {
    throw new Error("X did not return an authorization code.");
  }
  return codes[0];
}

function isXID(value) {
  return typeof value === "string" && /^\d+$/.test(value);
}

export async function connectX({ clientId, redirectUri, launchAuth }, fetchImpl = fetch) {
  const redirect = new URL(redirectUri);
  if (redirect.protocol !== "https:" || redirect.username || redirect.password || redirect.search || redirect.hash) {
    throw new Error("The X authorization callback must be an HTTPS URL without credentials or parameters.");
  }
  const state = randomParameter();
  const verifier = randomParameter();
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier));
  const params = new URLSearchParams({
    response_type: "code",
    client_id: clientId,
    redirect_uri: redirectUri,
    scope: SCOPES.join(" "),
    state,
    code_challenge: base64url(new Uint8Array(digest)),
    code_challenge_method: "S256",
  });
  const url = "https://x.com/i/oauth2/authorize?" + params.toString().replaceAll("+", "%20");
  const code = authorizeCallback(await launchAuth(url), redirect, state);
  const tokens = await exchangeToken(fetchImpl, {
    grant_type: "authorization_code",
    client_id: clientId,
    redirect_uri: redirectUri,
    code,
    code_verifier: verifier,
  });
  const response = await requestJSON(fetchImpl, "/2/users/me", "identify the authorized account", {
    headers: { Authorization: "Bearer " + tokens.accessToken },
  });
  const { id, username } = response?.data ?? {};
  if (!isXID(id) || typeof username !== "string" || !/^[A-Za-z0-9_]+$/.test(username)) {
    throw new Error("X did not identify the authorized account.");
  }
  return { id, username, ...tokens };
}

export async function refreshX(clientId, account, fetchImpl = fetch) {
  const tokens = await exchangeToken(fetchImpl, {
    grant_type: "refresh_token",
    client_id: clientId,
    refresh_token: account.refreshToken,
  }, account.refreshToken);
  return { id: account.id, username: account.username, ...tokens };
}

export async function uploadXImage(account, blob, fetchImpl = fetch) {
  if (!blob.size || blob.size > MAX_IMAGE_BYTES) {
    throw new Error("X accepts draft images up to 5 MB.");
  }
  const body = new FormData();
  body.append("media_category", "tweet_image");
  body.append("media", blob);
  const response = await requestJSON(fetchImpl, "/2/media/upload", "upload the image", {
    method: "POST",
    headers: { Authorization: "Bearer " + account.accessToken },
    body,
  });
  const id = response?.data?.id;
  if (!isXID(id)) throw new Error("X did not confirm the image upload.");
  return id;
}

export async function createXPost(account, text, mediaId, fetchImpl = fetch) {
  const body = { text };
  if (mediaId) body.media = { media_ids: [mediaId] };
  const response = await requestJSON(fetchImpl, "/2/tweets", "publish the post", {
    method: "POST",
    headers: {
      Authorization: "Bearer " + account.accessToken,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
  });
  const id = response?.data?.id;
  if (!isXID(id)) throw new Error("X did not confirm publication.");
  return id;
}
