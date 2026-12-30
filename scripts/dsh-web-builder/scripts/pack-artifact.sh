#!/usr/bin/env bash
# =============================================================================
# artifact 模式：导出离线镜像部署包（开箱即用）
#
#   对已通过冒烟测试的本地镜像：
#     1. 打上版本化标签 dsh-web:<dsh版本>-<架构>（如 dsh-web:0.3.0-rc.5-amd64），
#        docker save 后再 docker load 回读确认可重新导入
#     2. 用 Docker 20.10 守护进程容器（docker:20.10-dind）再验证一次 docker load，
#        保证旧版本 Docker（内网很常见）也能导入
#     3. 压缩为 dist/dsh-web-<版本>-linux-<架构>.tgz
#     4. 生成 dist/load.sh、dist/clear.sh（镜像引用与归档文件名已写死在脚本里）
#     5. 与 docker-compose.yml、预填好的 .env、workflow-params.json、README.md 一起打包，并生成 SHA256SUMS
#     6. 若设置了 GITHUB_STEP_SUMMARY，写入面向使用者的构建摘要
#
# 产物目录结构（即 Artifact zip 解压后的内容）：
#   .
#   ├── README.md
#   ├── docker-compose.yml
#   ├── .env                        # DSH_WEB_IMAGE=dsh-web:<版本>-<架构>，平台已预填
#   ├── workflow-params.json        # 本次 workflow run 的全部参数（JSON，单独文件）
#   ├── SHA256SUMS
#   └── dist/
#       ├── dsh-web-<版本>-linux-<架构>.tgz
#       ├── load.sh                 # 一键加载同级目录里的 tgz
#       └── clear.sh                # 一键清除对应镜像
#
# 输入（环境变量）：
#   IMAGE         本地镜像标签（已构建并通过冒烟测试）
#   ARCH          amd64 / arm64
#   DSH_VERSION   实际 dsh 版本（用于镜像标签、归档名与 README）
#   DATE          构建日期（YYYYMMDD）
#   OUT_DIR       输出目录（默认 dist/artifact-<arch>）
#   COMPOSE_FILE  docker-compose.yml 路径
#   ENV_EXAMPLE   .env.example 路径
#   VERIFY_OLD_DOCKER 1=用 Docker 20.10 容器验证导入；0=跳过（默认 1）
#   ARTIFACT_NAME Actions 构件名称（仅用于摘要展示，可留空自动推导）
#   REPO_URL      仓库地址（仅用于摘要中的文档链接，可留空）
#   WORKFLOW_PARAMS_FILE  本次 workflow run 的参数 JSON 文件（存在时复制到包根目录 workflow-params.json）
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
# 版本号会进入镜像 tag 与文件名，只允许安全字符
[[ "${DSH_VERSION}" =~ ^[0-9A-Za-z._-]+$ ]] || die "DSH_VERSION 含不允许的字符：${DSH_VERSION}"

DATE="${DATE:-$(date +%Y%m%d)}"
OUT_DIR="${OUT_DIR:-dist/artifact-${ARCH}}"
COMPOSE_FILE="${COMPOSE_FILE:-docker/docker-compose.yml}"
ENV_EXAMPLE="${ENV_EXAMPLE:-docker/.env.example}"
VERIFY_OLD_DOCKER="${VERIFY_OLD_DOCKER:-1}"
OLD_DOCKER_IMAGE="${OLD_DOCKER_IMAGE:-docker:20.10-dind}"
ARTIFACT_NAME="${ARTIFACT_NAME:-dsh-web-artifact-${ARCH}-${DATE}-dsh${DSH_VERSION}}"
REPO_URL="${REPO_URL:-}"
WORKFLOW_PARAMS_FILE="${WORKFLOW_PARAMS_FILE:-}"

# 版本化镜像引用与归档文件名（load.sh / clear.sh / .env 均使用同一个）
IMAGE_REF="dsh-web:${DSH_VERSION}-${ARCH}"
TGZ_NAME="dsh-web-${DSH_VERSION}-linux-${ARCH}.tgz"
DIST_DIR="${OUT_DIR}/dist"

