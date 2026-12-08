# devcontainer-builder

离线开发环境镜像构建工具：解析参数 → 渲染模板 → pip download →
docker 构建 → 打包 → Summary。由 `.github/workflows/build-devcontainer.yml`
调用，也可本地运行。内网使用手册见 `docs/offline-devcontainer.md`。

## 目录结构

```
scripts/devcontainer-builder/
├── main.py                  # 总入口：编排以下各模块
├── lib/
│   ├── params.py            # 输入解析、规范化、校验、glibc→manylinux 映射
│   ├── render.py            # 模板渲染与子模板拼接（compose 服务/dev 阶段等）
│   ├── pip.py               # pip download → wheels/（多平台标签展开）
│   ├── docker.py            # buildx 构建、外挂镜像 pull、docker save 直出 gzip
│   ├── package.py           # src tgz 打包
│   └── summary.py           # GITHUB_STEP_SUMMARY / GITHUB_OUTPUT
├── scripts/                 # 随 src 产物分发的部署辅助脚本（安装到项目根 scripts/）
│   ├── push-bundle.sh       # 本地按 scripts/manifest.txt 清单打包 bundle 并 SFTP
│   │                        #  上传（make push）
│   ├── apply-bundle.sh      # 部署服务器按清单应用 bundle（条目备份到
│   │                        #  bundles/backups/，make apply）
│   ├── rollback-bundle.sh   # 部署服务器从 bundles/backups/ 回滚（make rollback）
│   ├── clean-images.sh      # 清除项目根 compose 声明的镜像（make clean，按
│   │                        #  脚本目录上一级解析 docker-compose.yml）
│   └── .env.example         # push-bundle.sh 的 SYNC_REMOTE_* 变量模板
└── templates/
    ├── Dockerfile.prod.tmpl       # prod 阶段（基础镜像 + APT/自定义命令/Oracle + 离线 pip install）
    ├── Dockerfile.dev.tmpl        # dev 阶段（FROM prod + 开发工具）
    ├── Dockerfile.devonly.tmpl    # 仅 dev 镜像模式的单阶段 Dockerfile
    ├── Dockerfile.oracle.tmpl     # Oracle runtime_deps_only 块：运行依赖/环境变量（客户端由 compose 挂载）
    ├── Dockerfile.oracle.full.tmpl # Oracle full 块：运行依赖 + 官方 Basic 包下载解压 + 环境变量
    ├── Dockerfile.node.tmpl       # Node.js/npm 块（从官方 node 镜像复制，target_codec 含 node24 时插入）
    ├── Dockerfile.vue.tmpl        # Vue 3 + TypeScript + Vite Plus 块（仅 dev 阶段；全局 CLI + /opt/vue-template）
    ├── Dockerfile.react.tmpl      # React 19 + TypeScript + Vite Plus 块（仅 dev 阶段；全局 CLI + /opt/react-template）
    ├── vue/                       # Vue 启动模板（package.json/pnpm-workspace.yaml/.vscode/vite.config/src 等；
    │                              #   构建期复制为 docker/vue-template/，在 dev 镜像内 pnpm install；
    │                              #   仅作联网重建镜像的 COPY 源，不在源码根目录出现）
    ├── react/                     # React 启动模板（package.json/components.json/vite.config/src 等；
    │                              #   构建期复制为 docker/react-template/，在 dev 镜像内 pnpm install）
    ├── compose.base.tmpl          # compose 模板骨架（app 服务 + 占位块；输出为 .tpl）
    ├── compose.service.nginx.tmpl # nginx 服务子模板
    ├── compose.service.postgres.tmpl # postgres 服务子模板（服务名固定 db，含健康检查）
    ├── compose.service.mysql.tmpl    # mysql 服务子模板（服务名固定 db，含 mysqladmin ping 健康检查）
    ├── compose.service.mongo.tmpl    # mongo 服务子模板（服务名固定 db，含 mongosh ping 健康检查）
    ├── nginx.conf.tmpl            # nginx 配置模板（nginx_mode 启用时；service 模式
    │                              #  由独立 nginx 服务挂载，binary 模式由容器内 nginx 加载）
    ├── Makefile.tmpl              # make 目标（安装到项目根，路径按 pwd 解析）
    ├── requirements.txt.tmpl      # pip 包清单（含预装组件）
    ├── main.py.tmpl               # 占位入口（预装 Python 时随包分发；install.sh 在应用源码
    │                              #  目录 app/（febe_separation 为 api/）无 main.py 时复制）
    ├── main.go.tmpl               # 占位入口（预装 Golang 时随包分发；install.sh 在
    │                              #  app/（febe_separation 为 api/）无 main.go 时复制）
    ├── docker-run.sh.tmpl         # 容器默认启动脚本（镜像 ENTRYPOINT：cd /app 后运行预置入口
    │                              #  python main.py / go run main.go；install.sh 安装到 docker/，
    │                              #  compose 只读挂载覆盖镜像内副本，改脚本即改启动方式）
    ├── install.sh.tmpl            # 安装脚本（Makefile/AGENTS.md/devcontainer.json 到项目根；
    │                              #  docker-compose.yml/Dockerfile*/build.sh/docker-run.sh/
    │                              #  init-deps.sh/.env.example 到 docker/；requirements.txt 到
    │                              #  应用源码目录；scripts/ 部署辅助脚本、docs/DEVCONTAINER.md、
    │                              #  nginx/ 配置模板、合并忽略文件）
    ├── env.example.tmpl           # docker/.env.example（docker-compose.yml 运行时变量模板）
    ├── manifest.txt.tmpl          # scripts/manifest.txt 同步清单模板（按 source_layout/
    │                              #  nginx_mode 渲染默认条目）
    ├── index.html.tmpl            # web/ 占位静态页（仅 febe_separation 布局）
    ├── package.json.tmpl          # 前端工程占位（febe_separation 放 web/，single_app 放 app/；
    │                              #  预装 Node 时分发）
    ├── init-deps.sh.tmpl          # docker/init-deps.sh：按需生成 docker/deps/ 离线依赖目录
    │                              #  （deps 不再默认安装）
    ├── AGENTS.md.tmpl             # 项目根 AGENTS.md：AI Agent 使用约定（完全离线开发）
    ├── clean.sh.tmpl              # bundle 清理脚本（zip 顶层与 install.sh 同级分发，不装入项目：
    │                              #  动态检测 compose（docker compose 优先，docker-compose 兜底）后
    │                              #  compose down + 按 images.txt 删容器/镜像）
    ├── check.sh.tmpl              # bundle 自检脚本（zip 顶层与 install.sh 同级分发，不装入项目：
    │                              #  按 images.txt 逐镜像检查本机导入情况，全部导入 exit 0）
    ├── images.txt.tmpl            # 镜像清单（clean.sh 清理 / check.sh 自检用，zip 顶层分发）
    ├── Dockerfile.addon.tmpl      # 离线补装：基于现有镜像生成 addon 阶段（wheels 进 /tmp 同层删；
    │                              #  install.sh 安装到 docker/Dockerfile.addon）
    ├── build.sh.tmpl              # 离线补装入口（安装到 docker/，docker build docker/Dockerfile.addon）
    ├── dockerignore.tmpl          # 项目根 .dockerignore（安装/合并；构建上下文排除 downloads/
    │                              #  docker/deps/ 等；保留在项目根：context 是项目根）
    ├── gitignore.tmpl             # 项目根 .gitignore（安装/合并；忽略离线产物与补装缓存，
    │                              #  docker/deps/ 整体不入库）
    ├── readme.html.tmpl           # bundle 安装说明（HTML，放进 Artifact zip，引导 downloads/ 解压 + install.sh ../，含 --load 用法与 AI Agent 约定）
    └── README.src.tmpl            # src 产物内的快速上手说明（install.sh 安装为 docs/DEVCONTAINER.md）
```

