# 离线 Python 开发环境（build-devcontainer）使用手册

本工作流解决「外网开发 → 内网运行」的链路割裂问题：在外网 GitHub Actions 上
按参数构建通用的离线开发/运行 Docker 镜像并打包，内网机器只需有 Docker，
通过 Volume 挂载源码 + docker compose 即可开发与运行，**内网本机无需安装任何
Python / Go / Node 环境**。

## 运行模型

```
外网 GitHub Runner                         内网离线机器
────────────────────                       ────────────────────
参数解析与校验
模板渲染 (Dockerfile/compose.tpl/Makefile/
          manifest.txt)
pip download → wheels/
docker build (prod → dev / 仅 dev)         zip 放入项目根目录 downloads/ 解压
docker pull (外挂服务镜像, 按需)           docker load 镜像归档 tgz
打包镜像归档 tgz + src tgz + install.sh    bash install.sh ../ (downloads/ 内执行)
  + readme.html → 1 个 Artifact zip       → 项目根: Makefile/Dockerfile/
                                           Dockerfile.addon/build.sh/
────────── 传输（1 个 Artifact zip）─────→   docker-run.sh/.dockerignore/
上传唯一 Artifact + 写 Summary               .gitignore/docker-compose.yml/
                                           deps/ scripts/(含 manifest.txt)
                                           → app/ 或 api/ + web/ (源码目录)
                                           → docs/DEVCONTAINER.md (使用说明)
cd <项目根>（所有命令都在根目录执行）
make check / shell / lint / compile / test
make up (docker-run.sh 预置入口)
```

## 使用前提

- 已 Fork 本仓库到你的 GitHub 账号（工作流需以你的身份运行）。
- 内网机器：Docker >= 20.10（建议 23+），且带 compose v2 插件（`docker compose version` 可执行）。
  仅安装了 `docker-compose`（v1）时，install.sh 会自动把 Makefile 的 `COMPOSE` 改为 `docker-compose`；
  两者都没有时安装仍可完成，但会提示先安装 docker compose。
- 内网机器 CPU 架构需与构建时选择的平台一致（amd64 / arm64），否则容器启动报
  `exec format error`。
- 应用代码放在独立的项目根目录（如 `~/apps/myapp1`）。使用流程：在该目录下
  新建 `downloads/` 文件夹，把 bundle zip 放入并解压，然后在 `downloads/` 内
  执行 `bash install.sh ../`。`install.sh` 会把
  `Makefile`、`Dockerfile`（联网重建版）、`Dockerfile.addon`（离线补装版）、
  `requirements.txt`、`build.sh`、`docker-run.sh`、`docs/DEVCONTAINER.md`、
  `.dockerignore`、`.gitignore`、`docker-compose.yml`、`devcontainer.json`
  安装到该根目录（**所有 make / build.sh 命令都在根目录执行**），部署辅助脚本
  （含 `manifest.txt` 同步清单）安装到 `scripts/`，并准备应用源码目录
  （`single` 布局为 `app/`；`api_web` 布局为 `api/` + `web/`）。根目录已有
  同名文件时安装会终止，不会覆盖。

## 触发构建

1. 进入 Fork 后的仓库，点击 **Actions** → 左侧选择 **Build DevContainer** →
   **Run workflow**。
2. 填写参数后运行。运行完成后在 **Summary** 底部 **Artifacts** 下载唯一产物
   `<image_prefix>_devcontainer_<架构>_<时间戳>.zip`（架构为 `amd64` / `arm64`，
   时间戳为 UTC+8），zip 解压得到五个文件：
   - `devcontainer-docker-images_<架构>_<时间戳>.tgz`：Docker Images 镜像归档
     （gzip 压缩的 `docker save` 输出，可直接 `docker load`）
   - `devcontainer-src_<架构>_<时间戳>.tgz`：运行时源码包
   - `install.sh`：安装脚本（与 src tgz 放同一目录使用）
   - `readme.html`：简易安装说明（把 zip 放到项目根目录 `downloads/` 解压后
     `bash install.sh ../`；加 `--load` 可在安装开始前自动 `docker load`
     镜像归档）
   - `devcontainer.json`：本次运行的 workflow 输入参数快照（纯 JSON，详见下文）

   > Artifacts 只能是 zip 封装，工作流已设置 `compression-level: 0`（仅存储、
   > 不再二次压缩），解压 zip 即得到产物文件。"Bundle" 专指这个外部 zip 产物；
   > 内部用于 `docker load` 的 tgz 文件名为 "Docker Images"。
3. Summary 页同时给出本次构建的完整摘要（顶部为 devcontainer.json 的 minimal
   改动输入）与内网使用步骤。

### 触发参数（Inputs）

| 参数 | 类型 | 取值 / 格式 | 默认值 | 说明 |
|------|------|------------|--------|------|
| `platform` | choice | `linux-amd64` / `linux-arm64` | `linux-amd64` | 目标平台（需与内网机器 CPU 架构一致） |
| `target_codec` | choice | `python3.13` / `python3.13 + node24(npm+pnpm+npx)` / `golang1.26` / `golang1.26 + node24(npm+pnpm+npx)` / `python3.13 + golang1.26` / `python3.13 + golang1.26 + node24(npm+pnpm+npx)` / `none` / `node` / `golang1.20` / `python3.13 + golang1.20` | `python3.13` | 预装语言环境：Python 固定 3.13、Node 固定 24，`node24` = npm + 全局 pnpm + npx；Go 由选项决定版本（golang1.26 系列用 1.26、golang1.20 系列用 1.20）。`none` = 不预装语言运行时（debian slim），`node` = 仅 Node.js 24；纯 golang 变体无 Python/pip（基础镜像 `golang:<版本>-slim-bookworm`），python+go 组合在 `python:3.13-slim-bookworm` 基础上复制 Go 工具链 |
| `source_layout` | choice | `single` / `api_web` | `single` | 源码布局：`single` = 单体服务，应用源码只在 `app/`（compose 默认挂载 `./app/` → `/app`）；`api_web` = 前后端分离，后端在 `api/`（挂载 `/app`），前端在 `web/`（构建产物输出到 `web/dist/`，nginx_mode 启用时由 nginx 托管）。`api_web` 时 install.sh 额外创建 `web/` 并放置占位 `index.html`（预装 Node 时含 `package.json`）。`enable_fe_framework=vue/react` 时本参数联动为前后端分离（前端代码固定放 `web/`） |
| `pip_packages` | string | 用 `$` 分隔，如 `numpy$pandas$requests` | 空 | 附加 pip 包（空 = 无附加依赖；需要 target_codec 预装 Python） |
| `golang_mods` | string | 用 `$` 分隔，如 `github.com/gin-gonic/gin@v1.10.0$golang.org/x/text@latest` | 空 | 构建期预下载 Go 模块：在临时模块中执行 `go get` + `go mod download`，模块缓存写入镜像 `/go/pkg/mod`（GOMODCACHE），容器内 `go build` / `go run` 可直接离线命中（需要 target_codec 预装 Golang） |
| `apt_packages` | string | 空格分隔，如 `git vim curl` | 空 | 镜像内安装的 APT 工具 |
| `custom_install_cmd` | string | shell 命令 | 空 | 个性化安装命令，在镜像内 `RUN` 执行 |
| `enable_playwright` | boolean | — | `false` | 预装 Playwright（pip 包 + chromium 浏览器，有头/无头共用同一浏览器；浏览器固定在 `/opt/ms-playwright`，CLI 全局安装，容器内任意用户可用）。需要 target_codec 预装 Python。与 `enable_fe_framework=vue/react` 同开时：JS 版 `@playwright/test` 按 pip 版同一版本号安装并共用同一份 chromium（不重复下载），pip 版 CLI 改名 `playwright-py`，`playwright` 命令归 JS 版 |
| `enable_oracle_instantclient` | choice | `none` / `runtime_deps_only` / `full` | `none` | Oracle Instant Client 19 安装模式：`none` 不安装；`runtime_deps_only` 只装运行依赖（`libaio1`/`libnsl2`）+ `oracledb==2.5.1` + 环境变量，客户端本体由 compose 从宿主机只读挂载到 `/opt/oracle/instantclient19`（多容器共用）；`full` 完整安装，构建期从 Oracle 官方直链下载 Basic 包解压进镜像（客户端随镜像分发，无需挂载）。需要 target_codec 预装 Python |
| `preset_envs` | string | 用单个 `》` 分隔，如 `DB_HOST=10.0.0.1》DB_PORT=1521` | 空 | 预设环境变量，注入 app 与 dev 服务（同名值覆盖 Oracle 默认变量；值按字面量处理，`$` 无需转义） |
| `npm_packages` | string | 用 `$` 分隔，如 `vite$webpack$webpack-cli$vue$react` | 空 | 构建期全局安装的 npm 包（需要 target_codec 含 Node.js：node24 / node；构建机联网安装，内网容器可直接使用） |
| `npm_packages_dir` | string | 相对/绝对路径 | `deps/packages` | **Npm Download 产物所在目录**：把该工作流产出的 `packages/` 内容（`*.tgz` + `package.json`）放这里，compose 会把它只读挂载到容器 `/opt/npm-packages`，供 `make npm-install` 或 `bash build.sh` 一键离线安装前端依赖。相对项目根或绝对路径（需 target_codec 含 Node.js：node24 / node） |
| `css_framework_install` | choice | `none` / `bootstrap_pack_in_artifact` / `bootstrap_install_via_npm` / `tailwind_pack_in_artifact` / `tailwind_install_via_npm` | `none` | 预装前端框架（版本固定拉最新版）：`bootstrap` / `tailwind` 各有 `*_pack_in_artifact`（构建期下载离线 tgz 随 Artifact 分发，install.sh 解压到 `<项目根>/src/vendor/`）与 `*_install_via_npm`（镜像内 npm 全局安装）两种方式，详见「前端框架预装」；`*_install_via_npm` 需要 target_codec 含 node24 |
| `enable_fe_framework` | choice | `none` / `vue` / `react` | `none` | 前端完整技术栈：`vue` 时**自动启用 Node.js 24**（npm+pnpm+npx），并只在 **dev 镜像**预装 Vue 3 + TypeScript + Vite Plus 完整技术栈（Element Plus / Pinia / Vue Router / VueUse / Tailwind v4 / Reka UI + shadcn-vue / TipTap / Playwright 等，含 `node_modules`）；`react` 则为 React 19 + TypeScript + Vite Plus 完整技术栈（shadcn/ui nova + Base UI / React Router 7 / Zustand / TanStack Query / Tailwind v4 / dnd-kit / TipTap / Playwright 等，含 `node_modules`）。两者都会 **`source_layout` 联动为 `febe_separation`**：前端模板由 `make vue-init` / `make react-init` 初始化到 `web/`（不在源码根目录或 `app/`），模板骨架随 `docker/vue-template/` / `docker/react-template/` 分发。prod 镜像只保留后端依赖，前端 `dist/` 由 nginx 托管；`image_mode=prod-only` 时自动补建 dev 镜像。`enable_playwright` 同开时 JS 版 `@playwright/test` 与 pip 版 playwright 版本对齐并共用 chromium（pip 版 CLI 改名 `playwright-py`） |
| `nginx_mode` | choice | `none` / `nginx_binary` / `nginx_service` | `none` | nginx 托管：`none` 不启用；`nginx_binary` 把 nginx 经 APT 装进镜像（docker-run.sh 启动时拉起，宿主机 3000 → 容器 80）；`nginx_service` 启动独立 nginx compose 服务（`nginx:stable`，宿主机 8080 → 容器 80）。启用时项目根生成 `nginx/default.conf` 配置模板（`febe_separation` 布局默认 `/api/` 反代后端、`/` 托管 `web/dist` 静态产物）；web 一律打包静态文件托管到 nginx |
| `enable_db` | choice | `none` / `postgres16` / `mysql8.4` / `mongo9` | `none` | 外挂数据库服务（nginx 由 `nginx_mode` 单独配置，不在本参数中）：任选一个 DB；含 DB 时 app 服务自动 `depends_on` 该 DB 并等待健康检查通过 |
| `image_mode` | choice | `prod+dev` / `prod-only` / `dev-only` | `prod-only` | `prod+dev`：同时构建 prod 与 dev 镜像；`prod-only`：只构建 prod；`dev-only`：只构建 dev 镜像并用于部署（镜像归档只含该镜像） |
| `image_prefix` | string | 小写字母/数字/`._-` | `mydevc1` | 镜像名前缀：prod 镜像为 `<prefix>:<tag>`，dev 镜像为 `<prefix>-dev:<tag>`；仅 dev 镜像模式只有 `<prefix>-dev:<tag>`。Artifact 名也使用该前缀（`<prefix>_devcontainer_<架构>_<时间戳>`，架构为 `amd64` / `arm64`） |
| `image_tag` | choice | `latest` / `timestamp` | `latest` | 镜像 TAG：`latest`（每次构建覆盖同名镜像）或 `timestamp`（构建时间戳，UTC+8，如 `20260101-120000`） |
| `app_source_dir` | string | 相对/绝对路径 | `.` | 挂载进容器 `/app` 的目录：`.` = 整个项目根目录；相对路径 = 项目根目录下的子目录（如 monorepo 中的应用子目录，可避免 ruff/pytest 扫到无关源码）；也支持绝对路径。项目根目录由 `install.sh` 安装时传入（不支持 `~`） |
| `env_file` | string | 逗号/空格分隔 | 空 | **注入 app 服务的环境变量文件**（等价 compose `env_file`）：文件中的变量会进入 app 容器，常用于放置数据库密码、密钥等不适合写进 `preset_envs` 的配置。相对项目根或绝对路径（如 `.env`） |
| `enable_sync_tool` | boolean | — | `false` | 安装**代码同步工具（v-push）运行环境**：构建最小 `python:3.11-slim` + paramiko 镜像，固定名为 `devcontainer-vpush:py311`（与 `image_prefix` / `image_tag` 无关，多套 devcontainer 共用；运行环境变更时才更新 tag），作为独立 compose 服务 `v-push`（profile=`v-push`，`restart: "no"`，项目根含 `scripts/` 挂载到 `/project`）。安装后 `make v-push` 在容器内一次性执行 `scripts/push-bundle.sh`（`--rm`），宿主机无需 Python/paramiko；未勾选时仍可用 `make push` 本地执行。install.sh 导入镜像归档时，若本机已存在该镜像，只跳过 `devcontainer-vpush:py311` 一个镜像（按 manifest.json 筛选条目重建归档，其余镜像照常导入） |

