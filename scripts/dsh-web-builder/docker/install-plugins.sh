#!/usr/bin/env bash
# =============================================================================
# 构建期额外插件安装脚本
#
#   从环境变量 DSH_EXTRA_PLUGINS 读取英文逗号分隔的插件规格，逐个执行
#   `dsh plugin --profile web add <规格>`。每个规格单独安装，失败项一目了然。
#
#   规则：
#     - 规格原样透传，不改写
#     - 去除首尾空白与空项；同一规格重复出现只装一次
#     - 出现中文逗号、换行等明显误输入时给出清晰报错并失败
#     - 与内置插件（dsh-better-sidebar、dsh-web-startup-auth）同包视为冲突，直接失败
#     - 任何一个插件安装失败（含超时）都必须让构建失败，不降级为警告
# =============================================================================
set -euo pipefail

# 内置插件包名（版本由 Dockerfile 的 SIDEBAR_VERSION / AUTH_PLUGIN_VERSION 决定）
readonly BUILTIN_PLUGINS=("dsh-better-sidebar" "dsh-web-startup-auth")
# 单个插件安装的超时时间（秒）；无 TTY 的构建环境需要超时保护，避免挂死
readonly INSTALL_TIMEOUT="${PLUGIN_INSTALL_TIMEOUT:-900}"

log() { printf '[install-plugins] %s\n' "$*"; }
err() { printf '[install-plugins] ERROR: %s\n' "$*" >&2; }

raw="${DSH_EXTRA_PLUGINS:-}"
# 去除整体首尾空白
raw="${raw#"${raw%%[![:space:]]*}"}"
raw="${raw%"${raw##*[![:space:]]}"}"

if [[ -z "${raw}" ]]; then
  log "DSH_EXTRA_PLUGINS 为空，跳过额外插件安装"
  exit 0
fi

# 明显误输入检查：中文逗号、换行、制表符等，给出能定位问题的报错
if [[ "${raw}" == *"，"* || "${raw}" == *"、"* ]]; then
  err "DSH_EXTRA_PLUGINS 中出现了中文逗号/顿号（，或、），请改用英文逗号分隔"
  err "当前值：${raw}"
  exit 1
fi

if [[ "${raw}" == *$'\n'* || "${raw}" == *$'\r'* ]]; then
  err "DSH_EXTRA_PLUGINS 中出现了换行符，请改为单行、英文逗号分隔"
  exit 1
fi

if [[ "${raw}" == *$'\t'* ]]; then
  err "DSH_EXTRA_PLUGINS 中出现了制表符，请改用空格分隔参数或去掉多余空白"
  exit 1
fi

# 提取规格对应的包名：用于内置插件冲突检测。
# 支持 npm 规格：name / name@version / @scope/name / @scope/name@version
# git/https/本地路径等规格无法可靠提取包名，返回空（交由安装阶段校验）
package_name_of_spec() {
  local spec="$1"
  if [[ "${spec}" == @*/* ]]; then
    # scoped 包：@scope/name 或 @scope/name@version
    local rest="${spec#@}"
    local name_part="${rest%%@*}"
    printf '@%s' "${name_part}"
    return 0
  fi
  case "${spec}" in
    git+*|git:*|github:*|gitlab:*|bitbucket:*|http://*|https://*|file:*|link:*|/*|./*|../*|*:* )
      return 0
      ;;
  esac
  printf '%s' "${spec%%@*}"
}

declare -A seen=()
declare -a specs=()

IFS=',' read -r -a parts <<< "${raw}"
for part in "${parts[@]}"; do
  # 去除首尾空白（含空格）
  part="${part#"${part%%[![:space:]]*}"}"
  part="${part%"${part##*[![:space:]]}"}"
  if [[ -z "${part}" ]]; then
    continue
  fi

  pkg="$(package_name_of_spec "${part}")"
  for builtin in "${BUILTIN_PLUGINS[@]}"; do
    if [[ "${pkg}" == "${builtin}" ]]; then
      err "DSH_EXTRA_PLUGINS 与内置插件冲突：${part}（${builtin} 已由镜像内置）"
      exit 1
    fi
  done

  if [[ -n "${seen[${part}]:-}" ]]; then
    log "跳过重复规格：${part}"
    continue
  fi
  seen["${part}"]=1
  specs+=("${part}")
done

if [[ ${#specs[@]} -eq 0 ]]; then
  log "DSH_EXTRA_PLUGINS 只包含空项，跳过额外插件安装"
  exit 0
fi

log "待安装额外插件（${#specs[@]} 个）：${specs[*]}"

for spec in "${specs[@]}"; do
  log ">>> dsh plugin --profile web add ${spec}"
  if ! timeout "${INSTALL_TIMEOUT}" dsh plugin --profile web add "${spec}"; then
    err "插件安装失败：${spec}（超时 ${INSTALL_TIMEOUT}s 或退出码非 0）"
    exit 1
  fi
  log "<<< 安装成功：${spec}"
done

log "全部额外插件安装完成"