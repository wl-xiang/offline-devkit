#!/usr/bin/env bash
# =============================================================================
# 本地构建 DSH Web 镜像（仅构建本机架构，供 Git Bash / WSL / Linux 使用）
#
#   ./build.sh                          # 默认构建，镜像打标签 dsh-web:local
#   ./build.sh --version latest         # 安装 npm latest（标签版本自动解析）
#   ./build.sh --plugins "dsh-foo@1.0.0,github:owner/repo"
#   ./build.sh --base-image docker.m.daocloud.io/library/python:3.13-slim-bookworm
#   ./build.sh --tag dsh-web:mytag
#
# 所有选项也可用同名环境变量传入：IMAGE_TAG / DSH_VERSION / DSH_EXTRA_PLUGINS /
# BASE_IMAGE / NODE_DIST_MIRROR / GO_DL_MIRROR / DOCKER_CLI_MIRROR
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKER_DIR="${SCRIPT_DIR}/docker"

IMAGE_TAG="${IMAGE_TAG:-dsh-web:local}"
DSH_VERSION="${DSH_VERSION:-}"                 # 空 = 使用 Dockerfile 默认固定版本
DSH_EXTRA_PLUGINS="${DSH_EXTRA_PLUGINS:-}"
BASE_IMAGE="${BASE_IMAGE:-}"
NODE_DIST_MIRROR="${NODE_DIST_MIRROR:-}"
GO_DL_MIRROR="${GO_DL_MIRROR:-}"
DOCKER_CLI_MIRROR="${DOCKER_CLI_MIRROR:-}"

log() { printf '[build] %s\n' "$*"; }
die() { printf '[build] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)          IMAGE_TAG="${2:?--tag 需要参数}"; shift 2 ;;
    --version)      DSH_VERSION="${2:?--version 需要参数}"; shift 2 ;;
    --plugins)      DSH_EXTRA_PLUGINS="${2:?--plugins 需要参数}"; shift 2 ;;
    --base-image)   BASE_IMAGE="${2:?--base-image 需要参数}"; shift 2 ;;
    -h|--help)      usage ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done

command -v docker >/dev/null 2>&1 || die "未找到 docker，请先安装 Docker"

# 动态探测本机 OS 与架构：只构建本机当前那一个目标，不做交叉编译
uname_s="$(uname -s)"
case "${uname_s}" in
  Linux) ;;
  MINGW*|MSYS*|CYGWIN*) ;;
  *) die "不支持的系统：${uname_s}（请在 Linux / WSL / Git Bash 中运行）" ;;
esac

uname_m="$(uname -m)"
case "${uname_m}" in
  x86_64|amd64)  PLATFORM="linux/amd64" ;;
  aarch64|arm64) PLATFORM="linux/arm64" ;;
  *) die "不支持的架构：${uname_m}" ;;
esac

# DSH_VERSION 三种状态：
#   default：未指定，不传 DSH_VERSION build-arg，完全沿用 Dockerfile 默认值
#   latest ：解析 npm latest 实际版本写入标签，并显式传空 DSH_VERSION 安装 @latest
#   pinned ：固定版本，传 DSH_VERSION=<版本>
VERSION_MODE="pinned"
DSH_ARG="${DSH_VERSION}"
DSH_LABEL_VERSION=""
if [[ -z "${DSH_ARG}" ]]; then
  VERSION_MODE="default"
  DSH_LABEL_VERSION="$(sed -n 's/^ARG DSH_LABEL_VERSION=//p' "${DOCKER_DIR}/Dockerfile" | head -n1)"
elif [[ "${DSH_ARG}" == "latest" ]]; then
  VERSION_MODE="latest"
  if command -v npm >/dev/null 2>&1; then
    DSH_LABEL_VERSION="$(npm view @deepseek-ai/dsh@latest version 2>/dev/null | tr -d '[:space:]')"
  fi
  if [[ -z "${DSH_LABEL_VERSION}" ]]; then
    DSH_LABEL_VERSION="$(curl -fsSL "https://registry.npmjs.org/@deepseek-ai%2fdsh/latest" \
      | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -n1)"
  fi
  [[ -n "${DSH_LABEL_VERSION}" ]] || die "无法解析 @deepseek-ai/dsh@latest 的实际版本"
  log "latest 解析为：${DSH_LABEL_VERSION}"
else
  DSH_LABEL_VERSION="${DSH_ARG}"
fi
[[ -n "${DSH_LABEL_VERSION}" ]] || die "无法从 Dockerfile 读取 DSH_LABEL_VERSION 默认值"

