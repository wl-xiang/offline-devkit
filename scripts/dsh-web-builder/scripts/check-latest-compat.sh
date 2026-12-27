#!/usr/bin/env bash
# =============================================================================
# dsh 版本兼容性预检（构建之前执行）
#
#   两种模式（由 DSH_VERSION_REQUESTED 决定）：
#     - 未设置或为 latest：取 npm 上 @deepseek-ai/dsh@latest 的实际版本
#     - 固定版本：取该版本，并先确认 npm 上确实存在
#
#   随后读取两个内置插件最新版本声明的适配范围（dsh-better-sidebar 的
#   engines.dsh、dsh-web-startup-auth 的 peerDependencies["@deepseek-ai/dsh"]），
#   按 dsh 自身的 semver 语义（includePrerelease）比对。任一个不满足立即失败，
#   避免白跑一趟完整构建。
#
#   输入：DSH_VERSION_REQUESTED（可选，默认 latest）
#         DSH_DEFAULT_VERSION（可选，用于提示信息）
#   输出：$GITHUB_OUTPUT 写入 resolved_version=<实际要安装的 dsh 版本>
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

sidebar_version="$(npm view "${SIDEBAR_PKG}@latest" version 2>/dev/null | tr -d '[:space:]')"
[ -n "${sidebar_version}" ] || die "无法查询 ${SIDEBAR_PKG}@latest 的版本"
sidebar_range="$(npm view "${SIDEBAR_PKG}@${sidebar_version}" engines.dsh 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
log "${SIDEBAR_PKG}@${sidebar_version} engines.dsh = ${sidebar_range:-<空>}"

auth_version="$(npm view "${AUTH_PKG}@latest" version 2>/dev/null | tr -d '[:space:]')"
[ -n "${auth_version}" ] || die "无法查询 ${AUTH_PKG}@latest 的版本"
auth_range="$(npm view "${AUTH_PKG}@${auth_version}" peerDependencies --json 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const p=JSON.parse(s);process.stdout.write(String(p["@deepseek-ai/dsh"]||""))}catch{process.stdout.write("")}})' \
  | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
log "${AUTH_PKG}@${auth_version} peer @deepseek-ai/dsh = ${auth_range:-<空>}"

failed=0
if ! satisfies "${target_dsh}" "${sidebar_range}"; then
  printf '[latest-compat] %s@latest 声明适配范围 %s，不包含 dsh %s\n' "${SIDEBAR_PKG}" "${sidebar_range:-<空>}" "${target_dsh}" >&2
  failed=1
fi
if ! satisfies "${target_dsh}" "${auth_range}"; then
  printf '[latest-compat] %s@latest 声明适配范围 %s，不包含 dsh %s\n' "${AUTH_PKG}" "${auth_range:-<空>}" "${target_dsh}" >&2
  failed=1
fi

if [ "${failed}" -ne 0 ]; then
  die "dsh ${target_dsh} 尚未被内置插件声明适配，请等待插件适配，或改选固定版本（默认 ${DSH_DEFAULT_VERSION}）"
fi

log "dsh ${target_dsh} 已被两个内置插件声明适配"
emit "resolved_version" "${target_dsh}"