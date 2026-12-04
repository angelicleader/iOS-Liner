// Polyfills for iOS 16.7.16 (WebKit 615 / Safari 16.6)
// Specifically required because AbortSignal.any() was only added in Safari 17.4.

export function installIosPolyfills(): void {
  if (typeof AbortSignal === "undefined") return;

  if (typeof AbortSignal.any !== "function") {
    AbortSignal.any = function abortSignalAny(
      signals: Iterable<AbortSignal>,
    ): AbortSignal {
      const controller = new AbortController();
      const list = Array.from(signals);

      for (const sig of list) {
        if (sig.aborted) {
          controller.abort(sig.reason);
          return controller.signal;
        }
      }

      const cleanups: Array<() => void> = [];
      const cleanup = () => {
        for (const fn of cleanups) fn();
        cleanups.length = 0;
      };

      for (const sig of list) {
        const onAbort = () => {
          cleanup();
          controller.abort(sig.reason);
        };
        sig.addEventListener("abort", onAbort, { once: true });
        cleanups.push(() => sig.removeEventListener("abort", onAbort));
      }

      return controller.signal;
    };
  }

  if (typeof AbortSignal.timeout !== "function") {
    AbortSignal.timeout = function abortSignalTimeout(
      milliseconds: number,
    ): AbortSignal {
      const controller = new AbortController();
      setTimeout(() => {
        controller.abort(
          typeof DOMException !== "undefined"
            ? new DOMException("The operation timed out.", "TimeoutError")
            : new Error("TimeoutError"),
        );
      }, milliseconds);
      return controller.signal;
    };
  }

  if (
    typeof crypto !== "undefined" &&
    typeof crypto.randomUUID !== "function" &&
    typeof crypto.getRandomValues === "function"
  ) {
    try {
      (crypto as Crypto & { randomUUID: () => string }).randomUUID = () => {
        const bytes = crypto.getRandomValues(new Uint8Array(16));
        bytes[6] = (bytes[6]! & 0x0f) | 0x40;
        bytes[8] = (bytes[8]! & 0x3f) | 0x80;
        const hex = Array.from(bytes, (b) =>
          b.toString(16).padStart(2, "0"),
        ).join("");
        return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}` as `${string}-${string}-${string}-${string}-${string}`;
      };
    } catch {
      // ignore read-only crypto object
    }
  }
}
