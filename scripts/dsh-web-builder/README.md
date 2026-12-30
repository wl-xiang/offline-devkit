# DSH Web Docker 镜像构建与部署（scripts/dsh-web-builder）

本子目录提供一套完整方案：用 GitHub Actions（`.github/workflows/build-dsh-web.yml`）构建「预装登录鉴权、Node / Go / Python 工具链与常用插件的 DeepSeek Harness（dsh）Web 镜像」，并配合 `docker-compose.yml` 在 Linux AMD64 / ARM64 内网服务器上部署。支持推送 GHCR 与导出离线镜像包（纯离线环境导入）两种产出方式。

- 需求设计文档原稿的外部参考：见 `docs/dsh-web-docker-plan.md`（项目执行计划书 v1.0）
- 镜像内容：`python:3.13-slim-bookworm` 基础镜像（target_codec 不含 python3.13 时为 `debian:bookworm-slim`）+ Node.js 26（恒装，dsh 运行必需）+ 可选 Go 1.27 / Python 3.13（由 `target_codec` 决定）+ pnpm + Docker CLI（仅客户端）+ `@deepseek-ai/dsh` + 内置插件 `dsh-better-sidebar`、`dsh-web-startup-auth` + 可选额外插件，另支持 pip / npm / Go modules / APT 附加包、Playwright、Oracle Instant Client 与前端工具链预设等附加运行环境（与 Build DevContainer 同款参数）
- 运行时：非 root（uid/gid 1000 的 `dsh` 用户）运行 `dsh web --host 0.0.0.0 --port 3080`；数据目录 `/data`（`HOME=/data/home`、`DSH_HOME=/data/home/.dsh`）与工作区 `/workspace` 通过绑定挂载持久化到 compose 同级 `./volumes/`

## 目录结构

```text
scripts/dsh-web-builder/
├── README.md                       # 本文件
├── build.sh                        # 本机架构构建脚本（探测本机架构，只构建当前平台）
├── docker/
│   ├── Dockerfile                  # 镜像定义
│   ├── entrypoint.sh               # 运行时入口：root 密码、卷初始化/升级同步、降权启动
│   ├── install-plugins.sh          # 构建期解析并安装 dsh_extra_plugins
│   ├── docker-compose.yml          # 部署用 Compose
│   ├── .env.example                # 环境变量模板（全部变量 + 注释）
│   └── .dockerignore
├── scripts/
│   ├── validate-inputs.sh          # workflow 输入校验、矩阵与元数据生成
│   ├── check-latest-compat.sh      # dsh 版本兼容性预检（固定版本 / latest）
│   ├── smoke-test.sh               # 11 项冒烟断言（workflow 与本地共用）
│   ├── push-arch-tag.sh            # ghcr 模式：推送单架构标签
│   ├── merge-manifest.sh           # ghcr 模式：合并多架构标签
│   ├── pack-artifact.sh            # artifact 模式：导出离线镜像包
│   └── check-upstream.sh           # 定时检查上游新版本（只开 Issue 提醒）
└── docs/
    └── dsh-web-docker-plan.md      # 项目执行计划书
```

对应的仓库级文件：`.github/workflows/build-dsh-web.yml`（工作流编排）、根目录 `.gitattributes`（强制 `*.sh` 使用 LF，Windows 检出后仍可构建）、根目录 `.gitignore`（忽略 `.env`）。

---

## 1. 最低版本要求

| 项 | 要求 |
|---|---|
| Docker Engine | **20.10 及以上**（artifact 模式导出包会用 Docker 20.10 守护进程容器验证可导入）；建议 24+ |
| Docker Compose | **v2**（使用 `docker compose` 子命令，不用旧的 `docker-compose`） |
| 服务器架构 | Linux AMD64（`linux/amd64`）或 Linux ARM64（`linux/arm64`）；镜像 `platform` 必须与服务器架构一致 |
| 磁盘 | 镜像约 1.5–2 GB（含 Node/Go/pnpm store），数据卷首次初始化还需几百 MB 副本空间 |

服务器无需预装 Node / Go / Python，容器内已预装。

## 2. 快速开始（部署到服务器）

### 2.1 使用 GHCR 镜像

```bash
# 服务器上准备部署目录，放入仓库里的 scripts/dsh-web-builder/docker/docker-compose.yml 和 .env.example
mkdir -p /opt/dsh-web && cd /opt/dsh-web
cp /path/to/docker-compose.yml .
cp /path/to/.env.example .env
# 编辑 .env：至少设置以下三项
#   DSH_WEB_IMAGE=ghcr.io/wl-xiang/dsh-web:latest
#   DSH_WEB_PLATFORM=linux/amd64
#   DSH_TRUSTED_HOSTS=192.168.1.100    # 浏览器实际访问用的服务器 IP 或域名（必填，否则访问返回 403 forbidden）
vi .env

# 若镜像是私有包，先登录 GHCR（只读令牌，见第 6.3 节）
# echo <PAT> | docker login ghcr.io -u <github用户名> --password-stdin

docker compose up -d
docker compose logs -f
```

### 2.2 使用离线镜像包（artifact 模式）

Actions 构件下载后解压，得到 `dist/`（内含镜像归档 `dsh-web-<版本>-linux-<架构>.tgz` 与 `load.sh`、`clear.sh`）以及 `docker-compose.yml`、`.env`、`README.md`、`SHA256SUMS`：

```bash
sha256sum -c SHA256SUMS
bash dist/load.sh      # 加载镜像 dsh-web:<版本>-<架构>（如 dsh-web:0.3.0-rc.5-amd64），.env 已预填 DSH_WEB_IMAGE
# 编辑 .env：把 DSH_TRUSTED_HOSTS 设为实际访问用的服务器 IP 或域名（否则浏览器访问返回 403 forbidden）
docker compose up -d
docker compose logs -f
```

业务数据全部保存在部署目录下的 `./volumes/`（`./volumes/dsh-home` → `/data`、`./volumes/workspace` → `/workspace`，不再使用 Docker 命名卷）；时区默认 `TZ=Asia/Shanghai`，并只读映射宿主机 `/etc/localtime` 与 `/etc/timezone`。`~/.bashrc` / `~/.profile` 首次启动自动生成且持久化在 `./volumes/dsh-home/home/` 下；自定义二进制工具可放在 `./volumes/opt/bin`（对应容器 `/opt/custom/bin`，已自动加入 PATH），详见 5.3 节。

清除镜像：`docker compose down` 后执行 `bash dist/clear.sh`（仅删除对应镜像，不删除 `./volumes` 下的数据目录）。

### 2.3 首次注册管理员（重要安全提示）

