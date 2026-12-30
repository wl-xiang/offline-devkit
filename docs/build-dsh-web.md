# Build DSH Web Image（DSH Web Docker 镜像构建）

`Build DSH Web Image`（`.github/workflows/build-dsh-web.yml`）构建可暴露到公网并强制登录鉴权的 DeepSeek Harness（dsh）Web Docker 镜像：基础镜像按 `target_codec` 自动选择（含 python3.13 时 `python:3.13-slim-bookworm`，否则 `debian:bookworm-slim`），恒装 Node.js 26（dsh 运行必需）、pnpm、Docker CLI（仅客户端）与内置插件（`dsh-better-sidebar`、`dsh-web-startup-auth`），Go / Python 与 pip、npm、Go modules、APT 附加包、Playwright、Oracle Instant Client、前端工具链预设等运行环境由 `target_codec` 及同款 Build DevContainer 参数控制，支持追加额外插件，产出可推送到 GHCR 或导出为离线镜像包（artifact），配合 Compose 在 Linux AMD64 / ARM64 服务器部署。

> 部署、变量表、备份恢复与升级回滚、修改/重置密码、反向代理参考配置、已知限制与故障排查，见 **[scripts/dsh-web-builder/README.md](../scripts/dsh-web-builder/README.md)**；设计与实测复核记录见 [scripts/dsh-web-builder/docs/dsh-web-docker-plan.md](../scripts/dsh-web-builder/docs/dsh-web-docker-plan.md)。

## 触发方式

- **手动**：**Actions** → **Build DSH Web Image** → **Run workflow**，填写参数后运行。
- **标签**：推送 `w*` 标签（如 `w2026.12.27`）等价于使用默认输入构建，并额外推送同名镜像标签。
- 无定时任务：原「每周一 09:00 上游新版本检查」定时触发（及对应的 `check-upstream` job）已取消，不再自动创建提醒 Issue。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `dsh_version` | 是 | `0.3.0-rc.5` / `0.4.0-rc.1` / `0.4.0-rc.2` / `latest` | `0.3.0-rc.5` | 下拉 choice。默认 `0.3.0-rc.5`（内置插件均原生适配）；`0.4.0-rc.1` / `0.4.0-rc.2` 自动联动 `dsh-better-sidebar@0.37.0`（官方适配 0.4），并对尚未声明适配 0.4 的 `dsh-web-startup-auth@0.2.2` 使用 dsh 官方 `allow-version` 精确版本豁免做试验性实测（以构建期预检与 11 项冒烟裁决）；`latest` 先解析实际版本再按对应版本线映射 |
| `dsh_extra_plugins` | 否 | 文本 | 空 | 英文逗号分隔的额外插件规格，内容即 `dsh plugin --profile web add` 后面的部分，例如 `pkg-a@1.0.0,git+https://git.example.com/team/pkg-b.git` |
| `release_type` | 是 | `ghcr` / `artifact` | `ghcr` | `ghcr` 推送到 GitHub Container Registry；`artifact` 导出离线镜像包作为 Artifact（保留 14 天） |
| `platforms` | 是 | 下拉 choice：`linux/amd64` / `linux/arm64` / `linux/amd64,linux/arm64` | `linux/amd64` | 目标平台（下拉菜单单选；选 `linux/amd64,linux/arm64` 表示双平台，自动展开为两个并行构建矩阵） |
| `target_codec` | 是 | 下拉 choice：与 Build DevContainer 同款 10 个选项 | `python3.13 + golang1.27 + node26(npm+pnpm+npx)` | 预装语言运行时组合。dsh-web 沿用镜像固定版本：`python3.13` = Python 3.13、`node26` = Node.js 26（恒装）、`golang1.27` / `golang1.20` = Go 1.27.5；`none` / `node26` = 精简为仅 Node 工具链（基础镜像换 `debian:bookworm-slim`） |
| `pip_packages` | 否 | 文本，`$` 分隔 | 空 | pip 附加包（如 `numpy$pandas>=2.0`）；需要 `target_codec` 含 python3.13 |
| `npm_packages` | 否 | 文本，`$` 分隔 | 空 | npm 附加全局包（如 `vite$webpack`）；Node 恒装，无需其他前提 |
| `golang_mods` | 否 | 文本，`$` 分隔 | 空 | 预下载进 `/go/pkg/mod` 的 Go modules（可带 `@版本`）；需要 `target_codec` 含 golang |
| `apt_packages` | 否 | 文本，空格分隔 | 空 | APT 附加包（如 `git vim curl`） |
| `custom_install_cmd` | 否 | 文本 | 空 | 镜像内自定义安装命令（最后执行；不含换行符） |
| `enable_playwright` | 是 | boolean | `false` | 预装 Playwright（pip）+ chromium（`/opt/ms-playwright`）；需要 `target_codec` 含 python3.13 |
| `enable_oracle_instantclient` | 是 | 下拉 choice：`none` / `runtime_deps_only` / `full` | `none` | Oracle Instant Client 19（`runtime_deps_only` 客户端由宿主机挂载，`full` 构建期下载进镜像）；需要 `target_codec` 含 python3.13 |
| `enable_fe_framework` | 是 | 下拉 choice：`none` / `vue` / `react` | `none` | 前端工具链预设（仅依赖不装项目模板）：`vue` / `react` 各预装对应工具链 CLI 并追加版本对齐的 `@playwright/test`；Node 恒装，无需其他前提 |

