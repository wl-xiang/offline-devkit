# Vue 3 + TypeScript + Vite Plus 启动模板

由 devcontainer 的 `enable_fe_framework=vue` 预置（仅 dev 镜像，含 node_modules）。

## 命令

推荐走项目根 Makefile 目标（容器内直调本地二进制，完全离线，不经 pnpm）：

```bash
make vue-dev         # vp dev（Vite 开发服务器，0.0.0.0:5173）
make vue-build       # vp build（产物 dist/，由 nginx 托管）
make vue-inline      # 单文件构建：JS/CSS/图标全部内联为一个 HTML（双击即用）
                     # INLINE_OUT=prompt-manager.html 可指定产物名
make vue-check       # 格式化 + lint + 类型检查
make vue-test        # Vitest 单元测试
make vue-e2e         # Playwright E2E
make shell           # 进入容器后可用 ./node_modules/.bin/vp analyze 生成构建分析
```

注意：bind mount 场景下避免 `pnpm exec` / `pnpm run`（pnpm 可能因 store 路径
校验触发联网重装依赖）；需要 pnpm 时先 `make shell` 在容器内使用。

## 技术栈

- Vue 3（Composition API）+ TypeScript
- Vue Router 4 / Pinia / pinia-plugin-persistedstate / Axios / VueUse
- Element Plus / Lucide / motion-v / Tailwind CSS v4 / Reka UI / shadcn-vue
- vue-draggable-plus / TipTap
- Vite Plus（Rolldown、Oxlint、Oxfmt、Vitest、vp check、Vite Task）
- vue-tsc / @vue/test-utils / Stylelint / Commitlint / Playwright / rollup-plugin-visualizer

环境变量只暴露 `VITE_` 前缀（见 `.env.example`）。VS Code 默认 formatter 为 Oxc
（`.vscode/settings.json`），推荐安装 `oxc.oxc-vscode`。

## Playwright 说明

- 本项目的 `@playwright/test`（JS 版，前端 E2E 测试）与镜像内 pip 安装的
  `playwright`（Python 版，后端浏览器自动化）**版本对齐**，chromium 共用
  `/opt/ms-playwright` 的同一 revision，不会重复下载。
- 项目内测试统一走本地二进制 `./node_modules/.bin/playwright test`
  （`make vue-e2e` 即直调该命令）。
- 全局命令 `playwright` 为 JS 版 CLI；镜像同时启用 pip Playwright 时，
  Python 版 CLI 为 `playwright-py`（如 `playwright-py codegen`）。
