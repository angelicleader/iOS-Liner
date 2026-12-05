import { useCallback, useState } from "react";
import { useDebouncedSearch } from "./useDebouncedSearch";
import {
  api,
  type ApiSearchItem,
  type PublicPlaylistSearchItem,
  type PublicProfileSearchItem,
} from "@/shared/api";

export interface LinerProfileSearchResultItem {
  type: "profile";
  id: string;
  username: string | null;
  displayName: string | null;
  title: string;
  coverUrl: string;
  bio: string | null;
}

export interface LinerPlaylistSearchResultItem {
  type: "playlist";
  isLinerPlaylist: true;
  id: string;
  title: string;
  coverUrl: string;
  totalTracks: number;
  durationMs: number;
  owner: string;
  ownerUsername: string | null;
}

export type MixedSearchAllItem =
  ApiSearchItem | LinerProfileSearchResultItem | LinerPlaylistSearchResultItem;

export interface UseSearchAllOptions {
  enabled: boolean;
  limit: number;
  debounceMs: number;
}

export interface UseSearchAllResult {
  items: MixedSearchAllItem[];
  loading: boolean;
  hasLoaded: boolean;
  catalogFailed: boolean;
  runNow: () => void;
}

function toProfileItem(
  profile: PublicProfileSearchItem,
): LinerProfileSearchResultItem {
  return {
    type: "profile",
    id: profile.id,
    username: profile.username,
    displayName: profile.displayName,
    title:
      profile.displayName || (profile.username ? `@${profile.username}` : ""),
    coverUrl: profile.avatarUrl ?? "",
    bio: profile.bio,
  };
}

export function toLinerPlaylistItem(
  entry: PublicPlaylistSearchItem,
): LinerPlaylistSearchResultItem {
  const owner =
    entry.owner.displayName ||
    (entry.owner.username ? `@${entry.owner.username}` : "");
  return {
    type: "playlist",
    isLinerPlaylist: true,
    id: entry.playlist.id,
    title: entry.playlist.title,
    coverUrl: entry.playlist.coverUrls[0] ?? "",
    totalTracks: entry.playlist.trackCount,
    durationMs: entry.playlist.durationMs,
    owner,
    ownerUsername: entry.owner.username,
  };
}

function mixAllResults(
  q: string,
  catalogItems: ApiSearchItem[],
  profiles: LinerProfileSearchResultItem[],
  linerPlaylists: LinerPlaylistSearchResultItem[],
): MixedSearchAllItem[] {
  const cleanQuery = q.trim().replace(/^@+/, "").toLowerCase();
  const isHandleQuery = q.trim().startsWith("@");
  const hasExactUser = profiles.some(
    (p) => p.username?.toLowerCase() === cleanQuery,
  );

  // If the user explicitly typed @handle or matched an exact username, surface profiles at the top
  if (isHandleQuery || hasExactUser) {
    return [
      ...profiles.slice(0, 3),
      ...catalogItems.slice(0, 4),
      ...linerPlaylists.slice(0, 2),
      ...catalogItems.slice(4),
      ...profiles.slice(3),
      ...linerPlaylists.slice(2),
    ];
  }

  // Otherwise interleave top Liner users & public playlists naturally after top catalog hits
  return [
    ...catalogItems.slice(0, 3),
    ...profiles.slice(0, 2),
    ...linerPlaylists.slice(0, 2),
    ...catalogItems.slice(3),
    ...profiles.slice(2),
    ...linerPlaylists.slice(2),
  ];
}

export function useSearchAll(
  query: string,
  options: UseSearchAllOptions,
): UseSearchAllResult {
  const [items, setItems] = useState<MixedSearchAllItem[]>([]);
  const [loading, setLoading] = useState(false);
  const [hasLoaded, setHasLoaded] = useState(false);
  const [catalogFailed, setCatalogFailed] = useState(false);
  const reset = useCallback((pending: boolean) => {
    setItems([]);
    setLoading(pending);
    setHasLoaded(false);
    setCatalogFailed(false);
  }, []);

  const search = useCallback(async (q: string, signal: AbortSignal) => {
    let catalog: ApiSearchItem[] = [];
    let profiles: LinerProfileSearchResultItem[] = [];
    let playlists: LinerPlaylistSearchResultItem[] = [];
    const publish = () => {
      if (signal.aborted) return;
      const mixed = mixAllResults(q, catalog, profiles, playlists);
      setItems(mixed);
      if (mixed.length) setLoading(false);
    };
    const updateCatalog = (result: { items: ApiSearchItem[] }) => {
      catalog = result.items;
      publish();
    };
    await Promise.allSettled([
      api
        .search(q, "all", { signal, onPartial: updateCatalog })
        .then(updateCatalog, () => {
          if (!signal.aborted) setCatalogFailed(true);
        }),
      api.searchProfiles(q, 5, signal).then((res) => {
        profiles = res.items.map(toProfileItem);
        publish();
      }),
      api.searchPublicPlaylists(q, 5, signal).then((res) => {
        playlists = res.items.map(toLinerPlaylistItem);
        publish();
      }),
    ]);
    if (!signal.aborted) {
      setLoading(false);
      setHasLoaded(true);
    }
  }, []);

  const runNow = useDebouncedSearch(
    query,
    options.enabled,
    options.debounceMs,
    search,
    reset,
  );
  return { items, loading, hasLoaded, catalogFailed, runNow };
}
