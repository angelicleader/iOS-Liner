#!/usr/bin/env node
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DIST_DIR = path.resolve(__dirname, "../../dist-ios");
const PORT = Number(process.env.PORT || 47821);
const LINER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Liner/2.2.0 Chrome/142.0.0.0 Electron/44.9.3 Safari/537.36";

const ALLOWED_PROXY_DOMAINS = [
  "tryliner.fun",
  "youtube.com",
  "googlevideo.com",
  "ytimg.com",
  "ggpht.com",
  "googleusercontent.com",
  "soundcloud.com",
  "sndcdn.com",
  "soundcloud.cloud",
  "spotify.com",
  "spotifycdn.com",
  "spotify.link",
  "scdn.co",
  "deezer.com",
  "dzcdn.net",
  "music.apple.com",
  "mzstatic.com",
  "genius.com",
  "r2.cloudflarestorage.com",
];

function isAllowedProxyTarget(rawTarget) {
  try {
    const parsed = new URL(rawTarget);
    if (parsed.protocol !== "https:") return false;
    const host = parsed.hostname.toLowerCase();
    return ALLOWED_PROXY_DOMAINS.some(
      (domain) => host === domain || host.endsWith(`.${domain}`),
    );
  } catch {
    return false;
  }
}

let cachedEdgeKey = null;

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".wasm": "application/wasm",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ico": "image/x-icon",
};

const SKIP_REQ = new Set([
  "host",
  "connection",
  "origin",
  "referer",
  "x-liner-target-url",
  "accept-encoding",
  "content-length",
  "sec-fetch-site",
  "sec-fetch-mode",
  "sec-fetch-dest",
  "sec-fetch-user",
  "user-agent",
]);

const SKIP_RES = new Set([
  "connection",
  "keep-alive",
  "transfer-encoding",
  "content-encoding",
  "content-length",
  "access-control-allow-origin",
  "access-control-allow-headers",
  "access-control-allow-methods",
  "access-control-allow-credentials",
  "access-control-expose-headers",
]);

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

