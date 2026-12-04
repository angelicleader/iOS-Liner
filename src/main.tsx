import React from "react";
import ReactDOM from "react-dom/client";
import { installIosBridge, postIosMessage } from "@/ios";
import { initGlobalErrorHandlers } from "@/shared/utils/globalErrorHandlers";
import { hydrateScreenCache } from "@/shared/cache/screenCache";
import { applyStoredTheme } from "@/shared/utils/storedTheme";

installIosBridge();
initGlobalErrorHandlers();

const isOverlay = window.location.hash.startsWith("#/overlay");

if (!isOverlay) applyStoredTheme();

async function loadRoot(): Promise<React.ReactElement> {
  if (isOverlay) {
    const { default: OverlayApp } = await import("./app/OverlayApp");
    return <OverlayApp />;
  }
  const [
    { initMainWindowServices },
    { default: App },
    { default: RootErrorBoundary },
  ] = await Promise.all([
    import("./app/mainWindowServices"),
    import("./app/App"),
    import("@/shared/ui/RootErrorBoundary"),
    hydrateScreenCache(),
  ]);
  initMainWindowServices();
  return (
    <RootErrorBoundary>
      <App />
    </RootErrorBoundary>
  );
}

const rootElement = document.getElementById("root");

if (rootElement) {
  void loadRoot()
    .then((root) => {
      ReactDOM.createRoot(rootElement).render(
        <React.StrictMode>{root}</React.StrictMode>,
      );
      requestAnimationFrame(() => {
        postIosMessage({ action: "appReady" });
      });
    })
    .catch((err: unknown) => {
      const msg =
        err instanceof Error
          ? `${err.name}: ${err.message}\n${err.stack ?? ""}`
          : String(err);
      console.error("[Liner] Boot failed:", err);
      postIosMessage({ action: "bootError", message: msg });
      rootElement.innerHTML = `<pre style="color:#dcf4ca;background:#0a0a0a;padding:16px;font:12px monospace;white-space:pre-wrap;margin:0;height:100%;overflow:auto;">Liner boot error:\n${msg.replace(/</g, "&lt;")}</pre>`;
    });
}
