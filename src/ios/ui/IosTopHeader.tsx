import { memo } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { ArrowLeftLine } from "@mingcute/react";
import { SidebarStatusBadge } from "@/features/connectivity";
import { cn } from "@/shared/lib";
import { triggerIosHaptic } from "../detect";

const ROOT_ROUTES = new Set(["/", "/home", "/library"]);

function IosTopHeader() {
  const { pathname } = useLocation();
  const navigate = useNavigate();
  const isSubPage = !ROOT_ROUTES.has(pathname);

  return (
    <header
      className={cn(
        "relative z-[45] flex w-full shrink-0 items-center justify-between px-[12px] pb-[6px]",
        "ios-pt-safe bg-transparent select-none",
      )}
    >
      <div className="flex h-[38px] items-center gap-[8px]">
        {isSubPage ? (
          <button
            type="button"
            aria-label="Back"
            onClick={() => {
              triggerIosHaptic("light");
              if (window.history.length > 1) navigate(-1);
              else navigate("/");
            }}
            className="inline-flex h-[34px] w-[34px] items-center justify-center rounded-full border-0 bg-fill text-text-primary transition-transform active:scale-90"
          >
            <ArrowLeftLine size={20} />
          </button>
        ) : (
          <button
            type="button"
            onClick={() => {
              triggerIosHaptic("light");
              navigate("/");
            }}
            className="inline-flex items-center gap-[8px] border-0 bg-transparent p-0 active:scale-95 transition-transform"
          >
            <svg
              width="28"
              height="22"
              viewBox="0 0 45 35"
              fill="none"
              xmlns="http://www.w3.org/2000/svg"
              aria-label="Liner"
              className="h-[22px] w-auto select-none fill-accent-brand-text"
            >
              <path d="M4 0C1.79086 0 0 1.79086 0 4V27.2081C0 30.2751 3.30951 32.201 5.97608 30.6859L13.9629 26.1478C16.6295 24.6327 19.939 26.5587 19.939 29.6256V31C19.939 33.2091 21.7298 35 23.939 35H41C43.2091 35 45 33.2091 45 31V27.5586C45 25.3494 43.2091 23.5586 41 23.5586H35.2783C33.0691 23.5586 31.2783 21.7677 31.2783 19.5586V10.0519C31.2783 6.98497 27.9688 5.05899 25.3022 6.57411L17.3153 11.1121C14.6488 12.6273 11.3393 10.7013 11.3393 7.63433V4C11.3393 1.79086 9.54843 0 7.33929 0H4Z" />
            </svg>
            <span className="text-[17px] font-[700] tracking-[-0.03em] text-text-primary">
              Liner
            </span>
          </button>
        )}
      </div>

      <div className="flex items-center gap-[6px]">
        <SidebarStatusBadge />
      </div>
    </header>
  );
}

export default memo(IosTopHeader);
