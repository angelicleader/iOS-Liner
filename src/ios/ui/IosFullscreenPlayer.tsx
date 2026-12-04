import { useCallback, useEffect, useRef, useState } from "react";
import { AnimatePresence, motion } from "framer-motion";
import { DownLine, CloseLine } from "@mingcute/react";
import {
  PlaybackSpeed,
  Sidebar as QueueIcon,
  Tuning2,
  MusicNotes,
  TextSelection,
} from "@solar-icons/react";
import { usePlayerStore } from "@/features/player/store/playerStore";
import { useLyricsStore, LyricsNotchControls } from "@/features/lyrics";
import { preloadCoverArt, useCoverSrc } from "@/features/covers";
import KawarpWrapper from "@/features/player/ui/KawarpWrapper";
import { CanvasLyricsView } from "@/features/player/ui/CanvasLyricsView";
import { FullscreenCoverArt } from "@/features/player/ui/FullscreenCoverArt";
import { FullscreenTrackInfo } from "@/features/player/ui/FullscreenTrackInfo";
import { FullscreenTimeline } from "@/features/player/ui/FullscreenTimeline";
import { FullscreenTransportControls } from "@/features/player/ui/FullscreenTransportControls";
import { EqualizerPicker } from "@/features/player/ui/EqualizerPicker";
import { SpeedPitchPicker } from "@/features/player/ui/SpeedPitchPicker";
import { VolumePicker } from "@/features/player/ui/VolumePicker";
import { isEqActive } from "@/features/player/engine/equalizer";
import { CrossfadeCover } from "@/features/player/ui/CrossfadeCover";
import RightDrawer from "@/features/navigation/ui/RightDrawer";
import { useTranslation } from "@/languages";
import { cn } from "@/shared/lib";
import { triggerIosHaptic } from "../detect";

const KAWARP_FADE_IN_MS = 600;

export interface IosFullscreenPlayerProps {
  effectsReady?: boolean;
  onClose: () => void;
}

type ActivePanel = "player" | "lyrics";
type ActiveSheet = "none" | "queue" | "eq" | "speed";

