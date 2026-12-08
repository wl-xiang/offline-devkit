import { defineConfig } from "vite-plus";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { visualizer } from "rollup-plugin-visualizer";
import { viteSingleFile } from "vite-plugin-singlefile";
import { fileURLToPath, URL } from "node:url";

// Vite+ 统一工具链：vp dev / vp build / vp check / vp test / vp run。
// ANALYZE=1 时额外输出构建分析报告 dist/stats.html（rollup-plugin-visualizer）。
// INLINE=1（make react-inline）时启用 vite-plugin-singlefile：JS/CSS/图片/图标
// 全部内联进一个 HTML（输出 dist-inline/index.html），无 CDN、无网络依赖，
// 双击即用；日常开发仍按普通多文件工程拆分组件。
const inline = process.env.INLINE === "1";
export default defineConfig({
  plugins: [
    react(),
    tailwindcss(),
    ...(inline ? [viteSingleFile()] : []),
    ...(process.env.ANALYZE
      ? [visualizer({ filename: `${inline ? "dist-inline" : "dist"}/stats.html`, gzipSize: true, template: "treemap" })]
      : []),
  ],
  resolve: {
    alias: {
      "@": fileURLToPath(new URL("./src", import.meta.url)),
    },
  },
  server: {
    host: "0.0.0.0",
    port: 5173,
  },
  build: {
    outDir: inline ? "dist-inline" : "dist",
    sourcemap: false,
  },
  test: {
    environment: "jsdom",
    setupFiles: ["./src/test/setup.ts"],
    exclude: ["**/node_modules/**", "**/dist/**", "e2e/**"],
  },
});