command -v docker >/dev/null 2>&1 || die "未找到 docker"
[ -f "${COMPOSE_FILE}" ] || die "找不到 compose 文件：${COMPOSE_FILE}"
[ -f "${ENV_EXAMPLE}" ] || die "找不到 .env.example：${ENV_EXAMPLE}"

rm -rf "${OUT_DIR}"
mkdir -p "${DIST_DIR}"

work_dir="$(mktemp -d)"
dind_name="dsh-old-docker-verify-$$"
cleanup() {
  docker rm -f "${dind_name}" >/dev/null 2>&1 || true
  rm -rf "${work_dir}"
}
trap cleanup EXIT

# ---- 1. 打上版本化标签并导出 -------------------------------------------------
docker tag "${IMAGE}" "${IMAGE_REF}"
log "docker save ${IMAGE_REF}"
docker save -o "${work_dir}/image.tar" "${IMAGE_REF}"

# ---- 2. 回读确认可重新导入 --------------------------------------------------
log "docker load 回读验证"
docker load -i "${work_dir}/image.tar" >/dev/null
loaded_id="$(docker image inspect "${IMAGE_REF}" --format '{{.Id}}')"
saved_id="$(docker image inspect "${IMAGE}" --format '{{.Id}}')"
[ "${loaded_id}" = "${saved_id}" ] || die "回读后的镜像 ID 不一致：${loaded_id} vs ${saved_id}"
log "回读验证通过（${IMAGE_REF}，image id ${loaded_id}）"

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

# ---- 4. 压缩到 dist/ ---------------------------------------------------------
log "压缩为 dist/${TGZ_NAME}"
gzip -c -9 "${work_dir}/image.tar" > "${DIST_DIR}/${TGZ_NAME}"
rm -f "${work_dir}/image.tar"

# ---- 5. 部署文件：compose + 预填 .env + README ------------------------------
cp "${COMPOSE_FILE}" "${OUT_DIR}/docker-compose.yml"

# 预填好版本化镜像地址与对应平台的 .env
sed -e "s|^DSH_WEB_IMAGE=.*|DSH_WEB_IMAGE=${IMAGE_REF}|" \
    -e "s|^DSH_WEB_PLATFORM=.*|DSH_WEB_PLATFORM=linux/${ARCH}|" \
    "${ENV_EXAMPLE}" > "${OUT_DIR}/.env"

# 本次 workflow run 的全部参数（单独文件 workflow-params.json，随离线包一起分发）
WORKFLOW_PARAMS_TREELINE=""
if [ -n "${WORKFLOW_PARAMS_FILE}" ]; then
  [ -f "${WORKFLOW_PARAMS_FILE}" ] || die "找不到 WORKFLOW_PARAMS_FILE：${WORKFLOW_PARAMS_FILE}"
  cp "${WORKFLOW_PARAMS_FILE}" "${OUT_DIR}/workflow-params.json"
  WORKFLOW_PARAMS_TREELINE="├── workflow-params.json       # 本次 workflow run 的全部参数（JSON）"
  log "已写入 workflow 参数文件：${OUT_DIR}/workflow-params.json"
fi

# ---- 6. dist/load.sh 与 dist/clear.sh（把镜像引用与归档名写死在脚本里）------
cat > "${work_dir}/load.sh.in" <<'LOAD_EOF'
#!/usr/bin/env bash
# 加载 DSH Web 离线镜像（由构建产物生成：镜像引用与归档文件名已固定，无需手动修改）
set -euo pipefail

IMAGE_REF="@@IMAGE_REF@@"
TGZ_FILE="@@TGZ_NAME@@"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

if ! command -v docker >/dev/null 2>&1; then
  echo "[load] 错误：未找到 docker 命令，请先安装 Docker" >&2
  exit 1
fi
if [ ! -f "${TGZ_FILE}" ]; then
  echo "[load] 错误：在 ${SCRIPT_DIR} 下找不到镜像归档 ${TGZ_FILE}" >&2
  exit 1
fi

echo "[load] 正在导入镜像 ${TGZ_FILE}（约需数十秒）..."
docker load -i "${TGZ_FILE}"

