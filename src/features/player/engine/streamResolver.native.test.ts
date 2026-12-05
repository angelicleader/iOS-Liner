import { afterEach, describe, expect, it, vi } from "vitest";
import type { Track } from "@/shared/types";

vi.mock("@/shared/media/liner/linerPlayback", () => ({
  resolveLinerStream: () => new Promise<never>(() => {}),
}));

import {
  NATIVE_RESOLVE_TIMEOUT_MS,
  RESOLVE_TIMEOUT_MESSAGE,
  resolvePlaybackStream,
} from "./streamResolver";

const track: Track = {
  id: "yt:dQw4w9WgXcQ",
  title: "Song",
  artists: "Artist",
  durationMs: 200_000,
  coverUrl: "",
  playCount: 0,
};

describe("native iOS stream resolution", () => {
  afterEach(() => {
    delete window.__linerIosNative;
    vi.useRealTimers();
  });

  it("gives up on a hung lookup instead of loading forever", async () => {
    vi.useFakeTimers();
    window.__linerIosNative = { port: 47821 };
    const pending = resolvePlaybackStream(track).catch(
      (error: unknown) => error,
    );
    await vi.advanceTimersByTimeAsync(NATIVE_RESOLVE_TIMEOUT_MS);
    expect(await pending).toMatchObject({ message: RESOLVE_TIMEOUT_MESSAGE });
  });

  it("leaves desktop buffered resolves (preload, caching) unbounded", async () => {
    vi.useFakeTimers();
    const settled = vi.fn();
    void resolvePlaybackStream(track).then(settled, settled);
    await vi.advanceTimersByTimeAsync(NATIVE_RESOLVE_TIMEOUT_MS * 2);
    expect(settled).not.toHaveBeenCalled();
  });
});
