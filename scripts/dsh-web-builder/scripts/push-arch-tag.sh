#!/usr/bin/env bash
# =============================================================================
# ghcr 模式：把已通过冒烟测试的本地镜像打上架构标签并推送到 GHCR
#   标签：<日期>-dsh<版本>-<架构>（例如 20261227-dsh0.3.0-rc.5-amd64）
#   多架构标签由 merge-manifest.sh 在所有平台都成功后合并
#
# 输入（环境变量）：
#   IMAGE            本地镜像标签（默认 dsh-web:local）
#   IMAGE_NAME       镜像名（不含标签），如 ghcr.io/owner/dsh-web
#   DATE             构建日期（YYYYMMDD）
#   RESOLVED_VERSION dsh 实际版本
#   ARCH             amd64 / arm64
# 调用前需已 docker login ghcr.io
# =============================================================================
set -euo pipefail

log() { printf '[push-arch-tag] %s\n' "$*"; }
die() { printf '[push-arch-tag] ERROR: %s\n' "$*" >&2; exit 1; }

IMAGE="${IMAGE:-dsh-web:local}"
: "${IMAGE_NAME:?需要 IMAGE_NAME}"
: "${DATE:?需要 DATE}"
: "${RESOLVED_VERSION:?需要 RESOLVED_VERSION}"
: "${ARCH:?需要 ARCH}"

command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker image inspect "${IMAGE}" >/dev/null 2>&1 || die "本地不存在镜像 ${IMAGE}"

arch_tag="${DATE}-dsh${RESOLVED_VERSION}-${ARCH}"
log "docker tag ${IMAGE} ${IMAGE_NAME}:${arch_tag}"
docker tag "${IMAGE}" "${IMAGE_NAME}:${arch_tag}"
log "docker push ${IMAGE_NAME}:${arch_tag}"
docker push "${IMAGE_NAME}:${arch_tag}"
log "已推送 ${IMAGE_NAME}:${arch_tag}"