## 环境变量（workflow 会把 inputs 展开映射为这些变量）

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `PLATFORM` | `linux-arm64` | `linux-amd64` / `linux-arm64` |
| `TARGET_CODEC` | `python3.13` | 预装语言环境（10 个选项：`python3.13` / `golang1.26` / `python3.13 + golang1.26` 及各自的 `+ node24(npm+pnpm+npx)` 变体，另加 `none` / `node` / `golang1.20` / `python3.13 + golang1.20`；node24 = npm + 全局 pnpm + npx，`node` = 仅 Node.js 24，`none` = 不预装语言运行时。Python 固定 3.13、Node 固定 24，Go 由选项决定 1.26 / 1.20） |
| `GLIBC_VERSION` | `2.28` | 固定值（workflow 不再暴露），控制 manylinux 标签 |
| `PIP_MIRROR` | `pypi.org` | 固定值（workflow 不再暴露），pip 源 |
| `PIP_PACKAGES` | 空 | `$` 分隔的 pip 包列表 |
| `GOLANG_MODS` | 空 | `$` 分隔的 Go 模块（可带 `@版本`，如 `github.com/gin-gonic/gin@v1.10.0`），构建期在临时模块中 `go get` + `go mod download` 写入 `/go/pkg/mod`，容器内离线可用（需 target_codec 含 Golang） |
| `APT_PACKAGES` | 空 | 空格分隔的 APT 包 |
| `CUSTOM_INSTALL_CMD` | 空 | 镜像内的个性化安装命令 |
| `ENABLE_ORACLE_INSTANTCLIENT` | `none` | `none` / `runtime_deps_only`（运行依赖 + 环境变量 + `oracledb==2.5.1`，客户端由 compose 挂载）/ `full`（运行时依赖 + 官方 Basic 包完整安装进镜像） |
| `PRESET_ENVS` | 空 | 预设环境变量，单个 `》` 分隔的 `KEY=VALUE`（注入 app/dev 服务） |
| `NODE_VERSION` | `24` | 固定值（workflow 不再暴露） |
| `GO_VERSION` | 由 target_codec 决定（1.26 / 1.20） | 固定值（workflow 不再暴露），golang1.20 系列用 1.20，其余 1.26 |
| `NPM_PACKAGES` | 空 | `$` 分隔的全局 npm 包（需 target_codec 含 node24） |
| `NPM_REGISTRY` | `Official (npmjs.org)` | 固定为官方源（workflow 不再暴露） |
| `NPM_PACKAGES_DIR` | `deps/packages` | Npm Download 产物目录，只读挂载到 `/opt/npm-packages`；相对值相对 docker/ 目录（compose 项目目录）解析，默认 docker/deps/packages（init-deps.sh 生成）。compose/Makefile/.env 中的相对值自动补 `./` 前缀（compose 把裸相对路径当命名卷） |
| `ENABLE_FE_FRAMEWORK` | `none` | 前端完整技术栈：`none` / `vue` / `react`。`vue` 自动启用 Node 24（npm+pnpm+npx），并只在 dev 镜像预装 Vue 3 + TypeScript + Vite Plus（含 `node_modules`，`make vue-init` 离线初始化到前端目录）；`react` 预装 React 19 + TypeScript + Vite Plus（shadcn/ui nova + Base UI、React Router 7、Zustand、TanStack Query、Tailwind v4、dnd-kit、TipTap 等，`make react-init` 初始化）；prod 镜像只保留后端依赖，静态产物由 nginx 托管 |
| `ENABLE_EXTRA_SERVICES` | `none` | 外挂服务原始值透传（`none` / `nginx` / `postgres16` / `mysql8.4` / `mongo9` / `nginx + …`）；`enable_nginx` / `enable_postgres` / `enable_mysql` / `enable_mongo` 布尔由该原始值解析派生，含 DB 服务时 app 自动 depends_on（等待健康检查通过） |
| `BUILD_DEV_IMAGE` | `true` | 是否构建 dev 镜像 |
| `DEV_IMAGE_ONLY` | `false` | 仅构建 dev 镜像：不再区分 prod/dev，部署也用 dev 镜像，镜像归档只含该镜像（优先于 `BUILD_DEV_IMAGE`） |
| `IMAGE_PREFIX` | `mydevc1` | 镜像名前缀（prod `<prefix>:<tag>` / dev `<prefix>-dev:<tag>`；Artifact 名为 `<prefix>_devcontainer_<arch>_<ts>`） |
| `IMAGE_TAG` | `latest` | 镜像 TAG：`latest`（默认）或 `timestamp`（构建时间戳，UTC+8） |
| `APP_SOURCE_DIR` | `.` | 挂载为 /app 的源码目录（不支持 `~`） |
| `ENV_FILE` | 空 | 注入 app 服务的 env 文件，逗号/空格分隔 |
| `ENABLE_SYNC_TOOL` | `false` | 构建代码同步工具（v-push）运行环境：最小 `python:3.11-slim` + paramiko 镜像，固定名 `devcontainer-vpush:py311`（与 `image_prefix` / `image_tag` 无关），compose 服务 `v-push`（profile=`v-push`，restart=no，项目根含 `scripts/` 挂载到 `/project`）；Makefile 生成 `make v-push`（容器内一次性执行 push-bundle.sh），install.sh 导入镜像时本机已存在该镜像则只跳过这一个镜像 |
| `DEVCONTAINER_SKIP_DOCKER` | 空 | 置 `1` 跳过 docker 步骤（本地联调） |

