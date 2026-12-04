import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import icons from "unplugin-icons/vite";
import path from "path";
import pkg from "./package.json" with { type: "json" };

/**
 * Pure web/WKWebView Vite build configuration for Liner iOS
 * (Target: iPhone 8, iOS 16.7.16, Dopamine Rootless / TrollStore Lite).
 * Produces standalone static assets in `dist-ios/` bundled into `Liner.app/www/`.
 */
export default defineConfig(() => {
  const channel = process.env.LINER_CHANNEL ?? "production";

  return {
    base: "./",
    define: {
      __APP_VERSION__: JSON.stringify(pkg.version),
      __LINER_CHANNEL__: JSON.stringify(channel),
      "import.meta.env.VITE_IOS_BUILD": JSON.stringify("true"),
    },
    plugins: [
      react(),
      tailwindcss(),
      icons({ compiler: "jsx", jsx: "react" }),
      {
        name: "liner-ios-csp",
        transformIndexHtml() {
          return [
            {
              tag: "meta",
              attrs: {
                "http-equiv": "Content-Security-Policy",
                content: [
                  "default-src 'self'",
                  "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'",
                  "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
                  "font-src 'self' data: https://fonts.gstatic.com",
                  "img-src 'self' * http: https: data: blob: liner-local:",
                  "media-src 'self' * http: https: data: blob: liner-local:",
                  "connect-src 'self' * http: https: ws: wss: data: blob:",
                  "frame-src https://*.tryliner.fun http://127.0.0.1:*",
                  "worker-src 'self' blob:",
                  "object-src 'none'",
                  "base-uri 'self'",
                  "form-action 'none'",
                ].join("; "),
              },
              injectTo: "head-prepend",
            },
          ];
        },
      },
    ],
    clearScreen: false,
    resolve: {
      alias: {
        "@": path.resolve(import.meta.dirname, "./src"),
        "next/navigation": path.resolve(
          import.meta.dirname,
          "./src/lib/navigation.tsx",
        ),
        "next/link": path.resolve(
          import.meta.dirname,
          "./src/lib/navigation.tsx",
        ),
        "next/image": path.resolve(
          import.meta.dirname,
          "./src/components/ui/AppImage.tsx",
        ),
      },
    },
    build: {
      outDir: "dist-ios",
      emptyOutDir: true,
      target: ["safari16", "es2022"],
      chunkSizeWarningLimit: 2048,
    },
  };
});