# 内置插件版本按目标 dsh 版本线联动（与 workflow 共用同一份映射表）
# shellcheck source=scripts/builtin-plugin-matrix.sh
source "${SCRIPT_DIR}/scripts/builtin-plugin-matrix.sh"
select_builtin_plugins "${DSH_LABEL_VERSION}"
SIDEBAR_VERSION="${SIDEBAR_VERSION:-${BUILTIN_SIDEBAR_VERSION}}"
AUTH_PLUGIN_VERSION="${AUTH_PLUGIN_VERSION:-${BUILTIN_AUTH_PLUGIN_VERSION}}"
ALLOW_AUTH_VERSION_EXEMPTION="${ALLOW_AUTH_VERSION_EXEMPTION:-${BUILTIN_ALLOW_AUTH_EXEMPTION}}"
if [[ "${ALLOW_AUTH_VERSION_EXEMPTION}" == "true" ]]; then
  log "注意：将为 dsh-web-startup-auth@${AUTH_PLUGIN_VERSION} 启用 allow-version 精确版本豁免（试验性实测）"
fi

build_args=(
  --build-arg "DSH_LABEL_VERSION=${DSH_LABEL_VERSION}"
  --build-arg "SIDEBAR_VERSION=${SIDEBAR_VERSION}"
  --build-arg "AUTH_PLUGIN_VERSION=${AUTH_PLUGIN_VERSION}"
  --build-arg "ALLOW_AUTH_VERSION_EXEMPTION=${ALLOW_AUTH_VERSION_EXEMPTION}"
)
case "${VERSION_MODE}" in
  default) ;;  # 不传 DSH_VERSION，沿用 Dockerfile 默认固定版本
  latest)  build_args+=(--build-arg "DSH_VERSION=") ;;       # 显式传空 = 安装 npm @latest
  pinned)  build_args+=(--build-arg "DSH_VERSION=${DSH_ARG}") ;;
esac
[[ -n "${DSH_EXTRA_PLUGINS}" ]] && build_args+=(--build-arg "DSH_EXTRA_PLUGINS=${DSH_EXTRA_PLUGINS}")
[[ -n "${BASE_IMAGE}" ]] && build_args+=(--build-arg "BASE_IMAGE=${BASE_IMAGE}")
[[ -n "${NODE_DIST_MIRROR}" ]] && build_args+=(--build-arg "NODE_DIST_MIRROR=${NODE_DIST_MIRROR}")
[[ -n "${GO_DL_MIRROR}" ]] && build_args+=(--build-arg "GO_DL_MIRROR=${GO_DL_MIRROR}")
[[ -n "${DOCKER_CLI_MIRROR}" ]] && build_args+=(--build-arg "DOCKER_CLI_MIRROR=${DOCKER_CLI_MIRROR}")

# 额外插件参与 dsh.plugins 标签（内置插件版本已在上方按版本线解析）
PLUGINS_LABEL="dsh-better-sidebar@${SIDEBAR_VERSION},dsh-web-startup-auth@${AUTH_PLUGIN_VERSION}"
[[ -n "${DSH_EXTRA_PLUGINS}" ]] && PLUGINS_LABEL="${PLUGINS_LABEL},${DSH_EXTRA_PLUGINS}"

# 来源地址标签：优先 GitHub Actions 注入的环境变量，其次从 git 远端推导
SOURCE_URL="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}"
if [[ -z "${GITHUB_REPOSITORY:-}" ]]; then
  origin="$(git -C "${SCRIPT_DIR}" remote get-url origin 2>/dev/null || true)"
  case "${origin}" in
    git@github.com:*)       SOURCE_URL="https://github.com/${origin#git@github.com:}" ;;
    https://github.com/*)   SOURCE_URL="${origin}" ;;
    *)                      SOURCE_URL="" ;;
  esac
  SOURCE_URL="${SOURCE_URL%.git}"
fi

label_args=(--label "dsh.plugins=${PLUGINS_LABEL}")
[[ -n "${SOURCE_URL}" ]] && label_args+=(--label "org.opencontainers.image.source=${SOURCE_URL}")

log "平台：${PLATFORM}（仅本机架构）"
log "镜像标签：${IMAGE_TAG}"
log "DSH 版本模式：${VERSION_MODE}（build-arg DSH_VERSION=${DSH_ARG:-空}，标签版本=${DSH_LABEL_VERSION}）"
log "额外插件：${DSH_EXTRA_PLUGINS:-<无>}"

docker build \
  --platform "${PLATFORM}" \
  --progress=plain \
  -t "${IMAGE_TAG}" \
  -f "${DOCKER_DIR}/Dockerfile" \
  "${build_args[@]}" \
  "${label_args[@]}" \
  "${DOCKER_DIR}"

log "构建完成：${IMAGE_TAG}"
log "下一步：IMAGE=${IMAGE_TAG} bash ${SCRIPT_DIR}/scripts/smoke-test.sh"