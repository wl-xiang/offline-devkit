#!/usr/bin/env bash
# =============================================================================
# artifact 模式：导出离线镜像包
#
#   对已通过冒烟测试的本地镜像：
#     1. docker tag 为 dsh-web:local 并 docker save，再 docker load 回读确认可重新导入
#     2. 用 Docker 20.10 守护进程容器（docker:20.10-dind）再验证一次 docker load，
#        保证旧版本 Docker（内网很常见）也能导入
#     3. 压缩为 image-<arch>.tar.gz
#     4. 与 docker-compose.yml、预填好的 .env、README.md 一起打包，并生成 SHA256SUMS
#
# 输入（环境变量）：
#   IMAGE        本地镜像标签（已构建并通过冒烟测试）
#   ARCH         amd64 / arm64
#   DSH_VERSION  实际 dsh 版本（用于 README 说明）
#   DATE         构建日期（YYYYMMDD）
#   OUT_DIR      输出目录（默认 dist/artifact-<arch>）
#   COMPOSE_FILE docker-compose.yml 路径
#   ENV_EXAMPLE  .env.example 路径
#   VERIFY_OLD_DOCKER 1=用 Docker 20.10 容器验证导入；0=跳过（默认 1）
# =============================================================================
set -euo pipefail

log() { printf '[pack-artifact] %s\n' "$*"; }
die() { printf '[pack-artifact] ERROR: %s\n' "$*" >&2; exit 1; }

: "${IMAGE:?需要 IMAGE（本地镜像标签）}"
: "${ARCH:?需要 ARCH（amd64 / arm64）}"
case "${ARCH}" in
  amd64|arm64) ;;
  *) die "ARCH 只允许 amd64 或 arm64，收到：${ARCH}" ;;
esac

DSH_VERSION="${DSH_VERSION:-unknown}"
DATE="${DATE:-$(date +%Y%m%d)}"
OUT_DIR="${OUT_DIR:-dist/artifact-${ARCH}}"
COMPOSE_FILE="${COMPOSE_FILE:-docker/docker-compose.yml}"
ENV_EXAMPLE="${ENV_EXAMPLE:-docker/.env.example}"
VERIFY_OLD_DOCKER="${VERIFY_OLD_DOCKER:-1}"
OLD_DOCKER_IMAGE="${OLD_DOCKER_IMAGE:-docker:20.10-dind}"

command -v docker >/dev/null 2>&1 || die "未找到 docker"
[ -f "${COMPOSE_FILE}" ] || die "找不到 compose 文件：${COMPOSE_FILE}"
[ -f "${ENV_EXAMPLE}" ] || die "找不到 .env.example：${ENV_EXAMPLE}"

rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

work_dir="$(mktemp -d)"
dind_name="dsh-old-docker-verify-$$"
cleanup() {
  docker rm -f "${dind_name}" >/dev/null 2>&1 || true
  rm -rf "${work_dir}"
}
trap cleanup EXIT

# ---- 1. 打上 dsh-web:local 标签并导出 ---------------------------------------
docker tag "${IMAGE}" dsh-web:local
log "docker save dsh-web:local"
docker save -o "${work_dir}/image.tar" dsh-web:local

# ---- 2. 回读确认可重新导入 --------------------------------------------------
log "docker load 回读验证"
docker load -i "${work_dir}/image.tar" >/dev/null
loaded_id="$(docker image inspect dsh-web:local --format '{{.Id}}')"
saved_id="$(docker image inspect "${IMAGE}" --format '{{.Id}}')"
[ "${loaded_id}" = "${saved_id}" ] || die "回读后的镜像 ID 不一致：${loaded_id} vs ${saved_id}"
log "回读验证通过（image id ${loaded_id}）"