export function IosFullscreenPlayer({
  effectsReady = true,
  onClose,
}: IosFullscreenPlayerProps) {
  const { t } = useTranslation();
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const nextCoverUrl = usePlayerStore(
    (s) => s.queue[s.currentIndex + 1]?.coverUrl,
  );
  const isEqEnabled = usePlayerStore((s) => s.isEqEnabled);
  const eqGains = usePlayerStore((s) => s.eqGains);
  const playbackRate = usePlayerStore((s) => s.playbackRate);
  const pitchSemitones = usePlayerStore((s) => s.pitchSemitones);

  const coverUrl = currentTrack?.coverUrl;
  const kawarpSrc = useCoverSrc(coverUrl);

  const [panel, setPanel] = useState<ActivePanel>("player");
  const [sheet, setSheet] = useState<ActiveSheet>("none");
  const [kawarpShown, setKawarpShown] = useState(false);

  const touchStartYRef = useRef<number | null>(null);

  useEffect(() => {
    if (!currentTrack) onClose();
  }, [currentTrack, onClose]);

  useEffect(() => {
    void preloadCoverArt(coverUrl);
    void preloadCoverArt(nextCoverUrl);
  }, [coverUrl, nextCoverUrl]);

  const onError = useCallback((err: Error) => {
    console.error("kawarp load error:", err);
  }, []);

  const onKawarpLoad = useCallback(() => {
    setTimeout(() => setKawarpShown(true), KAWARP_FADE_IN_MS);
  }, []);

  const {
    braccatoLyrics,
    lyricsLoading,
    lyricsError,
    plainLyrics,
    instrumental,
    currentLyricsTrackId,
  } = useLyricsStore();

  const currentTrackId = currentTrack?.id;
  const isMatchingTrack = Boolean(
    currentTrackId && currentLyricsTrackId === currentTrackId,
  );
  const hasLyrics = isMatchingTrack && braccatoLyrics.length > 0;
  const isInstrumental =
    isMatchingTrack &&
    !lyricsLoading &&
    !hasLyrics &&
    !lyricsError &&
    (instrumental || plainLyrics === "[INSTRUMENTAL]");

  const eqActive = isEqActive(isEqEnabled, eqGains);
  const speedActive =
    Math.abs((playbackRate ?? 1) - 1) > 0.001 ||
    Math.abs(pitchSemitones ?? 0) > 0.001;

  return (
    <div
      data-theme="dark"
      className="dark relative flex h-full w-full flex-col overflow-hidden bg-black text-white select-none"
      onTouchStart={(e) => {
        if (sheet !== "none" || panel === "lyrics") return;
        touchStartYRef.current = e.touches[0]?.clientY ?? null;
      }}
      onTouchEnd={(e) => {
        if (touchStartYRef.current === null) return;
        const endY = e.changedTouches[0]?.clientY ?? touchStartYRef.current;
        const dy = endY - touchStartYRef.current;
        touchStartYRef.current = null;
        if (dy > 110) {
          triggerIosHaptic("light");
          onClose();
        }
      }}
    >
      {/* Dynamic Kawarp WebGL shader backdrop */}
      <div className="pointer-events-none absolute inset-0 overflow-hidden">
        <div
          aria-hidden="true"
          className="absolute inset-0"
          style={{ backgroundColor: "var(--color-bg-primary)" }}
        />
        {(kawarpSrc || coverUrl) && !kawarpShown && (
          <img
            src={kawarpSrc || coverUrl}
            alt=""
            aria-hidden="true"
            draggable={false}
            className="pointer-events-none absolute inset-0 h-full w-full object-cover"
            style={{
              filter: "blur(64px) saturate(1.3)",
              transform: "scale(1.3)",
            }}
          />
        )}
        {effectsReady ? (
          <KawarpWrapper
            src={kawarpSrc}
            onLoad={onKawarpLoad}
            onError={onError}
          />
        ) : null}
      </div>

      <div className="pointer-events-none absolute inset-0 z-[1] bg-black/45" />

      {/* Top safe-area bar: dismiss chevron + segmented Player / Lyrics switch */}
      <div className="relative z-20 flex shrink-0 items-center justify-between px-[14px] pb-[6px] pt-[calc(var(--ios-safe-top)+8px)]">
        <button
          type="button"
          aria-label={t("player.close_fullscreen")}
          onClick={() => {
            triggerIosHaptic("light");
            onClose();
          }}
          className="inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-white/10 text-white/85 backdrop-blur-xl transition-transform active:scale-90"
        >
          <DownLine size={19} />
        </button>

        <div className="flex items-center gap-[4px] rounded-full bg-white/10 p-[3px] backdrop-blur-xl">
          <button
            type="button"
            onClick={() => {
              triggerIosHaptic("selection");
              setPanel("player");
            }}
            className={cn(
              "inline-flex h-[28px] items-center gap-[5px] rounded-full border-0 px-[12px] text-[12.5px] font-[600] transition-colors",
              panel === "player"
                ? "bg-white/20 text-white"
                : "bg-transparent text-white/65",
            )}
          >
            <MusicNotes size={14} weight="Bold" />
            <span>{t("player.tab_player")}</span>
          </button>

          <button
            type="button"
            onClick={() => {
              triggerIosHaptic("selection");
              setPanel("lyrics");
            }}
            className={cn(
              "inline-flex h-[28px] items-center gap-[5px] rounded-full border-0 px-[12px] text-[12.5px] font-[600] transition-colors",
              panel === "lyrics"
                ? "bg-white/20 text-white"
                : "bg-transparent text-white/65",
            )}
          >
            <TextSelection size={14} weight="Bold" />
            <span>{t("player.lyrics")}</span>
            {lyricsLoading && (
              <span className="h-[10px] w-[10px] animate-spin rounded-full border-[1.5px] border-white/70 border-t-transparent" />
            )}
          </button>
        </div>

        <button
          type="button"
          aria-label={t("player.queue")}
          onClick={() => {
            triggerIosHaptic("light");
            setSheet(sheet === "queue" ? "none" : "queue");
          }}
          className={cn(
            "inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 backdrop-blur-xl transition-transform active:scale-90",
            sheet === "queue"
              ? "bg-white/25 text-white"
              : "bg-white/10 text-white/85",
          )}
        >
          <QueueIcon size={17} weight="Outline" />
        </button>
      </div>

      {/* Main Content: Player Artwork View OR Fullscreen Syllable-Synced Lyrics */}
      <div className="relative z-10 flex min-h-0 flex-1 flex-col">
        {panel === "player" ? (
          <div className="mx-auto flex h-full w-full max-w-[420px] flex-col justify-between px-[22px] pb-[calc(var(--ios-safe-bottom)+14px)] pt-[6px]">
            {/* Centered Cover Art sized cleanly for iPhone 8 (375x667) */}
            <div className="flex min-h-0 flex-1 items-center justify-center py-[4px]">
              <div className="w-[min(70vw,264px,calc(100vh-390px))] min-w-[172px] shadow-[0_24px_60px_rgba(0,0,0,0.45)]">
                <FullscreenCoverArt sizes="280px" />
              </div>
            </div>

            {/* Track info + Timeline + Transport + Volume + Bottom Tools */}
            <div className="flex shrink-0 flex-col gap-[12px]">
              <FullscreenTrackInfo onClose={onClose} />
              <div onTouchStart={(e) => e.stopPropagation()}>
                <FullscreenTimeline />
              </div>
              <FullscreenTransportControls />

              {/* Volume slider */}
              <div
                className="px-[2px]"
                onTouchStart={(e) => e.stopPropagation()}
              >
                <VolumePicker
                  showIcon
                  showValue
                  size="sm"
                  className="w-full"
                  trackBg="rgba(255, 255, 255, 0.16)"
                  trackActiveBg="rgba(255, 255, 255, 0.28)"
                  fillColor="rgba(255, 255, 255, 0.92)"
                  iconClassName="text-white/75 active:text-white"
                  valueClassName="text-white/60 text-[11px]"
                />
              </div>

              {/* Bottom utility bar: EQ, Speed/Pitch, Lyrics */}
              <div className="flex items-center justify-around pt-[2px]">
                <button
                  type="button"
                  aria-label={t("player.equalizer")}
                  onClick={() => {
                    triggerIosHaptic("light");
                    setSheet("eq");
                  }}
                  className={cn(
                    "inline-flex h-[38px] items-center gap-[6px] rounded-full border-0 px-[12px] text-[12px] font-[500] transition-transform active:scale-95",
                    eqActive
                      ? "bg-accent-brand/20 text-accent-brand"
                      : "bg-white/8 text-white/75",
                  )}
                >
                  <Tuning2 size={17} weight={eqActive ? "Bold" : "Outline"} />
                  <span>EQ</span>
                </button>

                <button
                  type="button"
                  aria-label={t("player.speed_pitch")}
                  onClick={() => {
                    triggerIosHaptic("light");
                    setSheet("speed");
                  }}
                  className={cn(
                    "inline-flex h-[38px] items-center gap-[6px] rounded-full border-0 px-[12px] text-[12px] font-[500] transition-transform active:scale-95",
                    speedActive
                      ? "bg-accent-brand/20 text-accent-brand"
                      : "bg-white/8 text-white/75",
                  )}
                >
                  <PlaybackSpeed
                    size={17}
                    weight={speedActive ? "Bold" : "Outline"}
                  />
                  <span>{(playbackRate ?? 1).toFixed(2)}x</span>
                </button>

                <button
                  type="button"
                  onClick={() => {
                    triggerIosHaptic("light");
                    setPanel("lyrics");
                  }}
                  className={cn(
                    "inline-flex h-[38px] items-center gap-[6px] rounded-full border-0 px-[12px] text-[12px] font-[500] transition-transform active:scale-95",
                    hasLyrics
                      ? "bg-white/14 text-white"
                      : "bg-white/8 text-white/60",
                  )}
                >
                  <TextSelection size={16} weight="Outline" />
                  <span>{t("player.lyrics")}</span>
                </button>
              </div>
            </div>
          </div>
        ) : (
          <div className="flex min-h-0 flex-1 flex-col">
            {/* Compact Now Playing Header */}
            <div className="flex shrink-0 items-center gap-[10px] px-[16px] pt-[6px] pb-[4px]">
              <div className="relative h-[38px] w-[38px] shrink-0 overflow-hidden rounded-[8px] bg-white/10">
                <CrossfadeCover
                  url={coverUrl || ""}
                  sizes="38px"
                  imageClassName="object-cover"
                />
              </div>
              <div className="flex min-w-0 flex-1 flex-col">
                <span className="truncate text-[14px] font-[600] text-white">
                  {currentTrack?.title}
                </span>
                <span className="truncate text-[12px] text-white/65">
                  {currentTrack?.artists}
                </span>
              </div>
            </div>

            {/* Horizontal glass pill for Lyrics source, Genius, offset & report controls */}
            <div className="relative z-20 flex shrink-0 items-center justify-center px-[14px] pb-[6px]">
              <div className="inline-flex max-w-full flex-wrap items-center justify-center gap-y-[2px] rounded-[14px] bg-white/10 px-[6px] py-[3px] backdrop-blur-xl">
                <LyricsNotchControls hasLyrics={hasLyrics} />
              </div>
            </div>

            {/* Full-bleed CanvasLyricsView */}
            <div className="relative min-h-0 flex-1 overflow-hidden px-[8px]">
              {hasLyrics ? (
                <div className="absolute inset-0 flex flex-col">
                  <CanvasLyricsView lyrics={braccatoLyrics} />
                </div>
              ) : (
                <div className="flex h-full flex-col items-center justify-center gap-[8px] px-[24px] text-center text-white/65">
                  {lyricsLoading ? (
                    <>
                      <span className="h-[24px] w-[24px] animate-spin rounded-full border-[2px] border-white/60 border-t-transparent" />
                      <span className="text-[14px]">
                        {t("player.loading_lyrics")}
                      </span>
                    </>
                  ) : isInstrumental ? (
                    <span className="text-[15px] font-[500]">
                      {t("player.instrumental")}
                    </span>
                  ) : (
                    <span className="text-[15px] font-[500]">
                      {t("player.no_lyrics")}
                    </span>
                  )}
                </div>
              )}
            </div>

            {/* Compact bottom controls while reading lyrics */}
            <div className="shrink-0 bg-gradient-to-t from-black/75 via-black/45 to-transparent px-[18px] pb-[calc(var(--ios-safe-bottom)+12px)] pt-[10px]">
              <FullscreenTimeline />
              <div className="mt-[8px]">
                <FullscreenTransportControls />
              </div>
            </div>
          </div>
        )}
      </div>

      {/* Bottom Sheets for Queue, Equalizer, and Speed/Pitch */}
      <AnimatePresence>
        {sheet !== "none" && (
          <>
            <motion.div
              key="ios-player-sheet-backdrop"
              initial={{ opacity: 0 }}
              animate={{ opacity: 1 }}
              exit={{ opacity: 0 }}
              transition={{ duration: 0.18 }}
              onClick={() => setSheet("none")}
              className="absolute inset-0 z-30 bg-black/55 backdrop-blur-sm"
            />
            <motion.div
              key={`ios-player-sheet-${sheet}`}
              initial={{ y: "100%" }}
              animate={{ y: 0 }}
              exit={{ y: "100%" }}
              transition={{ duration: 0.26, ease: [0.22, 1, 0.36, 1] }}
              className={cn(
                "absolute inset-x-0 bottom-0 z-40 flex flex-col overflow-hidden rounded-t-[20px]",
                "bg-bg-elevated/96 backdrop-blur-2xl border-t border-white/10 ios-pb-safe",
                sheet === "queue" ? "h-[78%]" : "max-h-[78%]",
              )}
            >
              <div className="flex shrink-0 items-center justify-between px-[16px] pt-[12px] pb-[6px]">
                <span className="text-[15px] font-[600] text-white">
                  {sheet === "queue"
                    ? t("player.queue")
                    : sheet === "eq"
                      ? t("player.equalizer")
                      : t("player.speed_pitch")}
                </span>
                <button
                  type="button"
                  aria-label={t("common.close") || "Close"}
                  onClick={() => setSheet("none")}
                  className="inline-flex h-[30px] w-[30px] items-center justify-center rounded-full border-0 bg-white/10 text-white/80"
                >
                  <CloseLine size={16} />
                </button>
              </div>

              <div className="min-h-0 flex-1 overflow-y-auto px-[12px] pb-[14px]">
                {sheet === "queue" && <RightDrawer />}
                {sheet === "eq" && <EqualizerPicker className="w-full" />}
                {sheet === "speed" && (
                  <SpeedPitchPicker
                    className="w-full"
                    onClose={() => setSheet("none")}
                  />
                )}
              </div>
            </motion.div>
          </>
        )}
      </AnimatePresence>
    </div>
  );
}

export default IosFullscreenPlayer;
