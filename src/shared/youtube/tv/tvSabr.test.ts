import { afterEach, describe, expect, it, vi } from "vitest";

const sabr = vi.hoisted(() => ({
  start: vi.fn(),
  abort: vi.fn(),
  ios: false,
  mimeType: 'audio/mp4; codecs="mp4a.40.2"',
}));

vi.mock("googlevideo/sabr-stream", () => ({
  SabrStream: vi.fn(function SabrStream() {
    return { start: sabr.start, abort: sabr.abort };
  }),
}));
vi.mock("./tvPlayerRequest", () => ({ tvUserAgent: () => "tv" }));
vi.mock("@/ios/detect", () => ({ isIosRuntime: () => sabr.ios }));

import { startTvSabr, type TvSabrDownload } from "./tvSabr";

const download = {
  url: "https://rr1.googlevideo.com/sabr",
  player: { formats: [], ustreamerConfig: "" },
  clientVersion: "7",
  poToken: "AAAA",
  videoId: "dQw4w9WgXcQ",
} as unknown as TvSabrDownload;

function startWith(mimeType: string) {
  sabr.start.mockReturnValue({
    audioStream: new ReadableStream(),
    selectedFormats: {
      audioFormat: { mimeType, bitrate: 128000, contentLength: 10 },
    },
  });
  return startTvSabr(download);
}

describe("YouTube TV SABR audio format", () => {
  afterEach(() => {
    sabr.start.mockReset();
    sabr.abort.mockReset();
    sabr.ios = false;
  });

  it("keeps WebM/Opus on desktop", () => {
    startWith('audio/webm; codecs="opus"');
    expect(sabr.start.mock.calls[0]?.[0].audioPreferences).toEqual({
      container: "webm",
    });
  });

  it("asks for MP4/AAC on iOS, where AVPlayer cannot decode WebM", () => {
    sabr.ios = true;
    const stream = startWith('audio/mp4; codecs="mp4a.40.2"');
    expect(sabr.start.mock.calls[0]?.[0].audioPreferences).toEqual({
      container: "mp4",
      preferredAudioCodec: "aac",
    });
    expect(stream.format.mimeType).toContain("audio/mp4");
  });

  it("fails fast on iOS when YouTube only offers WebM", () => {
    sabr.ios = true;
    expect(() => startWith('audio/webm; codecs="opus"')).toThrow(/AAC/);
    expect(sabr.abort).toHaveBeenCalled();
  });
});