if ! docker image inspect "${IMAGE_REF}" >/dev/null 2>&1; then
  echo "[load] 错误：导入完成但未找到镜像 ${IMAGE_REF}，请检查归档是否完整" >&2
  exit 1
fi
echo "[load] 完成，已加载镜像：${IMAGE_REF}"
echo "[load] 下一步：回到上一级目录编辑 .env（至少设置 DSH_TRUSTED_HOSTS），然后执行 docker compose up -d"
LOAD_EOF

cat > "${work_dir}/clear.sh.in" <<'CLEAR_EOF'
#!/usr/bin/env bash
# 清除 DSH Web 离线镜像（仅删除镜像本身，不会删除容器与 ./volumes 下的数据目录）
set -euo pipefail

IMAGE_REF="@@IMAGE_REF@@"

if ! command -v docker >/dev/null 2>&1; then
  echo "[clear] 错误：未找到 docker 命令，请先安装 Docker" >&2
  exit 1
fi

if ! docker image inspect "${IMAGE_REF}" >/dev/null 2>&1; then
  echo "[clear] 镜像 ${IMAGE_REF} 不存在，无需清理"
  exit 0
fi

# 检查是否有容器（含已停止）仍在使用该镜像
users="$(docker ps -a --filter "ancestor=${IMAGE_REF}" --format '{{.Names}}（{{.Status}}）' || true)"
if [ -n "${users}" ]; then
  echo "[clear] 以下容器仍在使用镜像 ${IMAGE_REF}：" >&2
  printf '  %s\n' "${users}" >&2
  echo "[clear] 请先移除这些容器（例如回到上一级目录执行 docker compose down，或 docker rm -f <容器名>）再重试；./volumes 下的数据不会被删除" >&2
  exit 1
fi

docker rmi "${IMAGE_REF}"
echo "[clear] 已清除镜像 ${IMAGE_REF}"
CLEAR_EOF

sed -e "s|@@IMAGE_REF@@|${IMAGE_REF}|g" -e "s|@@TGZ_NAME@@|${TGZ_NAME}|g" \
  "${work_dir}/load.sh.in" > "${DIST_DIR}/load.sh"
sed -e "s|@@IMAGE_REF@@|${IMAGE_REF}|g" \
  "${work_dir}/clear.sh.in" > "${DIST_DIR}/clear.sh"
chmod +x "${DIST_DIR}/load.sh" "${DIST_DIR}/clear.sh"

# ---- 7. 包内 README.md -------------------------------------------------------
cat > "${work_dir}/README.md.in" <<'PKG_README_EOF'
# DSH Web 离线部署包（linux/@@ARCH@@ · dsh @@DSH_VERSION@@ · @@DATE@@）

本目录是 GitHub Actions「Build DSH Web Image」导出的离线部署包，目标服务器无需外网即可部署。

- 产物名称：`@@ARTIFACT_NAME@@`
- 镜像引用：`@@IMAGE_REF@@`（`dist/load.sh` 导入后使用该名字，`.env` 已预填）

## 目录结构

```text
.
├── README.md                  # 本说明
├── docker-compose.yml         # 部署用 Compose
├── .env                       # 环境变量（已预填镜像与平台，至少修改 DSH_TRUSTED_HOSTS）
@@WORKFLOW_PARAMS_TREELINE@@
├── SHA256SUMS                 # 文件校验和
└── dist/
    ├── @@TGZ_NAME@@           # 离线镜像归档（docker save，gzip 压缩）
    ├── load.sh                # 一键加载镜像（导入 @@IMAGE_REF@@）
    └── clear.sh               # 一键清除镜像（仅删除 @@IMAGE_REF@@，不删 ./volumes 数据）
```

## 数据目录、用户配置与时区

