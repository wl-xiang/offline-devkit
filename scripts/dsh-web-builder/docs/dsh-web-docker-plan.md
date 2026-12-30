# DSH Web Docker 镜像构建 — 项目执行计划书

> 版本：v1.0　日期：2026-12-27　状态：待实施
> 需求来源：设计文档《dsh-web-docker-提示词.md》（以下简称"设计文档"）
> 需求对齐结论见第 2 节，已与仓库维护者（威廉）逐项确认。

---

## 1. 背景与目标

### 1.1 背景

DeepSeek Harness（dsh，npm 包 `@deepseek-ai/dsh`）是一个"一切皆插件"的开源 Agent Harness，通过 `dsh web` 提供 Web 界面。需要将其部署在内网服务器上，供内网用户通过浏览器登录后使用，形态类似内网版的 Web Agent 工作台。内网服务器可能完全无法访问外网，因此方案必须支持纯离线部署。

### 1.2 目标

交付一个 GitHub Actions workflow（`.github/workflows/build-dsh-web.yml`），使用者无需本地安装构建工具，在 Actions 页面填写参数即可得到按需定制的 DSH Web Docker 镜像，并配套 Compose 文件在 Linux AMD64 / Linux ARM64 服务器上部署。

核心能力：

| 能力 | 说明 |
|---|---|
| 可定制 | dsh 版本、额外插件、发布方式、目标平台均通过参数控制 |
| 开箱即用 | 容器预装 Python 3.13、Go 1.27、Node.js 26 与常用开发工具 |
| 可离线 | `artifact` 模式导出离线镜像包，内网 `docker load` 后直接部署 |
| 可持久化 | `/workspace` 与 dsh 数据随命名卷持久化，容器重建不丢失 |
| 可升级回滚 | 升级自动同步插件并保留用户配置，留有旧 profile 备份 |
| 安全 | 非 root 运行、单管理员账号、root 密码运行时注入 |

### 1.3 关键约束

- dsh 必须运行在 Docker 容器内。
- 镜像内不得出现任何密码、令牌或预置账号凭据。
- 构建必须可复现：除 `dsh_version=latest` 外，所有组件版本显式固定。
- 仓库在 Windows 上检出后必须仍可构建（`*.sh` 强制 LF，不依赖 Git 权限位）。

---

## 2. 需求对齐结论（与设计文档的差异）

以下 8 项在计划阶段与维护者逐项确认，以本节为准，设计文档与之冲突处按本节执行。

| # | 事项 | 设计文档原文 | 对齐结论 | 原因 |
|---|---|---|---|---|
| 1 | 文件布局 | Dockerfile、compose、`.env.example` 等放仓库根目录 | 全部收入 `scripts/dsh-web-builder/`，根目录零新增功能文件 | 本仓库是 monorepo，子功能自治，与 `scripts/devcontainer-builder/` 惯例一致；同时避免 workflow YAML 过于庞大 |
| 2 | 冒烟测试脚本 | `scripts/smoke-test.sh` | `scripts/dsh-web-builder/scripts/smoke-test.sh` | 同上 |
| 3 | 根目录配置文件 | 新增 `.gitignore`、`.gitattributes`、`.dockerignore` | 仅追加 `.gitignore`（加 `.env` 一行）与新增 `.gitattributes`；`.dockerignore` 放 `docker/` 子目录 | 前两者是仓库级配置无法避免；`.dockerignore` 随构建上下文走 |
| 4 | ARM64 本地验证 | 本地构建"本机架构是什么就构建什么" | 本地只验 AMD64；ARM64 由 Actions 原生运行机跑同一套冒烟断言 | 维护者本机为 Windows，无法本地验证 ARM64 |
| 5 | workflow 文件名 | `build-dsh-web.yml` | 沿用 | 与仓库现有 `build-devcontainer.yml` 命名风格一致 |
| 6 | 本地构建入口 | 无 | 新增 `build.sh`（Git Bash / WSL，仅构建本机架构） | 方便本机自检 |
| 7 | 根目录 README | 新增 README（根目录） | 追加简短一节并链接到子文件夹 README；完整手册放 `scripts/dsh-web-builder/README.md` | 保持根 README 作为 monorepo 总览 |
| 8 | 完成后的验证 | 未明确 | 实施完成后按 AGENTS.md 规定，用 `gh workflow run` 触发 `build-dsh-web.yml` 并跟踪到全绿 | 仓库协作规则要求 |