> **固定值（不再作为输入暴露）**：`glibc_version=2.28`（manylinux 标签）、
> `pip_mirror=Official (pypi.org)`、`npm_registry=Official (npmjs.org)`；
> 语言版本由 `target_codec` 决定——Python `3.13`、Node.js `24`、Go `1.26` 或 `1.20`。
> 应用端口固定 `3000:3000`（`nginx_binary` 模式为宿主机 3000 → 容器 80），
> 需要改端口直接编辑生成的 `docker/docker-compose.yml`（`app_port` 已不再作为输入）。

> **提示**：`pip_packages` 输入框无法换行，使用 `$` 分隔多个包，与
> `pip_download.yml` 的约定一致。

### 参数校验规则

以下情况会在构建开始前直接失败并给出清晰错误：

- `platform` / `target_codec` / `source_layout` / `nginx_mode` / `enable_db` / `image_tag` / `enable_oracle_instantclient` / `css_framework_install` / `enable_fe_framework` 不在取值范围内
- `pip_packages` / `enable_playwright` / `enable_oracle_instantclient` 需要 target_codec 预装 Python（python3.13 系列）
- `golang_mods` 需要 target_codec 预装 Golang（golang1.20 / golang1.26 系列）
- `npm_packages` / `css_framework_install=*_install_via_npm` 需要 target_codec 含 Node.js（node24 / node）
- `image_prefix` 含非法字符（仅允许小写字母/数字/`.`/`_`/`-`）
- `app_source_dir` / `env_file` 使用 `~`（不会展开，请写绝对路径或相对路径）
- `preset_envs` 不是 `KEY=VALUE` 形式、变量名非法或重复
- npm 包名非法（仅 `name` / `@scope/name`，可带 `@版本`）
- `npm_packages_dir` 含空白、`:`、`~` 等非法字符（仅允许字母/数字/`.`/`_`/`-`/`/`）

## 产物说明

唯一 Artifact 为 `<image_prefix>_devcontainer_<架构>_<yyyymmdd-HHMMSS>.zip`
（架构为 `amd64` / `arm64`，时间戳 UTC+8），
zip 内含以下五个文件（`compression-level: 0`，仅存储不再二次压缩）：

| 文件 | 用途 |
|------|------|
| `devcontainer-docker-images_<架构>_<时间戳>.tgz` | Docker Images 镜像归档（`docker load` 用） |
| `devcontainer-src_<架构>_<时间戳>.tgz` | 运行时源码包 |
| `install.sh` | 安装脚本（与 src tgz 放同一目录） |
| `readme.html` | 简易安装说明（建议把 zip 放到项目根目录 `downloads/` 下解压后 `bash install.sh ../`；`--load` 可自动导入镜像） |
| `devcontainer.json` | 本次运行的 workflow 输入参数快照（纯 JSON；由 `install.sh` 安装到项目根目录） |
| `<框架标签>-<version>.tgz` | 仅 `css_framework_install` 为 `*_pack_in_artifact` 时存在：前端框架离线包（bootstrap → `bootstrap-<version>.tgz`，tailwind → `tailwindcss-browser-<version>.tgz`，构建期从 npm 源下载最新版），`install.sh` 自动解压到前端源码目录的 `<项目根>/web/vendor/`（single 布局为 `app/vendor/`） |

#### devcontainer.json

纯 JSON 文件，记录本次运行在
GitHub 前端输入的原始参数值，顶层分四个 section：

- `meta`（构建来源信息，非输入参数，排在最前）：当前包含 `repo` ——本
  devcontainer 构建所在仓库的 GitHub URL（来自 CI 环境的
  `GITHUB_SERVER_URL` / `GITHUB_REPOSITORY`；本地联调无 CI 环境时记 `""`）。
- `full`（全量版）：记录全部 workflow inputs——留空字符串记 `""`，未勾选的
  checkbox 记 `false`；
- `normal`（正常版）：省略留空字符串与默认值（未勾选）checkbox；
- `minimal`（精简版）：再省略取默认值的参数（含 choice），只保留用户实际
  改动过的输入。该 section 同时以表格形式输出到运行页面的 **Summary**。

值为前端提交的原始字符串（checkbox 解析为布尔，其余不做规范化，如
`target_codec` 组合值按原始文本记录）。
该文件仅用于追溯本次构建的输入，
`install.sh` 会把它安装到项目根目录。

### devcontainer-docker-images_<架构>_<yyyymmdd-HHMMSS>.tgz

该文件是 `docker save` 输出经 gzip 压缩得到的镜像归档（prod、dev、nginx、
postgres/mysql/mongo，以及 `enable_sync_tool` 时的 v-push 运行环境镜像
`devcontainer-vpush:py311`，按本次参数），可直接 `docker load -i` 导入，无需
再解一层 tar。`image_mode=dev-only` 时归档中只有一个 dev 镜像（外加按需启用的
nginx/postgres/mysql/mongo/v-push）。install.sh 导入时会检测本机是否已存在
`devcontainer-vpush:py311`，已存在则从归档中剔除该镜像条目、其余镜像照常导入。
Summary 中同时给出 SHA256，便于校验传输完整性。
（按 manifest.json 筛选重建临时归档）只导入其余镜像。
Summary 中同时给出 SHA256，便于校验传输完整性。

### devcontainer-src_<架构>_<yyyymmdd-HHMMSS>.tgz

解压后得到顶层目录 `devcontainer-src/`（正常使用无需手动解压，由 `install.sh`
完成）：

