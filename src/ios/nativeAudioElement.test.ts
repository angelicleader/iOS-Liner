import { afterEach, describe, expect, it, vi } from "vitest";
import { IosNativeAudioElement } from "./nativeAudioElement";

describe("native audio playback lifecycle", () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
    delete window.__linerIosAudioEvent;
  });

  function createAudio() {
    const audio = new IosNativeAudioElement();
    audio.src = "https://example.com/audio.m4a";
    return audio;
  }

  it("waits for playing, ignores stale events and shares a pending play", async () => {
    const audio = createAudio();
    const settled = vi.fn();
    const play = audio.play();
    void play.then(settled);
    expect(audio.play()).toBe(play);
    audio.handleNativeEvent({ type: "canplay", loadId: 1, readyState: 4 });
    audio.handleNativeEvent({ type: "playing", loadId: 99 });
    await Promise.resolve();
    expect(settled).not.toHaveBeenCalled();
    audio.handleNativeEvent({ type: "playing", loadId: 1, paused: false });
    await play;
    expect(settled).toHaveBeenCalledOnce();
  });

  it("rejects a pending play with native diagnostics", async () => {
    const audio = createAudio();
    const result = expect(audio.play()).rejects.toThrow(
      "AVFoundationErrorDomain -11800",
    );
    audio.handleNativeEvent({
      type: "error",
      loadId: 1,
      message: "AVFoundationErrorDomain -11800",
    });
    await result;
  });

  it("bounds a stalled startup and stops the native player", async () => {
    vi.useFakeTimers();
    const audio = createAudio();
    const result = audio.play().catch((error: unknown) => error);
    await vi.advanceTimersByTimeAsync(20_000);
    expect(await result).toMatchObject({
      message: expect.stringMatching(/timed out/i),
    });
    expect(audio.paused).toBe(true);
  });

  it.each(["pause", "replace", "remove"])(
    "aborts pending play on %s",
    async (action) => {
      const audio = createAudio();
      const result = expect(audio.play()).rejects.toMatchObject({
        name: "AbortError",
      });
      if (action === "pause") audio.pause();
      if (action === "replace") audio.src = "https://example.com/next.m4a";
      if (action === "remove") audio.removeAttribute("src");
      await result;
    },
  );

  it("rejects play when a blob cannot be uploaded", async () => {
    vi.spyOn(globalThis, "fetch").mockRejectedValue(
      new Error("Blob upload failed"),
    );
    const audio = new IosNativeAudioElement();
    audio.src = "blob:failed";
    await expect(audio.play()).rejects.toThrow("Blob upload failed");
  });

  it("emits one pause for a local command, not a second delayed native pause", async () => {
    const audio = createAudio();
    const play = audio.play();
    audio.handleNativeEvent({ type: "playing", paused: false, readyState: 4 });
    await play;
    const paused = vi.fn();
    audio.addEventListener("pause", paused);
    audio.pause();
    audio.handleNativeEvent({ type: "pause", loadId: 1, paused: true });
    expect(paused).toHaveBeenCalledOnce();
  });

  it("keeps the clock frozen through canplay/seeked until actual playing", async () => {
    vi.spyOn(performance, "now").mockReturnValue(0);
    const audio = createAudio();
    const play = audio.play();
    audio.handleNativeEvent({ type: "playing", paused: false, readyState: 4 });
    await play;
    audio.handleNativeEvent({ type: "waiting", currentTime: 5, readyState: 2 });
    audio.handleNativeEvent({ type: "canplay", readyState: 4 });
    audio.handleNativeEvent({ type: "seeked", currentTime: 10 });
    vi.spyOn(performance, "now").mockReturnValue(5_000);
    expect(audio.currentTime).toBe(10);
    audio.handleNativeEvent({ type: "playing", currentTime: 10 });
    vi.spyOn(performance, "now").mockReturnValue(6_000);
    expect(audio.currentTime).toBe(11);
  });
});
