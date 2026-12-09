const origin = "https://content-manager-topaz-one.vercel.app";
const imageTypes = new Set(["image/jpeg", "image/png", "image/webp"]);
const imageLimit = 5 * 1024 * 1024;
const uuidPattern = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

export function validAppKey(value) {
  return typeof value === "string" && /^cm_app_[A-Za-z0-9_-]{43}$/.test(value);
}

export function createContentAPI(fetchImpl = fetch) {
  async function request(path, key, { allowMissing = false, ...options } = {}) {
    const headers = new Headers(options.headers);
    headers.set("Authorization", "Bearer " + key);
    const response = await fetchImpl(new URL(path, origin).href, {
      ...options, headers, cache: "no-store", credentials: "omit", redirect: "error",
      signal: AbortSignal.timeout(20_000),
    });
    if (response.status === 401 || response.status === 403) {
      throw new Error("Content Manager declined the app key. Check the connection.");
    }
    if (allowMissing && response.status === 404) return null;
    if (!response.ok) throw new Error(`Content Manager request failed (HTTP ${response.status}).`);
    return response;
  }

  function draftPath(id) {
    if (!uuidPattern.test(id)) throw new Error("Content Manager returned an invalid draft ID.");
    return "/api/drafts/" + id;
  }

  return {
    async profiles(key) {
      const { profiles } = await (await request("/api/profiles", key)).json();
      if (!Array.isArray(profiles)) throw new Error("Content Manager returned an invalid profiles list.");
      return profiles
        .filter(profile => uuidPattern.test(profile?.id) && typeof profile.name === "string" &&
          ["x", "twitter"].includes(profile.platform?.toLowerCase()))
        .map(({ id, name, handle }) => ({ id, name, handle }));
    },
    async oldestReady(key, profileId) {
      const query = new URLSearchParams({ profile_id: profileId, status: "ready", order: "oldest", limit: "1" });
      const { drafts } = await (await request("/api/drafts?" + query, key)).json();
      if (!Array.isArray(drafts)) throw new Error("Content Manager returned an invalid drafts list.");
      return drafts[0] ?? null;
    },
    async draft(key, id) {
      const response = await request(draftPath(id), key, { allowMissing: true });
      if (!response) return null;
      const { draft } = await response.json();
      if (draft?.id !== id) throw new Error("Content Manager returned the wrong draft.");
      return draft;
    },
    async markShared(key, id) {
      const { draft } = await (await request(draftPath(id), key, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ status: "shared" }),
      })).json();
      if (draft?.id !== id || draft.status !== "shared") {
        throw new Error("Content Manager did not confirm the Shared status.");
      }
    },
    async image(key, value) {
      const url = new URL(value);
      if (url.origin !== origin || url.username || url.password ||
          url.search || url.hash || !/^\/api\/images\/[a-f0-9]{64}$/.test(url.pathname)) {
        throw new Error("Import this image into Content Manager before publishing the draft.");
      }
      const response = await request(url.pathname, key);
      const mime = response.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
      if (!imageTypes.has(mime) || Number(response.headers.get("content-length")) > imageLimit) {
        throw new Error("X images must be JPEG, PNG, or WebP and no larger than 5 MB.");
      }
      const reader = response.body.getReader();
      const chunks = [];
      let size = 0;
      try {
        while (true) {
          const { value: chunk, done } = await reader.read();
          if (done) break;
          size += chunk.byteLength;
          if (size > imageLimit) {
            await reader.cancel();
            throw new Error("The draft image exceeds the 5 MB upload limit.");
          }
          chunks.push(chunk);
        }
      } finally {
        reader.releaseLock();
      }
      if (!size) throw new Error("The draft image is empty.");
      return new Blob(chunks, { type: mime });
    },
  };
}
