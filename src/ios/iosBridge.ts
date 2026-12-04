import type {
  DeeplinkTarget,
  ElectronCacheStats,
  LinerElectronApi,
} from "../../electron/preload";
import type {
  AuthRefreshResult,
  StoredAuthSession,
} from "../../electron/auth-session-store";
import type {
  LocalImportResult,
  LocalLibraryUsage,
  LocalTrackRecord,
} from "../../electron/local-tracks/types";
import type {
  SavedLibraryUsage,
  SavedLyricsState,
  SavedTrackInput,
  SavedTrackRecord,
  SavedTracksPartUsage,
} from "../../electron/saved-tracks/types";
import type { TvSession as YoutubeTvSession } from "../../electron/youtube/tv-session";
import type { SolveResult as YoutubeSolveResult } from "../../electron/youtube/n-solver";
import { APP_VERSION } from "@/shared/config/version";
import { isIosBuild, isIosNativeShell, postIosMessage } from "./detect";
import { installIosPolyfills } from "./polyfills";
import { installIosNetworkProxy } from "./proxyFetch";
import {
  getServerTimeOffset,
  signCoverUrlWasm,
  signRawPayloadWasm,
  signRequestWasm,
  syncServerTime,
} from "./wasmSigner";

const AUTH_STORAGE_KEY = "liner_auth_session";
const YT_AUTH_STORAGE_KEY = "liner_youtube_auth_session";
const DEAD_REFRESH_CODES = new Set([
  "INVALID_REFRESH_TOKEN",
  "REFRESH_SESSION_EXPIRED",
]);
const REFRESH_PATH = "/v1/auth/refresh";

interface PendingNativeRpc {
  resolve: (value: unknown) => void;
  reject: (reason: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

const pendingRpcs = new Map<string, PendingNativeRpc>();
let rpcCounter = 0;

function invokeIosNative<T>(
  action: string,
  payload: Record<string, unknown> = {},
  timeoutMs = 25_000,
): Promise<T> {
  if (!isIosNativeShell()) {
    return Promise.reject(
      new Error(`iOS native bridge unavailable for ${action}`),
    );
  }
  const requestId = `ios_${Date.now()}_${++rpcCounter}`;
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => {
      pendingRpcs.delete(requestId);
      reject(new Error(`iOS bridge timeout: ${action}`));
    }, timeoutMs);

    pendingRpcs.set(requestId, {
      resolve: resolve as (value: unknown) => void,
      reject,
      timer,
    });

    const sent = postIosMessage({ action, requestId, ...payload });
    if (!sent) {
      clearTimeout(timer);
      pendingRpcs.delete(requestId);
      reject(new Error(`Failed to send iOS bridge message: ${action}`));
    }
  });
}

function parseStoredSession(raw: unknown): StoredAuthSession | null {
  if (!raw || typeof raw !== "object") return null;
  const candidate = raw as Record<string, unknown>;
  if (
    typeof candidate.accessToken === "string" &&
    candidate.accessToken.length > 0 &&
    typeof candidate.refreshToken === "string" &&
    candidate.refreshToken.length > 0
  ) {
    return candidate as StoredAuthSession;
  }
  return null;
}

function readLocalSession(key: string): StoredAuthSession | null {
  try {
    const raw = localStorage.getItem(key);
    return raw ? parseStoredSession(JSON.parse(raw)) : null;
  } catch {
    return null;
  }
}

function writeLocalSession(
  key: string,
  session: StoredAuthSession | null,
): void {
  try {
    if (session) {
      localStorage.setItem(key, JSON.stringify(session));
    } else {
      localStorage.removeItem(key);
    }
  } catch {
    // ignore private mode / quota issues
  }
}

declare global {
  interface Window {
    __linerIosResolveRpc?: (
      requestId: string,
      value: unknown,
      error?: string,
    ) => void;
    __linerIosDispatchDeeplink?: (target: DeeplinkTarget) => void;
    __linerIosRemoteCommand?: (command: {
      type:
        | "play"
        | "pause"
        | "toggle"
        | "next"
        | "previous"
        | "seek"
        | "skipForward"
        | "skipBackward";
      positionSec?: number;
      deltaSec?: number;
    }) => void;
  }
}

let bridgeInstalled = false;