## 本地运行

```bash
# 需要本机有 docker（或设置 DEVCONTAINER_SKIP_DOCKER=1 跳过 docker 步骤）
PLATFORM=linux-amd64 PIP_PACKAGES='numpy$requests' \
DEVCONTAINER_SKIP_DOCKER=1 \
python scripts/devcontainer-builder/main.py
```

产物输出到仓库 `dist/` 目录（已被 .gitignore 忽略）。本地运行时可设置
`GITHUB_STEP_SUMMARY` / `GITHUB_OUTPUT` 环境变量指定输出文件，未设置时
Summary 直接打印到终端。

## 与 scripts/pip/pip_download.py 的关系

`lib/pip.py` 复用了 pip_download.py 的下载逻辑（`--only-binary=:all:` +
manylinux 平台标签 + `--python-version` 交叉下载 + 镜像源），但**直接调用
`python -m pip download`** 而非经 pip_download.py 转发，原因：

1. **平台标签展开**：pip（>= 25）对显式 `--platform` 不再向低版本 glibc 标签
   展开，只传 `manylinux_2_28_<arch>` 会漏掉仅带
   `manylinux_2_17_<arch>.manylinux2014_<arch>` 复合标签的 wheel（如 ruff）。
   本模块按目标 glibc 向下展开为多个 `--platform` 一起传入。
