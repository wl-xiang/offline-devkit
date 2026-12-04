# React 19 + TypeScript + Vite Plus 启动模板

由 devcontainer 的 `enable_fe_framework=react` 预置（仅 dev 镜像，含 node_modules）。

## 命令

推荐走项目根 Makefile 目标（容器内直调本地二进制，完全离线，不经 pnpm）：

```bash
make react-init      # 首次从镜像内 /opt/react-template 复制到 web/
make react-dev       # vp dev（0.0.0.0:5173）
make react-build     # vp build（产物 dist/，由 nginx 托管）
make react-check     # 格式化 + lint + 类型检查
make react-test      # Vitest + Testing Library
make react-e2e       # Playwright E2E
```

bind mount 场景避免直接使用 `pnpm exec` / `pnpm run`，以防 store 路径校验触发联网重装。

## 技术栈约定

- React 19 + TypeScript + React Router v7 数据路由。
- Zustand（persist / immer / devtools）管理客户端状态；TanStack Query 管理服务端数据。
- Axios、React Use、Tailwind CSS v4。
- shadcn/ui Nova（`components.json` 的 `style: base-nova`）+ Base UI；不混用 Radix。
- CVA + clsx + tailwind-merge、Lucide、Motion、react-resizable-panels。
- dnd-kit 仅使用新一代 `@dnd-kit/react` + `@dnd-kit/helpers`，不与旧版 `@dnd-kit/core` / `sortable` 混用。
- react-hook-form + zod + `@hookform/resolvers` + Nova `Field`、TipTap、TanStack Table / Virtual。
- Vite Plus 统一提供 Rolldown / Oxlint / Oxfmt / Vitest / tsgolint / Vite Task；无需 ESLint / Prettier。
- Testing Library + jest-dom + jsdom、Stylelint、Commitlint、Playwright、rollup-plugin-visualizer。

仅 `VITE_` 前缀变量会暴露给客户端，见 `.env.example`。VS Code 默认 formatter 为 Oxc。

## Playwright

JS 版 `@playwright/test` 与 pip 版 Playwright 在启用时按同一版本对齐，共用
`/opt/ms-playwright` 的 chromium。项目内统一直调 `./node_modules/.bin/playwright`；
pip 版 CLI 在共存镜像中名为 `playwright-py`。
