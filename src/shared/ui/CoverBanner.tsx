import type { ReactNode } from "react";
import { useBannerColor } from "@/shared/hooks/useBannerColor";
import { HERO_SUBTITLE_CLASS } from "./EntityHero";

/** the big name of a banner page, the same as on an artist's page */
export const BANNER_TITLE_CLASS =
  "font-roboto-flex-heading m-0 text-[26px] sm:text-[48px] leading-[1.12] sm:leading-[1.05] tracking-[-0.02em] sm:tracking-[-0.03em] text-text-primary line-clamp-2 sm:line-clamp-1";

// the color stays solid behind the cover and name, then fades out into the page
const BANNER_FADE =
  "linear-gradient(to bottom, black 0%, black 55%, transparent 100%)";

const ARTWORK_CLASS =
  "relative h-[156px] w-[156px] sm:h-[140px] sm:w-[140px] shrink-0 overflow-hidden rounded-[10px] sm:rounded-[6px] bg-border-alpha-14 shadow-[0_12px_32px_rgba(0,0,0,0.32)] sm:shadow-none";

/**
 * The cover's color across the banner, faded in once read. Dark theme: a deep fill darkening a
 * little toward the bottom, under light text. Light theme: a pale tint of the same hue, lightening
 * toward the bottom, so the dark name stays readable.
 */
function BannerGradient({
  colorSource,
  placeholder,
}: {
  colorSource?: string;
  placeholder?: ReactNode;
}) {
  const colors = useBannerColor(colorSource);
  const shown = colors ? "opacity-100" : "opacity-0";
  return (
    <div
      className="pointer-events-none absolute inset-0 overflow-hidden"
      style={{ maskImage: BANNER_FADE, WebkitMaskImage: BANNER_FADE }}
    >
      {!colors && placeholder}
      <div
        className={`absolute inset-0 transition-opacity duration-500 ease-out dark:hidden ${shown}`}
        style={
          colors
            ? {
                background: `linear-gradient(to bottom, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, 0.3) 100%), ${colors.light}`,
              }
            : undefined
        }
      />
      <div
        className={`absolute inset-0 hidden transition-opacity duration-500 ease-out dark:block ${shown}`}
        style={
          colors
            ? {
                background: `linear-gradient(to bottom, rgba(0, 0, 0, 0) 0%, rgba(0, 0, 0, 0.4) 100%), ${colors.dark}`,
              }
            : undefined
        }
      />
    </div>
  );
}

export interface CoverBannerProps {
  /** the square cover above the name */
  artwork?: ReactNode;
  /** the image whose colors make the banner's gradient */
  colorSource?: string;
  title: ReactNode;
  byline?: ReactNode;
  subtitle?: ReactNode;
  meta?: ReactNode;
  actions?: ReactNode;
  trailingActions?: ReactNode;
}

