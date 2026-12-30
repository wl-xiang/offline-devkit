#!/usr/bin/env bash
# Load the offline Docker image tarball (tgz) produced with this bundle.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARBALL=""

usage() {
  cat <<'EOF'
Usage: ./load.sh [path/to/image.tgz]

自动加载本目录下随包附带的 Docker 镜像 tgz（也可用位置参数指定其他路径）。
加载完成后镜像名取自 .env 中的 XXL_JOB_EXECUTOR_IMAGE。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    *)
      if [ -n "$TARBALL" ]; then echo "错误：只能指定一个 tgz 文件路径" >&2; exit 2; fi
      TARBALL="$1"; shift ;;
  esac
done

if ! command -v docker >/dev/null 2>&1; then
  echo "错误：未找到 docker 命令，请先安装并启动 Docker。" >&2
  exit 1
fi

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
EXPECTED_IMAGE="$(read_env_value XXL_JOB_EXECUTOR_IMAGE "$ENV_FILE")"
if [ -z "$EXPECTED_IMAGE" ]; then
  EXPECTED_IMAGE="$(read_env_value XXL_JOB_EXECUTOR_IMAGE "$SCRIPT_DIR/.env.example")"
fi

if [ -z "$TARBALL" ]; then
  shopt -s nullglob
  candidates=("$SCRIPT_DIR"/*.tgz)
  shopt -u nullglob
  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "错误：在 $SCRIPT_DIR 下未找到 *.tgz 镜像包。" >&2
    exit 1
  elif [ "${#candidates[@]}" -gt 1 ]; then
    matched=()
    for f in "${candidates[@]}"; do
      case "$(basename "$f")" in
        XXL*Job*Executor*|*xxl-job-executor*) matched+=("$f") ;;
      esac
    done
    if [ "${#matched[@]}" -eq 1 ]; then
      TARBALL="${matched[0]}"
    else
      echo "错误：找到多个 tgz 文件，请显式指定要加载的文件：" >&2
      printf '  %s\n' "${candidates[@]}" >&2
      exit 1
    fi
  else
    TARBALL="${candidates[0]}"
  fi
fi

if [ ! -f "$TARBALL" ]; then
  echo "错误：镜像包不存在: $TARBALL" >&2
  exit 1
fi

if ! docker info >/dev/null 2>&1; then
  echo "错误：Docker daemon 未运行或当前用户无权限访问。" >&2
  exit 1
fi

echo "==> 正在加载镜像包: $(basename "$TARBALL")"
docker load -i "$TARBALL"

if [ -n "$EXPECTED_IMAGE" ]; then
  if ! docker image inspect "$EXPECTED_IMAGE" >/dev/null 2>&1; then
    echo "错误：加载完成后未找到 .env 中声明的镜像 $EXPECTED_IMAGE，请检查 tgz 与包版本是否匹配。" >&2
    exit 1
  fi
  echo "==> 镜像加载完成并已校验: $EXPECTED_IMAGE"
  echo "下一步：按需编辑 $ENV_FILE（尤其确认 XXL_JOB_ADMIN_ADDRESSES 与 Admin 侧执行器组 AccessToken），然后执行："
  echo "  cd \"$SCRIPT_DIR\" && docker compose -f \"Docker Compose.yaml\" up -d"
fi