其余设计文档内容（版本事实、镜像要求、运行时要求、冒烟断言、验收标准）全部照单执行。

---

## 3. 目录与文件清单

```text
.
├── .gitattributes                          # 新增：*.sh 强制 LF（仓库级）
├── .gitignore                              # 追加：.env
├── README.md                               # 追加：DSH Web 构建一节
├── .github/workflows/
│   └── build-dsh-web.yml                   # 核心：构建 / 测试 / 发布 / 上游检查
└── scripts/dsh-web-builder/
    ├── README.md                           # 面向部署者的完整使用手册
    ├── docs/dsh-web-docker-plan.md         # 本计划书
    ├── build.sh                            # 本地构建入口（本机架构）
    ├── docker/                             # 构建上下文 = 本目录
    │   ├── .dockerignore
    │   ├── Dockerfile
    │   ├── entrypoint.sh
    │   ├── install-plugins.sh
    │   ├── docker-compose.yml
    │   └── .env.example
    └── scripts/                            # workflow 与本地共用的脚本
        ├── smoke-test.sh                   # 11 项冒烟断言
        ├── validate-inputs.sh              # 输入校验
        ├── check-latest-compat.sh          # latest 兼容性预检
        ├── merge-manifest.sh               # 多架构 manifest 合并
        ├── pack-artifact.sh                # 离线包打包与旧版 Docker 回读验证
        └── check-upstream.sh               # 定时检查上游并开 Issue 提醒
```

文件职责说明：

| 文件 | 职责 |
|---|---|
| `build-dsh-web.yml` | 只做编排：校验 → 矩阵构建 → 冒烟测试 → 发布或导出 → 上游检查；逻辑全部下沉到脚本 |
| `Dockerfile` | 基础镜像 + 工具链 + dsh + 插件预装 + golden 副本 + 构建期预检 |
| `entrypoint.sh` | root 启动 → 设 root 密码 → 初始化或同步卷 → 降权到 `dsh` 用户 exec |
| `install-plugins.sh` | 构建期解析并安装 extra 插件，含冲突检测与逐项超时 |
| `docker-compose.yml` | 单服务部署，含卷、健康检查、资源限制、日志轮转 |
| `smoke-test.sh` | 11 项断言，workflow 与本地共用同一脚本 |
| `validate-inputs.sh` | 平台列表校验，拒绝未知值 |
| `check-latest-compat.sh` | `latest` 时读取两个内置插件版本声明并与 npm latest 比对 |
| `merge-manifest.sh` | 各平台推送架构标签后合并多架构标签 |
| `pack-artifact.sh` | `docker save` → `docker load` 回读 → 旧版 Docker 导入验证 → 打包 |
| `check-upstream.sh` | 定时任务：识别"插件已适配且高于默认值"的 dsh 新版本并开 Issue |
| `build.sh` | 本地构建入口，探测本机 OS 与架构，仅构建本机目标 |

---

## 4. 分阶段实施步骤

### 阶段 0：事实复核（前置，必须先做）

设计文档第 3 节标注【事实】的内容需要用 `npm view` 等手段复核，第 3.4 节【待实测】各项需要在实施中逐条验证。