2. **失败判定**：pip_download.py 会吞掉 pip 的失败退出码（最终 exit 0），
   只能靠日志扫描判断；直接调用可严格依赖返回码。

## 主要设计点

- **install.sh + docker/ 目录布局**：install.sh 先做全部前置检查再写盘（compose、
  docker/ 文件、Makefile、requirements.txt、AGENTS.md、scripts/ 脚本、
  docs/DEVCONTAINER.md、nginx 配置无同名冲突），
  可选 `--load` 在安装开始前自动 docker load 同目录的镜像归档（`--load-only`
  则只导入镜像、不做任何安装），然后：把 src 解压到临时目录（安装后清理，
  项目内不留原始副本）；把 compose 模板原样复制到 `<根>/docker/` 为
  `docker-compose.yml`（仅去掉 `.tpl` 后缀，不做渲染；compose 项目目录 =
  docker/，运行时读取 docker/.env）；把 `Makefile` /
  `AGENTS.md`（AI Agent 使用约定）/ `devcontainer.json`（workflow 输入参数
  快照）/ `.dockerignore` / `.gitignore` 安装到项目根，把 `Dockerfile`
  （联网重建版）/ `Dockerfile.addon`（离线补装版，build.sh 引用）/ `build.sh` /
  `docker-run.sh` / `init-deps.sh` / `.env.example` 安装到 `<根>/docker/`，
  `requirements.txt` 安装到应用源码目录（`single_app` 为 `<根>/app/`，
  `febe_separation` 为 `<根>/api/`；联网重建版 Dockerfile 的 context 为项目根，
  按同一路径 COPY），`README.md` 安装为 `docs/DEVCONTAINER.md`（根目录不放
  README.md），把包内 `scripts/`（`manifest.txt` 同步清单 / `push-bundle.sh` /
  `apply-bundle.sh` / `rollback-bundle.sh` / `clean-images.sh` /
  `.env.example`）安装到 `<根>/scripts/`（同名冲突时终止；目录已存在但无同名
  文件时合并安装），安装/合并 `.dockerignore` 与
  `.gitignore`（已存在时仅追加缺失条目）；在 `docs/` 下创建 `.gitkeep`；
  **deps/ 不再默认安装**：需要离线补装时在项目根执行
  `bash docker/init-deps.sh` 生成 `<根>/docker/deps/`（wheels 离线安装头 +
  packages 占位文件，`.gitignore` 整体忽略 docker/deps/）；
  创建应用源码目录（`single_app` 布局为 `<根>/app/`，`febe_separation` 布局为
  `<根>/api/` + `<根>/web/`，compose 默认挂载 /app），按
  预装语言环境放置占位入口：预装 Python 缺 main.py 时复制占位 main.py，
  预装 Golang 缺 main.go 时复制占位 main.go；`package.json`（预装 Node 时）
  按布局放入 `app/`（single_app）或 `web/`（febe_separation，另含占位
  index.html）；nginx_mode 启用时创建 `<根>/nginx/` 并安装
  default.conf 配置模板。`docker/.env.example`
  （docker-compose.yml 运行时变量模板，默认值与 compose 内置默认值一致）仅在
  缺失时安装。`-d/--default` 为
  一键写法：未指定 INSTALL_PATH 时项目根为 `../`，源码放入 `../app/`
  （febe_separation 为 `../api/` + `../web/`）；若同时指定 INSTALL_PATH，
  则以该路径作为项目根（显式路径优先）。Makefile 路径按**执行时 pwd** 解析，build.sh 按**脚本
  自身位置**解析（在项目根执行 `bash docker/build.sh`）。模板内
  `${SRC_ROOT:-../app/}`（febe_separation 为 `${SRC_ROOT:-../api/}`，挂载为
  /app；相对 docker/ 解析，../ 即项目根）与
  `${SRC_ROOT_NAME:-app}`（compose 项目名后缀）由 docker compose 运行时解析。
  install.sh 会检测 compose 命令：仅有 `docker-compose`（v1）时把 Makefile 的
  `COMPOSE` 改为 `docker-compose`；两者都没有时保持默认并输出红色警告。
