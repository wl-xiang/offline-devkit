#!/usr/bin/env bash
# =============================================================================
# 校验并归一化 workflow 输入，生成构建矩阵与元数据
#
# 读取环境变量（由 workflow 提供；标签 / 定时触发时 inputs 为空，workflow 已回退默认值）：
#   EVENT_NAME               workflow_dispatch / push
#   INPUT_DSH_VERSION        dsh 版本（固定版本或 latest）
#   INPUT_DSH_EXTRA_PLUGINS  额外插件（英文逗号分隔，同 dsh plugin add 之后的规格）
#   INPUT_RELEASE_TYPE       ghcr / artifact
#   INPUT_PLATFORMS          平台下拉选项值（linux/amd64、linux/arm64，或双平台选项 linux/amd64,linux/arm64）
#   GITHUB_REPOSITORY_OWNER  仓库所有者（镜像名中使用，转全小写）
#   GITHUB_REF_NAME          触发引用名（标签触发时为 Git 标签名）
#   GITHUB_REF_TYPE          触发引用类型（tag / branch）
#
# 输出写入 $GITHUB_OUTPUT（若已设置），同时打印到 stdout。
# =============================================================================
set -euo pipefail

readonly ALLOWED_PLATFORMS=("linux/amd64" "linux/arm64")
readonly DSH_DEFAULT_VERSION="${DSH_DEFAULT_VERSION:-0.3.0-rc.5}"

log() { printf '[validate-inputs] %s\n' "$*"; }
die() { printf '[validate-inputs] ERROR: %s\n' "$*" >&2; exit 1; }

# 输出 key=value：写入 GITHUB_OUTPUT 并打印（便于本地调试）
emit() {
  local key="$1" value="$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "${key}" "${value}" >> "${GITHUB_OUTPUT}"
  fi
  printf '%s=%s\n' "${key}" "${value}"
}

# ---- dsh_version -------------------------------------------------------------
dsh_version="${INPUT_DSH_VERSION:-}"
dsh_version="${dsh_version#"${dsh_version%%[![:space:]]*}"}"
dsh_version="${dsh_version%"${dsh_version##*[![:space:]]}"}"
if [ -z "${dsh_version}" ]; then
  dsh_version="${DSH_DEFAULT_VERSION}"
fi

# ---- dsh_extra_plugins -------------------------------------------------------
extra_plugins="${INPUT_DSH_EXTRA_PLUGINS:-}"
extra_plugins="${extra_plugins#"${extra_plugins%%[![:space:]]*}"}"
extra_plugins="${extra_plugins%"${extra_plugins##*[![:space:]]}"}"
if [[ "${extra_plugins}" == *$'\n'* || "${extra_plugins}" == *$'\r'* ]]; then
  die "dsh_extra_plugins 不能包含换行符，请用英文逗号分隔"
fi
if [[ "${extra_plugins}" == *"，"* || "${extra_plugins}" == *"、"* ]]; then
  die "dsh_extra_plugins 中出现了中文逗号/顿号，请改用英文逗号分隔"
fi
if [[ -z "${extra_plugins}" ]]; then
  extra_plugins=""
fi

# ---- release_type ------------------------------------------------------------
release_type="${INPUT_RELEASE_TYPE:-}"
if [ -z "${release_type}" ]; then
  # 标签触发固定使用 ghcr（见 workflow）
  release_type="ghcr"
fi
case "${release_type}" in
  ghcr|artifact) ;;
  *) die "release_type 只允许 ghcr 或 artifact，收到：${release_type}" ;;
esac

# ---- platforms（choice 下拉传入：单平台值或双平台逗号组合，按逗号切分后逐项比对允许列表）----
platforms_raw="${INPUT_PLATFORMS:-linux/amd64}"
[ -n "${platforms_raw}" ] || platforms_raw="linux/amd64"

if [[ "${platforms_raw}" == *$'\n'* || "${platforms_raw}" == *$'\r'* ]]; then
  die "platforms 不能包含换行符，请用英文逗号分隔"
fi

