import { describe, expect, it, afterEach, vi } from "vitest";
import {
  signCoverUrl as electronSignCoverUrl,
  signRawPayload as electronSignRawPayload,
} from "../../electron/crypto";
import {
  signCoverUrlWasm,
  signRawPayloadWasm,
  signRequestWasm,
} from "./wasmSigner";
import { installIosPolyfills } from "./polyfills";
import { shouldProxyUrl } from "./proxyFetch";
import { IosNativeAudioElement } from "./nativeAudioElement";
import { selectBestAudioFormat } from "@/shared/youtube/innertube/innertubeAudioFormats";

describe("Liner iOS runtime", () => {
  afterEach(() => {
    delete (window as { linerElectron?: unknown }).linerElectron;
    delete (window as { webkit?: unknown }).webkit;
    delete (window as { __linerIosAudioEvent?: unknown }).__linerIosAudioEvent;
    vi.restoreAllMocks();
  });

  it("WASM signer produces identical cover and raw signatures to Electron main process", async () => {
    const coverPayload =
      "eyJ1IjoiaHR0cHM6Ly9pMS5zbmRjZG4uY29tL2FydHdvcmtzLmpwZyIsInMiOjEwMjR9";
    const expectedCover = electronSignCoverUrl(coverPayload);
    const actualCover = await signCoverUrlWasm(coverPayload);
    expect(actualCover).toBe(expectedCover);

    const rawBytes = new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8]);
    const expectedRaw = electronSignRawPayload(rawBytes);
    const actualRaw = await signRawPayloadWasm(rawBytes);
    expect(actualRaw).toBe(expectedRaw);

    const signed = await signRequestWasm({
      method: "POST",
      path: "/v1/auth/login",
      body: '{"email":"test@example.com"}',
      timestamp: 1700000000,
    });
    expect(signed.signature).toBeTruthy();
    expect(signed.timestamp).toBe(1700000000);
    expect(signed.nonce).toMatch(/^[0-9a-f]{16}$/);
  });

  it("polyfills AbortSignal.any for iOS 16.7.16 Safari 16.6", () => {
    const originalAny = AbortSignal.any;
    try {
      (AbortSignal as unknown as { any?: unknown }).any = undefined;
      installIosPolyfills();
      expect(typeof AbortSignal.any).toBe("function");

      const c1 = new AbortController();
      const c2 = new AbortController();
      const combined = AbortSignal.any([c1.signal, c2.signal]);
      expect(combined.aborted).toBe(false);
      c2.abort("cancelled");
      expect(combined.aborted).toBe(true);
      expect(combined.reason).toBe("cancelled");
    } finally {
      AbortSignal.any = originalAny;
    }
  });

  it("matches Liner API and media hosts for localhost CORS proxying", () => {
    expect(shouldProxyUrl("https://api.tryliner.fun/v1/auth/login")).toBe(true);
    expect(
      shouldProxyUrl("https://rr1---sn.googlevideo.com/videoplayback"),
    ).toBe(true);
    expect(shouldProxyUrl("https://i1.sndcdn.com/artworks-123.jpg")).toBe(true);
    expect(
      shouldProxyUrl("https://bucket.r2.cloudflarestorage.com/track.m4a"),
    ).toBe(true);
    expect(shouldProxyUrl("http://127.0.0.1:47821/index.html")).toBe(false);
    expect(shouldProxyUrl("https://example.com/foo")).toBe(false);
  });

  it("prefers AAC (itag 140) over WebM Opus on iOS 16", () => {
    (window as { linerElectron?: { platform: string } }).linerElectron = {
      platform: "ios",
    };
    const selected = selectBestAudioFormat([
      {
        itag: 251,
        url: "https://example.com/opus",
        mimeType: 'audio/webm; codecs="opus"',
        bitrate: 160000,
      },
      {
        itag: 140,
        url: "https://example.com/aac",
        mimeType: 'audio/mp4; codecs="mp4a.40.2"',
        bitrate: 128000,
      },
    ]);
    expect(selected?.itag).toBe(140);
    expect(
      selectBestAudioFormat([
        {
          itag: 251,
          url: "https://example.com/opus",
          mimeType: "audio/webm",
          bitrate: 160000,
        },
      ]),
    ).toBeNull();
  });

  it("bridges IosNativeAudioElement playback, volume, rate, and native events", async () => {
    const messages: Array<Record<string, unknown>> = [];
    (window as { webkit?: unknown }).webkit = {
      messageHandlers: {
        linerIos: {
          postMessage: (msg: unknown) => {
            messages.push(msg as Record<string, unknown>);
          },
        },
      },
    };

    const audio = new IosNativeAudioElement();
    expect(audio.canPlayType('audio/mp4; codecs="mp4a.40.2"')).toBe("probably");
    expect(audio.canPlayType('audio/webm; codecs="opus"')).toBe("");

    audio.src = "https://rr1.googlevideo.com/videoplayback?itag=140";
    expect(messages.at(-1)).toMatchObject({
      action: "audioLoad",
      url: "https://rr1.googlevideo.com/videoplayback?itag=140",
      loadId: 1,
    });

    audio.volume = 0.42;
    expect(messages.at(-1)).toEqual({ action: "audioSetVolume", volume: 0.42 });

    audio.preservesPitch = false;
    audio.playbackRate = 1.25;
    expect(messages.at(-1)).toEqual({
      action: "audioSetRate",
      rate: 1.25,
      preservesPitch: false,
    });

    const events: string[] = [];
    audio.addEventListener("loadedmetadata", () =>
      events.push("loadedmetadata"),
    );
    audio.addEventListener("canplay", () => events.push("canplay"));
    audio.addEventListener("playing", () => events.push("playing"));
    audio.addEventListener("ended", () => events.push("ended"));

    const play = audio.play();
    expect(messages.at(-1)).toEqual({ action: "audioPlay" });

    window.__linerIosAudioEvent?.({
      type: "loadedmetadata",
      loadId: 1,
      duration: 215,
      readyState: 4,
      currentTime: 0,
    });
    window.__linerIosAudioEvent?.({
      type: "canplay",
      loadId: 1,
      readyState: 4,
    });
    window.__linerIosAudioEvent?.({
      type: "playing",
      loadId: 1,
      currentTime: 10,
      paused: false,
      readyState: 4,
    });
    await play;
    expect(audio.duration).toBe(215);
    expect(audio.paused).toBe(false);
    expect(audio.currentTime).toBeGreaterThanOrEqual(10);

    // Stale loadId events are ignored
    window.__linerIosAudioEvent?.({
      type: "ended",
      loadId: 99,
      ended: true,
    });
    expect(audio.ended).toBe(false);

    window.__linerIosAudioEvent?.({
      type: "ended",
      loadId: 1,
      currentTime: 215,
      ended: true,
    });
    expect(audio.ended).toBe(true);
    expect(events).toEqual(["loadedmetadata", "canplay", "playing", "ended"]);
  });
});
