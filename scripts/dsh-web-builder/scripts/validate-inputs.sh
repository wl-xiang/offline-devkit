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
#   INPUT_TARGET_CODEC       预装语言运行时组合（与 Build DevContainer 同款选项；
#                            dsh-web 沿用镜像固定版本：node24=Node.js 26 恒装、
#                            golang1.26 / golang1.20=Go 1.27.5、python3.13=Python 3.13）
#   INPUT_PIP_PACKAGES       pip 附加包（$ 分隔；需 python3.13）
#   INPUT_NPM_PACKAGES       npm 附加全局包（$ 分隔；Node 恒装无前提）
#   INPUT_GOLANG_MODS        Go modules 预下载（$ 分隔；需 golang）
#   INPUT_APT_PACKAGES       APT 附加包（空格分隔）
#   INPUT_CUSTOM_INSTALL_CMD 镜像内自定义安装命令
#   INPUT_ENABLE_PLAYWRIGHT  预装 Playwright + chromium（需 python3.13）
#   INPUT_ENABLE_ORACLE_INSTANTCLIENT  Oracle Instant Client 模式（none / runtime_deps_only / full；需 python3.13）
#   INPUT_ENABLE_FE_FRAMEWORK          前端预设（none / vue / react，仅依赖不装项目模板）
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

# 去除首尾空白
trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "${s}"
}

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

# ---- target_codec（与 Build DevContainer 同款选项；dsh-web 沿用镜像固定版本）----
# node24 / none 在 dsh-web 中等价（Node.js 为 dsh 运行必需，恒装）；选项中的
# 版本号仅表示语言：python3.13=Python 3.13、golang1.26 / golang1.20=Go 1.27.5。
readonly TARGET_CODEC_DEFAULT="python3.13 + golang1.26 + node24(npm+pnpm+npx)"
readonly TARGET_CODEC_CHOICES=(
  "python3.13"
  "python3.13 + node24(npm+pnpm+npx)"
  "golang1.26"
  "golang1.26 + node24(npm+pnpm+npx)"
  "python3.13 + golang1.26"
  "python3.13 + golang1.26 + node24(npm+pnpm+npx)"
  "none"
  "node24"
  "golang1.20"
  "python3.13 + golang1.20"
)

target_codec="$(trim "${INPUT_TARGET_CODEC:-}")"
[ -n "${target_codec}" ] || target_codec="${TARGET_CODEC_DEFAULT}"
codec_ok=0
for c in "${TARGET_CODEC_CHOICES[@]}"; do
  if [ "${target_codec}" = "${c}" ]; then codec_ok=1; break; fi
done
if [ "${codec_ok}" -ne 1 ]; then
  die "target_codec 只允许以下选项：${TARGET_CODEC_CHOICES[*]}（收到：${target_codec}）"
fi

python_enabled=false
case "${target_codec}" in *python3.13*) python_enabled=true ;; esac
go_enabled=false
case "${target_codec}" in *golang*) go_enabled=true ;; esac

if [ "${python_enabled}" = "true" ]; then
  base_image="python:3.13-slim-bookworm"
else
  base_image="debian:bookworm-slim"
fi

# ---- pip_packages（$ 分隔；包名会拼进 Dockerfile RUN，须严格校验字符集）------
# 允许 name[extra] 与 ==/>=/<=/!=/~=/</>/> 版本说明符；输出时逐个加双引号，
# Dockerfile 里经 eval 安装（>= 等比较符不加引号会被 shell 当成重定向）。
readonly PIP_PACKAGE_RE='^[A-Za-z0-9][A-Za-z0-9._-]*(\[[A-Za-z0-9,._-]+\])?((==|=|<=|>=|<|>|!=|~=)[A-Za-z0-9][A-Za-z0-9._*+-]*)?$'
pip_pkgs=()
pip_raw="$(trim "${INPUT_PIP_PACKAGES:-}")"
if [ -n "${pip_raw}" ]; then
  if [ "${python_enabled}" != "true" ]; then
    die "pip_packages 需要 target_codec 预装 Python（python3.13 系列）"
  fi
  IFS='$' read -r -a _pip_parts <<< "${pip_raw}"
  for t in "${_pip_parts[@]}"; do
    t="$(trim "${t}")"
    [ -n "${t}" ] || continue
    if ! [[ "${t}" =~ ${PIP_PACKAGE_RE} ]]; then
      die "pip 包名非法（仅允许 name[extra]，可带 ==/>=/<=/!=/~=/</> 版本；多个包请用 \$ 分隔）: ${t}"
    fi
    pip_pkgs+=("\"${t}\"")
  done
fi
pip_packages_out="${pip_pkgs[*]:-}"

# ---- npm_packages（$ 分隔；Node.js 恒装，无 target_codec 前提）---------------
readonly NPM_PACKAGE_RE='^(@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*(@[a-z0-9][a-z0-9._-]*)?$'
npm_pkgs=()
npm_raw="$(trim "${INPUT_NPM_PACKAGES:-}")"
if [ -n "${npm_raw}" ]; then
  IFS='$' read -r -a _npm_parts <<< "${npm_raw}"
  for t in "${_npm_parts[@]}"; do
    t="$(trim "${t}")"
    [ -n "${t}" ] || continue
    if ! [[ "${t}" =~ ${NPM_PACKAGE_RE} ]]; then
      die "npm 包名非法（仅允许 name / @scope/name，可带 @版本；多个包请用 \$ 分隔）: ${t}"
    fi
    npm_pkgs+=("${t}")
  done
fi
npm_packages_out="${npm_pkgs[*]:-}"

