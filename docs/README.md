# 文档索引

本目录保存各 GitHub Actions 工作流的详细说明与平台参考资料。根目录 [README.md](../README.md) 只做概览，按需跳转到这里。

## 各 Action 详情

| 工作流 | 文档 | 内容 |
|---|---|---|
| Pip Download | [pip-download.md](pip-download.md) | pip wheel 离线包下载：Action 参数、产物、校验、本地脚本用法 |
| Npm Download | [npm-download.md](npm-download.md) | npm 离线包下载：Action 参数、产物、Verdaccio 发布、本地脚本用法 |
| Build DevContainer | [offline-devcontainer.md](offline-devcontainer.md) | 离线 Python 开发环境镜像构建与内网使用手册 |
| Build DSH Web Image | [build-dsh-web.md](build-dsh-web.md) | DSH Web Docker 镜像构建、产物与部署入口 |
| Build XXL job executor | [build-xxl-job-executor.md](build-xxl-job-executor.md) | XXL-JOB Gitea `pythonTask` Executor 3.5 适配版构建、离线包、Admin 接入、参数与排障 |
| Build Herdr Offline Installer | [build-herdr-offline.md](build-herdr-offline.md) | Herdr App + 兼容 herdr-core 离线安装包：参数、内网安装/自动升级、卸载回滚与排障 |
| Generate Software Installer | [generate-software-installer.md](generate-software-installer.md) | Zed / WindTerm Linux 安装器套件生成 |
| IDE Remote Server Download | [ide-remote-server-download.md](ide-remote-server-download.md) | Zed / VS Code / Winc / OpenIDEA 远程开发 Server 离线下载与部署 |
| Clean Workflow Run History | [cleanup-run-history.md](cleanup-run-history.md) | 按条数或天数清理 Actions 运行记录 |

## 构建工具内部说明

- [scripts/devcontainer-builder/README.md](../scripts/devcontainer-builder/README.md)：DevContainer 构建工具的参数、模板与本地运行方式
- [scripts/dsh-web-builder/README.md](../scripts/dsh-web-builder/README.md)：DSH Web 镜像的部署、变量、备份恢复、反向代理与故障排查
- [scripts/xxl-job-executor-builder/README.md](../scripts/xxl-job-executor-builder/README.md)：XXL-JOB Executor 构建器结构、本地构建与真实 Gitea 只读联动测试
- [scripts/herdr-offline-builder/README.md](../scripts/herdr-offline-builder/README.md)：Herdr 离线包 Core 协议匹配依据、升级语义、目录结构与本地/E2E 测试方法
- [scripts/dsh-web-builder/docs/dsh-web-docker-plan.md](../scripts/dsh-web-builder/docs/dsh-web-docker-plan.md)：DSH Web 子项目执行计划书（含实测复核记录）

## 参考资料

- [npm-offline-package-guide.md](npm-offline-package-guide.md)：npm 离线安装的几种方案对比（缓存法、tarball 法等）
- [platforms.md](platforms.md)：pip wheel 平台 / 架构 / ABI 标签速查
- [platform-qa.md](platform-qa.md)：平台相关问答
- [prompt.pip.txt](prompt.pip.txt)：pip 下载工具早期需求草稿（历史参考）