```
devcontainer-src/
├── Dockerfile                   # 联网重建版，多阶段 prod/dev；仅 dev 镜像模式下为单阶段
│                                # dev（install.sh 安装到项目根 Dockerfile；compose build
│                                # 与 make build 使用，COPY 项目根 requirements.txt）
├── Dockerfile.addon             # 离线补装版：基于现有镜像把 deps/wheels/ 打进 addon 镜像
│                                # （install.sh 安装到项目根 Dockerfile.addon，build.sh 引用）
├── docker-compose.yml.tpl       # compose 模板（install.sh 原样复制到项目根为 docker-compose.yml）
├── Makefile                     # check/up/down/shell/dev/lint/compile/test 等（复制到项目根；
│                                #  lint/compile/test 仅预装 Python 时生成）
├── requirements.txt             # pip 包清单（联网重建版 Dockerfile COPY 用）
├── docker-run.sh                # 容器默认启动脚本（镜像 ENTRYPOINT；install.sh 复制到项目根，
│                                #  compose 只读挂载覆盖镜像内副本，改脚本即改启动方式）
├── main.py                      # 占位入口（预装 Python 时随包分发；install.sh 复制到
│                                #  <项目根>/app/（api_web 布局为 api/），缺 main.py 时放置）
├── main.go                      # 占位入口（预装 Golang 时随包分发，go run main.go）
├── index.html                   # web 占位静态页（仅 api_web 布局；复制到 <项目根>/web/）
├── package.json                 # web 前端工程占位（仅 api_web 布局且预装 Node 时）
├── Dockerfile.addon             # （见上）
├── build.sh                     # 离线补装入口（复制到项目根；deps/wheels 有 .whl 时
│                                #  补装 Python 包，deps/packages 有 *.tgz 时一键
│                                #  离线加载 Npm Download 产物的前端依赖）
├── .dockerignore                # 复制/合并到项目根：构建上下文排除 downloads/ deps/ 等
├── .gitignore                   # 复制/合并到项目根：忽略离线产物与补装缓存
├── .env.example                 # docker-compose.yml 运行时变量模板（复制到项目根，仅缺失时安装）
├── README.md                    # 快速上手说明（install.sh 安装为 docs/DEVCONTAINER.md）
├── scripts/                     # 部署辅助脚本（安装到项目根 scripts/）
│   ├── manifest.txt             # push/apply/rollback 的目标清单（按 source_layout/
│   │                            #  nginx_mode 渲染默认条目，可自行增删）
│   ├── push-bundle.sh           # 本地按清单打包 bundle 并 SFTP 上传（make push）
│   ├── apply-bundle.sh          # 部署服务器按清单应用 bundle（备份到 bundles/backups/）
│   ├── rollback-bundle.sh       # 部署服务器从 bundles/backups/ 回滚（make rollback）
│   ├── clean-images.sh          # 清除项目根 compose 声明的镜像（make clean）
│   └── .env.example             # push-bundle.sh 的 SYNC_REMOTE_* 变量模板
└── nginx/                       # 仅 nginx_mode 启用时生成配置模板
    └── default.conf             # install.sh 安装到 <项目根>/nginx/default.conf
```

src 包内**只有 `docker-compose.yml.tpl` 模板，不包含渲染后的
`docker-compose.yaml`**；模板中的 `${SRC_ROOT:-./app/}`（api_web 布局为
`${SRC_ROOT:-./api/}`）与 `${SRC_ROOT_NAME:-app}`
两个环境变量由 docker compose 在运行时以 `:-` 默认值语法解析。compose 还把项目根的
`docker-run.sh` 只读挂载到
容器 `/usr/local/bin/docker-run.sh`（覆盖镜像内 ENTRYPOINT 副本）；target_codec
含 Node.js（node24 / node）时模板还会内置
`${NPM_PACKAGES_DIR:-./deps/packages}` 只读挂载；Oracle 为 `runtime_deps_only`
模式时另有 `${ORACLE_CLIENT_DIR:-/opt/oracle/instantclient19}` 只读挂载。
后两者都可在运行时用环境变量覆盖（`full` 模式客户端已打进镜像，不生成挂载）。

`deps/wheels/` 不随源码包分发 wheel：所有 wheel 已在镜像构建阶段安装（云端构建经
BuildKit bind mount 参与，不落入任何镜像层），运行容器内没有 wheels；
离线补装见「离线补装 Python 包」。

### install.sh

安装脚本（与两个 tgz、readme.html 同在 bundle zip 内）。建议把 bundle zip 放到
项目根目录的 `downloads/` 文件夹下解压后在 `downloads/` 中执行：

```bash
bash install.sh ../              # 参数 = 你的项目根目录（downloads/ 的上级）
bash install.sh --load ../       # 加 --load：安装开始前自动 docker load
                                 # 同目录的镜像归档 tgz（无需再手动 load）
bash install.sh --no-load ../    # 照常安装，但跳过镜像导入（--no-load 覆盖 --load/-d）
bash install.sh --load-only      # 只导入镜像归档，不做任何安装操作
bash install.sh -d               # 一键默认：未传路径时项目根为 ../，源码放入 ../app/
bash install.sh -d ../myproj     # 一键默认，但安装到指定项目根 ../myproj
bash install.sh -d --no-load     # 一键默认安装，但跳过镜像导入
bash install.sh --load --load-target dev ../
                                 # 安装并只导入 dev 镜像（不导入 prod）
bash install.sh --load-only --load-target prod
                                 # 只导入 prod 镜像（部署用），不做安装
```

`--load-target <dev|prod|app|all>` 配合 `--load` / `--load-only` / `-d` 使用，
prod+dev 镜像模式下可选择只导入需要的镜像：`dev` = 仅 dev 镜像（不导入 prod）；
`prod` = 仅 prod 镜像（不导入 dev）；`app` = 应用服务使用的镜像（= prod，仅
dev 镜像模式下为 dev 镜像）；`all`（默认）= 导入归档内全部镜像。sidecar 镜像
（nginx / postgres / mysql / mongo，如已打包）在任何 target 下都会一并导入。

脚本会（先做全部前置检查、再写盘，任一检查失败都不会留下半套安装）：

1. 把 src 包解压到临时目录（安装完成后清理，项目内不留副本，无原始副本目录）；
2. 把包内 `docker-compose.yml.tpl` **原样复制**到项目根目录，命名为去掉
   `.tpl` 后缀的 `docker-compose.yml`（不做任何渲染；目标文件已存在则报错，
   避免覆盖你自己的 compose 配置）；
3. 把 `Makefile`、`build.sh`、`Dockerfile`（联网重建版）、`Dockerfile.addon`
   （离线补装版，build.sh 引用）、`requirements.txt`、`docker-run.sh` 按映射
   安装到项目根目录，`README.md` 安装为 `docs/DEVCONTAINER.md`（根目录不放
   README.md），`devcontainer.json`（workflow 输入参数快照）安装到项目根，
   并把部署辅助脚本 `manifest.txt` / `push-bundle.sh` / `apply-bundle.sh` /
   `rollback-bundle.sh` / `clean-images.sh` 与其变量模板
   `scripts/.env.example` 安装到项目根 `scripts/` 目录——所有
   make / build.sh 命令此后都在项目根目录执行；目标文件已存在时报错终止，
   不会覆盖你自己的同名文件（`scripts/` 目录已存在但无同名脚本时合并安装）；
4. 把 `.dockerignore` 与 `.gitignore` 安装到项目根目录：文件不存在时创建；
   已存在时仅**追加缺失条目**（原有内容不动）；并在 `docs/` 下创建
   `.gitkeep` 占位文件；另安装根目录 `.env.example`（docker-compose.yml
   运行时变量模板，默认值与 compose 内置默认值一致，仅缺失时安装）；
5. 创建 `<项目根>/deps/wheels/requirements.gitkeep.txt` 离线安装头（内容
   `--no-index --find-links=./`，仅缺失时创建），并创建 `<项目根>/deps/packages/`
   与占位 `packages.gitkeep.json`。`.gitignore` 会忽略 `deps/` 下除这两个
   gitkeep 占位文件以外的全部内容（wheel / Npm Download 产物等大文件不入库）。
   pip 会把 `--find-links=./`
   解析到该文件所在目录：把 wheel 放进 `deps/wheels/` 后，容器内外均可用
   `pip install -r deps/wheels/requirements.gitkeep.txt <包名>` 离线安装；把 Npm
   Download Action 产物的 `packages/` 内容放进 `deps/packages/` 后，
   `bash build.sh` 可一键离线加载前端依赖；
6. 准备应用源码目录（compose 默认挂载为容器内 `/app`）：`single` 布局为
   `<项目根>/app/`；`api_web` 布局为 `<项目根>/api/` + `<项目根>/web/`。
   按预装语言环境放置占位入口：预装 Python 时缺 `main.py` 则复制占位
   `main.py`，预装 Golang 时缺 `main.go` 则复制占位 `main.go`（均不覆盖已有
   文件）；api_web 布局另在 `web/` 放置占位 `index.html`（预装 Node 时含
   `package.json`）；
7. nginx_mode 启用时创建 `<项目根>/nginx/` 并安装配置模板 `default.conf`
   （`nginx_service` 由独立 nginx 服务挂载；`nginx_binary` 由容器内 nginx
   加载；均可手工修改，修改随 manifest 的 `nginx/` 条目同步）；
8. 检测 compose 命令：有 `docker compose` 插件时不改 Makefile；只有
   `docker-compose` 时把 Makefile 的 `COMPOSE` 改为 `docker-compose`；
   两者都没有时保持默认，并在结束时给出红色警告。

> 为什么 compose 文件带 `.tpl` 后缀：避免被 docker compose 自动发现或被
> `-f` 误用，与项目根目录下用户自己的 compose 配置彻底隔离——compose 多
> 文件合并对 `ports` 等列表只做并集、无法通过 override 移除，`*.override.yaml`
> 自动合并也会产生同样问题。复制到项目根目录的 `docker-compose.yml` 是
> compose 实际使用的运行文件，可放心手工修改；`${SRC_ROOT:-./app/}` /
> `${SRC_ROOT_NAME:-app}` 也可在运行 `docker compose` 时用环境变量覆盖。

### clean-images.sh（一键清除镜像）

安装到项目根 `scripts/` 目录的 `scripts/clean-images.sh` 从项目根
`docker-compose.yml`（按脚本目录上一级解析）的 services
声明中读取镜像清单（app / dev / nginx / postgres / mysql / mongo 等服务的
`image:`），确认后
逐个执行 `docker rmi -f`；本机不存在的镜像自动跳过，`-y` 跳过确认。
推荐用 `make clean` 调用（支持 `ARGS` 透传），也可直接执行脚本：

```bash
make clean                        # 列出 compose 中声明的镜像，确认后删除
make clean ARGS="-y"              # 直接删除（适合脚本 / CI）
bash scripts/clean-images.sh -y   # 等价写法
```

