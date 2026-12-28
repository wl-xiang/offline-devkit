#!/usr/bin/env bash
# =============================================================================
# DSH Web 容器入口脚本
#
#   容器以 root 启动，本脚本按顺序完成：
#     1. 设置 / 锁定 root 密码，并立即清除密码环境变量
#     2. 准备持久化目录 /data（首次复制 golden 基准副本；镜像升级时备份并同步）
#     3. 准备 /workspace、用户 dotfiles 骨架与自定义工具目录 /opt/custom（注入 PATH）
#     4. 通过 gosu 降权到 dsh 用户 exec 目标命令（dsh 成为主进程，信号可正确传递）
#
#   任一步失败都以非零退出码退出。管理员账号不在此处创建：
#   首次启动后由使用者在浏览器中注册（凭据保存在 DSH_HOME/web-auth.json）。
# =============================================================================
set -euo pipefail

readonly GOLDEN_HOME="/opt/build-home/.dsh"
readonly GOLDEN_STAMP="/opt/dsh-image/golden-sync-stamp"
readonly DATA_DIR="/data"
readonly WORKSPACE_DIR="/workspace"
readonly DSH_USER="dsh"
readonly DSH_GROUP="dsh"
readonly SECRET_FILE="/run/secrets/root_password"
readonly SYNC_STAMP_NAME="golden-sync-stamp"

