import { describeStreamUrl } from "@/shared/utils/playbackLog";
import type { PlaybackStream } from "./playbackStream";

export function describePlaybackStream(stream: PlaybackStream): string {
  const parts = [
    `source=${stream.source ?? "unknown"}`,
    stream.clientName ? `client=${stream.clientName}` : null,
    `mime=${stream.mimeType || "unknown"}`,
    `codec=${stream.codec || "unknown"}`,
    stream.itag ? `itag=${stream.itag}` : null,
    stream.bitrate ? `bitrate=${stream.bitrate}` : null,
    stream.contentLength ? `bytes=${stream.contentLength}` : null,
    stream.blob
      ? `blob=${stream.blob.size}`
      : `url=${describeStreamUrl(stream.url)}`,
    stream.standIn ? "stand-in" : null,
  ];
  return parts.filter(Boolean).join(" ");
}
