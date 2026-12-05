import { useLyricsStore } from "@/features/lyrics";

export function useFullscreenLyrics(currentTrackId: string | undefined) {
  const braccatoLyrics = useLyricsStore((s) => s.braccatoLyrics);
  const lyricsLoading = useLyricsStore((s) => s.lyricsLoading);
  const lyricsError = useLyricsStore((s) => s.lyricsError);
  const plainLyrics = useLyricsStore((s) => s.plainLyrics);
  const instrumental = useLyricsStore((s) => s.instrumental);
  const currentLyricsTrackId = useLyricsStore((s) => s.currentLyricsTrackId);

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

  return { braccatoLyrics, lyricsLoading, hasLyrics, isInstrumental };
}