| 复核项 | 方法 | 影响 |
|---|---|---|
| dsh 及两个插件的最新版本与 `engines.dsh` 范围 | `npm view @deepseek-ai/dsh version engines` 等 | 决定默认值 `0.3.0-rc.5` 是否仍准确 |
| Node / Go / pnpm 版本与 SHA256 | 官方发布源 | 决定 Dockerfile 构建参数默认值 |
| `dsh web` 的 `--host` / `--port` 参数 | `dsh web --help` | 决定 CMD 写法 |
| `web` profile 初始化来源 | 空 `DSH_HOME` 上执行 `--dump-config` | 决定插件安装顺序 |
| pnpm 缓存目录与 `.modules.yaml` 绑定 | 实际安装后查看 | 决定 golden 复制策略 |
| pnpm 构建审批配置键 | dsh / pnpm 版本实际配置 | 决定非交互构建写法 |
| 端口映射是否触发 Host 信任围栏 | 本地 `docker run -p` 后访问 | 决定是否默认加 `--trusted-host` |
| 断网启动表现 | `--network none` | 决定健康检查宽限期 |
| 遥测与更新检查开关 | dsh 配置与源码 | 决定镜像默认配置 |

产出：事实复核结果写入本计划书附录 A，差异项在此记录。

### 阶段 1：Dockerfile

**1.1 基础镜像与工具链**

- 基础镜像 `python:3.13-slim-bookworm`，通过 `BASE_IMAGE` 参数化，可换镜像站地址。
- Node 26.15.1、Go 1.27.5 官方 tarball 安装，按 `TARGETARCH` 选包，安装前校验 SHA256。
- apt 安装：`ca-certificates curl wget git openssh-client unzip jq xz-utils tzdata build-essential pkg-config gosu less procps`，使用 `--no-install-recommends` 并清理缓存。
- 预装 Docker CLI 静态二进制（仅客户端，不含守护进程）。
- 设置 `LANG=C.UTF-8`、`TZ=Asia/Shanghai`、Git `safe.directory`，创建非 root 用户 `dsh`（uid/gid 1000）与 `/workspace`。

**1.2 构建期预装插件**

- 构建期 `HOME=/opt/build-home`、`DSH_HOME=/opt/build-home/.dsh`，pnpm 缓存目录固定为绝对路径（构建期与运行期一致）。
- 安装顺序：`--dump-config` 触发 `web` 模板初始化 → better-sidebar → startup-auth → extra 插件。
- extra 插件由 `install-plugins.sh` 从环境变量读取并逐个安装，不拼接进 Dockerfile 的 RUN。
- 版本精确固定，`DSH_VERSION` 为空时显式 `@latest`。
- 构建期预检：`--dump-config` 确认两个内置插件出现且未被跳过，`web-startup` 已禁用且 `connection` 条目存在；任一条件不满足则构建失败。

**1.3 镜像元数据与 golden 标记**

- `/opt/dsh-image/build-info.json`：记录 dsh 版本、插件版本、Node / Go / Python 版本。
- OCI 标准标签与自定义标签 `dsh.version`、`dsh.plugins`。
- golden 同步标记：dsh 版本 + 插件列表 + Node 主版本号，供运行时判断是否需要同步。

### 阶段 2：运行时 entrypoint.sh

容器以 root 启动，完成初始化后通过 `exec gosu dsh: "$@"` 降权。步骤：

1. 设置 root 密码（`chpasswd` 走标准输入，用完立即 `unset ROOT_PASSWORD`），为空则锁定 root。
2. 准备持久化目录 `/data`：首次复制 golden；非首次且同步标记变化时，先把 `profiles/web` 备份为 `web.bak-<时间戳>`（最多保留 2 份），再只同步插件相关文件，必须保留 `cordis.patch.yml`、pnpm 工作区配置与用户状态。
3. 准备 `/workspace`，确保存在并归属 `dsh`。
4. 降权启动，dsh 为主进程。

管理员账号：镜像与 entrypoint 都不创建账号；首次启动后由使用者在浏览器注册（约定账号 `dsh / dsh@1234`，不写进任何文件）。README 必须提示：注册完成前不要对外公布地址。

### 阶段 3：Compose 部署文件

