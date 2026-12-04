import { memo } from "react";
import { playerEngine } from "@/features/player";
import SongCardWithMenu from "@/features/player/ui/SongCardWithMenu";
import type { Track } from "@/shared/types";
import SectionHeading from "./SectionHeading";

export interface ListeningNowSectionProps {
  title: string;
  tracks: Track[];
  headingMarginTop?: string;
}

function formatDuration(durationMs: number | undefined): string | undefined {
  if (!durationMs) return undefined;
  const minutes = Math.floor(durationMs / 60000);
  const seconds = Math.floor((durationMs % 60000) / 1000);
  return `${minutes}:${seconds.toString().padStart(2, "0")}`;
}

function ListeningNowSection({
  title,
  tracks,
  headingMarginTop,
}: ListeningNowSectionProps) {
  const colCount = Math.min(3, Math.max(1, Math.ceil(tracks.length / 3)));
  const desktopGridColsClass =
    colCount === 1
      ? "lg:grid-cols-1"
      : colCount === 2
        ? "lg:grid-cols-2"
        : "lg:grid-cols-3";
  const mobileAutoColsClass =
    colCount === 1
      ? "auto-cols-[100%]"
      : "auto-cols-[calc(100%-24px)] sm:auto-cols-[calc(50%-6px)]";

  return (
    <section className="flex flex-col">
      <SectionHeading title={title} marginTop={headingMarginTop} />

      <div
        className={`mt-[12px] grid grid-flow-col grid-rows-3 ${mobileAutoColsClass} ${desktopGridColsClass} gap-x-[8px] overflow-x-auto px-[16px] pb-[8px] snap-x snap-mandatory lg:mx-[16px] lg:px-0 lg:overflow-x-visible lg:auto-cols-auto lg:snap-none`}
      >
        {tracks.map((track) => (
          <div key={track.id} className="min-w-0 snap-start">
            <SongCardWithMenu
              id={track.id}
              title={track.title}
              artists={track.artists}
              artistId={track.artistId}
              artistList={track.artistList}
              coverUrl={track.coverUrl}
              duration={formatDuration(track.durationMs)}
              durationMs={track.durationMs}
              explicit={track.explicit}
              onPlay={() => void playerEngine.startRadioStation(track)}
            />
          </div>
        ))}
      </div>
    </section>
  );
}

export default memo(ListeningNowSection);
