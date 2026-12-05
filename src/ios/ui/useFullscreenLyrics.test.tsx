import React, { act } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { createRoot, type Root } from "react-dom/client";
import { useLyricsStore } from "@/features/lyrics";
import { useFullscreenLyrics } from "./useFullscreenLyrics";

// @ts-expect-error - act support flag in vitest browserless DOM environment
globalThis.IS_REACT_ACT_ENVIRONMENT = true;

function Probe({ onRender }: { onRender: (hasLyrics: boolean) => void }) {
  const { hasLyrics } = useFullscreenLyrics("yt:track");
  onRender(hasLyrics);
  return null;
}

describe("useFullscreenLyrics", () => {
  let root: Root | null = null;

  afterEach(() => {
    act(() => root?.unmount());
    useLyricsStore.getState().reset();
  });

  it("does not rerender the fullscreen player when the active lyric line moves", () => {
    const onRender = vi.fn();
    root = createRoot(document.createElement("div"));
    act(() => {
      useLyricsStore.setState({
        currentLyricsTrackId: "yt:track",
        braccatoLyrics: [{ time: 0, text: "la" }] as never,
      });
    });
    act(() => root?.render(<Probe onRender={onRender} />));
    expect(onRender).toHaveBeenLastCalledWith(true);
    onRender.mockClear();
    act(() => useLyricsStore.getState().setActiveLineIndex(1));
    act(() => useLyricsStore.getState().setActiveLineIndex(2));
    expect(onRender).not.toHaveBeenCalled();
  });
});