- 业务数据全部持久化在部署目录下的 `./volumes/`：
  - `./volumes/dsh-home` → 容器 `/data`（会话、凭据、设置）。`dsh` 用户家目录 `~` 即 `/data/home`，首次启动会自动从 `/etc/skel` 生成默认 `.bashrc` 和 `.profile`（已有文件不会覆盖），所以 `~/.bashrc`、`~/.gitconfig` 等用户配置对应宿主机 `./volumes/dsh-home/home/.bashrc` 等路径，修改后永久保留。
  - `./volumes/workspace` → 容器 `/workspace`（默认工作区）。
  - `./volumes/opt` → 容器 `/opt/custom`（自定义工具目录）：把可执行文件拷进宿主机 `./volumes/opt/bin/` 并 `chmod +x`，或 `docker cp` 到容器 `/opt/custom/bin/`，由于 `/opt/custom/bin` 已自动加入容器 `PATH`（非交互 `bash -c` 同样生效），在容器里直接输入命令名即可运行。不要改为整挂 `/opt`，否则会覆盖镜像自带的入口脚本（`/opt/dsh-image`）、初始化模板（`/opt/build-home`）和 pnpm store（`/opt/pnpm`）。
- 目录首次 `docker compose up -d` 会自动创建，属主需允许 uid/gid 1000（`dsh` 用户）写入（必要时执行 `chown -R 1000:1000 ./volumes`）。
- 时区：`environment.TZ` 默认为 `Asia/Shanghai`（可在 `.env` 修改 `TZ`），同时只读映射宿主机 `/etc/localtime` 与 `/etc/timezone` 到容器内。注意在 Windows Docker Desktop 上本机调试时，VM 的 `/etc/localtime` 为 UTC，挂载后会覆盖容器内 `Asia/Shanghai` 时区文件，可临时去掉这两个文件映射只保留 `TZ`。

## 部署步骤（开箱即用）

```bash
# 1. 校验文件完整性
sha256sum -c SHA256SUMS

# 2. 加载镜像（自动加载同目录 dist/ 下的 @@TGZ_NAME@@）
bash dist/load.sh

# 3. 编辑 .env：把 DSH_TRUSTED_HOSTS 改为浏览器实际访问用的服务器 IP 或域名（必填，否则访问返回 403 forbidden）
#    按需修改 DSH_WEB_PORT（默认 3080）等其他变量

# 4. 启动
docker compose up -d
docker compose logs -f
```

## 首次访问（重要）

浏览器打开 `http://<服务器IP>:<DSH_WEB_PORT>/`（默认端口 3080），**立即**完成管理员账号注册（约定账号 `dsh / dsh@1234`）。
注册完成前，任何能访问该地址的人都可以注册为管理员，请务必先注册再把地址发给其他用户。

dsh 只自动信任容器自身网卡地址：通过宿主机 IP 或域名访问时，必须把该 IP/域名写入 `.env` 的
`DSH_TRUSTED_HOSTS`（逗号分隔多个，不含端口；匹配时忽略端口），否则会得到 403 `forbidden`。

## 清除镜像

```bash
# 如容器仍在使用该镜像，先停止并移除容器（./volumes/dsh-home 与 ./volumes/workspace 数据会保留）：
docker compose down
# 仅删除镜像 @@IMAGE_REF@@
bash dist/clear.sh
```

## 更多文档

- 完整部署手册（变量表、备份恢复、升级回滚、修改密码、反向代理、故障排查）：仓库 `scripts/dsh-web-builder/README.md`
- 快速入门：仓库 `docs/build-dsh-web.md`
PKG_README_EOF

sed -e "s|@@ARCH@@|${ARCH}|g" \
    -e "s|@@DSH_VERSION@@|${DSH_VERSION}|g" \
    -e "s|@@DATE@@|${DATE}|g" \
    -e "s|@@ARTIFACT_NAME@@|${ARTIFACT_NAME}|g" \
    -e "s|@@IMAGE_REF@@|${IMAGE_REF}|g" \
    -e "s|@@TGZ_NAME@@|${TGZ_NAME}|g" \
    -e "s|@@WORKFLOW_PARAMS_TREELINE@@|${WORKFLOW_PARAMS_TREELINE}|g" \
    "${work_dir}/README.md.in" > "${OUT_DIR}/README.md"