- 单服务 `dsh-web`，镜像名用变量，默认 `ghcr.io/<owner>/dsh-web:latest`。
- 端口 `${DSH_WEB_PORT:-3080}:3080`，`env_file: .env`，`.env.example` 提供全部变量及注释。
- 两个命名卷：`dsh-home` → `/data`，`workspace` → `/workspace`。
- `init: true`、合理的 `stop_grace_period`、`restart: unless-stopped` 与 `DSH_WEB_RESTART_MODE=exit` 配合。
- `shm_size: 1gb`、`pids_limit`、日志轮转、健康检查请求 `/api/auth/status`。
- 不默认挂载 `docker.sock`，保留注释掉的配置与风险警告。
- 通过 `docker compose config` 校验。

### 阶段 4：冒烟测试与 workflow

**4.1 冒烟测试（`scripts/smoke-test.sh`）**

按设计文档 8.4 节的 11 项断言实现，优先从容器外部经映射端口发起请求。任一断言失败则构建失败并上传容器日志。

**4.2 workflow（`build-dsh-web.yml`）**

- 触发：`workflow_dispatch`（4 个输入）、推送 `v*` 标签、每周定时。
- 开头调用 `validate-inputs.sh` 校验平台列表；标签或定时触发时每个参数写明回退默认值。
- 按平台展开构建矩阵，单个平台失败不取消其他平台；发布步骤必须等全部平台成功。
- `dsh_version=latest` 时在构建前调用 `check-latest-compat.sh` 做兼容性预检。
- 使用 buildx 逐平台构建，GHA 缓存，`provenance: false`、`sbom: false`。
- AMD64 用标准 Ubuntu 运行机，ARM64 优先 GitHub 原生运行机（`ubuntu-24.04-arm`）。
- 并发控制、整体超时、权限最小化（只有推送任务需要 `packages: write`，上游检查任务需要 `issues: write`）。
- 仓库所有者名称转全小写后拼接镜像名。

**4.3 发布逻辑（`merge-manifest.sh` / `pack-artifact.sh`）**

- `ghcr` 模式：各平台先推架构标签 `<日期>-dsh<版本>-<arch>`；全部成功后合并出 `<日期>-dsh<版本>`、`dsh-<版本>`、`<git短哈希>`、`latest`（仅含 AMD64 时）或 `latest-arm64`（仅 ARM64 时）；标签触发时额外推送与 Git 标签同名的镜像标签。
- `artifact` 模式：每平台 `docker save` → `docker load` 回读校验 → 用 Docker 20.10 守护进程容器验证可导入 → 压缩为 `dist/dsh-web-<版本>-linux-<架构>.tgz`（内含镜像 `dsh-web:<版本>-<架构>`），并在 `dist/` 生成 `load.sh`、`clear.sh`（镜像引用与归档名写死在脚本内）；与 compose、预填 `.env`、README、`SHA256SUMS` 打成一个构件，保留 14 天。

**4.4 定时上游检查（`check-upstream.sh`）**

每周一北京时间 9:00（UTC 1:00）读取 npm 上 dsh 的 `latest` 与两个内置插件的版本声明；若出现高于默认值且两个插件都已声明适配的 dsh 版本，且没有同样内容的未关闭 Issue，则创建 Issue 提醒维护者评估是否前移默认值。只提醒，不自动构建。

### 阶段 5：README 与文档

完整手册放 `scripts/dsh-web-builder/README.md`，覆盖设计文档第 10 节第 5 步的全部内容：

- 最低版本要求、快速开始、首次注册管理员步骤与安全提示。
- Action 使用说明：参数含义、示例、产物获取、AMD64 与 ARM64 部署。
- "重启""停止"按钮与在线升级在容器中的行为与限制。
- 全部变量说明、构建分发离线导入步骤、私有仓库镜像拉取方式。
- 备份恢复、升级回滚、修改与重置密码。
- Nginx 反向代理参考配置与 403 `forbidden` 处理。
- 遥测关闭说明、`docker.sock` 风险、宿主机目录挂载示例。
- 版本适配表与默认值维护方法、已知限制、故障排查。

根目录 `README.md` 追加简短一节并链接到上述手册。

### 阶段 6：自检与验证

