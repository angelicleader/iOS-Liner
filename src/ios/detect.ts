export interface IosNativeConfig {
  port: number;
  version?: string;
  iosVersion?: string;
  deviceModel?: string;
  initialAuthSession?: Record<string, unknown> | null;
  initialYoutubeAuthSession?: Record<string, unknown> | null;
}

export type IosHapticStyle =
  | "light"
  | "medium"
  | "heavy"
  | "selection"
  | "success"
  | "error";

declare global {
  interface Window {
    __linerIosNative?: IosNativeConfig;
    webkit?: {
      messageHandlers?: {
        linerIos?: {
          postMessage: (message: unknown) => void;
        };
      };
    };
  }
}

export function isIosNativeShell(): boolean {
  return (
    typeof window !== "undefined" && Boolean(window.__linerIosNative?.port)
  );
}

export function isIosBuild(): boolean {
  return (
    import.meta.env.VITE_IOS_BUILD === "true" || isIosNativeShell()
  );
}

export function isIosUserAgent(): boolean {
  if (typeof navigator === "undefined") return false;
  const ua = navigator.userAgent || "";
  return (
    /iPhone|iPad|iPod/i.test(ua) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
  );
}

export function isIosRuntime(): boolean {
  if (typeof window === "undefined") return false;
  return (
    isIosNativeShell() ||
    isIosBuild() ||
    window.linerElectron?.platform === "ios" ||
    isIosUserAgent()
  );
}

export function isMobileShell(): boolean {
  if (typeof window === "undefined") return false;
  if (isIosRuntime()) return true;
  return window.innerWidth < 768;
}

export function postIosMessage(payload: Record<string, unknown>): boolean {
  if (typeof window === "undefined") return false;
  const handler = window.webkit?.messageHandlers?.linerIos;
  if (!handler) return false;
  try {
    handler.postMessage(payload);
    return true;
  } catch {
    return false;
  }
}

export function triggerIosHaptic(style: IosHapticStyle = "light"): void {
  postIosMessage({ action: "haptic", style });
}
