import { describe, expect, it, afterEach } from "vitest";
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
import { selectBestAudioFormat } from "@/shared/youtube/innertube/innertubeAudioFormats";

describe("Liner iOS runtime", () => {
  afterEach(() => {
    delete (window as { linerElectron?: unknown }).linerElectron;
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
  });
});
