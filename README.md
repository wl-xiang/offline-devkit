# Offline DevKit

面向内网/隔离网络场景的离线工具箱：在外网通过 GitHub Actions 下载依赖、构建离线开发环境与服务镜像、生成软件安装器，把 Artifact 带入内网即可使用，目标机器无需外网。

## 快速开始

所有能力都在 GitHub Actions 中运行，无需克隆仓库或本地安装环境：

1. **Fork** 本仓库到自己的 GitHub 账号；
2. 进入 **Actions**，选择工作流 → **Run workflow**，填写参数后运行；
3. 运行结束后在该次运行页底部的 **Artifacts** 下载产物；
4. 按对应文档的解压 / 导入步骤在内网使用。

## Actions 一览

| 工作流 | 用途 | 主要产物 | 详细文档 |
|---|---|---|---|
| [Pip Download](.github/workflows/pip_download.yml) | 按平台 / 架构 / Python 版本 / glibc 下载 pip wheel 离线包 | `wheels_<platform>_<python>_<mmdd-HHMM>.zip` | [docs/pip-download.md](docs/pip-download.md) |
| [Npm Download](.github/workflows/npm_download.yml) | 下载 npm 包及全部子依赖，生成离线安装清单 | `npm_packages`（顶层 `packages/`） | [docs/npm-download.md](docs/npm-download.md) |
| [Build DevContainer](.github/workflows/build-devcontainer.yml) | 构建离线开发环境 / 运行镜像（Python / Go / Node、nginx、数据库、Playwright、Oracle、Vue / React 预设等） | `<image_prefix>_devcontainer_<架构>_<时间戳>.zip` | [docs/offline-devcontainer.md](docs/offline-devcontainer.md) |
| [Build DSH Web Image](.github/workflows/build-dsh-web.yml) | 构建 DeepSeek Harness（dsh）Web Docker 镜像，支持公网暴露 + 强制登录鉴权 | GHCR 镜像，或离线镜像包 Artifact | [docs/build-dsh-web.md](docs/build-dsh-web.md) |
| [Build XXL job executor](.github/workflows/build-xxl-job-executor.yml) | 构建对接 Gitea（`pythonTask` 拉 zip 解压执行脚本）的 XXL-JOB 3.5 适配版 Executor，支持 Admin Access Token，含完整 Docker E2E | `XXL Job Executor-<版本>-linux-<架构>.tgz` 离线镜像包（Dockerfile、Compose、`src/`、`load.sh`、`clean.sh` 等） | [docs/build-xxl-job-executor.md](docs/build-xxl-job-executor.md) |
| [Build Herdr Offline Installer](.github/workflows/build-herdr-offline.yml) | 自动打包最新 Herdr App 桌面端 + 协议兼容的 herdr-core 供离线 PC 安装/自动升级（支持 `linux-amd64` / `linux-arm64` / `windows-amd64`），原生 Runner 真实升级与终端存活 E2E | `herdr-offline-<platform>-<版本>`（含官方离线压缩包、install/uninstall 脚本、README、`SHA256SUMS` 与 `workflow-params.json`） | [docs/build-herdr-offline.md](docs/build-herdr-offline.md) |
| [Generate Software Installer](.github/workflows/generate_software_installer.yml) | 为 Zed / WindTerm 生成 Linux 安装器套件（安装脚本、桌面菜单、图标、MIME） | `<app>-installer-<platform>-<semver>` | [docs/generate-software-installer.md](docs/generate-software-installer.md) |
| [IDE Remote Server Download](.github/workflows/ide_remote_server_download.yml) | 离线下载 Zed / VS Code / Winc / OpenIDEA 远程开发 Server，并整理为客户端可识别的文件名 / 目录结构 | `zed-remote-server-*` / `vscode-remote-server-*` / `winc-remote-server-*` / `openidea-remote-server-*` | [docs/ide-remote-server-download.md](docs/ide-remote-server-download.md) |
| [Clean Workflow Run History](.github/workflows/cleanup-run-history.yml) | 按保留条数或保留天数清理 Actions 运行记录（支持预演） | 无 | [docs/cleanup-run-history.md](docs/cleanup-run-history.md) |

> 除 `Build DSH Web Image` 支持推送 `w*` 标签触发外，其余工作流均为手动触发（`Build DSH Web Image` 原有的每周上游版本检查定时任务已取消）。

## 文档

完整文档索引见 **[docs/README.md](docs/README.md)**。常用入口：

- pip / npm 离线包：[docs/pip-download.md](docs/pip-download.md)、[docs/npm-download.md](docs/npm-download.md)
- 离线 DevContainer：[docs/offline-devcontainer.md](docs/offline-devcontainer.md)
- DSH Web 镜像：[docs/build-dsh-web.md](docs/build-dsh-web.md)；部署、备份升级、反向代理与排障见 [scripts/dsh-web-builder/README.md](scripts/dsh-web-builder/README.md)
- XXL-JOB Gitea 定制 Executor（`pythonTask`）：[docs/build-xxl-job-executor.md](docs/build-xxl-job-executor.md)；构建器实现与本机测试见 [scripts/xxl-job-executor-builder/README.md](scripts/xxl-job-executor-builder/README.md)
- Herdr 桌面端离线安装包（App + 兼容 Core，自动升级保留终端）：[docs/build-herdr-offline.md](docs/build-herdr-offline.md)；构建器实现与本地测试见 [scripts/herdr-offline-builder/README.md](scripts/herdr-offline-builder/README.md)
- 本地构建工具：[scripts/devcontainer-builder/README.md](scripts/devcontainer-builder/README.md)、[scripts/dsh-web-builder/README.md](scripts/dsh-web-builder/README.md)、[scripts/xxl-job-executor-builder/README.md](scripts/xxl-job-executor-builder/README.md)、[scripts/herdr-offline-builder/README.md](scripts/herdr-offline-builder/README.md)

## 本地运行（可选）

不通过 Actions 时，也可在外网机器上直接运行 `scripts/` 下的工具。Python 脚本需要 Python 3.6+ 与 `pip install click jinja2`；npm 脚本需要 Node.js 18+ 与 `npm install -g npm-offline-packager`。

```bash
python scripts/pip/pip_download.py -p linux -a arm64 -v 311 --need-pack
python scripts/npm/npo_fetch.py --pt scripts/npm/packages.txt --need-pack
bash scripts/dsh-web-builder/build.sh
```

各工具的参数、配置文件与优先级说明见对应文档。

## 仓库结构

```text
.
├── .github/workflows/           # 9 个 Actions 工作流
├── docs/                        # 文档：各 Action 详情、平台资料与文档索引
├── scripts/
│   ├── pip/                     # pip 离线下载脚本与默认 requirements
│   ├── npm/                     # npm 离线打包脚本、配置与模板
│   ├── devcontainer-builder/    # 离线 DevContainer 构建工具（参数、模板、渲染）
│   ├── dsh-web-builder/         # DSH Web 镜像构建与部署（Dockerfile、compose、脚本、文档）
│   ├── herdr-offline-builder/   # Herdr App + 兼容 herdr-core 离线安装/升级包构建与原生 E2E
│   └── xxl-job-executor-builder/# XXL-JOB Gitea Python Executor 构建、Docker E2E 与离线打包
├── AGENTS.md                    # AI Agent 协作约定
└── README.md
```