浏览器打开 `http://<服务器IP>:3080/`（`<服务器IP>`/域名必须已写入 `.env` 的 `DSH_TRUSTED_HOSTS`，否则会看到 403 `forbidden`），**立即**完成管理员注册，约定账号为 `dsh / dsh@1234`（仅约定，不写入任何文件）。

> ⚠️ **注册完成前，任何能访问该地址的人都可以注册为管理员。** 首次启动后请先在本机完成注册，再把地址发给其他用户；注册成功后注册入口自动关闭，再次注册会被拒绝。
> 可用 `curl http://127.0.0.1:3080/api/auth/status` 确认（`registered: true` 表示已注册）。

登录后的使用步骤：在设置中配置模型 API Key → 在 `/workspace` 中新建项目 → 工具链已开箱可用（Node.js 恒装；Go / Python 是否预装取决于构建时的 `target_codec`，默认组合 `python3.13 + golang1.27 + node26(npm+pnpm+npx)` 全部预装）。

---

## 3. GitHub Actions 使用说明

工作流文件：`.github/workflows/build-dsh-web.yml`，显示名称 **Build DSH Web Image**。

### 3.1 触发方式

| 触发 | 说明 |
|---|---|
| `workflow_dispatch`（手动） | 仓库 **Actions → Build DSH Web Image → Run workflow**，在表单中选择/填写参数后运行 |
| 推送 `w*` 标签 | 等价于全部使用默认参数（`dsh_version=0.3.0-rc.5`、无额外插件、`release_type=ghcr`、`platforms=linux/amd64`），并在合并标签阶段额外推送与被推送 Git 标签同名的镜像标签（例如推送 `w2026.12.27` → 镜像标签 `w2026.12.27`） |

> 原 `schedule` 每周定时检查上游任务已取消，不再自动触发或创建 Issue；`scripts/check-upstream.sh` 仅保留供需要时本地手动执行（`--dry-run` 只打印不创建）。

### 3.2 输入参数

| 参数 | 类型 | 必填 | 默认值 | 说明 / 示例 |
|---|---|---|---|---|
| `dsh_version` | choice | 是 | `0.3.0-rc.5` | 可选 `0.3.0-rc.5`、`0.4.0-rc.1`、`0.4.0-rc.2`、`latest`。默认值 `0.3.0-rc.5` 是两个内置插件均原生声明适配的固定版本；选 `0.4.0-rc.1` / `0.4.0-rc.2` 时自动联动 `sidebar@0.37.0`（官方适配 0.4）并对 `auth@0.2.2` 启用官方 `allow-version` 豁免实测；选 `latest` 时先解析 npm latest 实际版本再按版本线映射预检 |
| `dsh_extra_plugins` | string | 否 | 空 | 英文逗号分隔，内容即 `dsh plugin --profile web add` 后面的部分。例：`my-plugin@1.2.3`、`pkg-a@1.0.0,git+https://git.example.com/team/pkg-b.git`。不能与内置插件同名；不能使用中文逗号/顿号/换行 |
| `release_type` | choice | 是 | `ghcr` | `ghcr`：推送到 GitHub Container Registry；`artifact`：导出离线镜像包作为 Actions 构件 |
| `platforms` | choice | 是 | `linux/amd64` | 下拉单选：`linux/amd64`（仅 AMD64）、`linux/arm64`（仅 ARM64）或 `linux/amd64,linux/arm64`（双平台选项，由 `validate-inputs.sh` 按逗号切分展开为两个平台矩阵） |
| `target_codec` | choice | 是 | `python3.13 + golang1.27 + node26(npm+pnpm+npx)` | 预装语言运行时组合（与 Build DevContainer 同款 10 个选项）。**dsh-web 沿用镜像固定版本**：`python3.13` = Python 3.13、`node26` = Node.js 26（dsh 运行必需，实际恒装）、`golang1.27` / `golang1.20` = Go 1.27.5；`none` / `node26` 均为精简为仅 Node 工具链（不装 Python / Go，基础镜像换为 `debian:bookworm-slim`）。默认值与既有镜像内容一致 |
| `pip_packages` | string | 否 | 空 | pip 附加包，`$` 分隔（如 `numpy$pandas>=2.0`；可带 `==`/`>=` 等版本说明符）。需要 `target_codec` 含 python3.13 |
| `npm_packages` | string | 否 | 空 | npm 附加全局包，`$` 分隔（如 `vite$webpack$webpack-cli`）。Node.js 恒装，无需其他前提 |
| `golang_mods` | string | 否 | 空 | 预下载进镜像模块缓存的 Go modules，`$` 分隔（如 `github.com/gin-gonic/gin@v1.10.0`），构建期 `go get` + `go mod download` 写入 `/go/pkg/mod`，容器内离线可用。需要 `target_codec` 含 golang |
| `apt_packages` | string | 否 | 空 | APT 附加包，空格分隔（如 `git vim curl`） |
| `custom_install_cmd` | string | 否 | 空 | 镜像内自定义安装命令（如 `curl https://xxx/install.sh | bash`），在全部附加组件安装完成后执行；不能包含换行符 |
| `enable_playwright` | boolean | 是 | `false` | 预装 Playwright（pip）+ chromium 浏览器（浏览器位于 `/opt/ms-playwright`）。需要 `target_codec` 含 python3.13 |
| `enable_oracle_instantclient` | choice | 是 | `none` | Oracle Instant Client 19 模式：`none` 不安装；`runtime_deps_only` 只装运行库（libaio1/libnsl2）+ `oracledb` pip 包 + 环境变量，客户端由使用者在宿主机提供并经 compose 卷只读挂载到 `/opt/oracle/instantclient19`；`full` 构建期从 Oracle 官方直链下载客户端完整装进镜像。需要 `target_codec` 含 python3.13 |
| `enable_fe_framework` | choice | 是 | `none` | 前端工具链预设（仅依赖，不装项目模板）：`vue` = 预装 Vue 工具链 CLI（vite-plus / vue-tsc / shadcn-vue / tailwindcss 等）；`react` = 预装 React 工具链 CLI（vite-plus / shadcn / tailwindcss 等）；两者都会追加 `@playwright/test`（enable_playwright 时与 pip 版 playwright 对齐同一版本并共用 chromium）。Node.js 恒装，无需其他前提 |

> Actions 的 `choice` 不支持多选，因此双平台用单个逗号分隔选项 `linux/amd64,linux/arm64` 表达；由标签触发时 `inputs` 为空，工作流已为每个参数写明回退默认值。

### 3.3 每次运行做了什么

