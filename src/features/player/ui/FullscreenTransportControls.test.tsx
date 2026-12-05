import React, { act } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { createRoot, type Root } from "react-dom/client";
import { FullscreenTransportControls } from "./FullscreenTransportControls";
import { usePlayerStore } from "../store/playerStore";

// @ts-expect-error - act support flag in vitest browserless DOM environment
globalThis.IS_REACT_ACT_ENVIRONMENT = true;

describe("FullscreenTransportControls", () => {
  let root: Root | null = null;
  let host: HTMLDivElement | null = null;

  afterEach(() => {
    act(() => root?.unmount());
    host?.remove();
  });

  it("does not rerender on timeline ticks, only on transport state", () => {
    const rendered = vi.fn();
    host = document.createElement("div");
    document.body.appendChild(host);
    root = createRoot(host);
    act(() =>
      root?.render(
        <React.Profiler id="transport" onRender={rendered}>
          <FullscreenTransportControls />
        </React.Profiler>,
      ),
    );
    rendered.mockClear();
    act(() => usePlayerStore.getState().setPosition(1_000));
    act(() => usePlayerStore.getState().setPosition(1_250));
    expect(rendered).not.toHaveBeenCalled();
    act(() => usePlayerStore.getState().setStatus("playing"));
    expect(rendered).toHaveBeenCalled();
    expect(host.querySelector('[aria-label="Pause"]')).not.toBeNull();
  });
});
