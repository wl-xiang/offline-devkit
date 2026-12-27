#!/usr/bin/env bash
# =============================================================================
# 合并多架构 manifest 标签（ghcr 模式，所有平台都构建成功后执行）
#
# 输入（环境变量）：
#   IMAGE_NAME  镜像名（不含标签），如 ghcr.io/owner/dsh-web
#   SOURCES     各平台已推送的架构标签（英文逗号分隔）
#   TARGET_TAGS 要合并出的多架构标签（英文逗号分隔）；留空时按下方规则自动推导
#
# 用 docker buildx imagetools create 把各单架构 manifest 组合为多架构 manifest list。
# 调用前需已 docker login 且已设置 buildx builder。
# =============================================================================
set -euo pipefail

log() { printf '[merge-manifest] %s\n' "$*"; }
die() { printf '[merge-manifest] ERROR: %s\n' "$*" >&2; exit 1; }

: "${IMAGE_NAME:?需要 IMAGE_NAME}"
: "${SOURCES:?需要 SOURCES（逗号分隔的架构标签）}"

command -v docker >/dev/null 2>&1 || die "未找到 docker"

src_args=()
IFS=',' read -r -a srcs <<< "${SOURCES}"
for s in "${srcs[@]}"; do
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  [ -n "${s}" ] || continue
  src_args+=("${IMAGE_NAME}:${s}")
done

[ "${#src_args[@]}" -gt 0 ] || die "SOURCES 为空"

# 合并出的目标标签（按设计文档 8.5 节）：
#   <日期>-dsh<版本>、dsh-<版本>、<git 短哈希>、latest（含 AMD64 时）、
#   latest-arm64（含 ARM64 时）、由标签触发时同名 Git 标签
# 若显式给出 TARGET_TAGS 环境变量则以它为准，否则按上述规则推导：
#   DATE / RESOLVED_VERSION 必填；SHORT_SHA / GIT_TAG / HAS_AMD64 / HAS_ARM64 可选
if [ -n "${TARGET_TAGS:-}" ]; then
  IFS=',' read -r -a tags <<< "${TARGET_TAGS}"
else
  : "${DATE:?需要 DATE（YYYYMMDD）或显式 TARGET_TAGS}"
  : "${RESOLVED_VERSION:?需要 RESOLVED_VERSION 或显式 TARGET_TAGS}"
  tags=("${DATE}-dsh${RESOLVED_VERSION}" "dsh-${RESOLVED_VERSION}")
  if [ -n "${SHORT_SHA:-}" ]; then
    tags+=("${SHORT_SHA}")
  fi
  if [ "${HAS_AMD64:-false}" = "true" ]; then
    tags+=("latest")
  fi
  if [ "${HAS_ARM64:-false}" = "true" ]; then
    tags+=("latest-arm64")
  fi
  if [ -n "${GIT_TAG:-}" ]; then
    tags+=("${GIT_TAG}")
  fi
fi
created=0
created_tags=()
for t in "${tags[@]}"; do
  t="${t#"${t%%[![:space:]]*}"}"
  t="${t%"${t##*[![:space:]]}"}"
  [ -n "${t}" ] || continue
  log "创建多架构标签 ${IMAGE_NAME}:${t} <- ${src_args[*]}"
  docker buildx imagetools create -t "${IMAGE_NAME}:${t}" "${src_args[@]}"
  created=$((created + 1))
  created_tags+=("${t}")
done

[ "${created}" -gt 0 ] || die "TARGET_TAGS 为空"

log "合并完成，共创建 ${created} 个标签"
log "校验第一个目标标签的 manifest：${IMAGE_NAME}:${tags[0]}"
docker buildx imagetools inspect "${IMAGE_NAME}:${tags[0]}" || true

# ---- Actions Summary（面向使用者）--------------------------------------------
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### 🚀 已推送到 GHCR · 多架构镜像"
    echo ""
    echo "| 项目 | 值 |"
    echo "|---|---|"
    echo "| 镜像名称 | \`${IMAGE_NAME}\` |"
    echo "| 合并的平台 | \`${SOURCES}\` |"
    echo "| 标签数量 | ${created} |"
    echo ""
    echo "#### 已创建的标签与拉取命令"
    echo ""
    echo "| 标签 | 拉取命令 |"
    echo "|---|---|"
    for t in "${created_tags[@]}"; do
      echo "| \`${t}\` | \`docker pull ${IMAGE_NAME}:${t}\` |"
    done
    echo ""
    echo "在服务器 \`.env\` 中设置 \`DSH_WEB_IMAGE=${IMAGE_NAME}:latest\`（或表中任一标签，多架构清单会自动选对架构），并设置 \`DSH_TRUSTED_HOSTS\`（必填，否则 403），然后 \`docker compose up -d\`。"
    if [ -n "${REPO_URL:-}" ]; then
      echo ""
      echo "完整部署手册：[scripts/dsh-web-builder/README.md](${REPO_URL}/blob/master/scripts/dsh-web-builder/README.md)"
    fi
    echo ""
  } >> "$GITHUB_STEP_SUMMARY"
fi