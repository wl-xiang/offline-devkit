import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "./e2e",
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  use: {
    baseURL: "http://127.0.0.1:5173",
    trace: "on-first-retry",
    // 容器内以宿主机 UID（非 root）运行，Chromium sandbox 在部分 Docker 主机上不可用
    launchOptions: { args: ["--no-sandbox"] },
  },
  webServer: {
    // 直调本地二进制，避免 bind mount 下 pnpm 因 store 校验触发联网重装。
    command: "./node_modules/.bin/vp dev",
    url: "http://127.0.0.1:5173",
    reuseExistingServer: !process.env.CI,
  },
  projects: [
    {
      name: "chromium",
      use: { ...devices["Desktop Chrome"] },
    },
  ],
});
