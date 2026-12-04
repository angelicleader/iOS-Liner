import { memo } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { Settings3Fill, Settings3Line } from "@mingcute/react";
import { sidebarNavItems } from "@/features/navigation/data/navigation";
import { useModalStore } from "@/features/library";
import { ProfileModalTestButton } from "@/features/profile";
import { useTranslation } from "@/languages";
import { cn } from "@/shared/lib";
import { triggerIosHaptic } from "../detect";

export interface IosTabBarProps {
  searchOpen: boolean;
  onSearchToggle: () => void;
  onCloseSearch: () => void;
}

function IosTabBar({
  searchOpen,
  onSearchToggle,
  onCloseSearch,
}: IosTabBarProps) {
  const { pathname } = useLocation();
  const navigate = useNavigate();
  const { t } = useTranslation();
  const openSettings = useModalStore((s) => s.openSettings);
  const settingsOpen = useModalStore((s) => s.settingsOpen);

  const navItems = sidebarNavItems.filter((item) => item.id !== "settings");

  const isRouteActive = (href?: string) => {
    if (!href || searchOpen) return false;
    if (href === "/") return pathname === "/" || pathname === "/home";
    return pathname === href || pathname.startsWith(`${href}/`);
  };

  return (
    <nav
      aria-label="Primary Navigation"
      className={cn(
        "relative z-[55] w-full shrink-0 border-t border-border-alpha-14",
        "bg-surface-glass/95 backdrop-blur-2xl backdrop-saturate-150",
        "ios-pb-safe select-none",
      )}
    >
      <div className="mx-auto flex h-[54px] max-w-[520px] items-center justify-around px-[8px]">
        {navItems.map((item) => {
          const Icon = item.Icon;
          const isSearch = item.id === "search";
          const active = isSearch ? searchOpen : isRouteActive(item.href);
          const label = t(`common.sidebar.${item.id}`) || item.label;

          return (
            <button
              key={item.id}
              type="button"
              aria-label={label}
              aria-current={active ? "page" : undefined}
              onClick={() => {
                triggerIosHaptic("selection");
                if (isSearch) {
                  onSearchToggle();
                } else if (item.href) {
                  if (searchOpen) onCloseSearch();
                  navigate(item.href);
                }
              }}
              className={cn(
                "flex h-[44px] min-w-[58px] flex-col items-center justify-center gap-[2px] rounded-[12px] border-0 bg-transparent px-[8px] transition-all duration-150 active:scale-[0.94]",
                active
                  ? "text-accent-brand-text"
                  : "text-text-secondary opacity-75",
              )}
            >
              <Icon size={23} />
              <span className="max-w-[66px] truncate text-[10px] font-[500] leading-none tracking-[-0.01em]">
                {label}
              </span>
            </button>
          );
        })}

        <button
          type="button"
          aria-label={t("common.sidebar.settings") || "Settings"}
          onClick={() => {
            triggerIosHaptic("selection");
            if (searchOpen) onCloseSearch();
            openSettings();
          }}
          className={cn(
            "flex h-[44px] min-w-[58px] flex-col items-center justify-center gap-[2px] rounded-[12px] border-0 bg-transparent px-[8px] transition-all duration-150 active:scale-[0.94]",
            settingsOpen
              ? "text-accent-brand-text"
              : "text-text-secondary opacity-75",
          )}
        >
          {settingsOpen ? (
            <Settings3Fill size={22} />
          ) : (
            <Settings3Line size={22} />
          )}
          <span className="max-w-[66px] truncate text-[10px] font-[500] leading-none tracking-[-0.01em]">
            {t("common.sidebar.settings") || "Settings"}
          </span>
        </button>

        <div
          className="flex h-[44px] min-w-[48px] items-center justify-center"
          onClick={() => triggerIosHaptic("selection")}
        >
          <ProfileModalTestButton />
        </div>
      </div>
    </nav>
  );
}

export default memo(IosTabBar);