export function installIosBridge(): boolean {
  if (typeof window === "undefined") return false;
  installIosPolyfills();

  // Do not overwrite an existing real Electron preload bridge
  if (window.linerElectron) return false;
  if (!isIosBuild() && !isIosNativeShell()) return false;
  if (bridgeInstalled) return true;
  bridgeInstalled = true;

  document.documentElement.dataset.platform = "ios";
  document.documentElement.classList.add("ios-app");

  installIosNetworkProxy();

  // RPC response hook invoked by Swift evaluateJavaScript
  window.__linerIosResolveRpc = (requestId, value, error) => {
    const entry = pendingRpcs.get(requestId);
    if (!entry) return;
    pendingRpcs.delete(requestId);
    clearTimeout(entry.timer);
    if (error) {
      entry.reject(new Error(error));
    } else {
      entry.resolve(value);
    }
  };

  // Deeplink listener registry
  const deeplinkListeners = new Set<(target: DeeplinkTarget) => void>();
  const queuedDeeplinks: DeeplinkTarget[] = [];

  window.__linerIosDispatchDeeplink = (target: DeeplinkTarget) => {
    if (!target?.type || !target?.id) return;
    if (deeplinkListeners.size === 0) {
      queuedDeeplinks.push(target);
      return;
    }
    for (const cb of deeplinkListeners) {
      try {
        cb(target);
      } catch {
        // ignore listener failure
      }
    }
  };

  // Hydrate auth sessions synchronously from Swift bootstrap config or localStorage
  let currentAuthSession: StoredAuthSession | null =
    parseStoredSession(window.__linerIosNative?.initialAuthSession) ??
    readLocalSession(AUTH_STORAGE_KEY);
  let currentYoutubeSession: StoredAuthSession | null =
    parseStoredSession(window.__linerIosNative?.initialYoutubeAuthSession) ??
    readLocalSession(YT_AUTH_STORAGE_KEY);

  const authListeners = new Set<(session: StoredAuthSession | null) => void>();
  let inFlightRefresh: Promise<AuthRefreshResult> | null = null;

  const commitAuthSession = (next: StoredAuthSession | null) => {
    currentAuthSession = next;
    writeLocalSession(AUTH_STORAGE_KEY, next);
    postIosMessage({ action: "setAuthSession", session: next });
    for (const cb of authListeners) {
      try {
        cb(next);
      } catch {
        // ignore listener failure
      }
    }
  };

  const refreshAuth = async (input: {
    apiBaseUrl: string;
    refreshToken?: string;
  }): Promise<AuthRefreshResult> => {
    const current = currentAuthSession;
    if (!current) return { outcome: "no_session", session: null };
    if (
      input.refreshToken &&
      input.refreshToken !== current.refreshToken &&
      !inFlightRefresh
    ) {
      return { outcome: "rotated", session: current };
    }
    if (inFlightRefresh) return inFlightRefresh;

    inFlightRefresh = (async (): Promise<AuthRefreshResult> => {
      const base = input.apiBaseUrl.replace(/\/+$/, "");
      let reason = "";
      for (let attempt = 0; attempt < 2; attempt++) {
        try {
          const body = JSON.stringify({ refreshToken: current.refreshToken });
          const signed = await signRequestWasm({
            method: "POST",
            path: REFRESH_PATH,
            body,
          });
          const res = await fetch(`${base}${REFRESH_PATH}`, {
            method: "POST",
            credentials: "include",
            headers: {
              "Content-Type": "application/json",
              "x-liner-signature": signed.signature,
              "x-liner-timestamp": String(signed.timestamp),
              "x-liner-nonce": signed.nonce,
            },
            body,
          });

          const dateHeader = res.headers.get("date");
          if (dateHeader) syncServerTime(dateHeader);

          if (res.ok) {
            const parsed = (await res.json()) as Partial<StoredAuthSession>;
            const merged = parseStoredSession({
              ...current,
              ...parsed,
              user: parsed.user ?? current.user,
            });
            if (!merged) {
              return {
                outcome: "transient",
                session: currentAuthSession,
                reason: "malformed refresh response",
              };
            }
            if (currentAuthSession?.refreshToken !== current.refreshToken) {
              return { outcome: "rotated", session: currentAuthSession };
            }
            commitAuthSession(merged);
            return { outcome: "refreshed", session: merged };
          }

          let code = "";
          try {
            const data = (await res.json()) as Record<string, unknown>;
            code = typeof data?.code === "string" ? data.code : "";
          } catch {
            // ignore non-json error body
          }
          reason = [String(res.status), code].filter(Boolean).join(" ");
          if (res.status !== 401 && res.status !== 403) break;
          if (DEAD_REFRESH_CODES.has(code)) {
            if (currentAuthSession?.refreshToken === current.refreshToken) {
              commitAuthSession(null);
            }
            return {
              outcome: currentAuthSession ? "rotated" : "signed_out",
              session: currentAuthSession,
              reason,
            };
          }
        } catch (err) {
          return {
            outcome: "transient",
            session: currentAuthSession,
            reason: err instanceof Error ? err.message : String(err),
          };
        }
      }
      return { outcome: "transient", session: currentAuthSession, reason };
    })().finally(() => {
      inFlightRefresh = null;
    });

    return inFlightRefresh;
  };

  // Intercept window.open so OAuth (Google / Discord) opens natively in SFSafariViewController / Safari
  if (isIosNativeShell()) {
    try {
      const originalOpen = window.open.bind(window);
      window.open = (
        url?: string | URL,
        target?: string,
        features?: string,
      ): Window | null => {
        const urlString =
          typeof url === "string"
            ? url
            : url instanceof URL
              ? url.toString()
              : "";
        if (urlString && /^https?:\/\//i.test(urlString)) {
          postIosMessage({ action: "openExternalUrl", url: urlString });
          return null;
        }
        return originalOpen(url, target, features);
      };
    } catch {
      // Non-fatal if window.open is read-only
    }
  }

  const noopUnsub = () => () => {};

  const api: LinerElectronApi = {
    platform: "ios",
    isHyprland: false,
    minimize: async () => {},
    toggleMaximize: async () => {},
    toggleFullScreen: async () => {},
    close: async () => {},
    isMaximized: async () => true,
    isFullScreen: async () => true,
    getRememberWindowBounds: async () => false,
    setRememberWindowBounds: async () => false,
    onWindowStateChange: noopUnsub,
    onWindowRestored: noopUnsub,
    onWindowMinimized: noopUnsub,
    notePresence: () => {},
    warmOverlay: () => {},
    dragStart: () => {},
    dragMove: () => {},
    dragEnd: () => {},

    // Exact Liner WASM request signer (identical HMAC signatures & canonical headers)
    signRequest: async (input) => {
      try {
        return await signRequestWasm(input);
      } catch (err) {
        return { error: err instanceof Error ? err.message : String(err) };
      }
    },
    syncServerTime: async (dateHeaderOrMs) => syncServerTime(dateHeaderOrMs),
    setEdgeKey: (key) => {
      postIosMessage({ action: "setEdgeKey", key: key ?? null });
    },
    getServerTimeOffset: async () => getServerTimeOffset(),
    signCoverUrl: async (payload) => signCoverUrlWasm(payload),
    signRawPayload: async (payload) => signRawPayloadWasm(payload),

    authSession: {
      get: () => currentAuthSession,
      set: async (next) => {
        const parsed = parseStoredSession(next);
        commitAuthSession(parsed);
        return parsed;
      },
      refresh: refreshAuth,
      onChange: (cb) => {
        authListeners.add(cb);
        return () => {
          authListeners.delete(cb);
        };
      },
    },

    youtubeAuthSession: {
      get: () => currentYoutubeSession,
      set: async (next) => {
        const parsed = parseStoredSession(next);
        currentYoutubeSession = parsed;
        writeLocalSession(YT_AUTH_STORAGE_KEY, parsed);
        postIosMessage({ action: "setYoutubeAuthSession", session: parsed });
        return parsed;
      },
    },

    onDeeplink: (cb) => {
      deeplinkListeners.add(cb);
      if (queuedDeeplinks.length > 0) {
        const pending = queuedDeeplinks.splice(0, queuedDeeplinks.length);
        for (const target of pending) {
          try {
            cb(target);
          } catch {
            // ignore
          }
        }
      }
      return () => {
        deeplinkListeners.delete(cb);
      };
    },

    diagnoseNetwork: async (hosts) => ({
      dns: hosts.map((host) => ({ host, ok: true, ms: 0 })),
      tcp: hosts.map((host) => ({ host, port: 443, ok: true, ms: 0 })),
      tls: hosts.map((host) => ({ host, ok: true, ms: 0 })),
      controls: [],
      trace: null,
      platform: "ios",
    }),

    probeNetwork: async (options) => {
      const apiBase = (options?.apiUrl || "https://api.tryliner.fun").replace(
        /\/+$/,
        "",
      );
      const probe = async (url: string) => {
        try {
          const res = await fetch(url, {
            method: "HEAD",
            signal: AbortSignal.timeout(6000),
          });
          return { ok: res.status < 500, status: res.status, failure: null };
        } catch (err) {
          const isTimeout =
            err instanceof Error &&
            (err.name === "TimeoutError" || err.name === "AbortError");
          return {
            ok: false,
            failure: (isTimeout ? "timeout" : "failed") as "timeout" | "failed",
          };
        }
      };
      const [apiRes, ytRes] = await Promise.all([
        probe(`${apiBase}/health`),
        probe("https://music.youtube.com/"),
      ]);
      const online = typeof navigator !== "undefined" ? navigator.onLine : true;
      return {
        internet: online || apiRes.ok || ytRes.ok,
        cloudflare: apiRes.ok,
        api: apiRes,
        youtube: ytRes.ok,
        youtubeFailure: ytRes.ok ? null : ytRes.failure,
        country: null,
        remoteStatus: null,
      };
    },

    openDownloads: async () => false,
    openExportFolder: async () => false,
    setAppIcon: async () => {},
    getAppVersion: async () => window.__linerIosNative?.version || APP_VERSION,

    getCacheStats: async (): Promise<ElectronCacheStats> => {
      if (isIosNativeShell()) {
        try {
          return await invokeIosNative<ElectronCacheStats>("getCacheStats");
        } catch {
          // fall through to browser estimate
        }
      }
      let usage = 0;
      try {
        const est = await navigator.storage?.estimate?.();
        usage = est?.usage ?? 0;
      } catch {
        // ignore
      }
      return {
        cacheSize: usage,
        httpCacheSize: 0,
        codeCacheSize: 0,
        serviceWorkerSize: 0,
        indexedDbSize: usage,
        localStorageSize: 0,
        blobStorageSize: 0,
        cachePath: "Library/Caches/Liner",
      };
    },
    openCacheFolder: async () => false,
    clearCoversCache: async () => {
      if (isIosNativeShell()) {
        await invokeIosNative("clearCoversCache").catch(() => false);
      }
      return true;
    },
    clearAudioCache: async () => {
      if (isIosNativeShell()) {
        await invokeIosNative("clearAudioCache").catch(() => false);
      }
      return true;
    },
    clearHttpCache: async () => {
      if (isIosNativeShell()) {
        await invokeIosNative("clearHttpCache").catch(() => false);
      }
      return true;
    },

    // Updates handled manually via TrollStore Lite / Sileo on iOS
    checkForUpdates: async () => ({ available: false }),
    downloadUpdate: async () => ({ success: false }),
    quitAndInstall: async () => false,
    onUpdateAvailable: noopUnsub,
    onUpdateDownloadProgress: noopUnsub,
    onUpdateDownloaded: noopUnsub,
    onUpdateError: noopUnsub,

    // Desktop-only integrations (safe no-ops on iOS)
    touchbarUpdateState: () => {},
    onTouchBarAction: noopUnsub,
    sendTouchBarAction: () => {},
    getTouchBarInitialState: async () => null,
    onTouchBarRequestSync: noopUnsub,
    overlayUpdateState: () => {},
    overlayReady: () => {},
    onOverlayAction: noopUnsub,
    sendOverlayAction: () => {},
    toggleOverlay: async () => false,
    isOverlayOpen: async () => false,
    closeOverlay: () => {},
    onOverlayState: noopUnsub,
    getOverlayInitialState: async () => null,
    updateOverlaySettings: () => {},
    pauseOverlayShortcuts: () => {},
    getShortcutStatus: async () => ({}),
    onShortcutStatus: noopUnsub,
    onOverlaySettingsChanged: noopUnsub,
    onOverlayVisibility: noopUnsub,
    setOverlayAuthenticated: () => {},
    discordUpdateState: () => {},
    discordUpdateSettings: () => {},
    getDiscordStatus: async () => ({ connected: false }),

    // YouTube worker RPC bridged to hidden WKWebView on iOS
    mintPoToken: (identifier) =>
      invokeIosNative<string>("youtubeMintPoToken", { identifier }, 20_000),
    youtubeTvSession: () =>
      invokeIosNative<YoutubeTvSession>("youtubeTvSession", {}, 20_000),
    youtubeSolveN: (playerId, values) =>
      invokeIosNative<YoutubeSolveResult>(
        "youtubeSolveN",
        { playerId, values },
        20_000,
      ),
    youtubePlayerEval: (script, env) =>
      invokeIosNative<Record<string, string>>(
        "youtubePlayerEval",
        { script, env },
        15_000,
      ),

    // Local tracks bridged to iOS Documents & UIDocumentPickerViewController
    localTracksList: async (): Promise<LocalTrackRecord[]> =>
      isIosNativeShell()
        ? invokeIosNative<LocalTrackRecord[]>("localTracksList").catch(() => [])
        : [],
    localTracksImport: async (paths): Promise<LocalImportResult> =>
      isIosNativeShell()
        ? invokeIosNative<LocalImportResult>("localTracksImport", { paths })
        : { added: [], duplicates: 0, failed: [] },
    localTracksPick: async (): Promise<LocalImportResult | null> =>
      isIosNativeShell()
        ? invokeIosNative<LocalImportResult | null>(
            "localTracksPick",
            {},
            120_000,
          )
        : null,
    localTracksRemove: async (ids) => {
      if (isIosNativeShell()) {
        await invokeIosNative("localTracksRemove", { ids });
      }
    },
    localTracksRemoveAll: async () =>
      isIosNativeShell()
        ? invokeIosNative<number>("localTracksRemoveAll").catch(() => 0)
        : 0,
    localTracksUsage: async (): Promise<LocalLibraryUsage> =>
      isIosNativeShell()
        ? invokeIosNative<LocalLibraryUsage>("localTracksUsage").catch(() => ({
            bytes: 0,
            count: 0,
          }))
        : { bytes: 0, count: 0 },

    // Saved offline tracks bridged to iOS Application Support storage
    savedTracksList: async (): Promise<SavedTrackRecord[]> =>
      isIosNativeShell()
        ? invokeIosNative<SavedTrackRecord[]>("savedTracksList").catch(() => [])
        : [],
    savedTracksSave: async (
      input: SavedTrackInput,
    ): Promise<SavedTrackRecord | null> => {
      if (!isIosNativeShell()) return null;
      const toBase64 = (bytes: Uint8Array): string => {
        let binary = "";
        const chunk = 0x8000;
        for (let i = 0; i < bytes.length; i += chunk) {
          binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
        }
        return btoa(binary);
      };
      const audioBase64 = toBase64(input.audio);
      const coverBase64 = input.cover ? toBase64(input.cover.data) : null;
      return invokeIosNative<SavedTrackRecord | null>(
        "savedTracksSave",
        {
          meta: input.meta,
          mimeType: input.mimeType,
          audioBase64,
          coverBase64,
          coverMimeType: input.cover?.mimeType ?? null,
          lyricsState: input.lyricsState ?? null,
          lyrics: input.lyrics ?? null,
        },
        60_000,
      );
    },
    savedTracksRemove: async (trackIds) =>
      isIosNativeShell()
        ? invokeIosNative<number>("savedTracksRemove", { trackIds }).catch(
            () => 0,
          )
        : 0,
    savedTracksRemoveAll: async () =>
      isIosNativeShell()
        ? invokeIosNative<number>("savedTracksRemoveAll").catch(() => 0)
        : 0,
    savedTracksUsage: async (): Promise<SavedLibraryUsage> =>
      isIosNativeShell()
        ? invokeIosNative<SavedLibraryUsage>("savedTracksUsage").catch(() => ({
            bytes: 0,
            count: 0,
            freeBytes: null,
          }))
        : { bytes: 0, count: 0, freeBytes: null },
    savedTracksUsageOf: async (trackIds): Promise<SavedTracksPartUsage> =>
      isIosNativeShell()
        ? invokeIosNative<SavedTracksPartUsage>("savedTracksUsageOf", {
            trackIds,
          }).catch(() => ({ bytes: 0, count: 0 }))
        : { bytes: 0, count: 0 },
    savedTracksOpenFolder: async () => false,
    savedTracksGetLyrics: async (trackId) =>
      isIosNativeShell()
        ? invokeIosNative<unknown | null>("savedTracksGetLyrics", {
            trackId,
          }).catch(() => null)
        : null,
    savedTracksSetLyrics: async (
      trackId: string,
      state: SavedLyricsState,
      lyrics?: unknown,
    ) =>
      isIosNativeShell()
        ? invokeIosNative<boolean>("savedTracksSetLyrics", {
            trackId,
            state,
            lyrics: lyrics ?? null,
          }).catch(() => false)
        : false,

    pathForFile: (file) => (file as File & { path?: string }).path ?? file.name,
  };

  window.linerElectron = api;
  return true;
}

export function syncIosStatusBarTheme(theme: "dark" | "light"): void {
  postIosMessage({ action: "setTheme", theme });
}

export function syncIosNowPlaying(
  payload: {
    title: string;
    artist: string;
    album?: string;
    coverUrl?: string;
    durationSec: number;
    positionSec: number;
    playbackRate: number;
    isPlaying: boolean;
  } | null,
): void {
  postIosMessage({ action: "updateNowPlaying", nowPlaying: payload });
}