log() { printf '[entrypoint] %s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
warn() { printf '[entrypoint] WARN: %s\n' "$*" >&2; }
die() { printf '[entrypoint] ERROR: %s\n' "$*" >&2; exit 1; }

# PID 1 直接运行时（例如 docker run 未带 --init），用 tini 接管僵尸进程回收后重入本脚本。
# 用环境变量防止无限重入；compose 的 init: true 已经在 PID 1 放了 init 进程，这里不会触发。
if [ "$$" -eq 1 ] && [ -z "${DSH_ENTRYPOINT_UNDER_TINI:-}" ] && command -v tini >/dev/null 2>&1; then
  export DSH_ENTRYPOINT_UNDER_TINI=1
  exec tini -g -- "$0" "$@"
fi

[ "$(id -u)" -eq 0 ] || die "entrypoint 需要以 root 启动（当前 uid=$(id -u)）"

# -----------------------------------------------------------------------------
# 1. root 密码
#    优先读取环境变量 ROOT_PASSWORD；未设置时读取 secret 文件（compose 用
#    secrets.environment 把 .env 中的 ROOT_PASSWORD 以文件挂载，避免出现在
#    `docker exec` 继承的容器环境变量里）。两者都为空则锁定 root 账号。
# -----------------------------------------------------------------------------
root_password="${ROOT_PASSWORD:-}"
if [ -z "${root_password}" ] && [ -r "${SECRET_FILE}" ]; then
  # 去掉文件末尾换行（secret 文件由 compose 写入，可能带换行）
  root_password="$(tr -d '\r\n' < "${SECRET_FILE}")"
fi

if [ -n "${root_password}" ]; then
  printf 'root:%s\n' "${root_password}" | chpasswd || die "设置 root 密码失败"
  log "已设置 root 密码（仅用于容器内 su / 运维）"
else
  passwd -l root >/dev/null 2>&1 || die "锁定 root 账号失败"
  log "ROOT_PASSWORD 为空，已锁定 root 账号"
fi
# 立即清除：容器内的 Agent 会派生 shell，若环境变量残留，Agent 读一下就能拿到 root 密码
unset ROOT_PASSWORD root_password

# -----------------------------------------------------------------------------
# 可选：把宿主机 docker 组 gid 附加给 dsh 用户（挂载 docker.sock 时需要）
# -----------------------------------------------------------------------------
if [ -n "${DOCKER_GID:-}" ]; then
  if ! getent group "${DOCKER_GID}" >/dev/null 2>&1; then
    groupadd --gid "${DOCKER_GID}" docker 2>/dev/null || true
  fi
  docker_group="$(getent group "${DOCKER_GID}" | cut -d: -f1 || true)"
  if [ -n "${docker_group}" ]; then
    usermod -aG "${docker_group}" "${DSH_USER}" || die "将 dsh 用户加入 docker 组失败"
    log "已把 ${DSH_USER} 加入宿主机组 ${docker_group} (gid=${DOCKER_GID})"
  else
    warn "未能为 DOCKER_GID=${DOCKER_GID} 找到/创建对应组，跳过"
  fi
fi

# -----------------------------------------------------------------------------
# 2. 持久化目录 /data
#    HOME=/data/home，DSH_HOME=/data/home/.dsh（与 dsh 默认位置一致）
# -----------------------------------------------------------------------------
: "${HOME:=/data/home}"
export HOME
: "${DSH_HOME:=/data/home/.dsh}"
export DSH_HOME

mkdir -p "${DATA_DIR}" "${DSH_HOME}"

# 仅当确实存在属主不对的文件时才递归修正（home 下可能有很大的包缓存，
# 每次启动都全量 chown 会明显拖慢启动）
fix_owner_if_needed() {
  local dir="$1"
  if [ -n "$(find "${dir}" \( ! -user "${DSH_USER}" -o ! -group "${DSH_GROUP}" \) -print -quit 2>/dev/null)" ]; then
    log "修正 ${dir} 的属主为 ${DSH_USER}:${DSH_GROUP}"
    chown -R "${DSH_USER}:${DSH_GROUP}" "${dir}"
  fi
}

# 同步时保留的用户状态文件（profile 内的用户配置，不得被镜像内容覆盖）
SYNC_PRESERVE_FILES=(
  "cordis.patch.yml"
  "pnpm-workspace.yaml"
  "compatibility.json"
)

sync_profile_from_golden() {
  local golden_profile="${GOLDEN_HOME}/profiles/web"
  local profile_dir="${DSH_HOME}/profiles/web"
  local stamp_ts
  stamp_ts="$(date '+%Y%m%d-%H%M%S')"

  [ -d "${golden_profile}" ] || die "镜像内缺少 golden profile：${golden_profile}"

  log "检测到镜像升级或插件/Node 变化，开始同步 web profile"
  # 同步前先备份现有 profiles/web，最多保留最近 2 份
  if [ -d "${profile_dir}" ]; then
    cp -a "${profile_dir}" "${DSH_HOME}/profiles/web.bak-${stamp_ts}"
    log "已备份现有 profile -> profiles/web.bak-${stamp_ts}"
    # 只保留最近 2 份备份（按时间倒序，从第 3 份起删除）
    local backups=()
    mapfile -t backups < <(find "${DSH_HOME}/profiles" -maxdepth 1 -mindepth 1 -type d -name 'web.bak-*' -printf '%f\n' 2>/dev/null | sort -r || true)
    local i
    for (( i = 2; i < ${#backups[@]}; i++ )); do
      rm -rf "${DSH_HOME}/profiles/${backups[$i]}"
      log "清理过旧备份 profiles/${backups[$i]}"
    done
  fi

  mkdir -p "${profile_dir}"
  # 插件相关文件：依赖声明、锁文件、node_modules 以镜像为准
  rm -rf "${profile_dir}/node_modules"
  cp -a "${golden_profile}/node_modules" "${profile_dir}/node_modules"

  local f
  for f in package.json pnpm-lock.yaml; do
    if [ -f "${golden_profile}/${f}" ]; then
      cp -a "${golden_profile}/${f}" "${profile_dir}/${f}"
    fi
  done

  # 保留用户配置：已在 profile 中存在的保持不动，缺失时从 golden 补齐
  for f in "${SYNC_PRESERVE_FILES[@]}"; do
    if [ ! -e "${profile_dir}/${f}" ] && [ -e "${golden_profile}/${f}" ]; then
      cp -a "${golden_profile}/${f}" "${profile_dir}/${f}"
      log "补齐缺失的 ${f}"
    fi
  done

  # golden 里其余插件相关文件（例如运行期不需要但属于插件目录的文件）在缺失时补齐
  local entry name
  for entry in "${golden_profile}"/* "${golden_profile}"/.[!.]*; do
    [ -e "${entry}" ] || continue
    name="$(basename "${entry}")"
    case "${name}" in
      node_modules|package.json|pnpm-lock.yaml) continue ;;
    esac
    if [ ! -e "${profile_dir}/${name}" ]; then
      cp -a "${entry}" "${profile_dir}/${name}"
    fi
  done

  # 会话、凭据、日志等 DSH_HOME 下的其他内容一律不动
  log "web profile 同步完成"
}

first_init_from_golden() {
  [ -d "${GOLDEN_HOME}" ] || die "镜像内缺少 golden 目录：${GOLDEN_HOME}"
  log "首次初始化：复制 golden profile 到持久化卷（文件较多，耗时可能较长）"
  # cp -a 保留硬链接关系（pnpm node_modules 内部大量硬链接），并保留权限位
  cp -a "${GOLDEN_HOME}/." "${DSH_HOME}/"
  log "golden profile 复制完成"
}

if [ ! -f "${DSH_HOME}/profiles/web/package.json" ]; then
  first_init_from_golden
elif [ ! -f "${DSH_HOME}/${SYNC_STAMP_NAME}" ] || ! cmp -s "${DSH_HOME}/${SYNC_STAMP_NAME}" "${GOLDEN_STAMP}"; then
  # 同步标记不一致：镜像升级、插件列表变化或 Node 主版本变化
  sync_profile_from_golden
else
  log "golden 同步标记一致，不做任何改动"
fi

# 写入/更新同步标记（首次初始化时 golden 已带一份，这里确保与镜像一致）
if [ -f "${GOLDEN_STAMP}" ]; then
  if ! cmp -s "${GOLDEN_STAMP}" "${DSH_HOME}/${SYNC_STAMP_NAME}" 2>/dev/null; then
    cp -a "${GOLDEN_STAMP}" "${DSH_HOME}/${SYNC_STAMP_NAME}"
  fi
else
  warn "镜像内缺少 ${GOLDEN_STAMP}，跳过同步标记写入"
fi

# 残留的 profile 写锁按 dsh 自身的规则处理（dsh 的 withFileLock 会自动接管
# 已退出进程留下的锁），这里只做提示，不删除任何锁文件
for lock in "${DSH_HOME}/profiles/web/package.json.lock"; do
  if [ -e "${lock}" ]; then
    warn "检测到残留锁文件 ${lock}（将由 dsh 自行接管处理）"
  fi
done

fix_owner_if_needed "${DATA_DIR}"

# -----------------------------------------------------------------------------
# 3. /workspace
# -----------------------------------------------------------------------------
mkdir -p "${WORKSPACE_DIR}"
if [ "$(stat -c '%u:%g' "${WORKSPACE_DIR}")" != "$(id -u "${DSH_USER}")":"$(id -g "${DSH_GROUP}")" ]; then
  chown "${DSH_USER}:${DSH_GROUP}" "${WORKSPACE_DIR}" || die "修正 ${WORKSPACE_DIR} 属主失败"
fi

# -----------------------------------------------------------------------------
# 3.5 用户 dotfiles 骨架与自定义工具目录（均随 ./volumes 持久化）
#     - ~ 即 /data/home（./volumes/dsh-home/home）：首次启动从 /etc/skel 补齐
#       .bashrc / .profile，已存在则保留用户修改，不覆盖；
#     - ./volumes/opt 挂载到 /opt/custom：bin/ 下的自定义二进制直接加入 PATH，
#       对登录 shell、交互 shell 和非交互 bash -c（Agent 工具调用）同时生效。
# -----------------------------------------------------------------------------
mkdir -p "${DATA_DIR}/home"
for dotfile in .bashrc .profile; do
  target="${DATA_DIR}/home/${dotfile}"
  if [ ! -f "${target}" ] && [ -f "/etc/skel/${dotfile}" ]; then
    cp "/etc/skel/${dotfile}" "${target}" || die "创建 ${target} 失败"
    log "已初始化用户配置 ${target}（来自 /etc/skel/${dotfile}）"
  fi
  chown "${DSH_USER}:${DSH_GROUP}" "${target}" 2>/dev/null || true
done

CUSTOM_OPT_DIR="/opt/custom"
mkdir -p "${CUSTOM_OPT_DIR}/bin"
chown "${DSH_USER}:${DSH_GROUP}" "${CUSTOM_OPT_DIR}" "${CUSTOM_OPT_DIR}/bin" 2>/dev/null || true
export PATH="${CUSTOM_OPT_DIR}/bin:${PATH}"

# -----------------------------------------------------------------------------
# 4. 组装 dsh 的附加参数并降权启动
#    DSH_TRUSTED_HOSTS：逗号分隔，追加到 dsh 的 --trusted-host（Host 信任围栏）
#    DSH_PUBLIC_URL：对外访问地址，透传为 --public-url
# -----------------------------------------------------------------------------
extra_args=()
if [ -n "${DSH_TRUSTED_HOSTS:-}" ]; then
  trusted_hosts=()
  IFS=',' read -r -a raw_hosts <<< "${DSH_TRUSTED_HOSTS}"
  for h in "${raw_hosts[@]}"; do
    h="${h#"${h%%[![:space:]]*}"}"
    h="${h%"${h##*[![:space:]]}"}"
    [ -n "${h}" ] && trusted_hosts+=("${h}")
  done
  if [ "${#trusted_hosts[@]}" -gt 0 ]; then
    # --trusted-host 是可变参数（<authority...>），连续传入多个值
    extra_args+=(--trusted-host "${trusted_hosts[@]}")
    log "追加 trusted-host：${trusted_hosts[*]}"
  fi
fi
if [ -n "${DSH_PUBLIC_URL:-}" ]; then
  extra_args+=(--public-url "${DSH_PUBLIC_URL}")
  log "追加 public-url：${DSH_PUBLIC_URL}"
fi

log "降权为 ${DSH_USER} 启动：$* ${extra_args[*]:-}"
exec gosu "${DSH_USER}:${DSH_GROUP}" "$@" ${extra_args[@]+"${extra_args[@]}"}