`--no-name` 用于清除 Docker images 中名称（REPOSITORY）与 Tag 均为 `<none>`
的悬空镜像（通常是旧构建残留），该模式不需要 `docker-compose.yml`：

```bash
make clean ARGS="--no-name"      # 列出 <none>:<none> 镜像，确认后删除
make clean ARGS="--no-name -y"   # 直接删除（适合脚本 / CI）
```

镜像被运行中的容器占用时无法删除，请先 `make down`。清除后可用
`bash downloads/install.sh --load-only` 或 `docker load -i` 重新导入镜像归档。

## 内网使用步骤

```bash
# 1. 下载唯一 Artifact <image_prefix>_devcontainer_<架构>_<时间戳>.zip，
#    放到你的项目根目录 downloads/ 文件夹下（没有就新建），并在 downloads/ 中解压：

# 2. 导入镜像 + 安装到项目根目录（均在 downloads/ 中执行，参数 ../ 即项目根目录）
#    --load 会在安装开始前自动 docker load 同目录的镜像归档（一步到位）
bash install.sh --load ../
#    （等价的两步写法：
#      docker load -i devcontainer-docker-images_amd64_20260101-120000.tgz
#      bash install.sh ../）

# 3. 离线自检：镜像是否已导入、CPU 架构是否匹配（在项目根目录执行）
cd ..
make check

# 4. 开发阶段（均在项目根目录执行）
make shell      # 进入 dev 容器交互式 bash（含 ruff/pytest 等）
make lint       # ruff check .
make compile    # python -m compileall -q .
make test       # pytest -q

# 5. 运行阶段（--no-build，不会联网构建/拉取）
make up
make logs       # 跟随日志
make down       # 停止
```

## 离线补装 Python 包（build.sh + Dockerfile.addon）

构建时漏了的包、后来才需要的包，都可以在**不联网**的内网机器上补进镜像，
无需重新跑一次 Action：

```bash
# 1. 联网机器：下载缺的包为 wheel（仓库 scripts/pip/ 即本工具，
#    或直接使用仓库的 Pip Download Action）
python scripts/pip/pip_download.py <包名...> -d /tmp/wheels
#    产物含 *.whl 和带 --no-index 头的 requirements.txt
#    把 /tmp/wheels 整个目录拷回内网项目根目录 deps/wheels/

# 2. 内网机器，在项目根目录执行：
bash build.sh [新TAG后缀]     # 后缀默认 addon-<时间戳>；prod 新镜像 <前缀>:<后缀>，
                             # dev 新镜像 <前缀>-dev:<后缀>

# 3. 按输出的 sed 命令把项目根目录的 docker-compose.yml 切换到新镜像（如
#    devcontainer-dev:addon-20260101-120000），然后：
make up && make logs
```

工作原理与说明：

- `Dockerfile.addon`（install.sh 复制到项目根目录时改名为 `Dockerfile`）
  按构建模式对每个应用镜像生成一个阶段（prod+dev 模式分别基于 prod / dev
  镜像；仅 dev 镜像模式只有 dev），`build.sh` 逐个
  `docker build --target` 生成 addon 镜像：prod 为 `<前缀>:addon-<时间戳>`，
  dev 为 `<前缀>-dev:addon-<时间戳>`（如 `devcontainer:addon-20260101-120000` /
  `devcontainer-dev:addon-20260101-120000`，可传参自定义后缀）。
- wheel 通过临时构建上下文复制到镜像内 `/tmp/addon-wheels`，`pip install
  --no-index --find-links` 安装后**同一 RUN 层内删除**——不会增大最终镜像
  体积；已在基础镜像中安装的依赖 pip 自动跳过。
- `deps/wheels/requirements.gitkeep.txt` 含真实包名（非 `--no-index --find-links=./`
  这类选项/注释/空行）时按清单安装（`--no-index` 头保证不联网）；只有
  离线安装头（install.sh 预置的初始状态）时，安装目录下全部 `*.whl`——
  只扔 wheel 进目录、不改 requirements 也能直接补装。
- 构建上下文是临时目录 `.addon-build`（只含 wheels），不会把整个项目目录
  发给 docker daemon。docker 只按**上下文根目录**查找 `.dockerignore`，因此
  项目根目录那份（排除 deps/）不会作用于补装构建；build.sh 还会显式清理
  上下文内的任何 dockerignore（双保险），云端每次构建也在 Verify 步骤用
  mock docker 干跑回归测试断言这一点。构建结束临时目录自动清理。请勿在
  项目根目录直接 `docker build .`——那会把整个项目作为上下文，且 `deps/`
  已被 .dockerignore 排除导致 COPY 失败。
- 回滚：重新 `docker load -i devcontainer-docker-images_<架构>_<时间戳>.tgz` 即可
  恢复原镜像。

## Makefile 目标

所有 make 命令在**项目根目录**执行（Makefile 由 install.sh 安装到项目根目录）。

| 目标 | 说明 |
|------|------|
| `make help` | 列出所有目标（目标说明须写在 `## ` 双井号之后才会显示） |
| `make check` | **离线自检**：打印 docker 架构，确认 compose 文件存在、逐个确认本次镜像已导入（缺失时提示 `docker load`） |
| `make build` | `docker compose build`（**需联网**：发布包不含 wheel，deps 从 apt/pip 源安装；离线机器勿用） |
| `make up` | `docker compose up -d --no-build`，后台启动 prod 服务（及已启用的外挂服务） |
| `make down` | 停止并移除容器与网络 |
| `make ps` | 查看容器状态（可透传参数：`make ps ARGS="-a"`） |
| `make exec` | 在运行中的容器执行命令：`make exec SERVICE=dev ARGS="bash"`（默认 `SERVICE=app`） |
| `make run` | **一次性运行**容器内命令（简单命令）：`make run dev python test1.py`（等价 `docker compose run --rm dev python test1.py`；第一个参数为 compose 服务名，缺省 `dev`，也可 `make run app <命令>`；容器退出即删除、失败不重启）。**限制**：仅支持各参数均不含 `-` / 引号 / 分号的简单命令（make 会把 `-V`、`-c` 当成自己的选项），带参数用 `make run dev -- python -V` 或 `make run ARGS='...'`；复杂命令用 `./dcrun.sh` |
| `./dcrun.sh` | **一次性运行**容器内任意命令（完整透传 argv）：`./dcrun.sh python -V`、`./dcrun.sh bash -lc 'echo "PWD=$(pwd)"; python -V'`（等价 `docker compose run --rm dev <命令>`；第一个参数可为服务名 `dev`（缺省）/ `app` / `v-push`；Agent / CI 非交互场景推荐） |
| `make logs` | 跟随查看日志 |
| `make push` | 在宿主机执行 `scripts/push-bundle.sh`，按 `scripts/manifest.txt` 清单打包并上传 bundle（参数透传：`make push ARGS="-y"`；需 Python 3.8+ 与 paramiko，脚本启动前会主动检查） |
| `make v-push` | 在容器内执行 push（`enable_sync_tool` 时生成）：通过 compose 服务 `v-push`（profile=`v-push`，一次性 `--rm`、restart=no）运行 `scripts/push-bundle.sh`，宿主机无需 Python/paramiko（参数透传：`make v-push ARGS="-y"`） |
| `make apply` | 执行 `scripts/apply-bundle.sh`，默认校验最新 bundle 并按清单覆盖条目（备份到 `bundles/backups/`）；也可用位置参数指定 bundle 路径：`make apply ARGS="bundles/bundle_xxx.tgz"`（参数透传：`make apply ARGS="-y"`） |
| `make rollback` | 执行 `scripts/rollback-bundle.sh`，用 `bundles/backups/` 下最新的备份恢复条目（参数透传：`make rollback ARGS="-y"`） |
| `make clean` | 执行 `scripts/clean-images.sh`，清除 compose 声明的镜像（`make clean ARGS="--no-name"` 清除 `<none>:<none>` 悬空镜像；参数透传） |
| `make shell` / `make dev` | 进入 dev 容器交互式 bash |
| `make lint` | ruff check . |
| `make compile` | python -m compileall -q . |
| `make test` | pytest -q |

> `shell` / `dev` / `run` 依赖 dev 镜像（`image_mode=prod+dev` 或 `dev-only` 时生成）；
> `lint` / `compile` / `test` 目标仅在 target_codec 预装 Python 时生成。上述目标
> 通过 compose 的 `dev` profile 激活，不影响
> `make up` 的运行行为。
>
> `make run` 中容器工作目录 `/app` **就是挂载的应用源码目录**（`single_app` 为
> `app/`，`febe_separation` 为 `api/`；`app_source_dir` 指定子目录时以该子目录为
> 准），因此脚本路径相对该目录写：宿主机 `app/test1.py` → `make run dev python
> test1.py`（只有 `app/app/` 这类嵌套子目录才需要额外前缀，例如
> `make run dev python app/test1.py`）；命令带 `-` 开头的参数时用 `--` 分隔，例如
> `make run dev -- python -V`。
>
> **`make run` 的参数限制**：make 自身会先解析命令行，`run` 的透传只适用于
> "简单命令"（各参数均为不含 `-` / 引号 / 分号 / `$` 的普通词）：
> `make run dev python -V`（不带 `--`）会因 `-V` 被 make 当成自己的选项而报
> "不适用的选项"；`bash -c '...'` 的 `-c`、引号、分号同理。三种正确写法：
> 1. 简单命令 + `--` 分隔：`make run dev -- python -V`；
> 2. 变量透传：`make run ARGS='bash -lc "echo hi; python -V"'`（注意 ARG 中的
>    `$` 会被宿主机侧展开，需要容器内展开 `$` 的命令请用下一种写法）；
> 3. **`./dcrun.sh`（推荐，完整透传 argv，无上述任何限制）**：
>    `./dcrun.sh bash -lc 'echo "PWD=$(pwd)"; python -V'`。
>
> 容器默认以当前用户身份运行：Makefile 自动导出 `HOST_UID`/`HOST_GID`
> （`$(id -u)` / `$(id -g)`），避免挂载目录出现 root 属主文件。临时需要
> root 时：`make shell HOST_UID=0 HOST_GID=0`（命令行变量优先于默认值）。

## 给 AI Agent 的使用约定