1. 本地（Windows，AMD64）用 `build.sh` 构建，再用 compose 启动，跑 `smoke-test.sh` 全部 11 项断言。
2. 在本地手动走一遍设计文档第 10 节第 3 步的浏览器验证（注册、登录、对话、工具链、重启持久化、断网启动）。
3. 按 AGENTS.md 规定探测 `workflow` 权限，提交推送后用 `gh workflow run build-dsh-web.yml --ref <branch>` 触发，`gh run watch` 跟踪到结束；失败则用 `gh run view --log-failed` 定位并修复重跑，直到全绿。
4. 逐条对照设计文档第 11 节验收标准给出通过 / 未通过结论，写入交付报告。

---

## 5. 验收标准映射

| 设计文档验收项 | 由哪个阶段保证 | 验证方式 |
|---|---|---|
| amd64 / arm64 构建成功且无交互 | 阶段 1 | 本地 AMD64 + Actions ARM64 |
| extra 插件安装、冲突与错误规格处理 | 阶段 1.2 | 构建失败即验证 |
| `dsh_version` 默认值固定、`latest` 可选 | 阶段 4.2 | workflow 参数界面 + 预检脚本 |
| 手动运行 workflow 可走到服务器启动登录 | 阶段 4 + 阶段 5 | Actions 全流程 |
| 镜像不创建账号、注册后关闭入口 | 阶段 2 | 冒烟断言 3、4、5 |
| 账号跨重启重建有效 | 阶段 2 + 阶段 3 | 冒烟断言 8 |
| `ROOT_PASSWORD` 生效且环境不可见、dsh 非 root | 阶段 2 | 冒烟断言 9 + 手动验证 |
| 数据持久化与升级保留配置 | 阶段 2 | 冒烟断言 8 + 手动升级验证 |
| 离线启动 | 阶段 2 | 冒烟断言 10 |
| 映射端口访问不出现 403 | 阶段 0 复核 | 冒烟断言 4、5 |
| Windows 检出后可构建 | 阶段 1 + `.gitattributes` | 本地构建即验证 |
| compose up / stop / down 正常 | 阶段 3 | 本地验证 |
| 参数组合产出正确、ARM64 不覆盖 `latest` | 阶段 4.3 | Actions 多次运行 |
| artifact 可重新导入并附校验 | 阶段 4.3 | `pack-artifact.sh` 内置回读 |
| 11 项冒烟断言 | 阶段 4.1 | `smoke-test.sh` |
| 定时检查不误报不重复 | 阶段 4.4 | 本地干跑 + Actions 定时 |
| README 覆盖全部要求内容 | 阶段 5 | 对照清单逐项核对 |

---

## 6. 风险与待实测项

| 风险 | 影响 | 应对 |
|---|---|---|
| pnpm 硬链接缓存迁移到卷后文件不完整 | 运行时插件加载失败 | 阶段 0 实测；复制使用 `cp -a` 保留硬链接并核对文件数与大小 |
| pnpm 缓存路径与 `.modules.yaml` 不一致 | 触发 `node_modules` 重装 | 缓存目录固定为绝对路径，构建期与运行期一致 |
| 端口映射触发 Host 信任围栏 | 用户访问 403 | 阶段 0 实测；README 说明 `DSH_TRUSTED_HOSTS` |
| `web` profile 初始化来源与官方模板不一致 | 鉴权补丁不生效 | 阶段 0 实测；构建期预检兜底 |
| 首次注册前任何人可抢占管理员 | 安全风险 | README 要求启动后立即注册再公布地址 |
| 构建证明导致旧版 Docker 无法导入 | 内网部署失败 | `provenance: false`、`sbom: false` + Docker 20.10 回读验证 |
| GitHub 原生 ARM64 运行机不可用 | ARM64 构建超时 | 退回 QEMU 并放宽超时 |
| dsh 预发布版本行为变动 | 升级后不兼容 | 版本固定 + 升级前备份 + profile 备份回滚 |
| 在线升级的插件被镜像同步还原 | 用户困惑 | README 明确说明限制 |