- **clean.sh + images.txt（bundle 清理）**：zip 顶层与 install.sh 同级分发的
  `clean.sh` 先动态检测本机 compose 命令（`docker compose` v2 插件优先，
  其次 v1 `docker-compose`，两者都不可用则跳过），再在项目根执行
  `compose down`（成功则容器已全部停止并移除；compose 文件在 docker/ 时按
  `-f docker/docker-compose.yml` 重试），失败则按 `images.txt` 逐镜像
  stop/rm 其容器，再按 `images.txt` 逐个 `docker rmi -f`（本机不存在的自动
  跳过）；脚本预置可执行位（workflow Verify 校验语法与关键逻辑）。
- **check.sh（bundle 镜像导入自检）**：zip 顶层与 install.sh 同级分发的
  `check.sh` 按 `images.txt` 逐镜像 `docker image inspect`，已导入（OK）
  显示镜像 ID / 架构 / 大小（与本机架构不符时给出行内警告），未导入（MISS）
  提示 `docker load -i` 导入方法；全部导入时退出码 0、有缺失时 1，可用于
  脚本判断。
- **clean-images.sh（make clean）**：安装到项目根 `scripts/` 的
  `scripts/clean-images.sh` 从 `<根>/docker/docker-compose.yml`（按脚本目录
  上一级再进 docker/ 解析）的 services 声明中提取 `image:` 值（app / dev /
  nginx / postgres / mysql / mongo 等），确认后用 `docker rmi -f` 逐个删除；本机不存在的
  镜像自动跳过，`-y` 跳过确认，Makefile 的 `clean` 目标支持 `ARGS` 透传
  （`make clean ARGS="-y"`）。`--no-name` 改为清除 REPOSITORY 与 TAG 均为
  `<none>` 的悬空镜像（不需要 compose 文件）。清除后可用
  `install.sh --load-only` 或 `docker load -i` 重新导入镜像归档。
- **离线补装（docker/build.sh + docker/Dockerfile.addon）**：wheel 放
  `docker/deps/wheels/`（init-deps.sh 生成），项目根执行 `bash docker/build.sh`
  基于现有镜像逐个
  `docker build --target` 生成 addon 新镜像（prod `<前缀>:<后缀>` / dev
  `<前缀>-dev:<后缀>`）。wheel
  复制到镜像 `/tmp/addon-wheels` 后在同一 RUN 层内安装并删除（不增大镜像）；
  构建上下文为临时目录 `.addon-build`（只含 wheels——docker 只按上下文根目录
  查找 .dockerignore，故不受根目录排除 deps/ 影响；build.sh 还会显式清理
  上下文内任何 dockerignore 双保险），构建后自动清理。deps/wheels/requirements.gitkeep.txt 含真实包名才
  按清单装，否则装目录下全部 `*.whl`（空清单不会静默 no-op）。回滚 = 重新
  docker load 原 `devcontainer-docker-images_<架构>_<时间戳>.tgz`。workflow 的
  Verify 步骤含 mock docker 干跑回归测试，持续断言补装上下文不受
  .dockerignore 影响。target_codec 含 node24 时 build.sh 还支持一键加载前端
  依赖：把 Npm Download Action 产物的 `packages/` 内容放到
  `docker/deps/packages/`，执行 `bash docker/build.sh` 即通过 dev 服务容器
  离线安装到挂载的源码目录（/app）。
