#!/usr/bin/env bash
# =============================================================================
# dsh 版本兼容性预检（构建之前执行）
#
#   两种模式（由 DSH_VERSION_REQUESTED 决定）：
#     - 未设置或为 latest：取 npm 上 @deepseek-ai/dsh@latest 的实际版本
#     - 固定版本：取该版本，并先确认 npm 上确实存在
#
#   内置插件版本由同目录 builtin-plugin-matrix.sh 按目标 dsh 版本线映射（可用环境变量
#   SIDEBAR_VERSION / AUTH_PLUGIN_VERSION / ALLOW_AUTH_VERSION_EXEMPTION 覆盖）。
#   - dsh-better-sidebar 必须原生声明 engines.dsh 适配目标版本；
#   - dsh-web-startup-auth 优先原生声明（peerDependencies["@deepseek-ai/dsh"]）；对尚未声明
#     适配的 0.4 线组合，映射表显式开启 dsh 官方 allow-version 精确版本豁免（试验性实测）。
#
#   输入：DSH_VERSION_REQUESTED（可选，默认 latest）
#         DSH_DEFAULT_VERSION（可选，用于提示信息）
#         EXTRA_PLUGINS（可选，仅用于拼接 plugins_label 输出）
#         SIDEBAR_VERSION / AUTH_PLUGIN_VERSION / ALLOW_AUTH_VERSION_EXEMPTION（可选覆盖）
#   输出：$GITHUB_OUTPUT 写入 resolved_version / sidebar_version / auth_plugin_version /
#         allow_auth_version_exemption / plugins_label
# =============================================================================
set -euo pipefail

readonly SIDEBAR_PKG="dsh-better-sidebar"
readonly AUTH_PKG="dsh-web-startup-auth"
readonly DSH_PKG="@deepseek-ai/dsh"
readonly SEMVER_SPEC="semver@7.7.2"
readonly DSH_DEFAULT_VERSION="${DSH_DEFAULT_VERSION:-0.3.0-rc.5}"

log() { printf '[latest-compat] %s\n' "$*"; }
die() { printf '[latest-compat] ERROR: %s\n' "$*" >&2; exit 1; }

command -v npm >/dev/null 2>&1 || die "需要 npm 来查询 registry"
command -v npx >/dev/null 2>&1 || die "需要 npx 来运行 semver"

emit() {
  local key="$1" value="$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "${key}" "${value}" >> "${GITHUB_OUTPUT}"
  fi
  printf '%s=%s\n' "${key}" "${value}"
}

# 安装一次 semver 包到临时目录，后续都用本地 bin（避免多次 npx 下载）
tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
npm install --prefix "${tmpdir}" --no-save --no-audit --no-fund "${SEMVER_SPEC}" >/dev/null 2>&1 \
  || die "安装 ${SEMVER_SPEC} 失败（需要访问 npm registry）"
SEMVER_BIN="${tmpdir}/node_modules/.bin/semver"
[ -x "${SEMVER_BIN}" ] || die "找不到 semver 可执行文件"

# dsh 使用 semver.satisfies(v, range, { includePrerelease: true }) 判定兼容性，
# 这里用 semver CLI 的 -p (--include-prerelease) 保持同一语义
satisfies() {
  local version="$1" range="$2"
  [ -n "${range}" ] || return 1
  [ -n "$("${SEMVER_BIN}" -r "${range}" -p "${version}" 2>/dev/null)" ]
}

requested="${DSH_VERSION_REQUESTED:-latest}"
if [ "${requested}" = "latest" ] || [ -z "${requested}" ]; then
  target_dsh="$(npm view "${DSH_PKG}@latest" version 2>/dev/null | tr -d '[:space:]')"
  [ -n "${target_dsh}" ] || die "无法查询 ${DSH_PKG}@latest 的版本"
  log "npm 上 ${DSH_PKG}@latest = ${target_dsh}"
else
  target_dsh="${requested}"
  actual_dsh="$(npm view "${DSH_PKG}@${target_dsh}" version 2>/dev/null | tr -d '[:space:]')"
  [ -n "${actual_dsh}" ] || die "npm 上不存在 ${DSH_PKG}@${target_dsh}（请检查版本号是否写错）"
  [ "${actual_dsh}" = "${target_dsh}" ] || die "版本解析不一致：请求 ${target_dsh}，npm 返回 ${actual_dsh}"
  log "使用固定版本 ${DSH_PKG}@${target_dsh}（npm 上存在）"
