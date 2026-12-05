import { describe, expect, it, vi } from "vitest";
import { withSoundCloudTracks } from "./catalogSearch";
import { searchSoundCloudTracks } from "@/shared/media/soundcloud";

vi.mock("@/shared/media/soundcloud", () => ({
  searchSoundCloudTracks: vi.fn(),
}));

describe("catalog search", () => {
  it("publishes catalog results while SoundCloud is still loading", async () => {
    let finish!: () => void;
    vi.mocked(searchSoundCloudTracks).mockReturnValueOnce(
      new Promise((resolve) => {
        finish = () => resolve([]);
      }),
    );
    const result = {
      items: [{ type: "artist" as const, id: "artist", name: "Artist" }],
    };
    const onPartial = vi.fn();
    const search = withSoundCloudTracks(
      "Artist",
      "all",
      Promise.resolve(result),
      { onPartial },
    );
    await Promise.resolve();
    expect(onPartial).toHaveBeenCalledWith(result);
    finish();
    await expect(search).resolves.toEqual(result);
  });

  it("reports an unreachable catalog instead of an empty search", async () => {
    vi.mocked(searchSoundCloudTracks).mockResolvedValueOnce([]);
    await expect(
      withSoundCloudTracks(
        "Song",
        "track",
        Promise.reject(new Error("offline")),
      ),
    ).rejects.toThrow("offline");
  });
});