# ---- golang_mods（$ 分隔；需 target_codec 含 golang）-------------------------
readonly GO_MODULE_RE='^[A-Za-z0-9][A-Za-z0-9._~/-]*(@[A-Za-z0-9._+~-]+)?$'
go_mods=()
golang_mods_raw="$(trim "${INPUT_GOLANG_MODS:-}")"
if [ -n "${golang_mods_raw}" ]; then
  if [ "${go_enabled}" != "true" ]; then
    die "golang_mods 需要 target_codec 预装 Golang（golang1.26 / golang1.20 系列）"
  fi
  IFS='$' read -r -a _mod_parts <<< "${golang_mods_raw}"
  for t in "${_mod_parts[@]}"; do
    t="$(trim "${t}")"
    [ -n "${t}" ] || continue
    if ! [[ "${t}" =~ ${GO_MODULE_RE} ]]; then
      die "Go 模块名非法（仅允许模块路径，可带 @版本，如 github.com/gin-gonic/gin@v1.10.0；多个模块请用 \$ 分隔）: ${t}"
    fi
    go_mods+=("${t}")
  done
fi
golang_mods_out="${go_mods[*]:-}"

# ---- apt_packages（空格分隔）-------------------------------------------------
readonly APT_PACKAGE_RE='^[A-Za-z0-9][A-Za-z0-9.+-]*$'
apt_pkgs=()
apt_raw="$(trim "${INPUT_APT_PACKAGES:-}")"
if [[ "${apt_raw}" == *$'\n'* || "${apt_raw}" == *$'\r'* ]]; then
  die "apt_packages 不能包含换行符，请用空格分隔"
fi
for t in ${apt_raw}; do
  if ! [[ "${t}" =~ ${APT_PACKAGE_RE} ]]; then
    die "APT 包名非法（仅允许小写包名字符，空格分隔）: ${t}"
  fi
  apt_pkgs+=("${t}")
done
apt_packages_out="${apt_pkgs[*]:-}"

# ---- custom_install_cmd（镜像内自定义安装命令）-------------------------------
custom_install_cmd="$(trim "${INPUT_CUSTOM_INSTALL_CMD:-}")"
if [[ "${custom_install_cmd}" == *$'\n'* || "${custom_install_cmd}" == *$'\r'* ]]; then
  die "custom_install_cmd 不能包含换行符"
fi

# ---- enable_playwright（boolean；需 python3.13）------------------------------
enable_playwright="$(trim "${INPUT_ENABLE_PLAYWRIGHT:-}")"
case "${enable_playwright}" in
  true|True|TRUE|1) enable_playwright="true" ;;
  ''|false|False|FALSE|0) enable_playwright="false" ;;
  *) die "enable_playwright 只允许 true / false，收到：${enable_playwright}" ;;
esac
if [ "${enable_playwright}" = "true" ] && [ "${python_enabled}" != "true" ]; then
  die "enable_playwright 需要 target_codec 预装 Python（python3.13 系列）"
fi

# ---- enable_oracle_instantclient（choice；需 python3.13）---------------------
oracle_mode="$(trim "${INPUT_ENABLE_ORACLE_INSTANTCLIENT:-}")"
[ -n "${oracle_mode}" ] || oracle_mode="none"
case "${oracle_mode}" in
  none|runtime_deps_only|full) ;;
  *) die "enable_oracle_instantclient 只允许 none / runtime_deps_only / full，收到：${oracle_mode}" ;;
esac
if [ "${oracle_mode}" != "none" ] && [ "${python_enabled}" != "true" ]; then
  die "enable_oracle_instantclient=${oracle_mode} 需要 target_codec 预装 Python（python3.13 系列）"
fi

# ---- enable_fe_framework（choice；仅依赖预设，不装项目模板）------------------
readonly FE_VUE_PACKAGES=("vite-plus" "vue-tsc" "stylelint" "@commitlint/cli" "@commitlint/config-conventional" "rollup-plugin-visualizer" "shadcn-vue" "tailwindcss" "@tailwindcss/cli")
readonly FE_REACT_PACKAGES=("vite-plus" "stylelint" "@commitlint/cli" "@commitlint/config-conventional" "rollup-plugin-visualizer" "shadcn" "tailwindcss" "@tailwindcss/cli")
fe_framework="$(trim "${INPUT_ENABLE_FE_FRAMEWORK:-}")"
[ -n "${fe_framework}" ] || fe_framework="none"
case "${fe_framework}" in
  none) fe_global_packages="" ;;
  vue) fe_global_packages="${FE_VUE_PACKAGES[*]}" ;;
  react) fe_global_packages="${FE_REACT_PACKAGES[*]}" ;;
  *) die "enable_fe_framework 只允许 none / vue / react，收到：${fe_framework}" ;;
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

log "platforms=${platforms_csv} release_type=${release_type} dsh_version=${dsh_version} extra_plugins=${extra_plugins:-<无>} target_codec=${target_codec}"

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
emit "target_codec" "${target_codec}"
emit "python_enabled" "${python_enabled}"
emit "go_enabled" "${go_enabled}"
emit "base_image" "${base_image}"
emit "pip_packages" "${pip_packages_out}"
emit "npm_packages" "${npm_packages_out}"
emit "golang_mods" "${golang_mods_out}"
emit "apt_packages" "${apt_packages_out}"
emit "custom_install_cmd" "${custom_install_cmd}"
emit "enable_playwright" "${enable_playwright}"
emit "enable_oracle_instantclient" "${oracle_mode}"
emit "enable_fe_framework" "${fe_framework}"
emit "fe_global_packages" "${fe_global_packages}"
emit "image_name" "${image_name}"
emit "date" "${date_shanghai}"
emit "short_sha" "${short_sha}"
emit "git_tag" "${git_tag}"
emit "dsh_default_version" "${DSH_DEFAULT_VERSION}"