import { useCallback, useState } from "react";
import { useDebouncedSearch } from "./useDebouncedSearch";
import { api, type ApiTrack } from "@/shared/api";
import { toClientTrack } from "@/shared/api";
import type { Track } from "@/shared/types";

export interface UseSearchTracksOptions {
  enabled?: boolean;
  limit?: number;
  debounceMs?: number;
}

export interface UseSearchTracksResult {
  tracks: Track[];
  loading: boolean;
  hasLoaded: boolean;
  error: Error | null;
  partialWarning?: string;
  runNow: () => void;
}

export function useSearchTracks(
  query: string,
  options: UseSearchTracksOptions = {},
): UseSearchTracksResult {
  const { enabled = true, debounceMs = 250 } = options;
  const [tracks, setTracks] = useState<Track[]>([]);
  const [loading, setLoading] = useState(false);
  const [hasLoaded, setHasLoaded] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  const reset = useCallback((pending: boolean) => {
    setTracks([]);
    setHasLoaded(false);
    setLoading(pending);
    setError(null);
  }, []);
  const search = useCallback(async (q: string, signal: AbortSignal) => {
    const publish = (res: Awaited<ReturnType<typeof api.search>>) => {
      if (signal.aborted) return;
      setTracks(
        res.items
          .filter(
            (item): item is ApiTrack & { type: "track" } =>
              item.type === "track",
          )
          .map(toClientTrack),
      );
      setLoading(false);
    };
    try {
      publish(await api.search(q, "track", { signal, onPartial: publish }));
    } catch (err) {
      if (!signal.aborted)
        setError(err instanceof Error ? err : new Error(String(err)));
    } finally {
      if (!signal.aborted) {
        setLoading(false);
        setHasLoaded(true);
      }
    }
  }, []);
  const runNow = useDebouncedSearch(query, enabled, debounceMs, search, reset);
  return { tracks, loading, hasLoaded, error, runNow };
}
