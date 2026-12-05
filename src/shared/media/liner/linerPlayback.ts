import { isIosRuntime } from "@/ios/detect";
import { getAuthSession, getValidAccessToken } from "@/shared/api/auth-session";
import { getApiBaseUrl } from "@/shared/api/baseUrl";
import { buildRoute } from "@/shared/api/route";
import type { ApiResponse, R2Plan } from "@/shared/contracts";
import { isAbortError } from "@/shared/utils/abort";
import { log } from "@/shared/utils/logger";

/** A presigned R2 url of the track's audio (`source: "r2"` plan). */
export type LinerAudioStream = R2Plan;

type PlaybackPlan = ApiResponse<"POST /v1/tracks/:trackId/playback">;

const REQUEST_TIMEOUT_MS = 5_000;
const STREAM_FAILED_BACKOFF_MS = 10 * 60_000;
const NETWORK_BACKOFF_MS = 60_000;

let pausedUntil = 0;
const unavailableUntil = new Map<string, number>();
function deferTrack(id: string, ms: number) {
  const now = Date.now();
  for (const [key, until] of unavailableUntil) {
    if (until <= now) unavailableUntil.delete(key);
  }
  unavailableUntil.set(id, now + ms);
}

function pause(ms: number, reason: string): void {
  pausedUntil = Date.now() + ms;
  log(
    "yellow",
    "playback",
    `liner audio paused for ${Math.round(ms / 1000)}s: ${reason}`,
  );
}

// the api answers every lookup with a plan: an r2 url, or "play it from the
// source yourself" with a reason. Budget, caps and a missing r2 come with
// retryAfterSeconds, the time before asking again makes sense. Null means:
// play from youtube / soundcloud
export async function resolveLinerStream(
  videoId: string,
  signal?: AbortSignal,
): Promise<LinerAudioStream | null> {
  if (
    Date.now() < Math.max(pausedUntil, unavailableUntil.get(videoId) ?? 0) ||
    !getAuthSession()?.accessToken
  )
    return null;
  const timeout = AbortSignal.timeout(REQUEST_TIMEOUT_MS);
  try {
    const token = await Promise.race([
      getValidAccessToken(),
      new Promise<null>((resolve) =>
        timeout.addEventListener("abort", () => resolve(null), { once: true }),
      ),
    ]);
    if (!token) return null;
    const { method, path } = buildRoute("POST /v1/tracks/:trackId/playback", {
      params: { trackId: videoId },
    });
    const res = await fetch(`${getApiBaseUrl()}${path}`, {
      credentials: "include",
      method,
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: "{}",
      signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
    });
    // 400 (an id the api does not take), 401, 500: play from the source
    if (!res.ok) return null;
    const plan = (await res.json()) as PlaybackPlan;
    if (plan.source === "r2") {
      // iOS 16 cannot play WebM/Ogg containers; allow audio/mp4 cleanly regardless of codec metadata.
      const mime = (plan.mimeType || "").toLowerCase();
      const isWebmOrOgg =
        mime.includes("webm") ||
        mime.includes("ogg") ||
        (!mime.includes("mp4") && plan.url.toLowerCase().includes(".webm"));
      if (isWebmOrOgg && isIosRuntime()) return null;
      return plan;
    }
    if (plan.retryAfterSeconds) {
      if (
        ["not_cached", "unavailable", "unsupported_provider"].includes(
          plan.reason,
        )
      )
        deferTrack(videoId, plan.retryAfterSeconds * 1000);
      else pause(plan.retryAfterSeconds * 1000, plan.reason);
    }
    return null;
  } catch (error) {
    if (isAbortError(error, signal) && signal?.aborted) throw error;
    pause(NETWORK_BACKOFF_MS, `lookup failed: ${String(error)}`);
    return null;
  }
}

export function markLinerStreamFailed(videoId: string): void {
  deferTrack(videoId, STREAM_FAILED_BACKOFF_MS);
}