fi

# 内置插件版本与目标 dsh 版本线联动（builtin-plugin-matrix.sh 为唯一映射表；
# 环境变量 SIDEBAR_VERSION / AUTH_PLUGIN_VERSION / ALLOW_AUTH_VERSION_EXEMPTION 可显式覆盖）。
# 对 auth 插件：若声明的 peer 范围已包含目标版本则原生安装；若不包含但映射表/调用方
# 允许 allow-version 豁免（当前仅限 0.4 线的试验性组合），则跳过预检拦截并交由
# Dockerfile allow-version + --dump-config 预检 + 运行时冒烟测试验证。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./builtin-plugin-matrix.sh
source "${SCRIPT_DIR}/builtin-plugin-matrix.sh"

select_builtin_plugins "${target_dsh}"
sidebar_version="${SIDEBAR_VERSION:-${BUILTIN_SIDEBAR_VERSION}}"
auth_version="${AUTH_PLUGIN_VERSION:-${BUILTIN_AUTH_PLUGIN_VERSION}}"
allow_auth_exemption="${ALLOW_AUTH_VERSION_EXEMPTION:-${BUILTIN_ALLOW_AUTH_EXEMPTION}}"
case "${allow_auth_exemption}" in
  true|false) ;;
  *) die "ALLOW_AUTH_VERSION_EXEMPTION 只能是 true 或 false，收到：${allow_auth_exemption}" ;;
esac

sidebar_range="$(npm view "${SIDEBAR_PKG}@${sidebar_version}" engines.dsh 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
[ -n "${sidebar_range}" ] || die "无法查询 ${SIDEBAR_PKG}@${sidebar_version} 的 engines.dsh"
log "${SIDEBAR_PKG}@${sidebar_version}（选用版本）engines.dsh = ${sidebar_range:-<空>}"

auth_range="$(npm view "${AUTH_PKG}@${auth_version}" peerDependencies --json 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const p=JSON.parse(s);process.stdout.write(String(p["@deepseek-ai/dsh"]||""))}catch{process.stdout.write("")}})' \
  | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
[ -n "${auth_range}" ] || die "无法查询 ${AUTH_PKG}@${auth_version} 的 peerDependencies"
log "${AUTH_PKG}@${auth_version}（选用版本）peer @deepseek-ai/dsh = ${auth_range:-<空>}"

failed=0
if ! satisfies "${target_dsh}" "${sidebar_range}"; then
  printf '[latest-compat] %s@%s 声明适配范围 %s，不包含 dsh %s\n' "${SIDEBAR_PKG}" "${sidebar_version}" "${sidebar_range:-<空>}" "${target_dsh}" >&2
  failed=1
fi

final_auth_exemption=false
if ! satisfies "${target_dsh}" "${auth_range}"; then
  if [ "${allow_auth_exemption}" = "true" ]; then
    final_auth_exemption=true
    log "WARNING: ${AUTH_PKG}@${auth_version} 声明范围 ${auth_range} 不包含 dsh ${target_dsh}，已按配置启用官方 allow-version 精确版本豁免（--accept-risk）进行试验性实测，最终结果以构建预检与冒烟测试为准"
  else
    printf '[latest-compat] %s@%s 声明适配范围 %s，不包含 dsh %s\n' "${AUTH_PKG}" "${auth_version}" "${auth_range:-<空>}" "${target_dsh}" >&2
    failed=1
  fi
fi

if [ "${failed}" -ne 0 ]; then
  die "dsh ${target_dsh} 尚未被内置插件声明适配，且未启用豁免，请改选其他固定版本"
fi

plugins_label="${SIDEBAR_PKG}@${sidebar_version},${AUTH_PKG}@${auth_version}"
if [ -n "${EXTRA_PLUGINS:-}" ]; then
  plugins_label="${plugins_label},${EXTRA_PLUGINS}"
fi
if [ "${final_auth_exemption}" = "true" ]; then
  log "dsh ${target_dsh} 将通过 sidebar 原生适配 + auth 精确版本豁免组合实测"
else
  log "dsh ${target_dsh} 已被两个内置插件原生声明适配"
fi
emit "resolved_version" "${target_dsh}"
emit "sidebar_version" "${sidebar_version}"
emit "auth_plugin_version" "${auth_version}"
emit "allow_auth_version_exemption" "${final_auth_exemption}"
emit "plugins_label" "${plugins_label}"