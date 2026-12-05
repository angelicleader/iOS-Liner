import { defineConfig } from "vite";
import path from "path";

export default defineConfig({
  clearScreen: false,
  define: {
    "process.env.NODE_ENV": JSON.stringify("production"),
  },
  build: {
    outDir: "dist-ios",
    emptyOutDir: false,
    target: ["safari16", "es2022"],
    minify: true,
    lib: {
      entry: path.resolve(
        import.meta.dirname,
        "./src/ios/youtubeWorkerEntry.ts",
      ),
      name: "LinerIosYoutubeWorker",
      formats: ["iife"],
      fileName: () => "ios-youtube-worker.js",
    },
  },
});
