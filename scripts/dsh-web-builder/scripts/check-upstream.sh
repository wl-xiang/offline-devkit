#!/usr/bin/env bash
# =============================================================================
# 定时检查上游 dsh 新版本（每周一 9:00 北京时间，由 workflow schedule 触发）
#
#   1. 读取 workflow 中 dsh_version 的默认值（当前默认固定版本）
#   2. 查询 npm 上 @deepseek-ai/dsh 的全部版本、以及两个内置插件最新版本的适配范围
#   3. 找出「高于默认值、且两个内置插件都已声明适配」的最高版本
#   4. 若存在，且没有同样内容的未关闭 Issue，则创建一个 Issue 提醒维护者评估是否前移默认值
#
#   只提醒，不自动构建。默认只打印计划；加 --dry-run 也仅打印不创建 Issue。
#
# 输入（环境变量）：GITHUB_REPOSITORY（owner/repo）、GH_TOKEN（创建 Issue 用）
# 用法：check-upstream.sh [--dry-run]
# =============================================================================
set -euo pipefail

readonly DSH_PKG="@deepseek-ai/dsh"
readonly SIDEBAR_PKG="dsh-better-sidebar"
readonly AUTH_PKG="dsh-web-startup-auth"
readonly SEMVER_SPEC="semver@7.7.2"
readonly ISSUE_LABEL="dsh-upstream"
readonly WORKFLOW_FILE="${WORKFLOW_FILE:-.github/workflows/build-dsh-web.yml}"

DRY_RUN=0
for arg in "$@"; do
  case "${arg}" in
    --dry-run) DRY_RUN=1 ;;
    *) echo "[check-upstream] 未知参数：${arg}" >&2; exit 2 ;;
  esac
done

log() { printf '[check-upstream] %s\n' "$*"; }
die() { printf '[check-upstream] ERROR: %s\n' "$*" >&2; exit 1; }

command -v npm >/dev/null 2>&1 || die "需要 npm"
command -v node >/dev/null 2>&1 || die "需要 node"

# ---- 当前默认版本：从 workflow 的 dsh_version 输入默认值读取 -----------------
default_version=""
if [ -n "${DEFAULT_DSH_VERSION:-}" ]; then
  default_version="${DEFAULT_DSH_VERSION}"
elif [ -f "${WORKFLOW_FILE}" ]; then
  default_version="$(awk '
    /^[[:space:]]*dsh_version:/ { f=1 }
    f && /^[[:space:]]*default:/ {
      sub(/^[[:space:]]*default:[[:space:]]*/, "");
      gsub(/^[\x27"]|[\x27"]$/, "");
      print; exit
    }
  ' "${WORKFLOW_FILE}")"
fi
[ -n "${default_version}" ] || die "无法确定当前默认 dsh 版本（请检查 ${WORKFLOW_FILE} 中 dsh_version 的 default）"
log "当前默认 dsh 版本：${default_version}"

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
npm install --prefix "${tmpdir}" --no-save --no-audit --no-fund "${SEMVER_SPEC}" >/dev/null 2>&1 \
  || die "安装 ${SEMVER_SPEC} 失败（需要访问 npm registry）"
SEMVER_BIN="${tmpdir}/node_modules/.bin/semver"
[ -x "${SEMVER_BIN}" ] || die "找不到 semver 可执行文件"

# ---- 两个内置插件最新版本的适配范围 -----------------------------------------
sidebar_version="$(npm view "${SIDEBAR_PKG}@latest" version 2>/dev/null | tr -d '[:space:]')"
[ -n "${sidebar_version}" ] || die "无法查询 ${SIDEBAR_PKG}@latest"
sidebar_range="$(npm view "${SIDEBAR_PKG}@${sidebar_version}" engines.dsh 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

auth_version="$(npm view "${AUTH_PKG}@latest" version 2>/dev/null | tr -d '[:space:]')"
[ -n "${auth_version}" ] || die "无法查询 ${AUTH_PKG}@latest"
auth_range="$(npm view "${AUTH_PKG}@${auth_version}" peerDependencies --json 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const p=JSON.parse(s);process.stdout.write(String(p["@deepseek-ai/dsh"]||""))}catch{process.stdout.write("")}})' \
  | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

log "${SIDEBAR_PKG}@${sidebar_version} engines.dsh = ${sidebar_range:-<空>}"
log "${AUTH_PKG}@${auth_version} peer @deepseek-ai/dsh = ${auth_range:-<空>}"