# ---- 3. 用 Docker 20.10 验证导入（旧版本 Docker 可能不识别新格式）----------
if [ "${VERIFY_OLD_DOCKER}" = "1" ]; then
  log "启动 ${OLD_DOCKER_IMAGE} 验证旧版 Docker 导入"
  docker run -d --privileged --name "${dind_name}" -e DOCKER_TLS_CERTDIR= "${OLD_DOCKER_IMAGE}" >/dev/null \
    || { log "无法启动 ${OLD_DOCKER_IMAGE}（可能无法访问 Docker Hub）；跳过旧版 Docker 验证"; VERIFY_OLD_DOCKER=0; }

  if [ "${VERIFY_OLD_DOCKER}" = "1" ]; then
    ready=0
    for _ in $(seq 1 60); do
      if docker exec "${dind_name}" docker info >/dev/null 2>&1; then ready=1; break; fi
      sleep 2
    done
    if [ "${ready}" -ne 1 ]; then
      log "Docker 20.10 守护进程未在 120s 内就绪，跳过旧版 Docker 验证"
    else
      docker cp "${work_dir}/image.tar" "${dind_name}:/image.tar"
      if docker exec "${dind_name}" docker load -i /image.tar >/dev/null 2>&1; then
        log "Docker 20.10 docker load 验证通过"
      else
        die "Docker 20.10 无法导入导出的镜像（旧版本 Docker 不兼容）"
      fi
    fi
  fi
else
  log "VERIFY_OLD_DOCKER=0，跳过旧版 Docker 验证"
fi

# ---- 4. 压缩 ----------------------------------------------------------------
log "压缩为 image-${ARCH}.tar.gz"
gzip -c -9 "${work_dir}/image.tar" > "${OUT_DIR}/image-${ARCH}.tar.gz"
rm -f "${work_dir}/image.tar"

# ---- 5. 部署文件：compose + 预填 .env + README ------------------------------
cp "${COMPOSE_FILE}" "${OUT_DIR}/docker-compose.yml"

# 预填好镜像地址（dsh-web:local）与对应平台的 .env
sed -e "s|^DSH_WEB_IMAGE=.*|DSH_WEB_IMAGE=dsh-web:local|" \
    -e "s|^DSH_WEB_PLATFORM=.*|DSH_WEB_PLATFORM=linux/${ARCH}|" \
    "${ENV_EXAMPLE}" > "${OUT_DIR}/.env"

cat > "${OUT_DIR}/README.md" <<EOF
# DSH Web 离线部署包（linux/${ARCH} / dsh ${DSH_VERSION} / ${DATE}）

本目录是 GitHub Actions 导出的离线镜像包，目标服务器无需外网即可部署。

## 文件清单

| 文件 | 说明 |
|---|---|
| \`image-${ARCH}.tar.gz\` | 离线镜像归档（内含 \`dsh-web:local\`，同时保留原始镜像标签） |
| \`docker-compose.yml\` | 部署用 Compose 文件 |
| \`.env\` | 已预填镜像地址（\`dsh-web:local\`）与平台（\`linux/${ARCH}\`）的环境变量，按需修改 |
| \`SHA256SUMS\` | 文件校验和 |

## 离线导入步骤

\`\`\`bash
# 1. 校验文件完整性
sha256sum -c SHA256SUMS

# 2. 导入镜像
docker load -i image-${ARCH}.tar.gz

# 3. 编辑 .env：把 DSH_TRUSTED_HOSTS 设为实际访问用的服务器 IP 或域名
#    （必填，否则浏览器访问会返回 403 forbidden），按需修改端口 DSH_WEB_PORT

# 4. 启动
docker compose up -d
docker compose logs -f
\`\`\`

## 首次访问

浏览器打开 \`http://<服务器IP>:${DSH_WEB_PORT:-3080}/\`，**立即**完成管理员账号注册
（约定账号 \`dsh / dsh@1234\`）。注册完成前，任何能访问该地址的人都可以注册为管理员，
请务必先注册再把地址发给其他用户。

dsh 只自动信任容器自身网卡地址：通过宿主机 IP 或域名访问时，必须把该 IP/域名写入
\`.env\` 的 \`DSH_TRUSTED_HOSTS\`（逗号分隔多个，不含端口），否则会得到 403 \`forbidden\`。
EOF

# ---- 6. 校验和与清单 --------------------------------------------------------
(
  cd "${OUT_DIR}"
  # 对除 SHA256SUMS 外的所有文件生成校验和
  find . -maxdepth 1 -type f ! -name 'SHA256SUMS' -printf '%P\n' | sort | while read -r f; do
    sha256sum "${f}"
  done > SHA256SUMS
)

log "产物目录：${OUT_DIR}"
ls -lh "${OUT_DIR}"