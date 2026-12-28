# =============================================================================
# DSH Web 镜像
#
#   镜像内容：Python 3.13 基础镜像 + Node / Go / pnpm / Docker CLI + dsh
#             + 内置插件（dsh-better-sidebar、dsh-web-startup-auth）+ 可选额外插件
#   构建期把 home 设为 /opt/build-home，并在 /opt/build-home/.dsh 里完成 web
#   profile 的官方模板初始化与插件安装，作为运行时复制到持久化卷的「基准副本」。
#
#   构建上下文为 scripts/dsh-web-builder/docker/（见同目录 .dockerignore）。
#   变更内置插件默认版本时，需同步修改：
#     - 本文件 SIDEBAR_VERSION / AUTH_PLUGIN_VERSION / DSH_VERSION
#     - .github/workflows/build-dsh-web.yml 的 dsh_version 默认值与选项
#     - scripts/dsh-web-builder/README.md 的版本适配表
# =============================================================================

ARG BASE_IMAGE=python:3.13-slim-bookworm
FROM ${BASE_IMAGE}

ARG TARGETARCH

# ---- 工具链版本 -------------------------------------------------------------
ARG NODE_VERSION=26.15.1
ARG GO_VERSION=1.27.5
ARG PNPM_VERSION=12.31.0
ARG DOCKER_CLI_VERSION=29.10.2

# 下载源：内网或访问官方源困难时可用 --build-arg 换镜像站；仓库内保留官方地址
ARG NODE_DIST_MIRROR=https://nodejs.org/dist
ARG GO_DL_MIRROR=https://go.dev/dl
ARG DOCKER_CLI_MIRROR=https://download.docker.com/linux/static/stable

# 官方安装包的 SHA256（按 TARGETARCH 选择），下载后校验再安装
ARG NODE_SHA256_AMD64=382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae
ARG NODE_SHA256_ARM64=47740c479c839dec174bfffccda8207540211c4d33031759fa168472f2fa6420
ARG GO_SHA256_AMD64=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
ARG GO_SHA256_ARM64=6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb

# ---- dsh 与内置插件（维护者手动维护，默认值是最新适配版本，不随 latest 变动）----
# 空字符串表示安装 npm latest；workflow 会把 latest 解析出的实际版本传给 DSH_LABEL_VERSION
ARG DSH_VERSION=0.3.0-rc.5
ARG DSH_LABEL_VERSION=0.3.0-rc.5
ARG SIDEBAR_VERSION=0.36.0
ARG AUTH_PLUGIN_VERSION=0.2.2
# 试验性开关：true 时在安装 AUTH_PLUGIN_VERSION 前调用 dsh 官方 `plugin allow-version`
# 授予该精确版本对当前 dsh 的豁免（--accept-risk），仅当映射组合需要跨声明范围实测时由 workflow 开启。
ARG ALLOW_AUTH_VERSION_EXEMPTION=false
# 额外插件：英文逗号分隔的插件规格。只作为环境变量由 install-plugins.sh 读取，
# 绝不拼进 RUN 命令，避免规格里的 $、反引号被 shell 展开。
ARG DSH_EXTRA_PLUGINS=
# 单个额外插件安装超时秒数（防内网 registry 挂死）
ARG PLUGIN_INSTALL_TIMEOUT=900