/** Album and playlist hero: a gradient of the cover's colors, the cover, the name and actions. */
export function CoverBanner({
  artwork,
  colorSource,
  title,
  byline,
  subtitle,
  meta,
  actions,
  trailingActions,
}: CoverBannerProps) {
  return (
    <section
      data-no-window-drag
      className="relative flex w-full min-w-0 flex-col overflow-hidden"
    >
      <BannerGradient colorSource={colorSource} />

      <div className="relative flex min-w-0 flex-col px-[16px] pt-[14px] pb-[16px] sm:p-[24px] sm:pb-[20px]">
        <div className="flex min-w-0 flex-col items-center text-center gap-[12px] sm:flex-row sm:items-end sm:text-left sm:gap-[20px]">
          {artwork && <div className={ARTWORK_CLASS}>{artwork}</div>}
          <div className="flex w-full min-w-0 flex-1 flex-col items-center sm:w-auto sm:items-start">
            <div className="w-full min-w-0">{title}</div>
            {byline && <div className="mt-[6px] min-w-0">{byline}</div>}
            {(subtitle || meta) && (
              // the artist and the facts share one line: "Artist · 2026 · 7 tracks · 13 min";
              // wraps cleanly on narrow mobile viewports instead of collapsing subtitle to 0px
              <div className="mt-[6px] sm:mt-[8px] flex max-w-full min-w-0 flex-wrap items-center justify-center gap-x-[6px] gap-y-[2px] sm:flex-nowrap sm:justify-start">
                {subtitle && <div className="min-w-0 shrink">{subtitle}</div>}
                {subtitle && meta && (
                  <span
                    aria-hidden
                    className="hidden sm:inline shrink-0 text-label text-text-secondary select-none"
                  >
                    ·
                  </span>
                )}
                {meta && <div className="min-w-0 sm:shrink-0">{meta}</div>}
              </div>
            )}
          </div>
        </div>

        {(actions || trailingActions) && (
          <div className="mt-[14px] sm:mt-[16px] flex flex-col sm:flex-row sm:flex-wrap sm:items-center sm:justify-between gap-[10px] sm:gap-[12px]">
            <div className="flex flex-wrap items-center justify-center sm:justify-start gap-[8px]">
              {actions}
            </div>
            <div className="flex w-full sm:w-auto flex-wrap items-center gap-[8px] sm:gap-[12px]">
              {trailingActions}
            </div>
          </div>
        )}
      </div>
    </section>
  );
}

export interface CoverBannerSkeletonProps {
  artwork?: ReactNode;
  colorSource?: string;
  title?: string;
  subtitle?: string;
}

/** CoverBanner while the page loads; a preview fills in what is already known. */
export function CoverBannerSkeleton({
  artwork,
  colorSource,
  title,
  subtitle,
}: CoverBannerSkeletonProps = {}) {
  return (
    <div className="relative flex w-full flex-col overflow-hidden">
      <BannerGradient
        colorSource={colorSource}
        placeholder={<div className="skeleton-shimmer absolute inset-0" />}
      />

      <div className="relative flex flex-col px-[16px] pt-[14px] pb-[16px] sm:p-[24px] sm:pb-[20px]">
        <div className="flex min-w-0 flex-col items-center gap-[12px] sm:flex-row sm:items-end sm:gap-[20px]">
          <div className={ARTWORK_CLASS}>
            {artwork ?? <div className="skeleton-shimmer h-full w-full" />}
          </div>
          <div className="flex min-w-0 flex-1 flex-col">
            {title ? (
              <h1 className={BANNER_TITLE_CLASS}>{title}</h1>
            ) : (
              <div className="skeleton-shimmer h-[44px] w-[40%] rounded-control" />
            )}
            <div className="mt-[8px] flex min-w-0 items-center gap-x-[10px]">
              {title && subtitle ? (
                <p className={`${HERO_SUBTITLE_CLASS} min-w-0 shrink`}>
                  {subtitle}
                </p>
              ) : (
                <div className="skeleton-shimmer h-[18px] w-[120px] shrink-0 rounded-[6px]" />
              )}
              <div className="skeleton-shimmer h-[14px] w-[160px] shrink-0 rounded-[5px]" />
            </div>
          </div>
        </div>

        <div className="mt-[16px] flex items-center justify-between gap-[12px]">
          <div className="flex items-center gap-[8px]">
            <div className="skeleton-shimmer h-[32px] w-[120px] rounded-[9px]" />
            <div className="skeleton-shimmer h-[32px] w-[52px] rounded-[9px]" />
          </div>
          <div className="flex items-center gap-[8px]">
            <div className="skeleton-shimmer h-[32px] w-[205px] rounded-[9px]" />
            <div className="skeleton-shimmer h-[32px] w-[140px] rounded-[9px]" />
            <div className="skeleton-shimmer h-[32px] w-[52px] rounded-[9px]" />
          </div>
        </div>
      </div>
    </div>
  );
}

export default CoverBanner;
