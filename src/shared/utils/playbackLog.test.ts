import { afterEach, describe, expect, it } from "vitest";
import {
  PLAYBACK_LOG_LIMIT,
  clearPlaybackLog,
  readPlaybackLog,
  recordPlaybackEvent,
  redactPlaybackText,
} from "./playbackLog";
import { log } from "./logger";

describe("playback log", () => {
  afterEach(() => clearPlaybackLog());

  it("keeps only the newest entries", () => {
    for (let i = 0; i < PLAYBACK_LOG_LIMIT + 5; i += 1)
      recordPlaybackEvent("playback", `event ${i}`);
    const entries = readPlaybackLog();
    expect(entries).toHaveLength(PLAYBACK_LOG_LIMIT);
    expect(entries[0]?.message).toBe("event 5");
  });

  it("drops signed query strings, tokens and local paths", () => {
    const text = redactPlaybackText(
      "load https://rr3---sn-abc.googlevideo.com/videoplayback?expire=1&sig=AAA&pot=BBB and file:///var/mobile/Containers/Data/tmp/liner-active-blob.m4a with Bearer abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnop pot=xyz",
    );
    expect(text).toContain(
      "https://rr3---sn-abc.googlevideo.com/videoplayback?…",
    );
    expect(text).toContain("file://[local]/liner-active-blob.m4a");
    expect(text).not.toMatch(
      /sig=AAA|pot=BBB|pot=xyz|Containers|abcdefghijklmnop/,
    );
  });

  it("captures playback and audio logger lines but not other tags", () => {
    log("cyan", "playback", "resolved liner audio (r2)");
    log("red", "audio", "error (code 4): AVFoundationErrorDomain -11800");
    log("cyan", "boot", "volume 1");
    expect(readPlaybackLog().map((entry) => entry.tag)).toEqual([
      "playback",
      "audio",
    ]);
  });
});
