import { afterEach, describe, expect, it } from "vitest";
import { IosNativeAudioElement } from "./nativeAudioElement";
import { clearPlaybackLog, readPlaybackLog } from "@/shared/utils/playbackLog";

describe("native audio playback log", () => {
  afterEach(() => {
    clearPlaybackLog();
    delete window.__linerIosAudioEvent;
  });

  it("records native playback events for the copyable log without timeupdates", () => {
    clearPlaybackLog();
    const audio = new IosNativeAudioElement();
    audio.src = "https://rr1.googlevideo.com/videoplayback?expire=1&sig=SECRET";
    audio.handleNativeEvent({ type: "timeupdate", loadId: 1, currentTime: 1 });
    audio.handleNativeEvent({
      type: "error",
      loadId: 1,
      currentTime: 1,
      message: "CoreMediaErrorDomain -12938: HTTP 403",
    });
    const lines = readPlaybackLog().map((entry) => entry.message);
    expect(lines).toEqual([
      "load #1 https://rr1.googlevideo.com/videoplayback?…",
      "error #1 at 1.0s: CoreMediaErrorDomain -12938: HTTP 403",
    ]);
  });
});
