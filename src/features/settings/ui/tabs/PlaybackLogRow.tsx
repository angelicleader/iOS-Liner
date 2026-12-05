import { useTranslation } from "@/languages";
import Button from "@/shared/ui/Button";
import { showToast } from "@/shared/ui";
import { copyIosPlaybackLog, isIosNativeShell } from "@/ios";
import { SettingRow } from "../controls";

export function PlaybackLogRow({ searchQuery }: { searchQuery?: string }) {
  const { t } = useTranslation();
  if (!isIosNativeShell()) return null;

  const copy = () => {
    const copied = copyIosPlaybackLog();
    showToast(
      t(
        copied
          ? "settings.playback_log.copied"
          : "settings.playback_log.failed",
      ),
      copied ? "success" : "error",
    );
  };

  return (
    <SettingRow
      title={t("settings.playback_log.title")}
      description={t("settings.playback_log.description")}
      titleKey="settings.playback_log.title"
      descKey="settings.playback_log.description"
      searchQuery={searchQuery}
      control={
        <Button variant="secondary" size="sm" type="button" onClick={copy}>
          {t("settings.playback_log.copy")}
        </Button>
      }
    />
  );
}