- **预装组件（勾选项）**：`enable_oracle_instantclient`
  三选一：`none` 不安装；`runtime_deps_only` 只安装 `libaio1` / `libnsl2` 并配置
  `ORACLE_HOME` / `LD_LIBRARY_PATH` / `TNS_ADMIN`，客户端由 compose 把
  `${ORACLE_CLIENT_DIR:-/opt/oracle/instantclient19}` 只读挂载到容器
  `/opt/oracle/instantclient19`（多容器共用）；`full` 参考
  [oracle2excel](https://github.com/wl-xiang/oracle2excel/blob/main/Dockerfile)
  在构建期下载官方 Instant Client 19 Basic 包并解压进镜像（客户端随镜像分发，
  不生成挂载）。后两者都追加 `oracledb==2.5.1`；
  node24（`target_codec` 含 node24）→ 从官方 `node:24-bookworm-slim` 复制
  node/npm 并经 npm 全局安装 pnpm（node24 = npm + pnpm + npx），可选
  `npm_packages` 构建期从官方 npm 源全局安装；Npm Download 产物目录由 compose
  只读挂载到 `/opt/npm-packages`，配合 `make npm-install` 离线安装前端依赖
  （`css_framework_install=*_install_via_npm` 等 npm 依赖不再自动补装 Node 层，
  target_codec 缺 node24 时直接校验报错）。
  预装 pip 包并入 requirements.txt 与 pip download（用户显式列出同名包时
  以用户声明为准），环境变量与 workflow inputs 一一对应；
  `enable_playwright` → 追加 pip 包 `playwright`，并在 INSTALL 之后执行
  `playwright install --with-deps chromium`（有头/无头共用同一浏览器；
  `PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright` 固定浏览器目录，容器内
  任意用户可用，playwright CLI 全局安装于 /usr/local/bin）。
  与 `enable_fe_framework=vue/react` 同开时，JS 版 `@playwright/test` 按 pip 版
  同一版本号全局安装（两版共用 /opt/ms-playwright 的同一 chromium，
  不重复下载），pip 版 CLI 改名为 `playwright-py`，`playwright` 命令归
  JS 版（详见 Dockerfile.vue.tmpl / Dockerfile.react.tmpl 内注释）。
- **预设环境变量**：`preset_envs`（单个 `》` 分隔的 `KEY=VALUE`）渲染为 compose
  app/dev 服务的 `environment`；与 Oracle 默认变量合并（同名覆盖），值中的
  `$` 转义为 `$$` 保证按字面量注入。
- **多阶段 Dockerfile**：`prod`（运行时）与 `dev`（`FROM prod` + ruff/pytest
  等工具）在同文件内分阶段构建，compose 通过 `target` 区分；dev 服务挂
  `profiles: [dev]`，仅 `make shell/lint/test` 激活，不影响 `make up`。
- **容器默认当前用户**：Makefile 自动导出 `HOST_UID=$(id -u)` /
  `HOST_GID=$(id -g)`（可 `make shell HOST_UID=0 HOST_GID=0` 覆盖），避免
  ruff/pytest/compileall 缓存（`.ruff_cache`/`.pytest_cache`/`__pycache__`）
  以 root 属主污染挂载目录。
- **仅 dev 镜像模式**（`dev_image_only=true`）：Dockerfile 渲染为单阶段 dev
  镜像，compose 的 app 服务直接使用该 dev 镜像，启动方式同样由镜像
  ENTRYPOINT（docker-run.sh）承载（镜像 `CMD ["bash"]` 供 make shell 使用），
  镜像归档只包含这一个镜像（不再生成
  prod 镜像文件）。app/dev 两个服务保留：
  prod+dev 模式两服务镜像本就不同，统一模板可避免生成器分支；dev 服务无
  restart/ports/depends_on，工具型 `compose run` 不会误拉起外挂服务。
- **启动方式由镜像 ENTRYPOINT（docker-run.sh）承载**：镜像构建时 COPY
  `docker-run.sh` 并设为 `ENTRYPOINT ["/usr/local/bin/docker-run.sh"]`，脚本
  默认 `cd /app` 后运行预置入口（预装 Python 时 `python main.py`、纯 Golang
  时 `go run main.go`），带参数调用时透传 exec；安装生成的
  `docker-compose.yml` 在 app 服务上写 `command: []`（不向 ENTRYPOINT 追加
  参数），并把 docker/docker-run.sh 只读挂载到 `/usr/local/bin/docker-run.sh`
  覆盖镜像内副本——直接改 docker/docker-run.sh 即可调整启动方式，无需重建
  镜像；`docker compose run --rm app <命令>` 仍按传入命令执行（透传 exec），
  `make shell` 走 dev 镜像的 `CMD ["bash"]`，互不冲突。
- **compose run 与 profile**：命令行显式指定的服务会自动激活其 profiles
  （compose v2 行为），因此 `DEV_RUN` 无需 `--profile dev`；但
  `make build`（`compose build`）需要 `--profile dev` 才会构建 dev 服务。
- **镜像命名与 TAG**：prod 为 `<前缀>:<TAG>`、dev 为 `<前缀>-dev:<TAG>`（如
  `devcontainer:latest` / `devcontainer-dev:latest`；`IMAGE_TAG=timestamp` 时为
  `devcontainer:20260101-120000` / `devcontainer-dev:20260101-120000`）。TAG
  由 `IMAGE_TAG` 选择 `latest`（默认）或构建时间戳（UTC+8）。产物文件名
  （bundle zip / 镜像归档 tgz / src tgz）统一使用 `<架构>_<UTC+8 时间戳>`，
  架构取 `amd64` / `arm64`（由 `platform` 推导，不带 `linux-` 前缀）。
- **唯一 Artifact**：`<镜像前缀>_devcontainer_<架构>_<时间戳>` 一个 zip 内含
  `devcontainer-docker-images_<架构>_<时间戳>.tgz`（docker save 直出 gzip，docker
  load 用）、`devcontainer-src_<架构>_<时间戳>.tgz`、`install.sh`、`clean.sh`
  （一键清理，按 `images.txt` 删容器/镜像）、`images.txt`、`readme.html`
  与 `devcontainer.json`；"Bundle" 专指该外部 zip，镜像归档文件名用 "Docker Images"。
  安装方式：zip 放项目根 `downloads/` 解压后 `bash install.sh ../`（加 `--load`
  可在安装开始前自动 docker load 同目录的镜像归档 tgz；`--load-only` 只导入
  镜像、不做安装）。
- **镜像瘦身**：基础镜像 slim-bookworm；apt 安装后同层 `apt-get clean` 并清理
  lists/archives；pip 统一 `--no-compile`（不生成 `.pyc`）；Node 仅复制
  node/npm 并删除 npm 自带 docs/man；Oracle `full` 模式的 wget/unzip 只用于
  构建期，安装/下载/`apt-get purge --auto-remove` 在同一 RUN 层完成，不残留
  在运行时镜像。dev 与 prod 共享基础层，`docker save` 归档中公共层只存一份。
- **AI Agent 约定**：src 产物 `README.md`（install.sh 安装为 docs/DEVCONTAINER.md）与
  `readme.html` 均包含「给 AI Agent 的使用约定」：Python / Go / Node 命令一律
  通过 `docker compose run --rm dev ...` / `make test` 等在容器内执行，不依赖
  宿主机环境；workflow 的 Verify 步骤会 grep 校验该段落存在。install.sh 另安装
  项目根 `AGENTS.md`：约定**完全离线开发**（只用容器内现有依赖、禁止联网安装/
  构建），缺刚需依赖时提示用户按 `./devcontainer.json`（workflow 输入参数快照）
  修改参数重建新的 devcontainer bundle。
- **glibc 语义**：基础镜像固定 slim-bookworm（glibc 2.36），glibc 参数仅决定
  pip download 请求的 manylinux 标签集合（目标 glibc 及以下全部标签）。
- **YAML 安全**：compose 中的 `command`、`/app` 挂载与 `environment` 值使用
  JSON 转义后的双引号标量注入，避免命令/环境变量含 `:`、空格、`$` 时破坏
  YAML 结构；Oracle/npm 的只读挂载使用 compose 运行时变量
  （`${ORACLE_CLIENT_DIR:-...}` / `${NPM_PACKAGES_DIR:-...}`），挂载路径在参数
  校验阶段限制为安全字符。
