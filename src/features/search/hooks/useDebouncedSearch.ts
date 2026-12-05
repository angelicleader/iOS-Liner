import { useCallback, useEffect, useRef } from "react";

export function useDebouncedSearch(
  query: string,
  enabled: boolean,
  delay: number,
  search: (query: string, signal: AbortSignal) => Promise<void>,
  reset: (pending: boolean) => void,
) {
  const request = useRef<AbortController | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const trimmed = query.trim();
  const active = enabled && trimmed.length >= 2;

  const runNow = useCallback(() => {
    if (!active) return;
    clearTimeout(timer.current);
    request.current?.abort();
    request.current = new AbortController();
    reset(true);
    void search(trimmed, request.current.signal);
  }, [active, trimmed, search, reset]);

  useEffect(() => {
    reset(active);
    if (active) timer.current = setTimeout(runNow, delay);
    return () => {
      clearTimeout(timer.current);
      request.current?.abort();
    };
  }, [active, delay, runNow, reset]);

  return runNow;
}
