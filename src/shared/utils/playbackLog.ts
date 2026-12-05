export interface PlaybackLogEntry {
  at: number;
  tag: string;
  message: string;
}

export const PLAYBACK_LOG_LIMIT = 200;
export const PLAYBACK_LOG_TAGS = new Set(["playback", "audio", "download"]);

const URL_PATTERN = /\b(?:https?|blob|file|liner-local):\/\/[^\s"'<>)]+/gi;
const TOKEN_PATTERN = /[A-Za-z0-9_\-%+/=.]{48,}/g;
const SECRET_PARAM_PATTERN =
  /\b(pot|sig|signature|lsig|token|access_token|authorization|bearer|n)=([^\s&;,]+)/gi;

const entries: PlaybackLogEntry[] = [];

function describeUrl(raw: string): string {
  try {
    const url = new URL(raw);
    if (url.protocol === "blob:") return "blob:[local]";
    if (url.protocol === "file:" || url.protocol === "liner-local:") {
      const name = url.pathname.split("/").pop() ?? "";
      return `${url.protocol}//[local]/${name}`;
    }
    const path = url.pathname.length > 40 ? "/…" : url.pathname;
    return `${url.protocol}//${url.host}${path}${url.search ? "?…" : ""}`;
  } catch {
    return "[url]";
  }
}

export function redactPlaybackText(text: string): string {
  return text
    .replace(URL_PATTERN, describeUrl)
    .replace(SECRET_PARAM_PATTERN, "$1=…")
    .replace(TOKEN_PATTERN, "[redacted]");
}

export function recordPlaybackEvent(tag: string, message: string): void {
  entries.push({ at: Date.now(), tag, message: redactPlaybackText(message) });
  if (entries.length > PLAYBACK_LOG_LIMIT)
    entries.splice(0, entries.length - PLAYBACK_LOG_LIMIT);
}

export function readPlaybackLog(): PlaybackLogEntry[] {
  return entries.slice();
}

export function clearPlaybackLog(): void {
  entries.length = 0;
}

export function describeStreamUrl(raw: string): string {
  return describeUrl(raw);
}