# ---- 8. 校验和（覆盖根目录与 dist/ 下所有文件）-------------------------------
(
  cd "${OUT_DIR}"
  find . -type f ! -name 'SHA256SUMS' -printf '%P\n' | LC_ALL=C sort | while IFS= read -r f; do
    sha256sum "${f}"
  done > SHA256SUMS
)

TGZ_SIZE="$(du -h "${DIST_DIR}/${TGZ_NAME}" | cut -f1)"
TOTAL_SIZE="$(du -sh "${OUT_DIR}" | cut -f1)"

log "产物目录：${OUT_DIR}"
log "镜像引用：${IMAGE_REF}"
find "${OUT_DIR}" -maxdepth 2 -printf '  %P\n' | LC_ALL=C sort
( cd "${OUT_DIR}" && ls -lh README.md docker-compose.yml .env SHA256SUMS dist )

# ---- 9. Actions Summary（面向使用者）-----------------------------------------
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### 📦 离线镜像包已生成 · linux/${ARCH}"
    echo ""
    echo "| 项目 | 值 |"
    echo "|---|---|"
    echo "| 下载位置 | 本页底部 **Artifacts** → \`${ARTIFACT_NAME}\`（保留 14 天） |"
    echo "| dsh 版本 | \`${DSH_VERSION}\` |"
    echo "| 镜像引用（name:tag） | \`${IMAGE_REF}\` |"
    echo "| 镜像归档 | \`dist/${TGZ_NAME}\`（${TGZ_SIZE}） |"
    echo "| 解压后总大小 | ${TOTAL_SIZE} |"
    if [ -n "${WORKFLOW_PARAMS_FILE}" ]; then
      echo "| 运行参数 | \`workflow-params.json\`（本次 run 全部参数与解析结果） |"
    fi
    echo "| 校验 | 内置 \`SHA256SUMS\`；已通过 \`docker load\` 回读与 Docker 20.10 导入验证 |"
    echo ""
    echo "#### 📁 包内结构"
    echo ""
    echo '```text'
    echo "."
    echo "├── README.md"
    echo "├── docker-compose.yml"
    echo "├── .env                      # DSH_WEB_IMAGE=${IMAGE_REF}，平台 linux/${ARCH}"
    if [ -n "${WORKFLOW_PARAMS_FILE}" ]; then
      echo "├── workflow-params.json      # 本次 workflow run 的全部参数（JSON）"
    fi
    echo "├── SHA256SUMS"
    echo "└── dist/"
    echo "    ├── ${TGZ_NAME}"
    echo "    ├── load.sh               # 一键导入镜像"
    echo "    └── clear.sh              # 一键清除镜像"
    echo '```'
    echo ""
    echo "#### 🚀 内网部署（4 步）"
    echo ""
    echo '```bash'
    echo "sha256sum -c SHA256SUMS"
    echo "bash dist/load.sh              # 导入镜像 ${IMAGE_REF}"
    echo "# 编辑 .env：设置 DSH_TRUSTED_HOSTS=<服务器IP或域名>（必填，否则 403）"
    echo "docker compose up -d"
    echo '```'
    echo ""
    echo "> ⚠️ 首次启动后请**立即**在浏览器打开 \`http://<服务器IP>:3080/\` 注册管理员（约定 \`dsh / dsh@1234\`）；注册完成前任何人都能注册为管理员。"
    echo ">"
    echo "> 通过宿主机 IP 或域名访问时，必须先把该 IP/域名写入 \`.env\` 的 \`DSH_TRUSTED_HOSTS\`（逗号分隔、不含端口），否则返回 403 \`forbidden\`。"
    echo ""
    echo "- 清理镜像：\`docker compose down\` 后执行 \`bash dist/clear.sh\`（只删镜像，不删 \`./volumes\` 数据）。"
    if [ -n "${REPO_URL}" ]; then
      echo "- 完整手册：[scripts/dsh-web-builder/README.md](${REPO_URL}/blob/master/scripts/dsh-web-builder/README.md) · [docs/build-dsh-web.md](${REPO_URL}/blob/master/docs/build-dsh-web.md)"
    fi
    echo ""
  } >> "$GITHUB_STEP_SUMMARY"
fi