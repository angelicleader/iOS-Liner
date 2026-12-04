import { useEffect, useRef } from "react";
import { useTheme } from "next-themes";
import { playerEngine, usePlayerStore } from "@/features/player";
import { isIosNativeShell } from "./detect";
import { syncIosNowPlaying, syncIosStatusBarTheme } from "./iosBridge";

/**
 * Syncs Liner's theme and playback state with the native iOS shell
 * (UIStatusBarStyle, MPNowPlayingInfoCenter, MPRemoteCommandCenter).
 * Completely inert on desktop Electron / browser builds.
 */
export function useIosNativeSync(): void {
  const { resolvedTheme } = useTheme();
  const lastPositionSyncRef = useRef(0);

  // Sync status bar style with current theme
  useEffect(() => {
    if (!isIosNativeShell()) return;
    syncIosStatusBarTheme(resolvedTheme === "light" ? "light" : "dark");
  }, [resolvedTheme]);

  // Receive Lock Screen / Control Center / AirPods commands from Swift
  useEffect(() => {
    if (!isIosNativeShell()) return;
    window.__linerIosRemoteCommand = (cmd) => {
      const store = usePlayerStore.getState();
      switch (cmd.type) {
        case "play":
          store.dispatch({ type: "RESUME_REQUESTED" });
          break;
        case "pause":
          store.dispatch({ type: "PAUSE_REQUESTED" });
          break;
        case "toggle":
          void playerEngine.togglePlayPause();
          break;
        case "next":
          void playerEngine.skipNext();
          break;
        case "previous":
          void playerEngine.skipPrevious();
          break;
        case "seek":
          if (
            typeof cmd.positionSec === "number" &&
            Number.isFinite(cmd.positionSec)
          ) {
            playerEngine.seek(Math.max(0, Math.round(cmd.positionSec * 1000)));
          }
          break;
        case "skipForward": {
          const delta = (cmd.deltaSec ?? 15) * 1000;
          const next = Math.min(
            store.durationMs || Number.MAX_SAFE_INTEGER,
            store.positionMs + delta,
          );
          playerEngine.seek(Math.round(next));
          break;
        }
        case "skipBackward": {
          const delta = (cmd.deltaSec ?? 15) * 1000;
          playerEngine.seek(Math.max(0, Math.round(store.positionMs - delta)));
          break;
        }
      }
    };
    return () => {
      delete window.__linerIosRemoteCommand;
    };
  }, []);

  // Push track metadata + playback state to MPNowPlayingInfoCenter
  useEffect(() => {
    if (!isIosNativeShell()) return;
    const push = (
      state: ReturnType<typeof usePlayerStore.getState>,
      force: boolean,
    ) => {
      const track = state.currentTrack;
      if (!track || state.status === "idle") {
        syncIosNowPlaying(null);
        return;
      }
      const now = Date.now();
      if (!force && now - lastPositionSyncRef.current < 4000) return;
      lastPositionSyncRef.current = now;
      syncIosNowPlaying({
        title: track.title,
        artist: track.artists,
        album: track.album?.title || "Liner",
        coverUrl: track.coverUrl || undefined,
        durationSec: Math.max(
          0,
          (state.durationMs || track.durationMs || 0) / 1000,
        ),
        positionSec: Math.max(0, (state.positionMs || 0) / 1000),
        playbackRate: state.playbackRate || 1,
        isPlaying: state.status === "playing" || state.status === "loading",
      });
    };

    push(usePlayerStore.getState(), true);

    return usePlayerStore.subscribe((state, prev) => {
      const metadataChanged =
        state.currentTrack?.id !== prev.currentTrack?.id ||
        state.status !== prev.status ||
        state.durationMs !== prev.durationMs ||
        state.playbackRate !== prev.playbackRate;
      const jumped = Math.abs(state.positionMs - prev.positionMs) > 2500;
      if (metadataChanged || jumped) {
        push(state, true);
      } else if (state.status === "playing") {
        push(state, false);
      }
    });
  }, []);
}