---

## 7. 不在本次范围内

- 多用户隔离、按用户划分工作区。
- HTTPS 终止与反向代理配置（由内网现有设施负责，README 仅给示例）。
- 内网包源与代理的自动配置（仅预留变量）。
- 模型与 API Key 的预置（用户登录后自行配置）。
- 自动跟进 dsh 新版本并构建（只做提醒）。

---

## 附录 A：事实复核记录（实施阶段回填，实测日期 2026-12-27/28）

| 复核项 | 设计文档结论 | 实际结果 | 差异与处理 |
|---|---|---|---|
| dsh 版本与默认值 | 0.3.0-rc.5 | npm `@deepseek-ai/dsh` 存在 0.3.0-rc.5；`next`/`latest` 通道已有 0.4.0 系列预发布；0.3.0-rc.5 仍是插件均适配的最高版本，保持为默认固定值 | 无差异；本地与 Actions 均安装 0.3.0-rc.5 成功 |
| better-sidebar 适配范围 | >=0.3.0-rc.1 <0.4.0 | `dsh-better-sidebar@0.36.0` engines.dsh = `>=0.3.0-rc.1 <0.4.0` | 无差异 |
| startup-auth 适配范围 | >=0.1.7-rc.1 <0.4.0-0 | `dsh-web-startup-auth@0.2.2` peer `@deepseek-ai/dsh` = `>=0.1.7-rc.1 <0.4.0-0` | 无差异；`0.4.0-rc.1` 不被 `<0.4.0-0` 接受，`latest` 选项在 0.4.0 前会被预检拒绝并提示 |
| Node / Go / pnpm 版本与 SHA256 | 26.15.1 / 1.27.5 / 12.31.0 | 官方包下载后 SHA256 校验全部通过；容器内实测 `node v26.15.1`、`go1.27.5`、`python 3.13.18`、`pnpm 12.31.0` | 无差异；另固定 Docker CLI 29.10.2（`--build-arg DOCKER_CLI_MIRROR` 可换源，国内可用清华镜像） |
| `dsh web` 参数 | `--host`、`--port` | 入口脚本以 `dsh web --host 0.0.0.0 --port 3080` 启动，并追加 `--trusted-host <authority...>`（可变参，多个连写）、`--public-url <url>`；均可正常生效 | 无差异 |
| `web` profile 初始化 | `--dump-config` 可触发 | `dsh --profile web --dump-config` 初始化出 `profiles/web/{package.json, cordis.patch.yml, cordis.yml, pnpm-workspace.yaml, pnpm-lock.yaml, node_modules}`；两个内置插件装完后 `--dump-config` 合成树包含 `dsh-better-sidebar`、`dsh-web-startup-auth`、`remote-web-startup`、`id: web-auth`、`id: connection`，且 `web-startup` 已 `disabled: true`，预检全部命中 | 无差异；构建期预检逻辑不需要调整 |
| pnpm 缓存目录与绑定 | 待实测 | 构建期与运行期 `npm_config_store_dir=/opt/pnpm/store`（绝对路径一致）；profile 采用 `nodeLinker: hoisted`（真实目录而非符号链接），运行期未触发重装；`cp -a` 复制后正常加载；`pnpm store prune` 后镜像约 2.67 GB | 与推断一致 |
| pnpm 构建审批配置键 | 待实测 | pnpm 12.31.0 从 `pnpm-workspace.yaml` 读取 `allowBuilds` / `dangerouslyAllowAllBuilds`。`dsh-better-sidebar@0.36.0` 无运行时依赖（不依赖 profile 内的 node-pty），写 `allowBuilds: node-pty: true` 会得到 `[WARN] These package permissions matched no dependency: node-pty`（构建仍成功）；`node-pty` 实际来自 dsh 全局安装且自带 linux-x64 prebuilds，实测 `pty.spawn('/bin/echo')` 正常。已改用 `dangerouslyAllowAllBuilds: true` 以放行额外插件的原生构建脚本 | 与设计文档假设"node-pty 是 better-sidebar 的原生依赖"不符，已按实测修正 Dockerfile 与注释 |
| npm 全局安装脚本门控（新增） | — | npm（Node 26 自带）安装 dsh 时提示 4 个包 install 脚本未在 `allowScripts` 白名单（dsh-subprocess-local postinstall、koffi、node-pty、protobufjs）；实测 postinstall 仅给 node-pty 的 `spawn-helper` 补可执行位（Linux prebuild 无该文件，无需执行），koffi 预编译可加载、node-pty 可创建 PTY | 保持默认门控；功能实测不受影响，记录备查 |
| 端口映射与 Host 围栏 | 待实测 | **会触发**：不设 `DSH_TRUSTED_HOSTS` 时经 `-p` 映射端口用宿主机 IP/域名作为 Host 访问 `/api/auth/status` 全部返回 403 `forbidden`（仅容器自身网卡 IP `172.17.0.x` 被自动信任）。设置 `DSH_TRUSTED_HOSTS=192.168.1.10,dsh.example.com` 后，`Host: 192.168.1.10`、`192.168.1.10:13082`、`dsh.example.com`、`dsh.example.com:443`、`dsh.example.com:13082` 均 200，未列出的 `evil.example.com` 仍 403（忽略端口） | 设计文档"若出现 403 则配置 trusted-host"升级为**部署必填项**：`.env.example`、README 快速开始/变量表/反向代理章节与 artifact 的 README 均明确要求设置 `DSH_TRUSTED_HOSTS` |
| 注册/登录接口行为 | 待实测 | `GET /api/auth/status` 首次 `registered:false`；`POST /api/auth/register` 首次 200 `{"ok":true}` 并下发 `dsh_sid`+`dsh-auth-*` cookie（HttpOnly），再次注册 400；错误密码 401；未登录访问受保护 `/api/*` 返回 401（带会话后为非 401）；`/` 在本机回环下 303 设置 cookie 后跳回登录页（标题 `DeepSeek Harness`） | 冒烟脚本据此实现 |
| 界面重启（退出码托管） | 待实测 | `POST /api/remote/restart`（带会话 + 同源 Origin）返回 202 `{"restarting":true,"mode":"exit","exitCode":75}`；容器以退出码 75 退出并被重启策略拉起（RestartCount 1），恢复健康，`docker logs` 行数增加 | 断言 11 已验证通过 |
| 断网启动表现 | 待实测 | `--network none` 启动全新容器：约数秒内 `dsh web` 监听 0.0.0.0:3080，容器内访问登录页 200，日志无 `ENOTFOUND/EAI_AGAIN/ECONNREFUSED/ETIMEDOUT/getaddrinfo/fetch failed` 报错 | 无异常；镜像默认 `DSH_TELEMETRY_DISABLED=1`、`NO_UPDATE_NOTIFIER=1`、`npm_config_update_notifier=false` |
| 遥测与更新检查开关 | 待实测 | 沿用阶段 0 复核：dsh 读取 `DSH_TELEMETRY_DISABLED`，镜像默认置 1；另设 `NO_UPDATE_NOTIFIER=1` 与 `npm_config_update_notifier=false` | 无差异 |
| 卷内数据目录结构（新增） | 待实测 | 首次初始化后 `/data/home/.dsh` 含 `profiles/web/`、`storages/workspace.json`、`.credentials.yaml`（模型凭据）、`web-auth.json`、`web-auth-events.jsonl`、`web-server.pid`、`web-server.json`、`golden-sync-stamp`；同步时只覆盖 `profiles/web/{node_modules,package.json,pnpm-lock.yaml}`，保留 `cordis.patch.yml`、`pnpm-workspace.yaml`、`cordis.yml`（缺失才补） | 与 entrypoint 实现一致 |
| profile 写锁 | 待实测 | 未制造强制终止场景；entrypoint 仅检测 `profiles/web/package.json.lock` 并打印告警，不删除锁文件，由 dsh 自身 `withFileLock` 接管 | 保持现状 |
| ROOT_PASSWORD 与环境隔离 | 要求 | compose 经 `secrets.environment` 挂载到 `/run/secrets/root_password`；实测 `docker exec` 环境无 `ROOT_PASSWORD`，`getent shadow root` 为有效密码哈希；未提供时 `passwd -l root` 锁定 | 无差异 |
| 进程用户 | 要求 | `tini` 为 PID 1（root），dsh 主进程 uid=1000（dsh），Node 26 的进程 comm 为 `node-MainThread` | 冒烟断言 9 按 `comm ~ /^node/` 匹配 |
| 本地/CI 实测结论 | — | 本地（Windows Docker Desktop 28.4.0，AMD64）构建成功，冒烟 15 项检查全通过，`docker compose config` 通过；GitHub Actions run 52139649192、52142267970（artifact 模式，linux/amd64）prepare、构建、冒烟（11 项断言）、导出（含 Docker 20.10 导入验证）、上传全部成功 | 构建中因本机容器网络无法访问 `download.docker.com`，本地改用 `--build-arg DOCKER_CLI_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/static/stable`；仓库默认仍保留官方地址 |
| artifact 实际下载与本地加载（新增） | 用户本地无外网构建条件，需在 Actions 构建后下载 Artifacts 本地 `docker load` | 从 run 52139649192 下载 `dsh-web-artifact-amd64-20261228-dsh0.3.0-rc.5`（573,739,862 字节，多线程分片下载），解压得 `image-amd64.tar.gz`（549.97 MB）、`docker-compose.yml`、`README.md`、`SHA256SUMS`；SHA256 校验一致；`docker load -i image-amd64.tar.gz` 47.3s 成功，镜像 `dsh-web:local`（id fce1b4ea71c2）；用该镜像跑 `smoke-test.sh` 15 项全部通过 | 发现缺陷：`upload-artifact@v4` 默认排除隐藏文件，导致 `SHA256SUMS` 中列出的 `.env` 未随包上传（`sha256sum -c` 会报缺失）。已在 workflow 上传步骤加 `include-hidden-files: true` 修复并触发新 run 验证 |
| 离线包结构与摘要优化（2026-12-28） | — | 镜像引用改为版本化 `dsh-web:<dsh版本>-<架构>`（例 `dsh-web:0.3.0-rc.5-amd64`）；归档改名 `dist/dsh-web-<版本>-linux-<架构>.tgz`；`dist/` 下生成 `load.sh`、`clear.sh`（镜像引用与归档名写死在脚本内，无需额外清单文件），`.env` 预填版本化镜像地址；`SHA256SUMS` 递归覆盖 `dist/`；Summary 改为面向使用者的参数表 + 产物结构 + 4 步部署命令（artifact 模式由 `pack-artifact.sh` 输出，ghcr 模式由 `merge-manifest.sh` 输出标签表） | 本地实测：`pack-artifact.sh` 产物结构与校验和正确，`sha256sum -c` 全过，`docker compose config` OK，`clear.sh` 删除镜像且幂等，`load.sh` 重新导入后镜像 `dsh-web:0.3.0-rc.5-amd64` 存在 |

## 附录 B：后续变更记录

- **0.4.0-rc.2 选项与 workflow-params.json（2026-12-30）**：`dsh_version` 下拉新增 `0.4.0-rc.2`（沿用 0.4 线映射：`dsh-better-sidebar@0.37.0` + `dsh-web-startup-auth@0.2.2` 官方 `allow-version` 豁免实测，sidebar 的 `engines.dsh` 范围 `>=0.4.0-rc.1 <0.5.0` 覆盖 rc.2）；每次 workflow run 生成 `workflow-params.json`（含原始 `inputs`、规范化参数与解析结果），artifact 模式作为离线包根目录的单独文件随包分发，ghcr 模式单独上传为 `dsh-web-workflow-params-<日期>-dsh<版本>` 构件；`pack-artifact.sh` 与包内 `SHA256SUMS` 已纳入该文件。
