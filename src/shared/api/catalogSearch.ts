import type { SearchResponse, SearchType } from "@/shared/contracts";
import { searchSoundCloudTracks } from "@/shared/media/soundcloud";
import { mergeSoundCloudTracks } from "@/shared/media/search";

export interface CatalogSearchOptions {
  signal?: AbortSignal;
  onPartial?: (result: SearchResponse) => void;
}

export async function withSoundCloudTracks(
  query: string,
  type: SearchType,
  primary: Promise<SearchResponse>,
  { signal, onPartial }: CatalogSearchOptions = {},
): Promise<SearchResponse> {
  if (type !== "all" && type !== "track") return primary;
  const timeout = AbortSignal.timeout(6000);
  const secondarySignal = signal ? AbortSignal.any([signal, timeout]) : timeout;
  let primaryItems: SearchResponse["items"] = [];
  const [catalog, soundcloud] = await Promise.allSettled([
    primary.then(({ items }) => {
      primaryItems = items;
      if (items.length && !signal?.aborted) onPartial?.({ items });
    }),
    searchSoundCloudTracks(query, secondarySignal).then((hits) => {
      if (
        hits.length &&
        onPartial &&
        !signal?.aborted &&
        !primaryItems.length
      ) {
        const items = mergeSoundCloudTracks(query, [], hits);
        if (items.length) onPartial({ items });
      }
      return hits;
    }),
  ]);
  if (signal?.aborted) throw signal.reason;
  const items = mergeSoundCloudTracks(
    query,
    primaryItems,
    soundcloud.status === "fulfilled" ? soundcloud.value : [],
  );
  if (!items.length && catalog.status === "rejected") throw catalog.reason;
  if (!items.length && soundcloud.status === "rejected")
    throw soundcloud.reason;
  return { items };
}
