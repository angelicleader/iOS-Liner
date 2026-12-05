import { readPlaybackLog } from "@/shared/utils/playbackLog";
import { postIosMessage } from "./detect";

export function copyIosPlaybackLog(): boolean {
  return postIosMessage({
    action: "copyPlaybackLog",
    entries: readPlaybackLog(),
  });
}
