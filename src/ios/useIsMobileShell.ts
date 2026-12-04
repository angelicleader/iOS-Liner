import { useEffect, useState } from "react";
import { isIosRuntime } from "./detect";

const MOBILE_BREAKPOINT_PX = 768;

export function useIsMobileShell(): boolean {
  const [mobile, setMobile] = useState<boolean>(() => {
    if (typeof window === "undefined") return false;
    return isIosRuntime() || window.innerWidth < MOBILE_BREAKPOINT_PX;
  });

  useEffect(() => {
    if (typeof window === "undefined") return;
    if (isIosRuntime()) {
      setMobile(true);
      return;
    }
    const update = () => {
      setMobile(window.innerWidth < MOBILE_BREAKPOINT_PX);
    };
    update();
    window.addEventListener("resize", update);
    return () => window.removeEventListener("resize", update);
  }, []);

  return mobile;
}