# ---- 基础环境 ---------------------------------------------------------------
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Shanghai

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl wget git openssh-client unzip zip bzip2 xz-utils jq \
      tzdata build-essential pkg-config gosu tini passwd less procps \
      vim-tiny nano file rsync lsof tree iproute2 \
 && ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime \
 && echo "${TZ}" > /etc/timezone \
 && rm -rf /var/lib/apt/lists/*

# ---- Node.js（官方 tarball，按 TARGETARCH 选择包名并校验 SHA256）------------
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) NODE_ARCH=x64;   NODE_SHA="${NODE_SHA256_AMD64}" ;; \
      arm64) NODE_ARCH=arm64; NODE_SHA="${NODE_SHA256_ARM64}" ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors --connect-timeout 30 "${NODE_DIST_MIRROR}/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" -o /tmp/node.tar.xz; \
    echo "${NODE_SHA}  /tmp/node.tar.xz" | sha256sum -c -; \
    mkdir -p /usr/local/lib/nodejs; \
    tar -xJf /tmp/node.tar.xz -C /usr/local/lib/nodejs; \
    ln -sfn "/usr/local/lib/nodejs/node-v${NODE_VERSION}-linux-${NODE_ARCH}" /usr/local/node; \
    rm -f /tmp/node.tar.xz; \
    /usr/local/node/bin/node -v

# ---- Go（官方 tarball，按 TARGETARCH 选择包名并校验 SHA256）-----------------
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) GO_SHA="${GO_SHA256_AMD64}" ;; \
      arm64) GO_SHA="${GO_SHA256_ARM64}" ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors --connect-timeout 30 "${GO_DL_MIRROR}/go${GO_VERSION}.linux-${TARGETARCH}.tar.gz" -o /tmp/go.tar.gz; \
    echo "${GO_SHA}  /tmp/go.tar.gz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm -f /tmp/go.tar.gz; \
    /usr/local/go/bin/go version

# ---- Docker CLI（仅客户端静态二进制，不含守护进程）--------------------------
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) DOCKER_ARCH=x86_64 ;; \
      arm64) DOCKER_ARCH=aarch64 ;; \
      *) echo "unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors --connect-timeout 30 "${DOCKER_CLI_MIRROR}/${DOCKER_ARCH}/docker-${DOCKER_CLI_VERSION}.tgz" -o /tmp/docker.tgz; \
    tar -xzf /tmp/docker.tgz -C /tmp; \
    install -m 0755 /tmp/docker/docker /usr/local/bin/docker; \
    rm -rf /tmp/docker /tmp/docker.tgz; \
    /usr/local/bin/docker --version

# /opt/custom/bin 由 ./volumes/opt 挂载提供（持久化自定义工具目录），前置进镜像默认 PATH，
# 使 PID 1、dsh 子进程以及 docker exec 的非交互/交互 shell 都能直接找到其中的工具。
ENV PATH=/opt/custom/bin:/usr/local/node/bin:/usr/local/go/bin:${PATH} \
    GOTOOLCHAIN=local

# ---- pnpm（dsh plugin 是 pnpm 转发器，PATH 上必须有 pnpm）-------------------
RUN npm install -g "pnpm@${PNPM_VERSION}" --no-audit --no-fund \
 && npm cache clean --force \
 && pnpm --version

# ---- 用户、目录与 Git 安全目录 ----------------------------------------------
# 非 root 用户 dsh（uid/gid 1000）；/data 是持久化卷挂载点，/workspace 是默认工作区
RUN set -eux; \
    groupadd --gid 1000 dsh; \
    useradd --uid 1000 --gid 1000 --home-dir /data/home --no-create-home --shell /bin/bash dsh; \
    mkdir -p /workspace /data/home /opt/build-home /opt/dsh-image /opt/pnpm/store /opt/custom/bin; \
    chown -R dsh:dsh /workspace /data /opt/custom; \
    printf '#!/bin/sh\nexport PATH="/opt/custom/bin:$PATH"\n' > /etc/profile.d/zz-custom-path.sh; \
    chmod 0644 /etc/profile.d/zz-custom-path.sh; \
    git config --system --add safe.directory /workspace; \
    git config --system --add safe.directory /data/home; \
    git config --system --add safe.directory '*'

# ---- 安装 dsh ---------------------------------------------------------------
# DSH_VERSION 为空字符串时显式安装 @latest（不要省略版本号）
RUN set -eux; \
    if [ -n "${DSH_VERSION}" ]; then DSH_SPEC="@deepseek-ai/dsh@${DSH_VERSION}"; else DSH_SPEC="@deepseek-ai/dsh@latest"; fi; \
    npm install -g "${DSH_SPEC}" --no-audit --no-fund; \
    npm cache clean --force; \
    dsh --version

# ---- 构建阶段的环境 ---------------------------------------------------------
# HOME / DSH_HOME 指向 /opt/build-home，使任何写入 ~/.dsh 的内容都落入基准副本。
# pnpm 缓存目录固定为绝对路径，且构建期与运行期完全一致：pnpm 会把 storeDir
# 记在 node_modules/.modules.yaml 中，路径不一致会导致运行时整棵依赖重装。
ENV CI=true \
    HOME=/opt/build-home \
    DSH_HOME=/opt/build-home/.dsh \
    npm_config_store_dir=/opt/pnpm/store

COPY install-plugins.sh entrypoint.sh /opt/dsh-image/
RUN chmod 0755 /opt/dsh-image/install-plugins.sh /opt/dsh-image/entrypoint.sh

# ---- 触发官方 web profile 模板初始化 ----------------------------------------
# --dump-config 会调用 prepareProfile 完成初始化：package.json（dsh.profile.bundles）、
# cordis.patch.yml（用户补丁层模板）、pnpm-workspace.yaml（packages / nodeLinker / autoInstallPeers）
RUN dsh --profile web --dump-config > /dev/null

# ---- 非交互构建：预先声明允许执行的原生依赖构建脚本 --------------------------
# pnpm 12 从 pnpm-workspace.yaml 读取配置；无 TTY 时若未声明允许列表，依赖的
# 构建脚本会被跳过（pnpm 的配置键是 allowBuilds / dangerouslyAllowAllBuilds）。
# 额外插件（dsh_extra_plugins）可能带原生依赖，无法逐个预知包名，这里直接放行
# 全部构建脚本；脚本抛错会让安装失败。dsh 自带的 node-pty 在全局安装里已有
# prebuilds，不依赖 profile 内的构建脚本（实测可直接创建 PTY）。
RUN set -eux; \
    printf '\n# 构建期无 TTY：放行依赖（含额外插件）的原生构建脚本\n# （pnpm 12 的 pnpm-workspace.yaml 配置键）\ndangerouslyAllowAllBuilds: true\n' \
      >> "${DSH_HOME}/profiles/web/pnpm-workspace.yaml"

# ---- 安装内置插件 -----------------------------------------------------------
# 版本精确固定（预发布版本用 ^ / ~ 范围匹配不到）
RUN set -eux; \
    timeout "${PLUGIN_INSTALL_TIMEOUT:-900}" dsh plugin --profile web add "dsh-better-sidebar@${SIDEBAR_VERSION}"; \
    if [ "${ALLOW_AUTH_VERSION_EXEMPTION}" = "true" ]; then \
      DSH_EXACT_VER="$(dsh --version | tr -d '[:space:]')"; \
      echo "警告：为 dsh-web-startup-auth@${AUTH_PLUGIN_VERSION} 申请 dsh ${DSH_EXACT_VER} 精确版本豁免（--accept-risk，试验性实测）"; \
      timeout "${PLUGIN_INSTALL_TIMEOUT:-900}" dsh plugin --profile web allow-version "dsh-web-startup-auth@${AUTH_PLUGIN_VERSION}" --dsh-version "${DSH_EXACT_VER}" --accept-risk; \
    fi; \
    timeout "${PLUGIN_INSTALL_TIMEOUT:-900}" dsh plugin --profile web add "dsh-web-startup-auth@${AUTH_PLUGIN_VERSION}"

# ---- 安装额外插件（若有）----------------------------------------------------
RUN /opt/dsh-image/install-plugins.sh

# ---- 构建期预检 -------------------------------------------------------------
# 用 --dump-config 输出 web profile 的合成结果，确认：
#   1. 两个内置插件都出现在配置树中，且没有被跳过（skipped）
#   2. 鉴权插件补丁依赖的 web-startup（已禁用）与 connection 条目都存在
# 任一条件不满足则构建失败，问题在构建阶段暴露，而不是等到运行时
RUN set -eux; \
    dsh --profile web --dump-config > /tmp/web-config-dump.yml 2> /tmp/web-config-dump.err; \
    if grep -qi 'skipped' /tmp/web-config-dump.err; then \
      echo '--- dump-config stderr ---'; cat /tmp/web-config-dump.err; \
      echo '构建期预检失败：存在被跳过的插件（skipped）' >&2; exit 1; \
    fi; \
    grep -q 'dsh-better-sidebar' /tmp/web-config-dump.yml || { echo '预检失败：配置树中没有 dsh-better-sidebar' >&2; exit 1; }; \
    grep -q 'dsh-web-startup-auth' /tmp/web-config-dump.yml || { echo '预检失败：配置树中没有 dsh-web-startup-auth' >&2; exit 1; }; \
    grep -q 'remote-web-startup' /tmp/web-config-dump.yml || { echo '预检失败：配置树中没有 remote-web-startup 启动器' >&2; exit 1; }; \
    grep -q 'id: web-auth' /tmp/web-config-dump.yml || { echo '预检失败：配置树中没有 web-auth 鉴权条目' >&2; exit 1; }; \
    grep -q 'id: connection' /tmp/web-config-dump.yml || { echo '预检失败：配置树中没有 connection 条目' >&2; exit 1; }; \
    awk '/id: web-startup$/{f=1} f&&/disabled: true/{ok=1} f&&/^- /{if(seen){exit} seen=1} END{exit ok?0:1}' /tmp/web-config-dump.yml \
      || { echo '预检失败：web-startup 未被禁用（鉴权补丁未生效）' >&2; exit 1; }; \
    echo '构建期预检通过'

# ---- 构建信息、同步标记与镜像标签 -------------------------------------------
# 同步标记同时包含 dsh 版本、插件列表、Node 主版本：前两者变化时运行时重新同步插件，
# Node 主版本变化时原生模块需要重装，同样触发同步
RUN set -eux; \
    DSH_RESOLVED="$(dsh --version | tr -d '[:space:]')"; \
    NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"; \
    GO_VER="$(go version | awk '{print $3}')"; \
    PY_VER="$(python3 --version | awk '{print $2}')"; \
    INSTALLED_DSH="${DSH_VERSION:-$DSH_RESOLVED}"; \
    BUILTIN_PLUGINS="dsh-better-sidebar@${SIDEBAR_VERSION},dsh-web-startup-auth@${AUTH_PLUGIN_VERSION}"; \
    ALL_PLUGINS="${BUILTIN_PLUGINS}"; \
    if [ -n "${DSH_EXTRA_PLUGINS}" ]; then ALL_PLUGINS="${ALL_PLUGINS},${DSH_EXTRA_PLUGINS}"; fi; \
    printf 'dsh=%s\nnode_major=%s\nplugins=%s\n' "${DSH_RESOLVED}" "${NODE_MAJOR}" "${ALL_PLUGINS}" > /opt/dsh-image/golden-sync-stamp; \
    jq -n \
      --arg dshVersion "${DSH_RESOLVED}" \
      --arg dshRequestedVersion "${DSH_VERSION:-latest}" \
      --arg sidebarVersion "${SIDEBAR_VERSION}" \
      --arg authPluginVersion "${AUTH_PLUGIN_VERSION}" \
      --arg extraPlugins "${DSH_EXTRA_PLUGINS}" \
      --arg nodeVersion "$(node -v)" \
      --arg goVersion "${GO_VER}" \
      --arg pythonVersion "${PY_VER}" \
      --arg arch "${TARGETARCH}" \
      --arg builtAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '{dshVersion:$dshVersion, dshRequestedVersion:$dshRequestedVersion, builtinPlugins:{ "dsh-better-sidebar":$sidebarVersion, "dsh-web-startup-auth":$authPluginVersion }, extraPluginsSpec:$extraPlugins, nodeVersion:$nodeVersion, goVersion:$goVersion, pythonVersion:$pythonVersion, arch:$arch, builtAt:$builtAt}' \
      > /opt/dsh-image/build-info.json; \
    cat /opt/dsh-image/build-info.json

# 清理 pnpm 缓存中不再被引用的包（仍被 node_modules 硬链接引用的文件保留）
RUN pnpm store prune \
 && chmod -R a+rwX /opt/pnpm/store \
 && rm -f /tmp/web-config-dump.yml /tmp/web-config-dump.err

# ---- 运行时环境与入口 -------------------------------------------------------
# HOME / DSH_HOME 指向持久化卷；npm_config_store_dir 与构建期保持一致
ENV HOME=/data/home \
    DSH_HOME=/data/home/.dsh \
    npm_config_store_dir=/opt/pnpm/store \
    DSH_WEB_RESTART_MODE=exit \
    DSH_TELEMETRY_DISABLED=1 \
    NO_UPDATE_NOTIFIER=1 \
    npm_config_update_notifier=false

WORKDIR /workspace

EXPOSE 3080

# 注意：source / licenses / 含额外插件的 dsh.plugins 标签由 build.sh 与 workflow 在
# 构建时用 --label / labels 覆盖写入（这里只写不依赖外部上下文的默认值）
LABEL org.opencontainers.image.title="dsh-web" \
      org.opencontainers.image.description="DeepSeek Harness Web (dsh web) with login auth, preinstalled Node/Go/Python toolchain and offline-ready plugins" \
      dsh.version="${DSH_LABEL_VERSION}" \
      dsh.plugins="dsh-better-sidebar@${SIDEBAR_VERSION},dsh-web-startup-auth@${AUTH_PLUGIN_VERSION}"

# 容器以 root 启动 entrypoint 完成初始化，再降权到 dsh 用户运行 dsh（见 entrypoint.sh）
ENTRYPOINT ["/opt/dsh-image/entrypoint.sh"]
CMD ["dsh", "web", "--host", "0.0.0.0", "--port", "3080"]