1. **prepare**：校验输入 → 展开平台矩阵（AMD64 → `ubuntu-24.04`，ARM64 → 原生 ARM64 运行机 `ubuntu-24.04-arm`，不用 QEMU）→ **版本预检与内置插件联动**（`builtin-plugin-matrix.sh` 按目标 dsh 版本线选择插件版本）：
   - 固定版本：确认 npm 上存在该版本；`dsh-better-sidebar` 必须原生声明 `engines.dsh` 包含目标版本；
   - `dsh-web-startup-auth`：声明的 peer 范围包含目标版本时原生安装（如 `0.3.0-rc.5` 配 `auth@0.2.2`）；对 `0.4` 线尚未声明适配的 `auth@0.2.2`，映射表开启 `allow_auth_version_exemption=true`，由 Dockerfile 执行官方 `dsh plugin allow-version ... --accept-risk` 豁免安装做试验性实测（作者 issue #64 提供官方豁免方式，最终能否工作由构建期 `--dump-config` 预检和运行时 11 项冒烟断言裁决）；
   - `latest`：先解析 npm latest 的实际版本，再按上述版本线映射插件组合。
2. **build-test**（每平台并行，互不取消）：buildx 构建本地镜像（GHA 层缓存，关闭 provenance/SBOM 附加清单以便旧版 Docker 导入）→ **冒烟测试 11 项断言**（`scripts/smoke-test.sh`，经映射端口从容器外发起请求）。
3. 通过后按 `release_type` 产出：
   - `ghcr` → 推送单架构标签 `<日期>-dsh<版本>-<架构>`；
   - `artifact` → 导出离线镜像包并上传构件（保留 14 天）。
4. **publish**（仅 ghcr，等所有平台都成功）：用 `docker buildx imagetools create` 合并出多架构标签。
5. 任一断言失败 → 本次运行失败，并把容器日志作为 `smoke-logs-<arch>-<run_attempt>` 构件上传（保留 7 天）。

### 3.4 产出物：ghcr 模式

镜像名：`ghcr.io/<owner 转小写>/dsh-web`（本仓库即 `ghcr.io/wl-xiang/dsh-web`）。

| 标签 | 何时推送 | 示例 |
|---|---|---|
| `<日期>-dsh<版本>-amd64` / `-arm64` | 每平台构建通过后先推单架构标签 | `20261227-dsh0.3.0-rc.5-amd64` |
| `<日期>-dsh<版本>` | 所有平台成功后合并 | `20261227-dsh0.3.0-rc.5` |
| `dsh-<版本>` | 同上 | `dsh-0.3.0-rc.5` |
| `<git 短哈希>` | 同上（如构建触发 commit 有短哈希） | `a1b2c3d` |
| `latest` | 本次构建**包含 AMD64** 时推送（双平台时 `latest` 是多架构清单；仅 AMD64 时是单架构） | `latest` |
| `latest-arm64` | 本次构建**包含 ARM64** 时推送（供 ARM64 服务器固定引用，不会被只构建 AMD64 的 `latest` 覆盖） | `latest-arm64` |
| `<Git 标签名>` | 仅在推送 `w*` 标签触发时 | `w2026.12.27` |

- 如何找到产物：仓库首页右侧 **Packages → dsh-web**（或 Actions 运行记录页的 Summary / 日志）；只有推了 `latest` 的运行才会更新 `latest`，**只选 ARM64 时不会覆盖 `latest`**。
- 部署到 AMD64 服务器：`.env` 里 `DSH_WEB_PLATFORM=linux/amd64`，`DSH_WEB_IMAGE=ghcr.io/wl-xiang/dsh-web:latest`（或某个固定日期标签）。
- 部署到 ARM64 服务器：`DSH_WEB_PLATFORM=linux/arm64`，`DSH_WEB_IMAGE=ghcr.io/wl-xiang/dsh-web:latest-arm64`（或 `dsh-<版本>` / 日期标签，多架构清单会自动选对架构）。

### 3.5 产出物：artifact 模式（离线镜像包）

- 每个平台一份 Actions 构件：`dsh-web-artifact-<arch>-<日期>-dsh<版本>`（例：`dsh-web-artifact-amd64-20261227-dsh0.3.0-rc.5`），保留 **14 天**，在 Actions 运行记录页底部 **Artifacts** 区下载。
- 解压后的目录结构：

```text
.
├── README.md                  # 离线导入步骤说明
├── docker-compose.yml         # 部署用 Compose（与仓库一致）
├── .env                       # 已预填 DSH_WEB_IMAGE=<镜像引用> 与 DSH_WEB_PLATFORM=linux/<arch>
├── workflow-params.json       # 本次 workflow run 的全部参数与解析结果（JSON）
├── SHA256SUMS                 # 校验和（含 dist/ 下文件，sha256sum -c SHA256SUMS）
└── dist/
    ├── dsh-web-<版本>-linux-<arch>.tgz   # 离线镜像归档
    ├── load.sh                # 一键加载同目录 tgz（镜像引用与文件名已写死在脚本内）
    └── clear.sh               # 一键清除对应镜像（不会删除容器与 ./volumes 数据）
```

| 文件 | 说明 |
|---|---|
| `dist/dsh-web-<版本>-linux-<arch>.tgz` | `docker save` 的镜像归档（内含镜像 `dsh-web:<版本>-<架构>`，如 `dsh-web:0.3.0-rc.5-amd64`）；导出前做过 `docker load` 回读校验，并在 CI 中额外启动 **Docker 20.10 守护进程容器**再 `docker load` 验证旧版本可导入 |
| `dist/load.sh` | 自动加载同级目录的镜像归档并校验镜像 `dsh-web:<版本>-<架构>` 已存在 |
| `dist/clear.sh` | 删除镜像 `dsh-web:<版本>-<架构>`；若有容器（含已停止）仍在使用该镜像会提示先用 `docker compose down` 移除容器 |
| `docker-compose.yml` | 部署用 Compose（与仓库一致） |
| `.env` | 已预填 `DSH_WEB_IMAGE=dsh-web:<版本>-<架构>` 与 `DSH_WEB_PLATFORM=linux/<arch>`，按需改端口、`DSH_TRUSTED_HOSTS` 等 |
| `README.md` | 离线导入与首次访问步骤说明 |
| `workflow-params.json` | 本次 workflow run 的全部参数（原始 inputs、规范化参数与解析出的版本/插件等结果），单独文件 |
| `SHA256SUMS` | 所有文件的校验和（`sha256sum -c SHA256SUMS`） |

离线导入步骤见 2.2 节。

> 每次 workflow run 都会生成 `workflow-params.json`：`release_type=artifact` 时随离线包放在根目录；`release_type=ghcr` 时单独上传为 `dsh-web-workflow-params-<日期>-dsh<版本>` 构件，方便追溯本次构建参数。

> Actions 运行页的 **Summary** 会给出本次构建的参数、产物名称、镜像引用、包内结构与 4 步部署命令；artifact 模式下包内结构与该摘要一致。

