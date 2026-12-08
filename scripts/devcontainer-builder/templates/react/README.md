# React 19 + TypeScript + Vite Plus 启动模板

由 devcontainer 的 `enable_fe_framework=react` 预置（仅 dev 镜像，含 node_modules）。

## 命令

推荐走项目根 Makefile 目标（容器内直调本地二进制，完全离线，不经 pnpm）：

```bash
make react-dev       # vp dev（Vite 开发服务器，0.0.0.0:5173）
make react-build     # vp build（产物 dist/，由 nginx 托管）
make react-inline    # 单文件构建：JS/CSS/图标全部内联为一个 HTML（双击即用）
                     # INLINE_OUT=prompt-manager.html 可指定产物名
make react-check     # 格式化 + lint + 类型检查（vp check）
make react-test      # Vitest 单元测试
make react-e2e       # Playwright E2E
make shell           # 进入容器后可用 ./node_modules/.bin/vp analyze 生成构建分析
```

注意：bind mount 场景下避免 `pnpm exec` / `pnpm run`（pnpm 可能因 store 路径
校验触发联网重装依赖）；需要 pnpm 时先 `make shell` 在容器内使用。

## 技术栈

- React 19（函数组件 + Hooks）+ TypeScript
- React Router 7（数据路由）/ Zustand（persist + immer + devtools）/ TanStack Query / Axios / React Use
- shadcn/ui（nova 风格，底座 Base UI）+ CVA + clsx + tailwind-merge / Tailwind CSS v4
- Lucide（lucide-react）/ Motion（motion/react）/ react-resizable-panels
- dnd-kit / react-hook-form + zod + @hookform/resolvers / TipTap
- Vite Plus（Rolldown、Oxlint、Oxfmt、Vitest、vp check、Vite Task）
- @types/react / @types/react-dom / @testing-library/react + jest-dom / Stylelint / Commitlint / Playwright / rollup-plugin-visualizer

模板类型检查由 `vp check` 承担，无需 vue-tsc 类工具。环境变量只暴露 `VITE_`
前缀（见 `.env.example`）。VS Code 默认 formatter 为 Oxc
（`.vscode/settings.json`），推荐安装 `oxc.oxc-vscode`。

## shadcn/ui 说明

`components.json` 已按 `style: base-nova`（shadcn/ui 的 nova 风格预设，底座
Base UI）配置。新增组件直接使用 shadcn CLI：

```bash
pnpm dlx shadcn@latest add button card dialog form table
```

## Playwright 说明

- 本项目的 `@playwright/test`（JS 版，前端 E2E 测试）与镜像内 pip 安装的
  `playwright`（Python 版，后端浏览器自动化）**版本对齐**，chromium 共用
  `/opt/ms-playwright` 的同一 revision，不会重复下载。
- 项目内测试统一走本地二进制 `./node_modules/.bin/playwright test`
  （`make react-e2e` 即直调该命令）。
- 全局命令 `playwright` 为 JS 版 CLI；镜像同时启用 pip Playwright 时，
  Python 版 CLI 为 `playwright-py`（如 `playwright-py codegen`）。