安装到项目根的 `docs/DEVCONTAINER.md`（bundle 内 src 包的 `README.md`，由
install.sh 复制改名而来）包含
面向 AI 编码 Agent 的约定，核心是：**Python / Go / Node 运行环境只在容器内，
宿主机无需安装，也不要用宿主机的 `python` / `pip` / `pytest` / `npm` / `go`**。
所有命令都在项目根目录执行：

| 目的 | 推荐命令（prod+dev / dev-only） |
|------|------|
| 查看 Python 版本 | `./dcrun.sh python -V` |
| 执行 Python 脚本 | `make run dev python path/to/script.py`（等价 `docker compose run --rm dev python path/to/script.py`） |
| 交互式 shell | `make shell` |
| 运行测试 | `make test`（单个文件：`./dcrun.sh pytest -q tests/test_x.py`） |
| 静态检查 / 编译检查 | `make lint` / `make compile` |
| 启动应用 / 查看日志 | `make up` / `make logs` |
| 前端离线依赖 | `make npm-install`（target_codec 含 Node.js 时） |

- 容器把应用源码目录（`app/`；`febe_separation` 为 `api/`，`app_source_dir`
  指定子目录时以该子目录为准）挂载为 `/app`，容器内修改会直接写回宿主机；
  命令中的脚本路径相对该目录写（宿主机 `app/test1.py` → `python test1.py`）。
- 首次使用先 `make check`；离线机器不要执行 `make build` / `docker compose build`。
- 缺 Python 包时不要在宿主机 `pip install`，走「离线补装 Python 包」流程。
- 仅 prod 镜像模式（`prod-only`）没有 ruff/pytest，一次性命令用
  `docker compose run --rm app python ...`；需要测试工具时重新构建并选择
  `prod+dev` 或 `dev-only`。
- 非交互场景（Agent / CI）**推荐统一用 `./dcrun.sh <命令>`**（完整透传任意
  参数，`python -V` / `bash -c '...'` / 含引号分号的命令都可用）；
  `make run dev <命令>` 仅适合简单形式，带 `-` 参数 / 引号 / 分号时按上文
  「`make run` 的参数限制」选择写法。

## 外挂服务

- **nginx**（`nginx_mode` 启用）：web 前端统一打包出静态文件（`web/dist/`）
  托管到 nginx。
  - `nginx_service`：独立 compose 服务（`nginx:stable`），宿主机
    `http://<host>:8080` → 容器 80 端口；挂载项目根 `nginx/default.conf` 配置
    模板，`api_web` 布局另挂载 `web/dist` 到 `/usr/share/nginx/html`（静态托管），
    `/api/` 反代到 app 容器端口；app 仅对容器网络 expose 端口（nginx 反代）。
  - `nginx_binary`：nginx 经 APT 安装进镜像内，`make up` 时由 docker-run.sh
    拉起；对外固定宿主机 3000 → 容器 80（容器内 nginx 反代到应用端口）；`api_web`
    布局把 `web/dist` 挂载进 app 容器 `/usr/share/nginx/html`。
  - 两种模式的配置模板都在项目根 `nginx/default.conf`，可直接修改（修改随
    manifest 的 `nginx/` 条目同步到部署服务器）。
- **postgres**（`enable_db` 为 `postgres16`）：`postgres:16`，compose
  服务名固定为 `db`，带 `pg_isready` 健康检查，仅容器网络内可达，连接串
  `postgres://postgres:postgres@db:5432/postgres`，数据持久化在项目根
  `./volumes/pgdata` 目录（bind mount，`make down` 不删除数据）。
- **mysql**（`enable_db` 为 `mysql8.4`）：`mysql:8.4`，compose
  服务名固定为 `db`，root 密码 `mysql` 并预置 `app` 库，带 `mysqladmin ping`
  健康检查，仅容器网络内可达，连接串 `mysql://root:mysql@db:3306/app`，
  数据持久化在项目根 `./volumes/mysqldata` 目录（bind mount）。
- **mongo**（`enable_db` 为 `mongo9`）：`mongo:9`，compose 服务名
  固定为 `db`，带 `mongosh ping` 健康检查，仅容器网络内可达，连接串
  `mongodb://db:27017`，数据持久化在项目根 `./volumes/mongodata` 目录
  （bind mount）。
- 内置依赖逻辑：`enable_db` 含 DB 服务（postgres16 / mysql8.4 /
  mongo9 任一）时，app 服务自动 `depends_on` 服务名 `db` 并等待健康检查通过
  （`condition: service_healthy`），避免启动期连接被拒；nginx 不产生
  `depends_on`。
- 所有 DB 数据目录统一映射到项目根 `volumes/` 下（`./volumes/pgdata` /
  `./volumes/mysqldata` / `./volumes/mongodata`），首次 `make up` 时由
  Docker 自动创建，数据随项目根目录走（备份/迁移直接拷贝该目录）。
- 所有服务均设置 `restart: unless-stopped` 与 `pull_policy: never`，离线环境
  不会尝试拉取镜像。

## Oracle Instant Client

`enable_oracle_instantclient` 是三选一模式：`none`（默认，不安装）、
`runtime_deps_only`、`full`。

### runtime_deps_only（客户端由宿主机挂载）

- 镜像内**只安装运行依赖**（`libaio1`、`libnsl2`）+ `oracledb==2.5.1`，
  并配置环境变量：
  `ORACLE_HOME=/opt/oracle/instantclient19`、
  `LD_LIBRARY_PATH=/opt/oracle/instantclient19`、`TNS_ADMIN=/app`、
  `PATH` 追加客户端目录。
- 客户端本体不下载、不打进镜像，而是由 `docker-compose.yml` 内置只读挂载：
  `${ORACLE_CLIENT_DIR:-/opt/oracle/instantclient19}:/opt/oracle/instantclient19:ro`
  ——同一台服务器上的多个容器共用同一份客户端，镜像体积也不再包含客户端。
- 内网准备步骤：
  1. 下载 Instant Client 19 Basic 包（x64 / arm64 与服务器一致）并解压，把
     其中的 `instantclient_19_19` 目录内容放到 `/opt/oracle/instantclient19`，
     确保 `/opt/oracle/instantclient19/libclntsh.so.19.1` 直接存在；
     官方直链目录
     `https://download.oracle.com/otn_software/linux/instantclient/1919000/`
     （x64：`instantclient-basic-linux.x64-19.19.0.0.0dbru.zip`，
     arm64：`instantclient-basic-linux.arm64-19.19.0.0.0dbru.zip`）；
  2. 客户端在其它目录（例如解压后就在 `/opt/oracle/instantclient_19_19`）：
     `export ORACLE_CLIENT_DIR=/opt/oracle/instantclient_19_19` 后再
     `make up`（无需重新构建镜像），或修改项目根 `docker-compose.yml` 中的
     默认值；
  3. 验证 Thick 模式加载：
     ```bash
     docker compose run --rm app python -c "import oracledb; oracledb.init_oracle_client(); print('OCI OK')"
     ```
     输出 `OCI OK` 即成功；报 `DPI-1047` / 找不到 `libclntsh.so` 说明宿主机
     目录为空或路径不对。
- `install.sh` 安装结束与 bundle 的 `readme.html` 都会打印以上提示。
- 挂载是只读的：升级客户端只需替换宿主机目录内容，再
  `make down && make up` 重启容器。

### full（客户端完整安装进镜像）