### 3.6 上游版本检查（定时任务已取消）

原「每周一 09:00（北京时间）」自动运行 `scripts/check-upstream.sh` 的定时触发及 workflow 中的 `check-upstream` job 已取消，不会自动创建提醒 Issue。该脚本保留在仓库中供手动检查：本地配置好 `GH_TOKEN`、`GITHUB_REPOSITORY` 后执行 `bash scripts/check-upstream.sh`（加 `--dry-run` 仅打印不创建 Issue）。

---

## 4. 界面上的「重启」「停止」与在线升级插件

镜像固定设置 `DSH_WEB_RESTART_MODE=exit`，Compose 默认 `restart: unless-stopped`：

- **「重启」按钮（设置 → 远程&认证 → 更新与服务 / 日志）**：进程以退出码 75 退出，Docker 按 `unless-stopped` 把容器重新拉起，服务恢复健康，新进程输出仍进入 `docker logs`（冒烟测试断言 11 已验证）。不要改成插件默认的自重启模式，否则新进程会脱离容器主进程、日志不再进入 `docker logs`。
- **「停止」按钮**：只会让容器退出后被 `unless-stopped` 立刻重新拉起，**无法保持停止**。若需要“停止后保持停止”，把 `docker-compose.yml` 里的 `restart` 改成 `on-failure` 再 `docker compose up -d`；注意该策略下 Docker 守护进程重启后不会自动恢复容器。也可以直接用 `docker compose stop` 停止容器。
- **界面里在线升级/安装的插件**：写在数据卷的 profile 里，镜像升级触发同步时，插件相关文件（`node_modules`、`package.json`、`pnpm-lock.yaml`）会按新镜像**还原**，即界面上装的/升级的插件被覆盖回镜像内版本；用户配置 `cordis.patch.yml` 与 `pnpm-workspace.yaml` 保留。需要通过镜像长期保留的插件请用 `dsh_extra_plugins` 写进镜像。

## 5. 变量说明

### 5.1 运行时变量（`.env` / compose 插值）

复制 `docker/.env.example` 为 `.env` 使用。**值包含 `$`、`#`、空格等特殊字符时**：`$` 写成 `$$`，或用单引号包裹整个值（例如 `ROOT_PASSWORD='Abc$123#x'`）。

| 变量 | 默认值 | 说明 |
|---|---|---|
| `DSH_WEB_IMAGE` | `ghcr.io/your-org/dsh-web:latest`（必填） | 镜像地址；离线部署包为 `dsh-web:<dsh版本>-<架构>`（如 `dsh-web:0.3.0-rc.5-amd64`，包内已预填） |
| `DSH_WEB_PORT` | `3080` | 宿主机端口（映射到容器内 3080） |
| `DSH_WEB_PLATFORM` | `linux/amd64` | `linux/amd64` 或 `linux/arm64`，必须与服务器架构一致 |
| `ROOT_PASSWORD` | 空 | 容器 root 密码（仅用于容器内 `su`/运维）；为空时 root 被锁定（`passwd -l root`）。经 compose `secrets` 以文件挂载到 `/run/secrets/root_password`，**不进入容器环境变量**，`docker exec` 进去也看不到 |
| `TZ` | `Asia/Shanghai` | 时区环境变量；compose 同时把宿主机 `/etc/localtime` 与 `/etc/timezone` 以 `:ro` 映射进容器（Linux 服务器上正常；注意 Windows Docker Desktop 的 VM `/etc/localtime` 是 UTC，绑定挂载会沿容器内软链覆盖 `Asia/Shanghai` 时区文件，导致 `date` 仍按 UTC 显示，Windows 本机调试时可去掉这两个时区文件映射只靠 `TZ`） |
| `NODE_EXTRA_CA_CERTS` | 空 | 内网自签 CA 证书在容器内的路径（Node 不读系统证书库；需自行把证书挂载进容器） |
| `DSH_TRUSTED_HOSTS` | 空 | **必填**：追加到 dsh Host 信任列表的地址（逗号分隔，如 `192.168.1.10,dsh.example.com`）。dsh 只自动信任容器自身网卡的地址，经宿主机 IP/域名/反向代理访问时不在列表内会直接返回 403 `forbidden`；填浏览器地址栏里用的主机名/IP 即可，不含端口（匹配忽略端口，已实测），可写多个 |
| `DSH_PUBLIC_URL` | 空 | 对外访问地址（经反向代理/HTTPS 时填写），如 `https://dsh.example.com/` |
| `DSH_WEB_RESTART_MODE` | `exit` | 固定为退出码托管模式；不建议改 |
| `HTTP_PROXY` / `HTTPS_PROXY` / `NO_PROXY` | 空 | 出网代理 |
| `NPM_CONFIG_REGISTRY` / `PIP_INDEX_URL` / `GOPROXY` | 空 | 内网包源，默认全部留空、不自动配置，由使用者按需填写 |
| `DOCKER_GID` | 空 | 挂载 `docker.sock` 时，把 dsh 用户加入的宿主机 docker 组 gid（`stat -c '%g' /var/run/docker.sock`） |

镜像内置默认环境变量（一般无需覆盖）：`HOME=/data/home`、`DSH_HOME=/data/home/.dsh`、`npm_config_store_dir=/opt/pnpm/store`、`DSH_WEB_RESTART_MODE=exit`、`DSH_TELEMETRY_DISABLED=1`、`NO_UPDATE_NOTIFIER=1`、`npm_config_update_notifier=false`、`LANG=C.UTF-8`、`TZ=Asia/Shanghai`。

### 5.2 镜像构建参数（Dockerfile ARG）