declare -a normalized=()
IFS=',' read -r -a _parts <<< "${platforms_raw}"
for p in "${_parts[@]}"; do
  p="${p#"${p%%[![:space:]]*}"}"
  p="${p%"${p##*[![:space:]]}"}"
  [ -n "${p}" ] || continue
  ok=0
  for allowed in "${ALLOWED_PLATFORMS[@]}"; do
    if [ "${p}" = "${allowed}" ]; then ok=1; break; fi
  done
  if [ "${ok}" -ne 1 ]; then
    die "platforms 中出现未知平台：${p}（只允许：${ALLOWED_PLATFORMS[*]}）"
  fi
  # 去重
  dup=0
  for existing in "${normalized[@]:-}"; do
    if [ "${existing}" = "${p}" ]; then dup=1; break; fi
  done
  if [ "${dup}" -eq 0 ]; then
    normalized+=("${p}")
  fi
done

if [ "${#normalized[@]}" -eq 0 ]; then
  die "platforms 为空：至少需要一个平台（${ALLOWED_PLATFORMS[*]}）"
fi

# ---- 构建矩阵：每个平台对应一个运行机（AMD64 标准 Ubuntu，ARM64 原生 ARM64 运行机）
matrix_items=()
archs=()
for p in "${normalized[@]}"; do
  arch="${p##*/}"
  case "${arch}" in
    amd64) runner="ubuntu-24.04" ;;
    arm64) runner="ubuntu-24.04-arm" ;;
    *) die "内部错误：未知架构 ${arch}" ;;
  esac
  archs+=("${arch}")
  matrix_items+=("{\"platform\":\"${p}\",\"arch\":\"${arch}\",\"runner\":\"${runner}\"}")
done

matrix="{\"include\":[$(IFS=,; echo "${matrix_items[*]}")]}"
platforms_csv="$(IFS=,; echo "${normalized[*]}")"
archs_csv="$(IFS=,; echo "${archs[@]}")"

has_amd64=false
has_arm64=false
for a in "${archs[@]}"; do
  [ "${a}" = "amd64" ] && has_amd64=true
  [ "${a}" = "arm64" ] && has_arm64=true
done

# ---- 元数据 -----------------------------------------------------------------
owner="${GITHUB_REPOSITORY_OWNER:-local-owner}"
owner_lower="$(printf '%s' "${owner}" | tr '[:upper:]' '[:lower:]')"
image_name="ghcr.io/${owner_lower}/dsh-web"

date_shanghai="$(TZ=Asia/Shanghai date +%Y%m%d 2>/dev/null || date -u +%Y%m%d)"

short_sha=""
if command -v git >/dev/null 2>&1 && git rev-parse --short HEAD >/dev/null 2>&1; then
  short_sha="$(git rev-parse --short HEAD)"
fi

git_tag=""
if [ "${EVENT_NAME:-}" = "push" ] && [ "${GITHUB_REF_TYPE:-}" = "tag" ] && [ -n "${GITHUB_REF_NAME:-}" ]; then
  git_tag="${GITHUB_REF_NAME}"
fi

log "platforms=${platforms_csv} release_type=${release_type} dsh_version=${dsh_version} extra_plugins=${extra_plugins:-<无>}"

# ---- 镜像 dsh.plugins 标签：按 dsh_version 映射初始组合（latest 最终由 precheck 覆写输出） ----
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./builtin-plugin-matrix.sh
source "${SCRIPT_DIR}/builtin-plugin-matrix.sh"
if [ "${dsh_version}" = "latest" ]; then
  dockerfile_path="${DOCKERFILE_PATH:-scripts/dsh-web-builder/docker/Dockerfile}"
  sidebar_ver="$(awk -F= '/^ARG SIDEBAR_VERSION=/{print $2; exit}' "${dockerfile_path}" | tr -d '[:space:]')"
  auth_ver="$(awk -F= '/^ARG AUTH_PLUGIN_VERSION=/{print $2; exit}' "${dockerfile_path}" | tr -d '[:space:]')"
  [ -n "${sidebar_ver}" ] && [ -n "${auth_ver}" ] || die "无法从 ${dockerfile_path} 读取内置插件默认版本"
else
  select_builtin_plugins "${dsh_version}"
  sidebar_ver="${BUILTIN_SIDEBAR_VERSION}"
  auth_ver="${BUILTIN_AUTH_PLUGIN_VERSION}"
fi
plugins_label="dsh-better-sidebar@${sidebar_ver},dsh-web-startup-auth@${auth_ver}"
if [ -n "${extra_plugins}" ]; then
  plugins_label="${plugins_label},${extra_plugins}"
fi
emit "plugins_label" "${plugins_label}"

emit "matrix" "${matrix}"
emit "platforms" "${platforms_csv}"
emit "archs" "${archs_csv}"
emit "has_amd64" "${has_amd64}"
emit "has_arm64" "${has_arm64}"
emit "release_type" "${release_type}"
emit "dsh_version" "${dsh_version}"
emit "extra_plugins" "${extra_plugins}"
emit "image_name" "${image_name}"
emit "date" "${date_shanghai}"
emit "short_sha" "${short_sha}"
emit "git_tag" "${git_tag}"
emit "dsh_default_version" "${DSH_DEFAULT_VERSION}"