- 参考
  [`oracle2excel` 的 Dockerfile](https://github.com/wl-xiang/oracle2excel/blob/main/Dockerfile)：
  镜像内安装 `libaio1`、`libnsl2`、`wget`、`unzip`，并在**构建期**从 Oracle
  官方公开直链下载 Instant Client 19 Basic 包（按 BuildKit `TARGETARCH`
  选择 x64 / arm64），解压到 `/opt/oracle/instantclient19`，同时校验
  `libclntsh.so.19.1` 的 ELF 架构与目标平台一致。
- 环境变量与 `runtime_deps_only` 完全一致，`oracledb==2.5.1` 同样预装。
- 客户端随镜像分发，**compose 不再挂载客户端**，内网无需准备任何 Oracle 文件；
  代价是镜像体积增大，升级客户端需要重新构建镜像。
- 验证：
  ```bash
  docker compose run --rm app python -c "import oracledb; oracledb.init_oracle_client(); print('OCI OK')"
  ```

## 前端离线开发（Node.js / npm）

`target_codec` 含 Node.js（node24 / node）时（如 `python3.13 + node24(npm+pnpm+npx)`），镜像内置
Node.js 24 + npm + 全局 pnpm + npx（node24 = npm + pnpm + npx，从官方
`node:24-bookworm-slim` 镜像复制，运行期无需联网），用于
vite / webpack / vue / react 等前端框架的离线开发。与 **Npm Download** 工作流
（仓库 `.github/workflows/npm_download.yml`）的集成方式：

1. 外网：运行 **Npm Download** 工作流，得到 `npm_packages` 产物（顶层
   `packages/`，含全部依赖的 `.tgz` 与离线安装清单）。
2. 内网：把产物中的 `packages/` 内容放到构建参数 `npm_packages_dir` 指定的目录
   （默认项目根目录 `deps/packages/`，install.sh 创建该目录与占位
   `packages.gitkeep.json`）。compose 以
   只读卷挂载到容器 `/opt/npm-packages`：
   `${NPM_PACKAGES_DIR:-./deps/packages}:/opt/npm-packages:ro`（相对值必须以
   `./` 开头——compose 把裸相对路径如 `deps/packages` 当作命名卷，导致整份
   compose 配置无效）。
3. 离线安装依赖到 `/app`（项目根目录执行，二选一）：
   ```bash
   bash build.sh        # 一键加载：检测到 deps/packages/*.tgz 即容器内离线安装
   # 或
   make npm-install
   # 等价于容器内：npm install --offline /opt/npm-packages/*.tgz
   ```
4. 开发调试（二选一）：
   - 推荐：把项目根 `docker-run.sh` 的默认命令改为 `npm run dev -- --host 0.0.0.0`，
     把 `docker/docker-compose.yml` 中 app 的 `ports` 行改为前端端口映射
     （vite `5173:5173` / webpack `8080:8080`，默认 `3000:3000`），
     `make up` 即带宿主机端口映射；源码经 `/app` 挂载，支持热更新；
   - 临时：在项目根执行
     `docker compose run --rm -p 5173:5173 dev npm run dev -- --host 0.0.0.0`
     （`make shell` 进入容器手动启动时需自行发布端口）。
- 离线包目录不在项目根时：`export NPM_PACKAGES_DIR=/data/packages`，或
  `make npm-install NPM_PACKAGES_DIR=/data/packages`（Makefile 已导出该变量，
  compose 会自动使用；相对路径值必须以 `./` 开头，否则 compose 当作命名卷）。
- `npm_packages`（`$` 分隔，如 `vite$webpack$webpack-cli$vue$react`）会在
  构建期以固定的官方源（`https://registry.npmjs.org`）全局安装，内网容器内
  可直接使用这些 CLI（如 `vite --version`）；`make check` 会检查离线包目录
  是否存在 `.tgz`。
- `make npm-install` 需要 dev 镜像（`image_mode=prod+dev` 或
  `dev-only`），与 `make shell` 一致。

## 前端框架预装（css_framework_install）

构建参数 `css_framework_install` 用单个下拉同时选择前端框架与安装方式，版本
固定拉取最新版（构建期从 npm registry 解析具体版本号）：

### Bootstrap

- **`bootstrap_pack_in_artifact`（离线优先）**：构建期从 npm 源下载
  `bootstrap-<version>.tgz`，随 Artifact 一起分发；`install.sh` 安装时自动解压
  到前端源码目录 `<项目根>/web/vendor/bootstrap-<version>/`（single 布局为
  `app/vendor/`），模板中直接引用其 `dist/` 下的 css/js
  静态资源即可。vendor 目录已存在时安装终止（避免覆盖）。
- **`bootstrap_install_via_npm`**：构建期在镜像内
  `npm install -g bootstrap@latest`（需要 target_codec 含 Node.js：node24 / node，缺失时构建前
  校验报错）。容器内静态资源位于
  `/usr/local/lib/node_modules/bootstrap/dist/`，用 `npm ls -g bootstrap`
  查看版本。

### Tailwind CSS

- **`tailwind_pack_in_artifact`（离线优先）**：构建期从 npm 源下载
  `tailwindcss-browser-<version>.tgz`（Tailwind 官方浏览器端运行时
  `@tailwindcss/browser`，`dist/index.global.js` 单文件自包含），随 Artifact
  一起分发；`install.sh` 安装时自动解压到
  `<项目根>/web/vendor/tailwindcss-browser-<version>/`（single 布局为
  `app/vendor/`）。模板中以静态目录 URL
  引用该 JS（路径按应用静态目录调整），即可在浏览器端编译 Tailwind 类名，
  **无需 Node 构建步骤**：

  ```html
  <script src="/static/vendor/tailwindcss-browser-<version>/dist/index.global.js"></script>
  ```

- **`tailwind_install_via_npm`**：构建期在镜像内
  `npm install -g tailwindcss@latest @tailwindcss/cli@latest`（两者按同一版本号
  发布；需要 target_codec 含 Node.js：node24 / node）。容器内
  `tailwindcss --version` 查看版本，离线构建示例：

  ```bash
  # 入口 input.css 需含 @import "tailwindcss";
  tailwindcss -i ./src/input.css -o ./src/output.css --minify
  ```

  CLI 扫描模板中的类名按需生成 CSS，产物放到应用静态目录即可。

### 通用说明

- **`none`（默认）**：不安装任何前端框架。
- `*_pack_in_artifact` 模式 vendor 目录已存在时安装终止（避免覆盖）；升级版本
  重新构建即可（自动拉取最新版），替换 vendor 目录。
- `*_install_via_npm` 模式需要 target_codec 含 Node.js（node24 / node；不再自动补装 Node.js 24
  + npm 镜像层，缺失时构建前校验报错）。

## Vue 前端技术栈（enable_fe_framework）

`enable_fe_framework=vue` 会**自动启用 Node.js 24**（npm + pnpm + npx），并把
**`source_layout` 联动为 `febe_separation`**（前端代码按约定固定放 `web/`，
后端在 `api/`），同时在 **dev 镜像**中预装完整的 Vue 3 + TypeScript + Vite Plus
技术栈；prod 镜像只保留后端依赖，前端静态产物 `dist/` 由 nginx 托管。

- **Node 自动启用**：即使 `target_codec` 不含 `node24`，选择 `vue` 也会安装
  Node 24；由 Vue 自动带出的 Node 只装进 dev 镜像（`target_codec` 显式含
  `node24` 时保持既有行为：prod/dev 都带 Node）。
- **布局联动**：无论 `source_layout` 传什么，`vue` 一律按 `febe_separation`
  生效——后端源码在 `api/`、前端在 `web/`，源码根目录不出现散落的前端目录。
- **dev 镜像必建**：`image_mode=prod-only` 时会自动补建 dev 镜像，因此
  `make vue-init` / `vue-dev` / `vue-build` 始终可用。
- **依赖落地**：构建期在 dev 镜像内生成 `/opt/vue-template` 并执行
  `pnpm install`，`node_modules` 一并固化，运行期完全离线。
- **初始化**：`make vue-init` 把模板复制到前端目录 `web/`（已存在
  `package.json` 时跳过）。
- **常用命令**：
  ```bash
  make vue-init     # 初始化模板（含 node_modules）
  make vue-dev      # vp dev --host 0.0.0.0（宿主机 5173）
  make vue-check    # vp check（格式化 + lint + 类型检查）
  make vue-test     # vp test（Vitest）
  make vue-e2e      # Playwright E2E（chromium 已内置）
  make vue-build    # vp build，产物输出到 <前端目录>/dist
  make vue-inline   # 单文件构建：JS/CSS/图标全部内联为一个 HTML（双击即用）
  ```
- **单文件发布**：`make vue-inline` 使用 `vite-plugin-singlefile` 把构建产物
  （JS / CSS / 图片 / 图标）全部内联成一个 HTML，默认输出
  `web/single-file.html`；用 `INLINE_OUT=prompt-manager.html` 指定产物名。
  产物无 CDN、无网络依赖，双击即可打开；日常开发仍是正常的多文件组件工程。
- **技术栈**：Vue 3、TypeScript、Vue Router 4、Pinia + persistedstate、Axios、
  VueUse、Element Plus、Lucide（`lucide-vue-next`）、`motion-v`、Tailwind CSS v4、
  Reka UI + shadcn-vue、`vue-draggable-plus`、TipTap；工具链 Vite Plus
  （Rolldown / Oxlint / Oxfmt / Vitest / Vite Task）、`vue-tsc`、
  `@vue/test-utils`、Stylelint、Commitlint、Playwright（chromium 下载到
  `/opt/ms-playwright`）、`rollup-plugin-visualizer`。
- **Playwright 共存**：JS 版 `@playwright/test`（前端 E2E）与 pip 版
  `playwright`（后端浏览器自动化）版本对齐安装，chromium 共用
  `/opt/ms-playwright` 的同一 revision，只下载一次。`enable_playwright`
  开启时 `playwright` 命令为 JS 版 CLI，pip 版 CLI 为 `playwright-py`
  （如 `playwright-py codegen`）；项目内测试统一走 `pnpm exec playwright`。
- **静态托管**：前端产物在 `web/dist`（`vue` 联动 `febe_separation` 布局），
  启用 nginx 时由 nginx 托管。
- **编辑器**：模板自带 `.vscode/extensions.json`（推荐 `oxc.oxc-vscode`）与
  `.vscode/settings.json`（默认 formatter 为 Oxc）。
- **环境变量**：仅 `VITE_` 前缀暴露给客户端（模板提供 `.env.example`）。
- **忽略规则**：生成的根 `.gitignore` / `.dockerignore` 会按 `web/` 自动追加
  `node_modules/`、`dist/`、`dist-inline/`、`.vite/`、`coverage/`、`playwright-report/`、
  `test-results/`、`*.tsbuildinfo` 与本地 `.env.local` 等；Vue 模板骨架放在
  `docker/vue-template/`（不占用源码根目录），该目录本身不整体忽略（随同步
  清单分发，供联网重建镜像 `COPY`），其中预装的 `node_modules/` 由通用规则排除。
- **pnpm 兼容**：pnpm 11+ 默认拒绝未放行的依赖构建脚本
  （`ERR_PNPM_IGNORED_BUILDS`）。模板在 `pnpm-workspace.yaml` 中用
  `allowBuilds` 放行 `@parcel/watcher`，并把 Vite+ 的 `vite` / `vitest`
  版本写入同一文件的 `overrides`（pnpm 12 起不再读取 `package.json` 的
  `pnpm` 字段）。Vite+ 环境托管通过 `VP_NODE_MANAGER=no` / `VP_PM_MANAGER=no`
  关闭，运行期不联网下载 Node。

## React 前端技术栈（enable_fe_framework）

`enable_fe_framework=react` 与 `vue` 的启用方式、布局联动完全一致（自动启用
Node.js 24、`source_layout` 联动 `febe_separation`、只在 dev 镜像预装、prod
只保留后端依赖、`image_mode=prod-only` 时自动补建 dev 镜像），区别在预装的
技术栈与 Makefile 目标前缀（`make react-*`）：

- **初始化**：`make react-init` 把模板复制到前端目录 `web/`（已存在
  `package.json` 时跳过）。
- **常用命令**：
  ```bash
  make react-init     # 初始化模板（含 node_modules）
  make react-dev      # vp dev --host 0.0.0.0（宿主机 5173）
  make react-check    # vp check（格式化 + lint + 类型检查）
  make react-test     # vp test（Vitest）
  make react-e2e      # Playwright E2E（chromium 已内置）
  make react-build    # vp build，产物输出到 <前端目录>/dist
  make react-inline   # 单文件构建：JS/CSS/图标全部内联为一个 HTML（双击即用）
  ```
- **单文件发布**：`make react-inline` 使用 `vite-plugin-singlefile` 把 JS / CSS /
  图片 / 图标全部内联成一个 HTML，默认输出 `web/single-file.html`（
  `INLINE_OUT=prompt-manager.html` 可指定产物名），无 CDN、无网络依赖，双击即用。
- **技术栈**：React 19、TypeScript、React Router 7（数据路由）、Zustand
  （persist / immer / devtools）、TanStack Query、Axios、React Use、
  shadcn/ui（`components.json` 中 `style: base-nova`，底座 Base UI）+
  CVA + clsx + tailwind-merge、Tailwind CSS v4、Lucide（`lucide-react`）、
  Motion（`motion/react`）、react-resizable-panels、dnd-kit、
  react-hook-form + zod + @hookform/resolvers、TipTap；工具链 Vite Plus
  （Rolldown / Oxlint / Oxfmt / Vitest / Vite Task）、`@types/react` /
  `@types/react-dom`、`@testing-library/react` + `@testing-library/jest-dom`、
  Stylelint、Commitlint、Playwright（chromium 下载到 `/opt/ms-playwright`）、
  `rollup-plugin-visualizer`。
- **类型检查**：由 `vp check` 承担（tsgolint + Oxlint + Oxfmt），无需
  `vue-tsc` 类独立类型检查工具。
- **布局/忽略规则/Playwright 共存**：与 Vue 相同；模板骨架放在
  `docker/react-template/`，根 `.gitignore` / `.dockerignore` 按 `web/`
  自动追加依赖与构建产物规则。

## 设计说明

### install.sh 与 compose 模板（.tpl）

- src 包内的 compose 文件名为 `docker-compose.yml.tpl`：`.tpl` 后缀保证它
  不会被 docker compose 自动发现，也不会被 `-f` 误用。compose 多文件合并对
  `ports` 等列表只做**并集**（无法通过 override 移除），`*.override.yaml`
  自动合并也会产生同样的问题——隔离后，devcontainer 的 compose 与应用根目录
  下用户自己的 compose 配置互不影响。
- `install.sh <项目根目录>`（推荐在项目根目录 `downloads/` 中以 `bash install.sh ../`
  调用）把 src 包解压到临时目录（安装后清理，项目内不留副本），并把模板**原样复制**
  到项目根目录为 `docker-compose.yml`（仅去掉 `.tpl` 后缀，不做渲染）。
  模板中的两个环境变量以 compose 的 `:-` 默认值语法书写、运行时解析：
  `${SRC_ROOT:-./app/}`（api_web 布局为 `${SRC_ROOT:-./api/}`）应用根目录
  （默认 = docker-compose.yml 所在项目根目录下的应用源码子目录，挂载为容器
  `/app`）、`${SRC_ROOT_NAME:-app}` compose 项目名后缀
  （项目名 = `<image_prefix>-<SRC_ROOT_NAME>`，避免多应用冲突）。需要时可在
  运行 compose 前设置环境变量覆盖（如 `SRC_ROOT=/data/other`）。
- 项目根目录的 `docker-compose.yml` 是用户可改的副本，`.tpl` 保持原样；
  `docker-compose.yml` 已存在时 install.sh 报错退出，不会覆盖。
- 应用源码目录缺少入口文件时，install.sh 按 target_codec 放置占位
  入口（预装 Python 放占位 `main.py`、预装 Golang 放占位 `main.go`，均不覆盖
  已有文件），保证 `make up` 开箱即用（否则预置入口立即退出，配合
  `restart: unless-stopped` 会无限重启）。

### 根目录操作文件（两个 Dockerfile 各司其职）

- install.sh 把 `Makefile` / `build.sh` / `Dockerfile`（联网重建版）/
  `Dockerfile.addon`（离线补装版）/ `requirements.txt` / `docker-run.sh`
  安装到**项目根目录**：所有 make / build.sh 命令都在项目根目录执行，无需
  cd 进子目录。这些脚本的全部路径按**执行时的工作目录（pwd）解析**。
- 根目录 `Dockerfile` 是联网重建版（compose 的 `build.dockerfile` 指向它，
  `make build` 需外网，COPY 项目根 `requirements.txt`）；根目录
  `Dockerfile.addon` 是离线补装版，由 build.sh 以 `-f Dockerfile.addon`
  引用——二者并存于项目根、各司其职、互不覆盖。
- `.dockerignore` / `.gitignore` 安装到项目根目录（已存在时仅追加缺失
  条目）：`/downloads/`（bundle 产物）、`.addon-build/`（补装构建临时目录）等不进入
  docker 构建上下文；`.gitignore` 对 `deps/` 只保留两个 gitkeep 占位文件
  （`deps/wheels/requirements.gitkeep.txt` 与
  `deps/packages/packages.gitkeep.json`），其余 wheel / Npm Download 产物等
  大文件一律不入库。`.dockerignore` 仍整体排除 `deps/`（wheel 构建时已装进
  镜像，不落层、不进入运行容器，无需随上下文分发）。
- install.sh 还会创建 `<项目根>/deps/wheels/requirements.gitkeep.txt` 离线安装头
  （`--no-index --find-links=./`）：pip 对 requirements 文件内的相对
  `--find-links` 按**该文件所在目录**解析，因此把 wheel 放进 `deps/wheels/` 后，
  在任意目录执行 `pip install -r deps/wheels/requirements.gitkeep.txt <包名>` 都能离线
  安装。Dockerfile.addon 安装时只有该文件含真实包名才按清单装，否则装目录
  下全部 `*.whl`——空清单不会静默装个寂寞。同时创建 `<项目根>/deps/packages/`
  与占位 `packages.gitkeep.json`：Npm Download Action 产物的 `packages/` 内容放到该
  目录后，`bash build.sh` 可一键离线加载前端依赖。

### 容器用户（root 污染防护）

- compose 中 app/dev 服务均设置 `user: "${HOST_UID:-0}:${HOST_GID:-0}"`。
  Makefile 自动导出 `HOST_UID=$(id -u)` / `HOST_GID=$(id -g)`，容器默认以
  当前用户身份运行——否则 ruff（`.ruff_cache`）、pytest（`.pytest_cache`）、
  compileall（`__pycache__`）及应用写入的文件都会变成 root 属主，普通用户
  无法删除。
- 需要 root（容器内 `pip install` 到系统目录）时：
  `make shell HOST_UID=0 HOST_GID=0`。
- 已知无害副作用：非 root UID 在容器内没有 passwd 条目，bash 提示
  `I have no name!`；容器端口小于 1024 时非 root 无法绑定低端口（默认应用端口
  3000，nginx_binary 模式的 80 由镜像内 nginx 以 root 启动）。

### glibc 语义

- 基础镜像按 target_codec 固定为 `python:3.13-slim-bookworm`、
  `golang:<1.20/1.26>-slim-bookworm` 或 `debian:bookworm-slim`（none / node），
  均为 slim-bookworm（glibc 2.36），保证任何 manylinux ≤ 2.34 标签的 wheel 都可运行。
- `glibc_version` 固定为 `2.28`（不再作为输入）：仅控制 **pip download 阶段
  选用的 manylinux 标签**，下载时会请求该 glibc 及其以下的所有 manylinux 标签
  （含 manylinux2014 别名），即「兼容目标 glibc」的 wheel 集合。
- 之所以传多个 `--platform`：pip（>= 25）对显式 `--platform` 不再做低版本 glibc
  标签展开，只传 `manylinux_2_28` 会漏掉仅带 `manylinux_2_17/manylinux2014`
  复合标签的 wheel（如 ruff）。

### prod / dev 镜像

- 单个 `Dockerfile` 多阶段构建：`prod` 只含运行时；`dev` 阶段 `FROM prod`
  追加 git/curl/vim/make 与 ruff/pytest/pytest-cov（wheel 在构建阶段随
  `wheels/` 离线安装）。
- 镜像命名：prod 为 `<前缀>:<TAG>`，dev 为 `<前缀>-dev:<TAG>`。如
  `devcontainer:latest` / `devcontainer-dev:latest`（`image_tag=latest`，默认，
  每次构建覆盖）或 `devcontainer:20260101-120000` /
  `devcontainer-dev:20260101-120000`（`image_tag=timestamp`）。
- 镜像瘦身：基础镜像固定 slim-bookworm；apt 安装后同层执行 `apt-get clean` 并
  清理 lists/archives；pip 统一使用 `--no-compile`（不生成 `.pyc`，配合
  `PYTHONDONTWRITEBYTECODE=1`）；Node.js 只复制 node/npm 并删除 npm 自带文档；
  Oracle `full` 模式的 `wget`/`unzip` 只用于构建期下载，安装、解压与
  `apt-get purge --auto-remove` 在同一层完成，不残留在运行时镜像中。
- 启动方式由镜像 ENTRYPOINT（docker-run.sh）承载：镜像构建时 COPY
  `docker-run.sh` 并设为 `ENTRYPOINT ["/usr/local/bin/docker-run.sh"]`，脚本
  默认 `cd /app` 后运行预置入口（预装 Python 时 `python main.py`、纯 golang
  时 `go run main.go`、none / node 时 `tail -f /dev/null` 保持常驻），带参数
  调用时透传执行；compose 的 app 服务写
  `command: []`（不向 ENTRYPOINT 追加参数），并把项目根的 `docker-run.sh`
  只读挂载到镜像内同一路径覆盖副本。直接改项目根的 docker-run.sh 即可自定义
  启动方式，无需重建镜像；`docker compose run --rm app <命令>` 不受影响
  （docker-run.sh 会透传 exec 该命令），`make shell` 通过 dev 镜像的
  `CMD ["bash"]` 进入交互终端，互不干扰。
- `image_mode=dev-only` 时不再生成两个镜像：Dockerfile 只有单阶段 `dev`，
  compose 的 app 服务直接引用该 dev 镜像，启动方式同样由镜像 ENTRYPOINT
  （docker-run.sh）承载（镜像 `CMD ["bash"]` 供 `make shell` 使用），`make up` 与
  `make shell/lint/test` 共用同一个镜像；镜像归档中也只保存这一个镜像。
- `wheels/` 仅在云端构建时经 BuildKit bind mount 参与安装，不复制进任何镜像层
  （构建上下文中的 `wheels/` 不会进入发布包，运行容器内也没有 wheels）；
  内网补装新包走 `build.sh`（见「离线补装 Python 包」）。

### 依赖下载

- 复用 `pip download --only-binary=:all:` 快速失败策略：无 wheel 的源码包
  会直接报错，此时请改用 `custom_install_cmd` 预编译，或反馈调整参数。
- dev 工具（ruff/pytest/pytest-cov）的 wheel 会在构建 dev 镜像时一并下载。
- **业务依赖必须在 `pip_packages` 中显式列出**（构建端拿不到业务代码，无法
  自动解析业务 `requirements.txt`）。漏装会在离线运行时表现为
  `ModuleNotFoundError`；此时可用 `build.sh` 离线补装（见「离线补装
  Python 包」），或临时把 wheel 放入项目根 `deps/wheels/` 后在容器内
  `pip install -r deps/wheels/requirements.gitkeep.txt <pkg>`（仅当前容器生效，
  重建容器即失效）。

## FAQ

**Q: 为什么内网 `make up` 报错找不到镜像 / 尝试联网构建？**
先执行 `docker load -i devcontainer-docker-images_<架构>_<时间戳>.tgz` 导入镜像，再在
所在的项目根目录执行 `make check` 确认所有镜像存在；`make up` 使用
`--no-build`，compose 中也设置了 `pull_policy: never`，不会联网。若仍失败，
说明镜像 TAG 与 compose 中不一致，请确认使用同一次构建的镜像归档与 src。

**Q: `docker load` 成功但容器起不来，日志报 `exec format error`？**
构建平台与服务器 CPU 架构不一致（例如构建时选了 `linux-arm64`，服务器是 x86）。
用 `uname -m` / `docker version` 确认后，按服务器架构重新构建。

**Q: 传输后 `docker load` 报 `unexpected EOF` / 校验不符？**
镜像归档通常几百 MB 到 1 GB+，传输中断很常见。对比 Summary 中的 SHA256：
`sha256sum devcontainer-docker-images_<架构>_<时间戳>.tgz`，不一致就重新传输。

**Q: `docker load` 磁盘空间不足？**
导入过程需要约 2 倍镜像体积的临时空间（`docker info` 查看 Docker Root Dir 所在分区）。

**Q: 业务项目里会被放进哪些 devcontainer 文件？**
项目根目录：`Makefile`、`Dockerfile`（联网重建版）、`Dockerfile.addon`
（离线补装版）、`requirements.txt`、`build.sh`、`docker-run.sh`、
`devcontainer.json`（workflow 输入参数快照）、
`.dockerignore`、`.gitignore`（后两者已存在时只追加条目）、`docker-compose.yml`
（install.sh 从模板复制而来）、`.env.example`（docker-compose.yml 运行时变量
模板，仅缺失时安装）、`scripts/`（同步清单 `manifest.txt` 与部署辅助脚本
`push-bundle.sh` / `apply-bundle.sh` / `rollback-bundle.sh` / `clean-images.sh`
及 `scripts/.env.example`；同名冲突时安装报错退出，不会覆盖）、
`deps/wheels/requirements.gitkeep.txt`（离线安装头，缺失时才创建）、
`deps/packages/packages.gitkeep.json`（占位；Npm Download 产物放这里）、
`docs/DEVCONTAINER.md`（快速上手说明）与 `docs/.gitkeep`，nginx_mode 启用时
另有 `nginx/default.conf` 配置模板；应用源码目录 `app/`（api_web 布局为
`api/` + `web/`）按 target_codec 放置占位入口（预装 Python 放占位
`main.py`、预装 Golang 放占位 `main.go`；api_web 布局 web/ 另有占位
`index.html`）。其余业务文件一律不动（如项目已有自己的 devcontainer.json /
scripts/manifest.md 等同名文件会报错终止——请先移走或合并）。

**Q: 如何重新安装 / 更新到新构建的版本？**
删除旧的 `<应用根>/docker-compose.yml`，以及
上次安装到根目录的 `Makefile` / `Dockerfile` / `Dockerfile.addon` /
`requirements.txt` / `build.sh` / `docker-run.sh` / `devcontainer.json` /
`docs/DEVCONTAINER.md` / `nginx/default.conf` / `scripts/` 下的同名脚本
（注意保留你手工修改过的配置与 `scripts/manifest.txt` 自定义条目），再用新的
`install.sh` + src tgz 重新安装（downloads/ 内 `bash install.sh ../`）。
`install.sh` 遇到已存在的 compose 文件或根目录同名文件会直接报错，
避免新旧版本混装或覆盖你的配置。

**Q: `make up` 后容器一直重启（Restarting）？**
`python: can't open file '/app/main.py'` 类错误说明预置入口指向的入口文件不存在：
确认项目根目录（或 `app_source_dir` 指定的子目录）下有对应入口文件，或修改
项目根目录 `docker-run.sh` 的默认命令（启动方式由镜像 ENTRYPOINT 承载，改根
目录脚本即可，无需重建镜像）。注意镜像 TAG 必须与本次导入
的镜像归档一致（先 `make check` 自检）。

**Q: 挂载目录里出现 root 属主文件 / 宿主机无法修改？**
默认不会：Makefile 自动导出 `HOST_UID`/`HOST_GID`（当前用户），容器以你的
身份运行。若你曾用 `HOST_UID=0` 运行产生了 root 文件，用
`sudo rm -rf <路径>` 清理，或 `sudo chown -R $(id -u):$(id -g) <路径>` 改回
属主。容器内需要 root 时：`make shell HOST_UID=0 HOST_GID=0`。

**Q: SELinux Enforcing 主机上容器读不到 `/app`？**
生成的 `docker/docker-compose.yml` 已在 app/dev 挂载行附近写好注释：在
`volumes` 的应用源码挂载路径末尾追加 `:z` 即可（如 `../app/:/app:z` /
`../api/:/app:z`）；这是宿主机安全策略层面的调整，无需重新构建镜像。

**Q: `make push` 报 Python 版本错误 / 缺少 paramiko，或宿主机根本没有 Python？**
`push-bundle.sh` 启动前会主动检查 Python 3.8+ 与 paramiko，并给出修复提示；
如果不想折腾宿主机环境，构建时勾选 `enable_sync_tool`，导入镜像后用
`make v-push ARGS="-y"` 在 `v-push` 容器内执行（一次性 `--rm`，宿主机只需
Docker）。重装/更新 devcontainer 时，本机已存在的固定镜像
`devcontainer-vpush:py311` 会被 install.sh 跳过导入（只跳过它，其他镜像照常导入）。
远端账户配置见 `scripts/.env`（`SYNC_REMOTE_USER` / `SYNC_REMOTE_PASSWORD` /
`SYNC_REMOTE_PATH`；用户名 + 密码与 sshkey 两种方式都支持）。

**Q: 应用起来了但宿主机访问不到？**
应用端口固定为 `3000:3000`（nginx_binary 模式为宿主机 3000 → 容器 80），并确认
应用监听 `0.0.0.0` 而不是 `127.0.0.1`。需要换端口时直接编辑
`docker/docker-compose.yml` 中 app 服务的 `ports` 行。启用 nginx_service 时
宿主机访问 `:8080`，由 nginx 反代到 app 的容器端口。

**Q: 跨架构构建（amd64 Runner 构建 arm64 镜像）很慢？**
不会出现：`platform=linux-arm64` 时工作流自动切换到 ARM 原生 Runner
（`ubuntu-24.04-arm`），docker build 全程原生执行，无需 QEMU 模拟。
公共仓库该 Runner 免费；私有仓库按分钟计费（2026-01 起可用）。若你把
`runs-on` 改回 x86 Runner 又要构建 arm64，需自行恢复
`docker/setup-qemu-action` 步骤（模拟执行速度约为原生 1/5~1/10）。

**Q: 某个 pip 包下载失败（No matching distribution）？**
多为该包无目标平台的 wheel（只有 sdist）。改用 `custom_install_cmd` 预编译，
或换用 `platform` 组合。

**Q: 离线运行时报 `ModuleNotFoundError`，缺的包怎么补？**
两步：联网机器用 `scripts/pip/pip_download.py` 下载该包 wheel 拷到
`<应用根目录>/wheels/`，内网在项目根目录执行 `bash build.sh`
生成 addon 镜像并按提示切换 compose。详见「离线补装 Python 包」。

**Q: 如何使用私有 PyPI？**
第一版未内置私有源选项。可 Fork 后在 `scripts/devcontainer-builder/lib/params.py`
的 `PIP_MIRRORS` 中增加条目（含认证 URL），或经镜像反代公开化。

**Q: 镜像归档体积偏大？**
镜像归档含 prod+dev（或仅 dev）+外挂服务镜像，几百 MB 到 1GB+ 属正常。已内置的
瘦身措施：slim-bookworm 基础镜像、apt 同层清理、pip `--no-compile`、Node 文档
清理、Oracle `full` 模式构建工具同层 purge。进一步压缩可选：
`image_mode=prod-only`（少一个 dev 镜像）、`image_mode=dev-only`（只保留一个镜像）、
Oracle 用 `runtime_deps_only`（客户端不进镜像）、不启用 node24/Oracle 等可选组件；
dev 镜像与 prod 镜像共享层，归档中公共层只存一份。Summary 中记录了每次产物大小
作为基线。

**Q: 镜像里没有 Oracle Instant Client，容器报 `DPI-1047`？**
`runtime_deps_only` 模式按设计不把客户端放进镜像：确认宿主机已把 Instant
Client 19 解压到 `/opt/oracle/instantclient19`（或设置 `ORACLE_CLIENT_DIR` 指向
实际目录），并确认 `libclntsh.so.19.1` 存在、架构与服务器一致。
`docker compose config` 可查看实际挂载路径。若不想在宿主机准备客户端，构建时
改选 `full` 模式，客户端会直接打进镜像。验证命令见「Oracle Instant Client」一节。

**Q: 前端项目怎么离线 `npm install` / 启动 vite / webpack？**
构建时让 `target_codec` 含 Node.js（`node24` 或 `node`，如
`python3.13 + node24(npm+pnpm+npx)`），
把 Npm Download 产物 `packages/` 内容放到项目根
`deps/packages/`（或 `npm_packages_dir` 指定的目录），在项目根执行
`bash build.sh`（一键离线加载）或 `make npm-install`
（等价于 `npm install --offline /opt/npm-packages/*.tgz`），再 `make shell` 后
`npm run dev -- --host 0.0.0.0`。镜像内已内置 Node.js/npm/pnpm，无需联网。

**Q: 内网 Docker / Compose 版本较老？**
建议 Docker >= 20.10（23+ 更稳妥，兼容 containerd image store 导出的归档）、
compose v2。生成的 compose 使用 `profiles`、`depends_on` 的 `condition`、
`pull_policy`（均需 compose v2）。若不支持，`make up` 仍可用（dev 服务会被忽略），
但 `make shell/lint/test` 需升级 compose 或改用
`docker run -it --rm -v $PWD:/app -w /app <dev镜像> bash`。