| 构建参数 | 默认值 | 说明 |
|---|---|---|
| `BASE_IMAGE` | `python:3.13-slim-bookworm` | 基础镜像（本地访问 Docker Hub 困难时可传镜像站地址；workflow 按 `target_codec` 是否含 python3.13 传 `python:3.13-slim-bookworm` 或 `debian:bookworm-slim`） |
| `TARGET_CODEC` | `python3.13 + golang1.27 + node26(npm+pnpm+npx)` | 预装语言运行时组合（写入 `build-info.json` 的 `targetCodec` 与镜像标签 `dsh.target-codec`；由 workflow 按 `target_codec` 输入传入） |
| `ENABLE_GO` | `true` | 是否安装 Go（`target_codec` 不含 golang 时为 `false`，跳过 Go tarball 安装） |
| `NODE_VERSION` | `26.15.1` | Node 官方二进制包版本（dsh 要求 ≥ 26.13.1 或 ^24.22.3；恒装，dsh 运行必需） |
| `GO_VERSION` | `1.27.5` | Go 官方二进制包版本 |
| `PNPM_VERSION` | `12.31.0` | `dsh plugin` 的依赖 |
| `DOCKER_CLI_VERSION` | `29.10.2` | Docker CLI 静态包版本（仅客户端） |
| `NODE_DIST_MIRROR` | `https://nodejs.org/dist` | Node 下载源 |
| `GO_DL_MIRROR` | `https://go.dev/dl` | Go 下载源 |
| `DOCKER_CLI_MIRROR` | `https://download.docker.com/linux/static/stable` | Docker CLI 下载源（如 `https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/static/stable`） |
| `NODE_SHA256_AMD64` / `NODE_SHA256_ARM64` | 实际校验值 | Node 安装包 SHA256（升级 Node 版本时同步更新） |
| `GO_SHA256_AMD64` / `GO_SHA256_ARM64` | 实际校验值 | Go 安装包 SHA256 |
| `DSH_VERSION` | `0.3.0-rc.5` | dsh 版本；传空字符串表示 `@latest`（workflow 始终传入预检解析后的确切版本） |
| `DSH_LABEL_VERSION` | `0.3.0-rc.5` | 写入镜像标签 `dsh.version` 的版本号 |
| `SIDEBAR_VERSION` | `0.36.0` | 内置插件 `dsh-better-sidebar` 版本（精确固定；workflow 按 `dsh_version` 自动传 `0.3.x→0.36.0`、`0.4.x→0.37.0`） |
| `AUTH_PLUGIN_VERSION` | `0.2.2` | 内置插件 `dsh-web-startup-auth` 版本（精确固定） |
| `ALLOW_AUTH_VERSION_EXEMPTION` | `false` | `true` 时先执行 `dsh plugin --profile web allow-version <auth>@<版本> --dsh-version <dsh版本> --accept-risk` 再安装 auth 插件（仅 workflow 对未原生声明适配的组合显式开启） |
| `DSH_EXTRA_PLUGINS` | 空 | 英文逗号分隔的额外插件规格（仅作为环境变量由 `install-plugins.sh` 读取，不拼进 shell 命令） |
| `PLUGIN_INSTALL_TIMEOUT` | `900` | 单个额外插件安装超时秒数 |
| `PIP_PACKAGES` | 空 | pip 附加包（workflow 由 `pip_packages` 输入转换：`$` 分隔转空格并逐个加双引号，Dockerfile 经 `eval` 安装；需 python3.13） |
| `NPM_PACKAGES` | 空 | npm 附加全局包（`$` 分隔转空格，构建期 `npm install -g`） |
| `GOLANG_MODS` | 空 | 预下载的 Go modules（`$` 分隔转空格，写入 `/go/pkg/mod`；需 golang） |
| `APT_PACKAGES` | 空 | APT 附加包（空格分隔） |
| `CUSTOM_INSTALL_CMD` | 空 | 镜像内自定义安装命令（最后执行） |
| `ENABLE_PLAYWRIGHT` | `false` | `true` 时安装 playwright pip 包 + chromium（`/opt/ms-playwright`；用户已在 `PIP_PACKAGES` 固定 playwright 版本时以其为准） |
| `ENABLE_ORACLE_INSTANTCLIENT` | `none` | Oracle Instant Client 模式（`none` / `runtime_deps_only` / `full`；需 python3.13） |
| `ENABLE_FE_FRAMEWORK` | `none` | 前端工具链预设（`none` / `vue` / `react`；仅依赖不装项目模板） |
| `FE_GLOBAL_PACKAGES` | 空 | 前端预设的全局 CLI 清单（workflow 由 `enable_fe_framework` 映射，`vue`/`react` 各自对应 vite-plus 等固定清单 + 对齐版本的 `@playwright/test`） |

镜像内信息文件：`/opt/dsh-image/build-info.json`（dsh/node/go/python 版本——go/python 为可选组件、未预装时记空字符串、内置插件版本、额外插件规格、target_codec、架构、构建时间）、`/opt/dsh-image/golden-sync-stamp`（同步标记：dsh 版本、Node 主版本、插件列表）；自定义镜像标签 `dsh.version`、`dsh.target-codec`、`dsh.plugins`，OCI 标签 `org.opencontainers.image.*`（title/description/source/revision）。

apt 已安装的常用工具：`ca-certificates curl wget git openssh-client unzip zip bzip2 xz-utils jq tzdata build-essential pkg-config gosu tini passwd less procps vim-tiny nano file rsync lsof tree iproute2`（另有 `tini`、`gosu`、`bash`）。

### 5.3 持久化目录、用户配置（`~/.bashrc`）与自定义二进制工具

compose 不使用命名卷，业务数据全部绑定挂载在部署目录的 `./volumes/` 下：

| 宿主机路径 | 容器路径 | 用途 |
|---|---|---|
| `./volumes/dsh-home` | `/data` | dsh 数据与整个用户家目录（`/data` 内含 `home/`） |
| `./volumes/workspace` | `/workspace` | 默认工作区 |
| `./volumes/opt` | `/opt/custom` | 自定义二进制 / 工具目录（持久化，跨容器重建与镜像升级保留） |

- **用户配置持久化**：`dsh` 用户 `HOME=/data/home`，因此 `~/.bashrc` 对应宿主机 `./volumes/dsh-home/home/.bashrc`，`~/.profile` 对应 `./volumes/dsh-home/home/.profile`，`~/.gitconfig`、`~/.npmrc`、`~/.ssh/` 同理。entrypoint 首次启动会从 `/etc/skel` 自动补齐缺失的 `.bashrc` 和 `.profile` 并修正属主为 `dsh:dsh`，**已有文件绝不覆盖**；直接在宿主机编辑对应文件或进容器编辑均可。手动进容器建议 `docker exec -it -u dsh dsh-web bash`（用 root 进去改的 `/root/.bashrc` 不在持久化卷内）。
- **`.bashrc` 生效范围**：`.bashrc` 只对交互式非登录 bash 生效；登录 shell 读 `~/.profile`，Agent 工具常用的非交互 `bash -c` 两者都不读。因此工具的可执行搜索路径不要依赖 `.bashrc`，用下面的 `PATH` 机制。
- **自定义二进制工具（拷贝即用）**：`/opt/custom/bin` 在 Dockerfile `ENV PATH` 中已前置，同时 `/etc/profile.d/zz-custom-path.sh` 覆盖登录 shell，entrypoint 也会兜底 `export`，因此对 PID 1、dsh 子进程、`docker exec` 的非交互/交互/登录 shell 全部生效，且不覆盖镜像原有 Node/Go 路径。
  - 宿主机拷贝：把可执行文件放入 `./volumes/opt/bin/` 并 `chmod +x`，容器内直接输入文件名即可执行；成套工具可放 `./volumes/opt/<tool>/` 下并把入口程序放进 `bin/`（或软链接进 `bin/`）。
  - 容器运行中拷贝：`docker cp <本地工具> dsh-web:/opt/custom/bin/`（实际落在宿主机 `./volumes/opt/bin/`，容器删除重建后仍在）。
  - **为什么不整挂 `/opt`**：镜像的入口脚本（`/opt/dsh-image/entrypoint.sh`）、首次初始化与升级用的 golden 模板（`/opt/build-home`）、预热的 pnpm store（`/opt/pnpm`）都在 `/opt` 下；Docker 先挂载后执行 entrypoint，空宿主目录整挂 `/opt` 会直接让容器无法启动。因此自定义目录挂在 `/opt/custom`。