if [ -z "${sidebar_range}" ] || [ -z "${auth_range}" ]; then
  die "插件未声明适配范围，无法判定兼容性"
fi

# ---- 找出所有「高于默认值且两个插件都适配」的 dsh 版本 ----------------------
mapfile -t all_versions < <(npm view "${DSH_PKG}" versions --json 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{for(const v of JSON.parse(s))console.log(v)}catch{}})')

[ "${#all_versions[@]}" -gt 0 ] || die "无法获取 ${DSH_PKG} 的版本列表"

# dsh 自身用 semver.satisfies(v, range, { includePrerelease: true })，
# 这里用 semver CLI 的 -p 保持一致语义；多个 -r 取交集
mapfile -t candidates < <("${SEMVER_BIN}" -r ">${default_version}" -r "${sidebar_range}" -r "${auth_range}" -p "${all_versions[@]}" 2>/dev/null || true)

highest=""
if [ "${#candidates[@]}" -gt 0 ]; then
  # 按 semver 升序排列后取最大值（semver --sort 支持）
  highest="$("${SEMVER_BIN}" -r ">${default_version}" -r "${sidebar_range}" -r "${auth_range}" -p --sort "${all_versions[@]}" 2>/dev/null | tail -n1 || true)"
fi

if [ -z "${highest}" ]; then
  log "没有发现「高于默认值 ${default_version} 且两个内置插件都已适配」的新版本，无需提醒"
  exit 0
fi

log "发现可前移的 dsh 新版本：${highest}（高于默认值 ${default_version}，两个内置插件均已声明适配）"

# ---- 去重：已有同内容的未关闭 Issue 则不重复创建 ----------------------------
title="[dsh 上游版本提醒] @deepseek-ai/dsh ${highest} 已被内置插件适配"
if [ "${DRY_RUN}" -eq 1 ]; then
  log "[dry-run] 将创建 Issue：${title}"
  exit 0
fi

command -v gh >/dev/null 2>&1 || die "需要 gh CLI 创建 Issue（可加 --dry-run 仅打印）"
: "${GITHUB_REPOSITORY:?需要 GITHUB_REPOSITORY（owner/repo）}"

existing="$(gh issue list --repo "${GITHUB_REPOSITORY}" --state open --label "${ISSUE_LABEL}" --limit 100 --json number,title 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const list=JSON.parse(s);const t=process.argv[1];const hit=list.find(i=>String(i.title||"").includes(t));process.stdout.write(hit?String(hit.number):"")}catch{}}, process.argv[1])' "${highest}" || true)"

if [ -n "${existing}" ]; then
  log "已存在未关闭的同内容 Issue #${existing}，跳过创建"
  exit 0
fi

# 标签不存在时先创建（失败不致命）
gh label create "${ISSUE_LABEL}" --repo "${GITHUB_REPOSITORY}" --color 1D76DB \
  --description "DSH 上游新版本提醒（自动创建）" >/dev/null 2>&1 || true

body="$(cat <<EOF
自动检查发现 npm 上存在**高于当前默认值、且两个内置插件都已声明适配**的 \`@deepseek-ai/dsh\` 版本。

| 项 | 值 |
|---|---|
| 可前移的新版本 | \`${highest}\` |
| 当前 workflow 默认值 | \`${default_version}\` |
| ${SIDEBAR_PKG} | \`${sidebar_version}\`（engines.dsh \`${sidebar_range}\`） |
| ${AUTH_PKG} | \`${auth_version}\`（peer \`${auth_range}\`） |

## 需要维护者评估是否前移默认值

如确认前移，请**同时**修改三处并保持一致：

1. \`.github/workflows/build-dsh-web.yml\`：\`dsh_version\` 的默认值，并在 options 里追加新版本
2. \`scripts/dsh-web-builder/docker/Dockerfile\`：\`DSH_VERSION\` / \`DSH_LABEL_VERSION\` 默认值，以及两个内置插件的默认版本（如有新版本）
3. \`scripts/dsh-web-builder/README.md\`：版本适配表

> 本提醒只做提示，不会自动构建；插件版本声明适配不等于实际运行验证通过，请按 README 做一次构建 + 冒烟测试后再前移。
EOF
)"

gh issue create --repo "${GITHUB_REPOSITORY}" --title "${title}" --body "${body}" --label "${ISSUE_LABEL}"
log "已创建 Issue：${title}"