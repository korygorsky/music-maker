import { defineConfig } from "vite";
import { intentApi } from "./server/plugin.ts";

export default defineConfig({
  plugins: [intentApi()],
  server: { port: 5173 },
  build: { chunkSizeWarningLimit: 1200 }, // three + tone in one bundle is fine for a local app
});