## 6. 构建、分发与离线导入

### 6.1 本机构建

```bash
cd <仓库根目录>
bash scripts/dsh-web-builder/build.sh --tag dsh-web:local
# 可选参数：
#   --version 0.3.0-rc.5        指定 dsh 版本（默认读 Dockerfile）
#   --plugins "pkg-a@1.0.0"     额外插件
#   --base-image <镜像地址>     替换基础镜像（内网/镜像站）
#   --docker-cli-mirror <地址>  替换 Docker CLI 下载源
# build.sh 会探测本机架构（Linux/macOS 用 uname），只构建本机对应平台；
# Windows 建议在 Git Bash / WSL 中执行，且自定义构建参数需通过环境变量传入，例如：
#   BASE_IMAGE=docker.m.daocloud.io/library/python:3.13-slim-bookworm \
#   DOCKER_CLI_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/static/stable \
#   bash scripts/dsh-web-builder/build.sh --tag dsh-web:local
```

冒烟测试（需要 Docker 可用，脚本内全部用 `docker run/exec`）：

```bash
IMAGE=dsh-web:local bash scripts/dsh-web-builder/scripts/smoke-test.sh
```

脚本文件必须保持 LF 换行（仓库 `.gitattributes` 已强制 `*.sh text eol=lf`）。

### 6.2 推送到 GHCR（本地构建产物）

```bash
echo <带 write:packages 的 PAT> | docker login ghcr.io -u <github用户名> --password-stdin
docker tag dsh-web:local ghcr.io/wl-xiang/dsh-web:dsh-0.3.0-rc.5
docker push ghcr.io/wl-xiang/dsh-web:dsh-0.3.0-rc.5
```

### 6.3 私有镜像包的公开 / 拉取

- **设为公开**（匿名可拉取）：GitHub → 个人/组织 **Packages** → 找到 `dsh-web` → **Package settings → Change visibility → Public**。默认新包为私有。
- **保持私有、服务器用只读令牌拉取**：生成仅勾选 `read:packages` 的 classic PAT（或 fine-grained 的 Packages: Read），然后在服务器：

```bash
echo <只读令牌> | docker login ghcr.io -u <github用户名> --password-stdin
docker compose pull && docker compose up -d
```

### 6.4 离线导入

见 2.2 节；内网服务器无外网时，只需把 artifact 构件整个目录拷入，`bash dist/load.sh` 加载镜像不需要任何网络。

## 7. 备份、恢复、升级与回滚

> ⚠️ 备份文件包含**模型 API Key 与账号凭据**（`/data/home/.dsh/web-auth.json` 等），必须妥善保管、限制访问。
> 备份正在运行的容器时，**先停止容器再复制目录**，保证会话数据库等文件完整。

所有业务数据都在 compose 同级 `./volumes/` 目录下：`./volumes/dsh-home`（容器 `/data`）与 `./volumes/workspace`（容器 `/workspace`），直接在宿主机备份/恢复即可，无需操作 Docker 命名卷。

### 7.1 备份

```bash
cd /opt/dsh-web
docker compose stop
mkdir -p backup
tar czf "backup/dsh-home-$(date +%F).tar.gz" -C ./volumes/dsh-home .
tar czf "backup/dsh-workspace-$(date +%F).tar.gz" -C ./volumes/workspace .
docker compose start
```

### 7.2 恢复

```bash
docker compose stop
# 恢复 dsh 数据（如工作区也要恢复，同理处理 ./volumes/workspace）
rm -rf ./volumes/dsh-home/*
tar xzf backup/dsh-home-2026-12-27.tar.gz -C ./volumes/dsh-home
docker compose start
# 目录内文件属主若异常，entrypoint 启动时会自动把 /data 修正为 dsh(1000)；也可手动 chown -R 1000:1000 ./volumes
```

### 7.3 升级

1. 先按 7.1 **备份**。
2. 拉取/导入新镜像：`.env` 中 `DSH_WEB_IMAGE` 改为新标签（离线包新版本为 `dsh-web:<新版本>-<架构>`，先 `bash dist/load.sh` 加载，并把 `.env` 的 `DSH_WEB_IMAGE` 改为该标签），然后 `docker compose up -d`（ghcr 需先 `docker compose pull`）。
3. 启动时 entrypoint 检测到同步标记（dsh 版本 / 插件列表 / Node 主版本）与镜像不一致，会：
   - 把现有 `/data/home/.dsh/profiles/web` 备份为 `web.bak-<时间戳>`（最多保留最近 2 份）；
   - 只同步插件相关文件：`node_modules/`、`package.json`、`pnpm-lock.yaml`（若存在，替换为镜像的新版本）；
   - **保留** `cordis.patch.yml`（用户补丁层）、`pnpm-workspace.yaml`，以及会话、凭据、日志、`/data/home` 下其他内容。
4. 升级后检查 `docker compose logs` 与设置页确认正常；首次同步会复制几百 MB 文件，启动宽限期在 healthcheck 的 `start_period: 180s` 内。

### 7.4 回滚

- **镜像回滚**：把 `.env` 的 `DSH_WEB_IMAGE` 改回旧标签（例如 `ghcr.io/wl-xiang/dsh-web:20261220-dsh0.3.0-rc.4` 或旧离线包 `docker load`），`docker compose up -d`；entrypoint 会把 profile 再次同步回旧镜像的插件版本，并产生新的 `web.bak-<ts>`。
- **数据不兼容时**：若新版本改写了会话/配置数据导致旧版本无法读取，停止容器并用 7.1 的备份整体恢复 `./volumes/dsh-home`；另外 `/data/home/.dsh/profiles/web.bak-<ts>` 里有升级前的 profile 副本，可手动替换回 `profiles/web`（先停容器）。
- **profile 回退细节**：`web.bak-*` 保留最近 2 份，旧备份超出后会被自动清理。

## 8. 修改密码与重置

