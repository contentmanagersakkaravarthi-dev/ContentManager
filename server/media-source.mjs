import dns from "node:dns/promises";
import https from "node:https";
import { BlockList, isIP } from "node:net";
import { Readable } from "node:stream";
import { AppError } from "./domain.mjs";

const invalid = () => new AppError(400, "untrusted_image_host", "Use a direct HTTPS file URL on a public host.");
const unavailable = () => new AppError(502, "image_unavailable", "The image is unavailable or redirects. Attach the file again to get a fresh download URL.");
const blockedV4 = new BlockList();
for (const [address, prefix] of [
  ["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8],
  ["169.254.0.0", 16], ["172.16.0.0", 12], ["192.0.0.0", 24], ["192.0.2.0", 24],
  ["192.88.99.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15], ["198.51.100.0", 24],
  ["203.0.113.0", 24], ["224.0.0.0", 4], ["240.0.0.0", 4],
]) blockedV4.addSubnet(address, prefix, "ipv4");
const globalV6 = new BlockList();
globalV6.addSubnet("2000::", 3, "ipv6");
const blockedV6 = new BlockList();
for (const [address, prefix] of [
  ["2001::", 23], ["2001:db8::", 32], ["2002::", 16], ["3fff::", 20],
]) blockedV6.addSubnet(address, prefix, "ipv6");

function isPublic({ address, family }) {
  if (isIP(address) !== family) return false;
  if (family === 4) return !blockedV4.check(address, "ipv4");
  return family === 6 && globalV6.check(address, "ipv6") && !blockedV6.check(address, "ipv6");
}

function fileUrl(raw) {
  if (typeof raw !== "string" || raw.length > 16384) throw invalid();
  let url;
  try { url = new URL(raw); } catch { throw invalid(); }
  const host = url.hostname;
  if (url.protocol !== "https:" || url.port || url.username || url.password || url.hash ||
      !/^[a-z0-9][a-z0-9.-]+\.[a-z]{2,}$/i.test(host) || isIP(host) ||
      /\.(?:local|localhost|internal|onion|home\.arpa)$/i.test(host)) throw invalid();
  return url;
}

async function resolvePublic(host, signal) {
  signal.throwIfAborted();
  // The system resolver cannot cancel an outstanding lookup. Bound how long we
  // wait and never start a connection after the total transfer deadline expires.
  let abort;
  const cancelled = new Promise((_, reject) => { abort = () => reject(unavailable()); });
  signal.addEventListener("abort", abort, { once: true });
  try {
    const found = await Promise.race([dns.lookup(host, { all: true, verbatim: true }), cancelled]);
    if (!found.length || !found.every(isPublic)) throw invalid();
    return found.find(entry => entry.family === 4) ?? found[0];
  } finally {
    signal.removeEventListener("abort", abort);
  }
}

export async function openImageSource(raw, signal) {
  const url = fileUrl(raw);
  const address = await resolvePublic(url.hostname, signal);
  signal.throwIfAborted();
  return new Promise((resolve, reject) => {
    // TLS validates the original hostname. Only the address chosen above may
    // be used for the socket; a second name lookup could change the target.
    const request = https.request(url, {
      method: "GET", agent: false, signal, family: address.family, servername: url.hostname,
      headers: { Accept: "image/png, image/jpeg, image/webp", "Accept-Encoding": "identity" },
      lookup: (_name, options, done) => {
        if (options.all) done(null, [address]);
        else done(null, address.address, address.family);
      },
    }, incoming => {
      const encoding = incoming.headers["content-encoding"];
      if (incoming.statusCode !== 200 || (encoding && encoding.toLowerCase() !== "identity")) {
        incoming.destroy();
        reject(unavailable());
        return;
      }
      const headers = new Headers();
      for (const key of ["content-length", "content-type"]) {
        if (typeof incoming.headers[key] === "string") headers.set(key, incoming.headers[key]);
      }
      resolve(new Response(Readable.toWeb(incoming), { headers }));
    });
    request.on("error", () => reject(unavailable()));
    request.end();
  });
}