## 流水线阶段

1. **校验输入与版本预检**：`scripts/dsh-web-builder/scripts/validate-inputs.sh`、`check-latest-compat.sh`，解析 dsh 版本、生成平台矩阵与构建摘要。
2. **按架构构建 + 冒烟测试**：在对应原生 runner（`ubuntu-24.04` / `ubuntu-24.04-arm`）构建镜像，运行 `smoke-test.sh` 验证工具链版本、首次注册/登录/鉴权、Host 围栏、离线启动、非 root 运行、重启恢复等；失败时上传容器日志。
3. **产出**：
   - `release_type=ghcr`：推送单架构镜像到 `ghcr.io/<owner>/dsh-web`，全部平台成功后由 `publish` 任务合并多架构标签；
   - `release_type=artifact`：`pack-artifact.sh` 导出离线部署包——`dist/dsh-web-<版本>-linux-<架构>.tgz`（内含镜像 `dsh-web:<版本>-<架构>`，如 `dsh-web:0.3.0-rc.5-amd64`）、`dist/load.sh`、`dist/clear.sh`，以及 `docker-compose.yml`、预填的 `.env`、`README.md`、`SHA256SUMS`，并用 Docker 20.10 容器验证旧版 Docker 也能导入。离线包是本次运行唯一的 Artifact（`docker/build-push-action` 的构建记录 `.dockerbuild` 已关闭上传，避免混入无效构件）。

## 产物与部署入口

- **GHCR**：在仓库 **Packages** 获取 `ghcr.io/<owner>/dsh-web:<标签>`。
- **离线镜像包（Artifact）**：在运行页 **Artifacts** 下载 `dsh-web-artifact-<arch>-<date>-dsh<version>`，解压后得到 `README.md`、`docker-compose.yml`、`.env`、`SHA256SUMS` 与 `dist/`（`dsh-web-<version>-linux-<arch>.tgz`、`load.sh`、`clear.sh`）。按包内 `README.md` 执行 `sha256sum -c SHA256SUMS`、`bash dist/load.sh`、编辑 `.env` 后 `docker compose up -d`；清除镜像用 `bash dist/clear.sh`（先 `docker compose down`）。Actions 运行页 **Summary** 也会列出本次产物名称、镜像引用、包内结构与 4 步部署命令。
- **重要**：`.env` 中的 `DSH_TRUSTED_HOSTS` 为必填项，需填写浏览器实际访问用的服务器 IP/域名（逗号分隔、不含端口）；dsh 只自动信任容器自身网卡地址，不设置时通过宿主机 IP 或域名访问会返回 403 `forbidden`。
- **首次访问**：浏览器打开 `http://<服务器IP>:<端口>/`，**立即**注册管理员账号（约定 `dsh / dsh@1234`）；注册完成前任何能访问该地址的人都可以注册为管理员。

## 本地构建（可选）

`scripts/dsh-web-builder/build.sh` 会探测本机架构，只构建本机对应平台，可在有 Docker 的 Linux / macOS / WSL / Git Bash 中运行：

```bash
bash scripts/dsh-web-builder/build.sh --tag dsh-web:local
# 自定义 dsh 版本与额外插件
bash scripts/dsh-web-builder/build.sh --version 0.3.0-rc.5 --plugins "pkg-a@1.0.0"
```

国内网络可通过环境变量替换基础镜像与 Docker CLI 下载源：

```bash
BASE_IMAGE=docker.m.daocloud.io/library/python:3.13-slim-bookworm \
DOCKER_CLI_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/static/stable \
bash scripts/dsh-web-builder/build.sh --tag dsh-web:local
```

完整说明见 [scripts/dsh-web-builder/README.md](../scripts/dsh-web-builder/README.md)。