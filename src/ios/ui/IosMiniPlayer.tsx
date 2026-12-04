import { memo } from "react";
import { AnimatePresence, motion } from "framer-motion";
import { HeartFill, HeartLine } from "@mingcute/react";
import { SkipNext } from "@solar-icons/react";
import { playerEngine, usePlayerState } from "@/features/player";
import { CrossfadeCover, TEXT_SWAP } from "@/features/player/ui/CrossfadeCover";
import {
  ICON_PAUSE,
  ICON_PLAY,
  PlayerMorphIcon,
} from "@/features/player/ui/morphPlayerIcons";
import { useIsTrackLiked, useToggleTrackLike } from "@/features/library/hooks";
import { isLocalTrackId } from "@/shared/media/local";
import { ExplicitBadge } from "@/shared/ui";
import { cn } from "@/shared/lib";
import { triggerIosHaptic } from "../detect";

export interface IosMiniPlayerProps {
  onFullscreenOpen: () => void;
}

function IosMiniPlayer({ onFullscreenOpen }: IosMiniPlayerProps) {
  const player = usePlayerState();
  const track = player.currentTrack;
  const isLiked = useIsTrackLiked(track?.id);
  const toggleLike = useToggleTrackLike();

  if (!track || player.status === "idle") return null;

  const isPlaying = player.status === "playing";
  const isLoading = player.status === "loading";
  const isLocal = isLocalTrackId(track.id);
  const durationMs = player.durationMs || track.durationMs || 0;
  const progress =
    durationMs > 0
      ? Math.min(100, Math.max(0, (player.positionMs / durationMs) * 100))
      : 0;

  return (
    <div className="relative z-[54] w-full shrink-0 px-[10px] pb-[6px] pt-[4px]">
      <div
        role="button"
        tabIndex={0}
        onClick={() => {
          triggerIosHaptic("light");
          onFullscreenOpen();
        }}
        onKeyDown={(e) => {
          if (e.key === "Enter" || e.key === " ") {
            e.preventDefault();
            onFullscreenOpen();
          }
        }}
        className={cn(
          "relative flex h-[56px] w-full items-center gap-[10px] overflow-hidden rounded-[14px] pl-[8px] pr-[10px]",
          "bg-bg-elevated/95 backdrop-blur-2xl backdrop-saturate-150",
          "border-[0.5px] border-border-tertiary shadow-[0_8px_24px_rgba(0,0,0,0.34)]",
          "active:scale-[0.985] transition-transform duration-150 select-none cursor-pointer",
        )}
      >
        {/* Cover */}
        <div className="relative h-[40px] w-[40px] shrink-0 overflow-hidden rounded-[8px] bg-fill ring-1 ring-white/[0.06]">
          <CrossfadeCover
            url={track.coverUrl || ""}
            sizes="40px"
            imageClassName="object-cover"
          />
        </div>

        {/* Animated Title & Artist matching desktop Liner */}
        <div className="grid min-w-0 flex-1 grid-cols-[minmax(0,1fr)]">
          <AnimatePresence initial={false}>
            <motion.div
              key={track.id}
              className="col-start-1 row-start-1 flex min-w-0 flex-col justify-center gap-[2px]"
              initial={{ opacity: 0, y: 4 }}
              animate={{ opacity: 1, y: 0 }}
              exit={{ opacity: 0, y: -4 }}
              transition={TEXT_SWAP}
            >
              <span className="truncate text-[14px] font-[500] leading-[17px] tracking-[-0.01em] text-text-primary">
                {track.title}
              </span>
              <span className="flex min-w-0 items-center gap-[4px] text-[12px] font-[400] leading-[15px] text-text-tertiary">
                {track.explicit && (
                  <ExplicitBadge size="sm" className="shrink-0" />
                )}
                <span className="truncate">{track.artists}</span>
              </span>
            </motion.div>
          </AnimatePresence>
        </div>

        {/* Transport & Like Controls */}
        <div
          className="flex shrink-0 items-center gap-[2px]"
          onClick={(e) => e.stopPropagation()}
        >
          {!isLocal && (
            <button
              type="button"
              aria-label={isLiked ? "Unlike" : "Like"}
              onClick={() => {
                triggerIosHaptic("light");
                toggleLike(track.id);
              }}
              className={cn(
                "inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-transparent transition-transform active:scale-90",
                isLiked ? "text-accent-brand-text" : "text-text-secondary",
              )}
            >
              {isLiked ? <HeartFill size={19} /> : <HeartLine size={19} />}
            </button>
          )}

          <button
            type="button"
            aria-label={isPlaying ? "Pause" : "Play"}
            onClick={() => {
              triggerIosHaptic("medium");
              void playerEngine.togglePlayPause();
            }}
            className="inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-btn-primary-bg text-btn-primary-text shadow-sm transition-transform active:scale-90"
          >
            <span className="relative flex h-[15px] w-[15px] items-center justify-center">
              <span
                className={cn(
                  "absolute inset-0 flex items-center justify-center transition-transform",
                  isLoading && "opacity-0",
                  !isPlaying && "translate-x-[0.5px]",
                )}
              >
                <PlayerMorphIcon
                  icon={isPlaying ? ICON_PAUSE : ICON_PLAY}
                  size={15}
                />
              </span>
              {isLoading && (
                <span className="absolute h-[14px] w-[14px] animate-spin rounded-full border-[2px] border-current border-t-transparent" />
              )}
            </span>
          </button>

          <button
            type="button"
            aria-label="Next track"
            onClick={() => {
              triggerIosHaptic("light");
              void playerEngine.skipNext();
            }}
            className="inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-transparent text-text-secondary transition-transform active:scale-90"
          >
            <SkipNext size={19} weight="Bold" />
          </button>
        </div>

        {/* Bottom inset hairline progress bar — never clips rounded corners */}
        <div className="pointer-events-none absolute bottom-0 left-[12px] right-[12px] h-[2px] overflow-hidden rounded-full bg-white/[0.08]">
          <div
            className="h-full rounded-full bg-accent-brand-text dark:bg-accent-brand transition-[width] duration-200 ease-linear"
            style={{ width: `${progress}%` }}
          />
        </div>
      </div>
    </div>
  );
}

export default memo(IosMiniPlayer);
