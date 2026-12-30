#!/usr/bin/env bash
# Remove the Docker image corresponding to this bundle (and optionally its containers via --down).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DO_DOWN=0
FORCE=0

usage() {
  cat <<'EOF'
Usage: ./clean.sh [--down] [-f|--force]

删除 .env 中 XXL_JOB_EXECUTOR_IMAGE 对应的本地 Docker 镜像（与 load.sh 对应）。
  --down       先通过 Docker Compose 停止并删除本包启动的容器和网络，再删镜像
  -f, --force  删除镜像时传 --force（默认若有容器引用该镜像则拒绝误删，提示先 --down）
  -h, --help   显示帮助

示例：
  ./clean.sh --down        # 停止本 Executor 容器并删除镜像（日志 ./volumes 默认保留）
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --down) DO_DOWN=1; shift ;;
    -f|--force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "错误：未知参数 $1" >&2; usage >&2; exit 2 ;;
  esac
done

read_env_value() {
  local key="$1" file="$2" line
  [ -f "$file" ] || return 0
  line="$(grep -E "^[[:space:]]*${key}=" "$file" | tail -n 1 || true)"
  line="${line#*=}"
  line="${line%\"}"; line="${line#\"}"
  line="${line%\'}"; line="${line#\'}"
  printf '%s' "$line"
}

ENV_FILE="$SCRIPT_DIR/.env"
IMAGE="$(read_env_value XXL_JOB_EXECUTOR_IMAGE "$ENV_FILE")"
if [ -z "$IMAGE" ]; then
  IMAGE="$(read_env_value XXL_JOB_EXECUTOR_IMAGE "$SCRIPT_DIR/.env.example")"
fi
if [ -z "$IMAGE" ]; then
  echo "错误：无法从 .env 或 .env.example 读取 XXL_JOB_EXECUTOR_IMAGE。" >&2
  exit 1
fi

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "错误：Docker 不可用或当前用户无权限访问。" >&2
  exit 1
fi

COMPOSE_FILE=""
for f in "Docker Compose.yaml" "docker-compose.yml" "docker-compose.yaml"; do
  if [ -f "$SCRIPT_DIR/$f" ]; then COMPOSE_FILE="$SCRIPT_DIR/$f"; break; fi
done

if [ "$DO_DOWN" -eq 1 ]; then
  if [ -z "$COMPOSE_FILE" ]; then
    echo "错误：指定了 --down 但未找到 Compose 文件。" >&2
    exit 1
  fi
  echo "==> 正在通过 Docker Compose 停止并移除容器: $(basename "$COMPOSE_FILE")"
  if [ -f "$ENV_FILE" ]; then
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" down
  else
    docker compose -f "$COMPOSE_FILE" down
  fi
fi

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "==> 镜像 $IMAGE 不存在，无需清理（幂等成功）。"
  exit 0
fi

USING_CONTAINERS="$(docker ps -a --filter "ancestor=$IMAGE" --format '{{.Names}}' || true)"
if [ -n "$USING_CONTAINERS" ]; then
  echo "以下容器仍在引用镜像 $IMAGE：" >&2
  printf '  %s\n' $USING_CONTAINERS >&2
  if [ "$FORCE" -eq 0 ]; then
    echo "为保护正在运行的容器，已拒绝删除。请先执行 './clean.sh --down' 或手动处理上述容器（强制删镜像可加 -f）。" >&2
    exit 1
  fi
fi

echo "==> 正在删除镜像: $IMAGE"
if [ "$FORCE" -eq 1 ]; then
  docker image rm -f "$IMAGE"
else
  docker image rm "$IMAGE"
fi

if docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "错误：镜像删除后仍可被 inspect 到。" >&2
  exit 1
fi
echo "==> 镜像已删除。注：./volumes 下的业务/日志数据未删除，如需清理请人工确认后自行删除。"