const server = http.createServer(async (req, res) => {
  const origin = req.headers.origin || "*";
  const urlObj = new URL(
    req.url || "/",
    `http://${req.headers.host || "localhost"}`,
  );

  if (req.method === "OPTIONS") {
    res.writeHead(200, {
      "Access-Control-Allow-Origin": origin,
      "Access-Control-Allow-Credentials": "true",
      "Access-Control-Allow-Headers":
        "*, authorization, content-type, range, x-liner-signature, x-liner-timestamp, x-liner-nonce, x-liner-edge, x-api-version, x-liner-platform, x-liner-version, x-liner-os, x-liner-target-url",
      "Access-Control-Allow-Methods":
        "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS",
      "Access-Control-Max-Age": "600",
    });
    res.end();
    return;
  }

  if (urlObj.pathname === "/__liner_proxy") {
    const target =
      req.headers["x-liner-target-url"] || urlObj.searchParams.get("url");
    if (!target || !isAllowedProxyTarget(String(target))) {
      res.writeHead(403, { "Content-Type": "text/plain" });
      res.end("Target host not allowed");
      return;
    }

    const fwdHeaders = {};
    let customUa = null;
    for (const [k, v] of Object.entries(req.headers)) {
      const lower = k.toLowerCase();
      if (lower === "x-liner-user-agent") {
        customUa = String(v);
        continue;
      }
      if (SKIP_REQ.has(lower) || v == null) continue;
      const val = Array.isArray(v) ? v.join(", ") : String(v);
      if (lower === "x-liner-edge" && val) {
        cachedEdgeKey = val;
      }
      fwdHeaders[k] = val;
    }
    const targetHost = new URL(String(target)).hostname.toLowerCase();
    if (
      (targetHost === "api.tryliner.fun" ||
        targetHost === "staging.tryliner.fun") &&
      cachedEdgeKey &&
      !Object.keys(fwdHeaders).some((k) => k.toLowerCase() === "x-liner-edge")
    ) {
      fwdHeaders["x-liner-edge"] = cachedEdgeKey;
    }
    fwdHeaders["User-Agent"] = customUa || LINER_UA;
    if (
      targetHost === "youtube.com" ||
      targetHost.endsWith(".youtube.com") ||
      targetHost === "googlevideo.com" ||
      targetHost.endsWith(".googlevideo.com")
    ) {
      const ytOrigin = String(target).includes("://www.youtube.com/")
        ? "https://www.youtube.com"
        : "https://music.youtube.com";
      fwdHeaders["Origin"] = ytOrigin;
      fwdHeaders["Referer"] = `${ytOrigin}/`;
    } else if (
      targetHost === "music.apple.com" ||
      targetHost.endsWith(".music.apple.com")
    ) {
      fwdHeaders["Origin"] = "https://music.apple.com";
      fwdHeaders["Referer"] = "https://music.apple.com/";
    } else if (
      targetHost === "soundcloud.com" ||
      targetHost.endsWith(".soundcloud.com") ||
      targetHost.endsWith(".sndcdn.com")
    ) {
      fwdHeaders["Origin"] = "https://soundcloud.com";
      fwdHeaders["Referer"] = "https://soundcloud.com/";
    }

    try {
      const body =
        req.method !== "GET" && req.method !== "HEAD"
          ? await readBody(req)
          : undefined;
      const upstream = await fetch(String(target), {
        method: req.method,
        headers: fwdHeaders,
        body: body && body.length > 0 ? body : undefined,
      });
      const buf =
        req.method === "HEAD"
          ? Buffer.alloc(0)
          : Buffer.from(await upstream.arrayBuffer());
      const outHeaders = {};
      upstream.headers.forEach((v, k) => {
        if (!SKIP_RES.has(k.toLowerCase())) outHeaders[k] = v;
      });
      outHeaders["Access-Control-Allow-Origin"] = origin;
      outHeaders["Access-Control-Allow-Credentials"] = "true";
      outHeaders["Access-Control-Expose-Headers"] =
        "*, date, x-instance, cf-mitigated, retry-after, x-request-id, content-range, accept-ranges";
      outHeaders["Content-Length"] = String(buf.length);
      res.writeHead(upstream.status, outHeaders);
      res.end(buf);
    } catch (err) {
      res.writeHead(502, {
        "Content-Type": "text/plain",
        "Access-Control-Allow-Origin": origin,
      });
      res.end(
        `Proxy error: ${err instanceof Error ? err.message : String(err)}`,
      );
    }
    return;
  }

  let rel = decodeURIComponent(urlObj.pathname);
  if (rel === "/" || rel === "") rel = "/index.html";
  const filePath = path.join(DIST_DIR, rel.replace(/^\/+/, ""));
  let resolved = filePath;
  if (!fs.existsSync(resolved) || fs.statSync(resolved).isDirectory()) {
    resolved = path.join(DIST_DIR, "index.html");
  }
  const ext = path.extname(resolved).toLowerCase();
  const mime = MIME[ext] || "application/octet-stream";

  if (path.basename(resolved) === "index.html") {
    let html = fs.readFileSync(resolved, "utf8");
    html = html.replace(
      "<head>",
      `<head><script>window.__linerIosPreviewProxy=true;</script>`,
    );
    res.writeHead(200, {
      "Content-Type": mime,
      "Cache-Control": "no-store",
    });
    res.end(html);
    return;
  }

  const stat = fs.statSync(resolved);
  res.writeHead(200, {
    "Content-Type": mime,
    "Content-Length": String(stat.size),
    "Access-Control-Allow-Origin": "*",
  });
  fs.createReadStream(resolved).pipe(res);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`Liner iOS Test Preview Server running on port ${PORT}:`);
  console.log(`  Local:   http://127.0.0.1:${PORT}/`);
  const nets = os.networkInterfaces();
  for (const [name, addrs] of Object.entries(nets)) {
    for (const addr of addrs || []) {
      if (addr.family === "IPv4" && !addr.internal) {
        console.log(`  LAN (${name}): http://${addr.address}:${PORT}/`);
      }
    }
  }
});