- **修改用户名/密码**：登录后进入设置 → **远程&认证 → 账号与安全**。修改会轮换会话密钥，**所有已登录的浏览器都需要重新登录**。
- **忘记密码 / 重置**（容器内执行，指定 `-u dsh` 以保持文件属主正确）：

```bash
docker compose exec -u dsh dsh-web dsh --profile web auth-reset --username dsh --password '新的密码@123'
# 只改密码：dsh --profile web auth-reset --password '...'
# 该命令只能修改已有账号，不能用于首次创建账号；重置后同样会让所有会话失效
```

- **修改 root 密码**：修改 `.env` 中 `ROOT_PASSWORD` 后 `docker compose up -d --force-recreate`（secret 文件内容随 `.env` 重建；不重建容器不会生效）。
- 首次创建管理员只需在浏览器访问首页按提示注册；若注册被误操作，可停容器删除 `/data/home/.dsh/web-auth.json` 后重启重新注册（会话与其它数据不受影响）。

## 9. 反向代理参考配置（仅示例）

要求：**必须保留真实的 `Host`**（绝不能改写成 `127.0.0.1`，否则 dsh 判定为“本机回环”而免登录放行全部流量）；必须支持 WebSocket 升级与长连接（侧边栏终端、实时输出依赖它）；放宽上传大小限制。

```nginx
server {
    listen 443 ssl http2;
    server_name dsh.example.com;

    ssl_certificate     /etc/nginx/certs/dsh.example.com.crt;
    ssl_certificate_key /etc/nginx/certs/dsh.example.com.key;

    # 文件上传/附件可能较大
    client_max_body_size 512m;

    location / {
        proxy_pass http://127.0.0.1:3080;
        # 保留浏览器发来的真实 Host（含端口），不要改成 127.0.0.1
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;

        # WebSocket 升级（终端、实时输出）
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";

        # 长连接与流式输出
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
        proxy_request_buffering off;
    }
}
```

配套 `.env`（经反向代理访问时）：

```dotenv
DSH_TRUSTED_HOSTS=dsh.example.com
DSH_PUBLIC_URL=https://dsh.example.com/
```

- **出现 403 `forbidden`**：说明请求的 `Host` 不在 dsh 信任列表内。dsh 只自动信任容器自身网卡地址（如 `172.17.0.x`），经宿主机 IP / 域名 / 反向代理访问**必须**把实际访问用的主机名或 IP 填入 `DSH_TRUSTED_HOSTS`（逗号分隔多个，不含端口，匹配时忽略端口）后 `docker compose up -d` 重建容器。已实测：未设置时用宿主机 IP:端口 或域名访问全部返回 403 `forbidden`，设置后放行、其他未列出的 Host 仍被拒。
- dsh 的登录限流按客户端 IP 计算且不信任 `X-Forwarded-For`：经过反向代理后所有用户共用同一个限流计数，一人输错多次可能让所有人暂时无法登录（每 IP 10 分钟内 5 次失败锁定 30 秒，另有全局退避）。
- 明文 HTTP 下凭据可被同网段嗅探；面向多用户使用请务必前置 HTTPS（本方案不负责 HTTPS 终止，由内网现有设施负责）。

## 10. 遥测与联网

镜像默认关闭遥测与更新提醒：`DSH_TELEMETRY_DISABLED=1`、`NO_UPDATE_NOTIFIER=1`、`npm_config_update_notifier=false`。内网环境不建议打开。如需打开遥测，在 `.env` 对应变量中覆盖为 `0` 并在 compose 的 `environment` 中加一行（当前 compose 未直接暴露该变量，默认沿用镜像值）。

## 11. 挂载 docker.sock 与宿主机目录

### 11.1 挂载 docker.sock（不默认开启）

> ⚠️ **风险**：把 `/var/run/docker.sock` 挂载进容器，等同于授予容器内进程（包括 Agent）**宿主机 root 权限**，Agent 可以创建特权容器、读写宿主机文件。仅在明确需要“容器内使用宿主机 Docker”且接受该风险时开启，并配合宿主机防火墙限制出站。

配套做法：先取消 `docker-compose.yml` 里 `docker.sock` 挂载的注释，再在 `.env` 设置 `DOCKER_GID` 为宿主机 docker 组的 gid（`stat -c '%g' /var/run/docker.sock`），entrypoint 会把 `dsh` 用户加入该组，否则 `dsh` 用户无权访问 socket：

```bash
# .env
DOCKER_GID=999
```

```yaml
# docker-compose.yml → volumes 追加
- /var/run/docker.sock:/var/run/docker.sock
```

### 11.2 `./volumes` 目录位置与权限

compose 中所有业务挂载源都固定写在 `./volumes/` 下（`./volumes/dsh-home`、`./volumes/workspace`）。如果 `./volumes` 所在磁盘空间不足、想落到其他大盘，用宿主机软链接把子目录指过去即可，compose 文件无需改动：

```bash
mkdir -p /srv/dsh/workspace
mv ./volumes/workspace/* /srv/dsh/workspace/ 2>/dev/null || true
rmdir ./volumes/workspace
ln -s /srv/dsh/workspace ./volumes/workspace
```

宿主机目录属主需为 uid/gid 1000（或先 `chown -R 1000:1000 ./volumes`）；entrypoint 启动时会自动把 `/data` 属主递归修正为 dsh、把 `/workspace` 根目录属主改为 dsh，但不会递归改 `/workspace` 下大量已有文件的所有权，属主不对会导致 Agent 无法写入。

## 12. 版本适配表与默认值维护

当前版本事实（核实于 2026-12-30）：

| 目标 dsh 线 | `dsh-better-sidebar` | `dsh-web-startup-auth` | 兼容方式 |
|---|---|---|---|
| `0.3.x`（默认 `0.3.0-rc.5`） | `0.36.0`（`engines.dsh: >=0.3.0-rc.1 <0.4.0`） | `0.2.2`（`peer: >=0.1.7-rc.1 <0.4.0-0`） | 两者均**原生声明适配** |
| `0.4.x`（选项 `0.4.0-rc.1` / `0.4.0-rc.2`） | `0.37.0`（`engines.dsh: >=0.4.0-rc.1 <0.5.0`，官方 Release 明确标注「DSH 0.4 适配」） | `0.2.2`（`peer` 仍 `<0.4.0-0`，作者 issue #64 未关闭） | sidebar 原生适配 + auth 官方 `allow-version` **豁免实测** |

公共运行时版本：Node.js `26.15.1`（满足 dsh 与 sidebar 0.37.0 的 `^24.22.3 || >=26.13.1`）、Go `1.27.5`、Python `3.13`、pnpm `12.31.0`。

