import { isIosRuntime } from "@/ios/detect";
import { asArray, asRecord } from "@/shared/utils/json";

export interface AudioFormat {
  itag: number;
  url: string;
  mimeType: string;
  bitrate: number;
  contentLength?: number;
  signatureCipher?: string;
}

export interface ResolvedAudioStream {
  url: string;
  mimeType: string;
  codec: "opus" | "aac";
  bitrate: number;
  itag: number;
  expiresAt: string | null;
  contentLength?: number;
  clientName?: string;
}

const PREFERRED_ITAGS = [251, 140, 250, 249, 139];

function toAudioFormat(raw: unknown): AudioFormat | null {
  const format = asRecord(raw);
  if (!format) return null;
  const { itag, mimeType } = format;
  const url = typeof format.url === "string" ? format.url : "";
  const signatureCipher =
    typeof format.signatureCipher === "string"
      ? format.signatureCipher
      : undefined;
  if (
    typeof itag !== "number" ||
    typeof mimeType !== "string" ||
    (!url && !signatureCipher)
  )
    return null;
  if (!mimeType.startsWith("audio/")) return null;
  const bitrate =
    typeof format.bitrate === "number"
      ? format.bitrate
      : Number(format.averageBitrate) || 0;
  const contentLength = Number(format.contentLength);
  return {
    itag,
    url,
    mimeType,
    bitrate,
    ...(Number.isFinite(contentLength) && contentLength > 0
      ? { contentLength }
      : {}),
    ...(signatureCipher ? { signatureCipher } : {}),
  };
}

export function extractAudioFormats(playerResponse: unknown): AudioFormat[] {
  const streamingData = asRecord(asRecord(playerResponse)?.streamingData);
  return asArray(streamingData?.adaptiveFormats)
    .map(toAudioFormat)
    .filter((format): format is AudioFormat => Boolean(format));
}

function browserPrefersAac(): boolean {
  if (typeof window === "undefined") return false;
  if (window.linerElectron?.platform === "ios") return true;
  if (typeof document !== "undefined") {
    try {
      const audio = document.createElement("audio");
      if (typeof audio.canPlayType === "function") {
        const opusSupport = audio.canPlayType('audio/webm; codecs="opus"');
        const aacSupport = audio.canPlayType('audio/mp4; codecs="mp4a.40.2"');
        if (!opusSupport && aacSupport) return true;
      }
    } catch {
      // ignore unsupported environments
    }
  }
  return false;
}

export function selectBestAudioFormat(
  formats: AudioFormat[],
  preferredCodec?: "opus" | "aac",
): AudioFormat | null {
  if (formats.length === 0) return null;
  if (isIosRuntime()) {
    formats = formats.filter(
      (format) => !/webm|ogg|opus/i.test(format.mimeType),
    );
  }
  const resolvedCodec =
    preferredCodec ?? (browserPrefersAac() ? "aac" : undefined);
  const aacOnly =
    resolvedCodec === "aac"
      ? formats.filter(
          (f) =>
            !f.mimeType.toLowerCase().includes("webm") &&
            !f.mimeType.toLowerCase().includes("opus"),
        )
      : formats;
  const pool = aacOnly.length > 0 ? aacOnly : formats;
  const order =
    resolvedCodec === "aac" ? [140, 139, 251, 250, 249] : PREFERRED_ITAGS;
  for (const itag of order) {
    const match = pool.find((format) => format.itag === itag);
    if (match) return match;
  }
  return [...pool].sort((a, b) => b.bitrate - a.bitrate)[0] ?? null;
}

function expiryFromUrl(url: string): string | null {
  try {
    const expire = Number(new URL(url).searchParams.get("expire"));
    return Number.isFinite(expire) && expire > 0
      ? new Date(expire * 1000).toISOString()
      : null;
  } catch {
    return null;
  }
}

export function toResolvedStream(format: AudioFormat): ResolvedAudioStream {
  const isOpus =
    format.mimeType.includes("opus") || format.mimeType.includes("webm");
  return {
    url: format.url,
    mimeType: format.mimeType.split(";")[0]?.trim() || "audio/webm",
    codec: isOpus ? "opus" : "aac",
    bitrate: format.bitrate || 160_000,
    itag: format.itag,
    expiresAt: expiryFromUrl(format.url),
    ...(format.contentLength ? { contentLength: format.contentLength } : {}),
  };
}

export function requiresBotCheck(playerResponse: unknown): boolean {
  return (
    asRecord(asRecord(playerResponse)?.playabilityStatus)?.status ===
    "LOGIN_REQUIRED"
  );
}

export function playabilityError(playerResponse: unknown): string | null {
  const status = asRecord(asRecord(playerResponse)?.playabilityStatus);
  if (!status || status.status === "OK") return null;
  return typeof status.reason === "string" && status.reason
    ? status.reason
    : `Playability status ${String(status.status)}`;
}
