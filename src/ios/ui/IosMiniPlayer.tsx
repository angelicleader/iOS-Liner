import { memo } from "react";
import { HeartFill, HeartLine } from "@mingcute/react";
import { Sidebar as QueueIcon } from "@solar-icons/react";
import {
  playerEngine,
  usePlayerState,
} from "@/features/player";
import {
  CrossfadeCover,
} from "@/features/player/ui/CrossfadeCover";
import {
  ICON_PAUSE,
  ICON_PLAY,
  PlayerMorphIcon,
} from "@/features/player/ui/morphPlayerIcons";
import { useIsTrackLiked, useToggleTrackLike } from "@/features/library/hooks";
import { isLocalTrackId } from "@/shared/media/local";
import { cn } from "@/shared/lib";
import { triggerIosHaptic } from "../detect";

export interface IosMiniPlayerProps {
  onFullscreenOpen: () => void;
  onQueueToggle: () => void;
}

function IosMiniPlayer({
  onFullscreenOpen,
  onQueueToggle,
}: IosMiniPlayerProps) {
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
    <div className="relative z-[54] w-full shrink-0 px-[6px] pb-[6px] pt-[2px]">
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
          "relative flex h-[58px] w-full items-center gap-[10px] overflow-hidden rounded-[14px] px-[8px] pr-[10px]",
          "bg-bg-elevated/92 backdrop-blur-2xl backdrop-saturate-150",
          "border border-border-alpha-14 shadow-[0_6px_24px_rgba(0,0,0,0.28)]",
          "active:scale-[0.99] transition-transform duration-150 select-none cursor-pointer",
        )}
      >
        {/* Top subtle hairline progress indicator */}
        <div className="pointer-events-none absolute top-0 left-0 right-0 h-[2px] bg-fill">
          <div
            className="h-full bg-accent-brand-text dark:bg-accent-brand transition-[width] duration-200 ease-linear"
            style={{ width: `${progress}%` }}
          />
        </div>

        {/* Cover */}
        <div className="relative h-[42px] w-[42px] shrink-0 overflow-hidden rounded-[9px] bg-fill">
          <CrossfadeCover
            url={track.coverUrl || ""}
            sizes="42px"
            imageClassName="object-cover"
          />
        </div>

        {/* Title & Artist */}
        <div className="flex min-w-0 flex-1 flex-col justify-center gap-[1px]">
          <span className="truncate text-[14px] font-[600] leading-[1.2] tracking-[-0.01em] text-text-primary">
            {track.title}
          </span>
          <span className="truncate text-[12px] font-[400] leading-[1.2] text-text-secondary">
            {track.artists}
          </span>
        </div>

        {/* Controls */}
        <div
          className="flex shrink-0 items-center gap-[4px]"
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
                isLiked ? "text-accent-primary" : "text-text-secondary",
              )}
            >
              {isLiked ? <HeartFill size={19} /> : <HeartLine size={19} />}
            </button>
          )}

          <button
            type="button"
            aria-label="Queue"
            onClick={() => {
              triggerIosHaptic("light");
              onQueueToggle();
            }}
            className="inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-transparent text-text-secondary transition-transform active:scale-90"
          >
            <QueueIcon size={18} weight="Outline" />
          </button>

          <button
            type="button"
            aria-label={isPlaying ? "Pause" : "Play"}
            onClick={() => {
              triggerIosHaptic("medium");
              void playerEngine.togglePlayPause();
            }}
            className="inline-flex h-[36px] w-[36px] items-center justify-center rounded-full border-0 bg-btn-primary-bg text-btn-primary-text shadow-sm transition-transform active:scale-92"
          >
            <span className="relative flex h-[16px] w-[16px] items-center justify-center">
              <span
                className={cn(
                  "absolute inset-0 flex items-center justify-center transition-transform",
                  isLoading && "opacity-0",
                  !isPlaying && "translate-x-[0.5px]",
                )}
              >
                <PlayerMorphIcon
                  icon={isPlaying ? ICON_PAUSE : ICON_PLAY}
                  size={16}
                />
              </span>
              {isLoading && (
                <span className="absolute h-[15px] w-[15px] animate-spin rounded-full border-[2px] border-current border-t-transparent" />
              )}
            </span>
          </button>
        </div>
      </div>
    </div>
  );
}

export default memo(IosMiniPlayer);