> 关于 auth 0.2.2 在 dsh 0.4 上的说明：截至 2026-12-29，官方仓库 `GDWhisper/dsh-web-startup-auth` 最高版本仍是 `0.2.2`，README 写明当前基线 `0.3.0-rc.5`、超出 `<0.4.0-0` 会被跳过；open issue #64 给出了 dsh 0.4 的 `allow-version` 官方豁免命令。`dsh_version=0.4.0-rc.1` / `0.4.0-rc.2` 正是用来实测「豁免后 auth 能否正常挂载、注册、登录、重启」的试验选项，不改动默认的 `0.3.0-rc.5` 稳定组合。

**默认值的维护方法**（平时不需要任何自动更新，由维护者手动维护）：

1. workflow：`.github/workflows/build-dsh-web.yml` 中 `dsh_version` 的 `options` 与 `default`，以及 `prepare` 步骤环境变量 `DSH_DEFAULT_VERSION`；
2. 插件映射表：`scripts/dsh-web-builder/scripts/builtin-plugin-matrix.sh`（按 dsh 版本线联动 sidebar / auth / 豁免开关）；
3. Dockerfile：`DSH_VERSION`、`DSH_LABEL_VERSION`、`SIDEBAR_VERSION`、`AUTH_PLUGIN_VERSION` 默认值（以及 `validate-inputs.sh`、`check-latest-compat.sh` 内的兜底默认值）；
4. 本 README 的版本适配表。

变更后按 `AGENTS.md` 用 `gh workflow run build-dsh-web.yml` 触发一次构建并跑冒烟测试确认（上游定时检查已取消，需要时手动运行 `scripts/check-upstream.sh` 检查上游适配情况）。

## 13. 已知限制

- **单管理员、单实例**：所有用户共用一个账号和同一个 `/workspace`，会话互相可见；只支持单实例部署，多用户隔离与按用户划分工作区不在范围内。
- 修改用户名/密码会轮换会话密钥，**所有登录用户都会被强制重新登录**。
- 经反向代理后所有用户共享同一个登录限流计数（dsh 不信任 `X-Forwarded-For`）。
- 明文 HTTP 传输，凭据可被同网段嗅探；面向多人使用必须前置 HTTPS 反向代理，且代理必须保留真实 `Host`。
- 镜像升级会**重置通过界面在线安装/升级的插件**为镜像内版本（用户 `cordis.patch.yml` 保留）。
- 容器内的 Agent 可以访问服务器所在网络（除非使用 `--network none` 运行），建议在宿主机防火墙上限制出站。
- 容器内的 Agent 与 dsh 使用**同一个系统用户**，能读取 dsh 自身的数据目录（含模型 API Key 与账号凭据）。不要让它处理不可信内容，否则应另行启用 dsh 的沙箱能力。
- 共用账号意味着所有登录用户都能看到并使用同一个模型 API Key。
- 首次启动后、管理员注册完成前，任何能访问到服务的人都可以注册为管理员。
- `docker.sock` 默认不挂载；开启即等于授予宿主机 root 权限（见第 11 节）。
- 界面「停止」按钮在 `restart: unless-stopped` 下不能保持停止（见第 4 节）。

## 14. 故障排查

| 现象 | 排查与处理 |
|---|---|
| 启动日志出现 `skipped` | 有插件因版本不兼容被跳过：`docker compose logs dsh-web \| grep -i skipped`，按日志里的适配范围调整 `dsh_version` / 插件版本后重建镜像 |
| 容器一直 `unhealthy` / 启动很久 | 首次初始化或升级同步要复制几百 MB profile，`start_period: 180s` 内属正常；超过后看 `docker compose logs`，确认 `/data` 卷空间充足、属主正常 |
| 访问返回 **403 `forbidden`** | Host 不在信任列表：把实际访问的域名/宿主机 IP 写入 `.env` 的 `DSH_TRUSTED_HOSTS`（逗号分隔）后 `docker compose up -d`；反向代理需保留真实 `Host`（`proxy_set_header Host $http_host;`） |
| 端口已被占用 | 修改 `.env` 的 `DSH_WEB_PORT`（宿主机端口）后 `docker compose up -d` |
| 容器反复重启、日志有退出码 75 | 这是 `DSH_WEB_RESTART_MODE=exit` 的约定退出码：界面点了重启或进程异常退出；检查日志确认是否恢复 |
| `docker exec` 里看不到 `ROOT_PASSWORD` | 预期行为：密码经 secret 文件挂载（`/run/secrets/root_password`），不进环境变量；root 密码是用 `chpasswd` 设置的 |
| `docker compose up` 报 `DSH_WEB_IMAGE` 必填 | 未创建 `.env` 或未填写 `DSH_WEB_IMAGE`：`cp .env.example .env` 并填写 |
| `exec format error` / 平台不匹配 | 镜像架构与服务器不一致：`.env` 的 `DSH_WEB_PLATFORM` 改为服务器架构（`uname -m`：`x86_64`→`linux/amd64`，`aarch64`→`linux/arm64`）并重新拉取/导入对应架构镜像 |
| 登录后终端/实时输出断连 | 反向代理未开启 WebSocket 升级或读超时过短（见第 9 节） |
| 镜像内自签证书访问失败 | Node 不读系统证书库：把 CA 证书挂载进容器并在 `.env` 设置 `NODE_EXTRA_CA_CERTS=<容器内证书路径>` |
| 构建时 `dsh plugin add` 卡住 | 给 `PLUGIN_INSTALL_TIMEOUT` 设合理值；内网源慢可在构建参数中传 `NPM_CONFIG_REGISTRY` 等 |
| 忘记管理员密码 | 见第 8 节 `auth-reset` 命令 |
| 构建缓存导致看不到最新内容 | workflow 使用 GHA 层缓存但插件层在 dsh 层之后，默认版本变更会改变 ARG 使缓存失效；仍异常时重新运行 workflow |

## 15. 本地验证与自检清单

- 本机构建：`bash scripts/dsh-web-builder/build.sh --tag dsh-web:local`
- 冒烟测试：`IMAGE=dsh-web:local bash scripts/dsh-web-builder/scripts/smoke-test.sh`（11 项断言见 `scripts/dsh-web-builder/docs/dsh-web-docker-plan.md` 阶段 4）
- 输入校验本地试跑：`INPUT_PLATFORMS="linux/amd64,linux/arm64" INPUT_RELEASE_TYPE=ghcr bash scripts/dsh-web-builder/scripts/validate-inputs.sh`
- Compose 校验：`docker compose -f scripts/dsh-web-builder/docker/docker-compose.yml config`（需要同目录有 `.env`）
- Workflow：修改后按 `AGENTS.md` 用 `gh workflow run build-dsh-web.yml --ref <分支> -f ...` 触发并跟踪到全绿