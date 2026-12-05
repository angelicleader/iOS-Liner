import React, { act } from "react";
import { afterEach, describe, expect, it } from "vitest";
import { createRoot, type Root } from "react-dom/client";
import { PlaybackLogRow } from "./PlaybackLogRow";
import {
  clearPlaybackLog,
  recordPlaybackEvent,
} from "@/shared/utils/playbackLog";

// @ts-expect-error - act support flag in vitest browserless DOM environment
globalThis.IS_REACT_ACT_ENVIRONMENT = true;

describe("PlaybackLogRow", () => {
  let root: Root | null = null;
  let host: HTMLDivElement | null = null;

  afterEach(() => {
    act(() => root?.unmount());
    host?.remove();
    delete window.__linerIosNative;
    delete (window as { webkit?: unknown }).webkit;
    clearPlaybackLog();
  });

  function render() {
    host = document.createElement("div");
    document.body.appendChild(host);
    root = createRoot(host);
    act(() => root?.render(<PlaybackLogRow />));
    return host;
  }

  it("is hidden outside the iOS app", () => {
    expect(render().querySelector("button")).toBeNull();
  });

  it("hands the redacted playback log to the native pasteboard", () => {
    const posted: Record<string, unknown>[] = [];
    window.__linerIosNative = { port: 47821 };
    (window as { webkit?: unknown }).webkit = {
      messageHandlers: {
        linerIos: {
          postMessage: (message: Record<string, unknown>) =>
            posted.push(message),
        },
      },
    };
    const toasts: string[] = [];
    const onToast = (event: Event) =>
      toasts.push((event as CustomEvent<{ message: string }>).detail.message);
    window.addEventListener("liner:toast", onToast);
    recordPlaybackEvent(
      "playback",
      "stream https://x.googlevideo.com/videoplayback?pot=SECRET",
    );
    const button = render().querySelector("button");
    expect(button?.textContent).toBe("Copy playback log");
    act(() => button?.click());
    window.removeEventListener("liner:toast", onToast);
    expect(posted).toHaveLength(1);
    expect(posted[0]).toMatchObject({
      action: "copyPlaybackLog",
      entries: [
        {
          tag: "playback",
          message: "stream https://x.googlevideo.com/videoplayback?…",
        },
      ],
    });
    expect(toasts).toEqual(["Playback log copied"]);
  });
});
