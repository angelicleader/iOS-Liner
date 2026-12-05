import { describe, expect, it } from "vitest";
import { describePlaybackStream } from "./streamSummary";

describe("describePlaybackStream", () => {
  it("names source, client, container and host without the signed query", () => {
    expect(
      describePlaybackStream({
        url: "https://rr5---sn-x.googlevideo.com/videoplayback?expire=1&sig=S&pot=P",
        source: "youtube",
        clientName: "WEB_REMIX",
        mimeType: "audio/mp4",
        codec: "aac",
        itag: 140,
        bitrate: 130000,
        contentLength: 3_400_000,
        expiresAtMs: null,
      }),
    ).toBe(
      "source=youtube client=WEB_REMIX mime=audio/mp4 codec=aac itag=140 bitrate=130000 bytes=3400000 url=https://rr5---sn-x.googlevideo.com/videoplayback?…",
    );
  });

  it("describes a buffered TV stream by size only", () => {
    expect(
      describePlaybackStream({
        blob: new Blob(["abc"], { type: "audio/webm" }),
        source: "youtube-tv",
        clientName: "TVHTML5",
        mimeType: "audio/webm",
        codec: "opus",
        bitrate: 0,
        expiresAtMs: null,
      }),
    ).toBe(
      "source=youtube-tv client=TVHTML5 mime=audio/webm codec=opus blob=3",
    );
  });
});
