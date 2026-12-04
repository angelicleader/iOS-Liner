import { isIosNativeShell } from "./detect";

// Mirrors OPEN_CORS_DOMAINS in electron/cors.ts so WKWebView requests
// to Liner API, YouTube, SoundCloud, R2, and cover/import hosts never hit CORS blocks.
const PROXY_DOMAINS = [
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

let installed = false;

export function getIosLocalOrigin(): string | null {
  if (isIosNativeShell()) {
    const port = window.__linerIosNative?.port;
    return port ? `http://127.0.0.1:${port}` : null;
  }
  if (
    typeof window !== "undefined" &&
    (window as Window & { __linerIosPreviewProxy?: boolean })
      .__linerIosPreviewProxy
  ) {
    return window.location.origin;
  }
  return null;
}

export function shouldProxyUrl(rawUrl: string): boolean {
  let parsed: URL;
  try {
    parsed = new URL(
      rawUrl,
      typeof location !== "undefined" ? location.href : undefined,
    );
  } catch {
    return false;
  }
  if (parsed.protocol !== "https:" && parsed.protocol !== "http:") return false;
  if (
    parsed.hostname === "127.0.0.1" ||
    parsed.hostname === "localhost" ||
    parsed.hostname === "[::1]"
  ) {
    return false;
  }
  return PROXY_DOMAINS.some(
    (domain) =>
      parsed.hostname === domain || parsed.hostname.endsWith(`.${domain}`),
  );
}

export function toIosProxyUrl(rawUrl: string): string {
  const origin = getIosLocalOrigin();
  if (!origin || !shouldProxyUrl(rawUrl)) return rawUrl;
  return `${origin}/__liner_proxy?url=${encodeURIComponent(rawUrl)}`;
}

export function rewriteLocalProtocolUrl(rawUrl: string): string {
  const origin = getIosLocalOrigin();
  if (!origin || !rawUrl.startsWith("liner-local://")) return rawUrl;
  return `${origin}/__liner_local/${rawUrl.slice("liner-local://".length)}`;
}

function normalizeUrlInput(input: RequestInfo | URL): string {
  if (typeof input === "string") return input;
  if (input instanceof URL) return input.toString();
  return input.url;
}

export function installIosNetworkProxy(): void {
  if (installed) return;
  const localOrigin = getIosLocalOrigin();
  if (!localOrigin) return;
  installed = true;

  const nativeFetch = window.fetch.bind(window);

  window.fetch = async (
    input: RequestInfo | URL,
    init?: RequestInit,
  ): Promise<Response> => {
    const rawUrl = normalizeUrlInput(input);

    if (rawUrl.startsWith("liner-local://")) {
      return nativeFetch(rewriteLocalProtocolUrl(rawUrl), init);
    }

    if (!shouldProxyUrl(rawUrl)) {
      return nativeFetch(input, init);
    }

    const baseHeaders = new Headers(
      input instanceof Request ? input.headers : undefined,
    );
    if (init?.headers) {
      new Headers(init.headers).forEach((value, key) => {
        baseHeaders.set(key, value);
      });
    }
    baseHeaders.set("x-liner-target-url", rawUrl);

    const method =
      init?.method ?? (input instanceof Request ? input.method : "GET");
    let body: BodyInit | null | undefined = init?.body;
    if (
      body === undefined &&
      input instanceof Request &&
      method !== "GET" &&
      method !== "HEAD"
    ) {
      try {
        body = await input.clone().arrayBuffer();
      } catch {
        body = undefined;
      }
    }

    const proxyEndpoint = `${localOrigin}/__liner_proxy?url=${encodeURIComponent(rawUrl)}`;
    return nativeFetch(proxyEndpoint, {
      method,
      headers: baseHeaders,
      body,
      signal:
        init?.signal ?? (input instanceof Request ? input.signal : undefined),
      credentials: "same-origin",
      redirect: init?.redirect ?? "follow",
    });
  };

  // Route HTMLAudioElement remote streams through the localhost Range proxy
  // so <audio crossOrigin="anonymous"> + WebAudio EQ/PitchShifter never fail CORS on iOS 16.
  try {
    const audioSrcDesc = Object.getOwnPropertyDescriptor(
      HTMLMediaElement.prototype,
      "src",
    );
    if (audioSrcDesc?.configurable && audioSrcDesc.set && audioSrcDesc.get) {
      Object.defineProperty(HTMLMediaElement.prototype, "src", {
        configurable: true,
        enumerable: true,
        get() {
          return audioSrcDesc.get!.call(this);
        },
        set(value: string) {
          if (typeof value === "string") {
            if (value.startsWith("liner-local://")) {
              audioSrcDesc.set!.call(this, rewriteLocalProtocolUrl(value));
              return;
            }
            if (shouldProxyUrl(value)) {
              audioSrcDesc.set!.call(this, toIosProxyUrl(value));
              return;
            }
          }
          audioSrcDesc.set!.call(this, value);
        },
      });
    }
  } catch {
    // Non-fatal if WebKit marks prototype src non-configurable
  }

  // Route crossOrigin images (used by Kawarp WebGL shader & cover palette extraction)
  // through the localhost CORS proxy so WebGL texImage2D never throws SecurityError.
  try {
    const imgSrcDesc = Object.getOwnPropertyDescriptor(
      HTMLImageElement.prototype,
      "src",
    );
    if (imgSrcDesc?.configurable && imgSrcDesc.set && imgSrcDesc.get) {
      Object.defineProperty(HTMLImageElement.prototype, "src", {
        configurable: true,
        enumerable: true,
        get() {
          return imgSrcDesc.get!.call(this);
        },
        set(value: string) {
          if (typeof value === "string") {
            if (value.startsWith("liner-local://")) {
              imgSrcDesc.set!.call(this, rewriteLocalProtocolUrl(value));
              return;
            }
            if (this.crossOrigin && shouldProxyUrl(value)) {
              imgSrcDesc.set!.call(this, toIosProxyUrl(value));
              return;
            }
          }
          imgSrcDesc.set!.call(this, value);
        },
      });
    }
  } catch {
    // Non-fatal if WebKit marks prototype src non-configurable
  }
}
