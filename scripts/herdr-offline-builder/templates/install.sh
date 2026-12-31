#!/usr/bin/env bash
# Herdr Desktop + herdr-core offline installer / upgrader (Linux amd64 / arm64).
# Never contacts the network: installs only from sibling bundle.conf and packages/ archives.
# Safe to re-run on newer offline bundles to upgrade an existing installation.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CONF_FILE="$HERE/bundle.conf"

log()  { printf '[herdr-install] %s\n' "$*"; }
warn() { printf '[herdr-install][警告] %s\n' "$*" >&2; }
die()  { printf '[herdr-install][错误] %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Herdr 离线安装 / 自动升级脚本（Linux）

用法: bash ./install.sh [选项]

选项:
  --force           强制用本包版本覆盖（允许降级与同版本重装，默认保护更新版本、同版本跳过替换）
  --keep-updates    不修改 settings.json 的 updates 设置（默认设为 "off" 避免内网定时联网检查更新）
  --no-core         跳过 herdr-core 安装/升级（仅安装 Herdr App）
  --skip-preflight  跳过 glibc 版本预检（高级排障时使用）
  --app-dir DIR     自定义 App 安装目录（默认 $XDG_DATA_HOME/herdr-app 或 ~/.local/share/herdr-app）
  --core-dir DIR    自定义 herdr-core 所在目录（默认 $HC_INSTALL_DIR 或 ~/.local/bin）
  -h, --help        显示本帮助

说明:
  - 首次安装和从旧版升级使用同一命令，无需先卸载旧版；个人配置、mods 与正在运行的终端均保留。
  - 安装前会先校验 App / herdr-core 压缩包 SHA-256 及核心二进制可执行性，失败不会破坏现有安装。
EOF
}

[ -f "$CONF_FILE" ] || die "找不到 $CONF_FILE，请确认已完整解压整个离线包，而不是只拷贝了 install.sh。"
# shellcheck disable=SC1090
. "$CONF_FILE"

# Explicit reference for shellcheck/static tools (values also verified in the loop below).
CORE_MIN="${CORE_MIN:-}"

for var in PLATFORM VENDOR_TARGET APP_VERSION CORE_VERSION CORE_MIN APP_GENERATION CORE_GENERATION \
           APP_ARCHIVE CORE_ARCHIVE APP_SHA256 CORE_SHA256; do
    val="${!var:-}"
    [[ $val =~ ^[0-9A-Za-z._/+:-]+$ ]] || die "bundle.conf 中 $var 的值无效或不安全，安装中止。"
done
GLIBC_MIN="${GLIBC_MIN:-}"
if [ -n "$GLIBC_MIN" ]; then
    [[ $GLIBC_MIN =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "bundle.conf 中 GLIBC_MIN 格式无效。"
fi
case "$APP_ARCHIVE" in packages/*.tar.gz) ;; *) die "APP_ARCHIVE 路径不合法: $APP_ARCHIVE" ;; esac
case "$CORE_ARCHIVE" in packages/*.tar.gz) ;; *) die "CORE_ARCHIVE 路径不合法: $CORE_ARCHIVE" ;; esac
case "$APP_ARCHIVE" in *..*) die "APP_ARCHIVE 包含非法 .. 路径" ;; esac
case "$CORE_ARCHIVE" in *..*) die "CORE_ARCHIVE 包含非法 .. 路径" ;; esac
[[ $APP_SHA256 =~ ^[0-9a-fA-F]{64}$ ]] || die "APP_SHA256 格式无效"
[[ $CORE_SHA256 =~ ^[0-9a-fA-F]{64}$ ]] || die "CORE_SHA256 格式无效"

FORCE=0
KEEP_UPDATES=0
NO_CORE=0
SKIP_PREFLIGHT=0
APP_DIR_OVERRIDE=""
CORE_DIR_OVERRIDE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1 ;;
        --keep-updates) KEEP_UPDATES=1 ;;
        --no-core) NO_CORE=1 ;;
        --skip-preflight) SKIP_PREFLIGHT=1 ;;
        --app-dir)
            [ $# -ge 2 ] || die "--app-dir 需要一个目录参数"
            APP_DIR_OVERRIDE="$2"; shift ;;
        --core-dir)
            [ $# -ge 2 ] || die "--core-dir 需要一个目录参数"
            CORE_DIR_OVERRIDE="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1（使用 --help 查看帮助）" ;;
    esac
    shift
done

[ "$(uname -s)" = "Linux" ] || die "当前系统不是 Linux。Windows 请使用 install.cmd 或 install.ps1。"
host_machine="$(uname -m)"
case "$host_machine" in
    x86_64|amd64) host_platform="linux-amd64" ;;
    aarch64|arm64) host_platform="linux-arm64" ;;
    *) host_platform="unknown" ;;
esac
[ "$host_platform" = "$PLATFORM" ] || die "离线包平台是 $PLATFORM，但当前机器架构为 $host_machine（$host_platform）。请下载匹配平台的离线包。"

for tool in tar awk sed grep mktemp chmod ln mv cp rm mkdir uname sort tail head; do
    command -v "$tool" >/dev/null 2>&1 || die "缺少系统基础命令: $tool"
done
if command -v sha256sum >/dev/null 2>&1; then
    HASH_TOOL="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    HASH_TOOL="shasum"
else
    die "缺少 sha256sum 或 shasum（通常来自 coreutils）"
fi

verify_sha256() {
    local file="$1" expected="$2" actual
    [ -f "$file" ] || die "离线包缺少文件: $file"
    if [ "$HASH_TOOL" = "sha256sum" ]; then
        actual="$(sha256sum "$file" | awk '{print $1}')"
    else
        actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    fi
    actual="${actual,,}"
    expected="${expected,,}"
    [ "$actual" = "$expected" ] || die "SHA-256 校验失败: $file（期望 $expected，实际 $actual）。安装已中止，未修改现有安装。"
}

run_limited() {
    if command -v timeout >/dev/null 2>&1; then
        timeout 60 "$@"
    else
        "$@"
    fi
}

semver_cmp() {
    awk -v a="$1" -v b="$2" '
    function cmpver(x, y,   nx, ny, px, py, na, nb, i, xa, xb, tx, ty, nt_x, nt_y, j) {
        sub(/^v/, "", x); sub(/^v/, "", y)
        sub(/\+.*$/, "", x); sub(/\+.*$/, "", y)
        nx = split(x, px, "-"); ny = split(y, py, "-")
        na = split(px[1], ax, "."); nb = split(py[1], by, ".")
        for (i = 1; i <= 3; i++) {
            xa = (i <= na && ax[i] ~ /^[0-9]+$/) ? ax[i] + 0 : 0
            xb = (i <= nb && by[i] ~ /^[0-9]+$/) ? by[i] + 0 : 0
            if (xa < xb) return -1
            if (xa > xb) return 1
        }
        if (nx == 1 && ny > 1) return 1
        if (nx > 1 && ny == 1) return -1
        if (nx == 1 && ny == 1) return 0
        split(px[2], tx, "."); split(py[2], ty, ".")
        nt_x = split(px[2], tx, "."); nt_y = split(py[2], ty, ".")
        for (j = 1; j <= nt_x && j <= nt_y; j++) {
            if (tx[j] == ty[j]) continue
            if (tx[j] ~ /^[0-9]+$/ && ty[j] ~ /^[0-9]+$/) return (tx[j]+0 < ty[j]+0) ? -1 : 1
            if (tx[j] ~ /^[0-9]+$/) return -1
            if (ty[j] ~ /^[0-9]+$/) return 1
            return (tx[j] < ty[j]) ? -1 : 1
        }
        return (nt_x < nt_y) ? -1 : ((nt_x > nt_y) ? 1 : 0)
    }
    BEGIN { print cmpver(a, b) }'
}

get_app_version() {
    local bin="$1" out first
    [ -x "$bin" ] && [ -f "$bin" ] || return 0
    out="$(run_limited "$bin" --version 2>/dev/null || true)"
    first="$(printf '%s\n' "$out" | head -n 1)"
    case "$first" in
        herdr-app\ *)
            out="${first#herdr-app }"
            printf '%s' "${out%% *}"
            ;;
    esac
}

get_core_version() {
    local bin="$1" out first
    [ -x "$bin" ] && [ -f "$bin" ] || return 0
    out="$(run_limited "$bin" --version 2>/dev/null || true)"
    first="$(printf '%s\n' "$out" | head -n 1)"
    case "$first" in
        hc\ *)
            out="${first#hc }"
            printf '%s' "${out%% *}"
            ;;
    esac
}

json_escape_value() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

# Safely set a string key at the top level of a JSON object without round-trip reserializing
# (preserves every other key and its formatting). Never touches non-object/corrupt JSON.
json_set_string_in_text() {
    local content="$1" key="$2" val="$3" esc_val rep match prefix suffix trimmed rest tail
    esc_val="$(json_escape_value "$val")"
    rep="\"$key\":\"$esc_val\""
    local pattern="\"$key\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|null|true|false|-?[0-9]+)"
    if [[ $content =~ $pattern ]]; then
        match="${BASH_REMATCH[0]}"
        prefix="${content%%"$match"*}"
        suffix="${content#*"$match"}"
        printf '%s%s%s' "$prefix" "$rep" "$suffix"
        return 0
    fi
    trimmed="${content#"${content%%[![:space:]]*}"}"
    if [ -z "$trimmed" ]; then
        printf '{"%s":"%s"}' "$key" "$esc_val"
        return 0
    fi
    [ "${trimmed:0:1}" = "{" ] || return 1
    rest="${trimmed:1}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    if [ "${rest:0:1}" = "}" ]; then
        tail="${rest:1}"
        tail="${tail#"${tail%%[![:space:]]*}"}"
        if [ -z "$tail" ]; then
            printf '%s{"%s":"%s"}' "${content%%"{"*}" "$key" "$esc_val"
            return 0
        fi
    fi
    prefix="${content%%"{"*}"
    suffix="${content#*"{"}"
    printf '%s{"%s":"%s", %s' "$prefix" "$key" "$esc_val" "$suffix"
}

format_desktop_exec_path() {
    local p="$1"
    if [[ $p =~ ^[A-Za-z0-9/._+-]+$ ]]; then
        printf '%s' "$p"
    else
        p="${p//\\/\\\\}"
        p="${p//\"/\\\"}"
        p="${p//\`/\`}"
        p="${p//\$/\\\$}"
        printf '"%s"' "$p"
    fi
}

APP_DIR="${APP_DIR_OVERRIDE:-${XDG_DATA_HOME:-$HOME/.local/share}/herdr-app}"
BIN_DIR="$HOME/.local/bin"
CORE_DIR="${CORE_DIR_OVERRIDE:-${HC_INSTALL_DIR:-$HOME/.local/bin}}"
if [ "${#APP_DIR}" -gt 1 ]; then APP_DIR="${APP_DIR%/}"; fi
if [ "${#CORE_DIR}" -gt 1 ]; then CORE_DIR="${CORE_DIR%/}"; fi
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
DESKTOP_FILE="$DATA_HOME/applications/herdr-app.desktop"
ICON_FILE="$DATA_HOME/icons/hicolor/scalable/apps/herdr-app.svg"

for checked_dir in "$APP_DIR" "$CORE_DIR"; do
    case "$checked_dir" in
        /*) ;;
        *) die "安装目录必须是绝对路径，收到: $checked_dir" ;;
    esac
done
if [ "$APP_DIR" = "/" ] || [ "$APP_DIR" = "$HOME" ]; then
    die "拒绝把根目录或 HOME 作为 App 安装目录: $APP_DIR"
fi
[ "$CORE_DIR" != "/" ] || die "拒绝把根目录作为核心安装目录"

# 1. Integrity verification before touching anything on the machine.
log "校验离线资源包 SHA-256 ..."
verify_sha256 "$HERE/$APP_ARCHIVE" "$APP_SHA256"
if [ "$NO_CORE" -eq 0 ]; then
    verify_sha256 "$HERE/$CORE_ARCHIVE" "$CORE_SHA256"
fi
log "SHA-256 校验通过"

# 2. Temporary workspace & trap cleanup.
TMP_WORK=""
FALLBACK_STAGED=""
cleanup() {
    [ -n "$TMP_WORK" ] && rm -rf "$TMP_WORK"
    [ -n "$FALLBACK_STAGED" ] && rm -f "$FALLBACK_STAGED"
    return 0
}
trap cleanup EXIT

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/herdr-offline.XXXXXX" 2>/dev/null || true)"
if [ -z "$TMP_WORK" ]; then
    mkdir -p "$HOME/.cache"
    TMP_WORK="$(mktemp -d "$HOME/.cache/herdr-offline.XXXXXX")"
fi
mkdir -p "$TMP_WORK/app" "$TMP_WORK/core"

log "解压离线包到临时目录 ..."
tar -xzf "$HERE/$APP_ARCHIVE" -C "$TMP_WORK/app" || die "解压 Herdr App 压缩包失败"
STAGED_APP="$TMP_WORK/app/herdr-app/herdr-app"
[ -f "$STAGED_APP" ] || die "App 压缩包内缺少 herdr-app/herdr-app"
chmod 755 "$STAGED_APP"

STAGED_CORE=""
if [ "$NO_CORE" -eq 0 ]; then
    tar -xzf "$HERE/$CORE_ARCHIVE" -C "$TMP_WORK/core" || die "解压 herdr-core 压缩包失败"
    STAGED_CORE="$TMP_WORK/core/herdr-core"
    [ -f "$STAGED_CORE" ] || die "Core 压缩包内缺少 herdr-core"
    chmod 755 "$STAGED_CORE"
    # Preflight: verify the bundled core actually executes on this machine (handles noexec /tmp too).
    staged_ver="$(get_core_version "$STAGED_CORE")"
    if [ "$staged_ver" != "$CORE_VERSION" ]; then
        mkdir -p "$CORE_DIR"
        FALLBACK_STAGED="$CORE_DIR/.herdr-core.staged.$$"
        cp "$STAGED_CORE" "$FALLBACK_STAGED" && chmod 755 "$FALLBACK_STAGED"
        staged_ver="$(get_core_version "$FALLBACK_STAGED")"
        if [ "$staged_ver" = "$CORE_VERSION" ]; then
            STAGED_CORE="$FALLBACK_STAGED"
        else
            die "离线包中的 herdr-core ($CORE_VERSION) 无法在当前机器执行（可能架构不符或执行环境受限），已中止且未改动现有安装。"
        fi
    fi
    log "herdr-core 预检通过（$staged_ver）"
fi

# 3. glibc preflight (Herdr App is built against glibc on Ubuntu 22.04).
if [ -n "$GLIBC_MIN" ] && [ "$SKIP_PREFLIGHT" -eq 0 ]; then
    if ldd --version 2>&1 | head -n 2 | grep -qi musl; then
        die "检测到 musl libc 系统；上游 Herdr App 官方二进制基于 glibc 构建。如确认通过兼容层运行可加 --skip-preflight。"
    fi
    cur_glibc=""
    if command -v getconf >/dev/null 2>&1; then
        cur_glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null || true)"
        cur_glibc="${cur_glibc#glibc }"
    fi
    if [[ ! $cur_glibc =~ ^[0-9]+\.[0-9]+ ]]; then
        cur_glibc="$(ldd --version 2>/dev/null | head -n 1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | tail -n 1 || true)"
    fi
    if [ -n "$cur_glibc" ]; then
        if [ "$(semver_cmp "$cur_glibc" "$GLIBC_MIN")" = "-1" ]; then
            die "当前系统 glibc 版本为 $cur_glibc，低于 Herdr App $APP_VERSION 所需的最低版本 $GLIBC_MIN。请升级系统 glibc 或换用满足版本要求的系统（如 Ubuntu 22.04+ / Debian 12+）。"
        fi
        log "glibc 版本检查通过（当前 $cur_glibc >= 最低要求 $GLIBC_MIN）"
    else
        warn "未能自动识别 glibc 版本，继续安装前请确认系统 glibc >= $GLIBC_MIN。"
    fi
fi

MISSING_LIBS=""
if command -v ldd >/dev/null 2>&1; then
    MISSING_LIBS="$(env -u LD_PRELOAD ldd "$STAGED_APP" 2>/dev/null | awk '/not found/ {print $1}' | sort -u || true)"
fi

# 4. Install / upgrade App atomically in its own directory, keeping user config untouched.
existing_app_ver="$(get_app_version "$APP_DIR/herdr-app")"
app_action=""
if [ ! -x "$APP_DIR/herdr-app" ] || [ ! -f "$APP_DIR/herdr-app" ]; then
    app_action="install"
    log "未检测到现有 Herdr App（或安装不完整），执行全新安装 -> $APP_VERSION"
else
    cmp_res="$(semver_cmp "${existing_app_ver:-0.0.0}" "$APP_VERSION")"
    if [ "$FORCE" -eq 1 ]; then
        app_action="install"
        log "按 --force 强制覆盖 App：当前 ${existing_app_ver:-未知} -> $APP_VERSION"
    elif [ "$cmp_res" = "-1" ]; then
        app_action="install"
        log "检测到旧版 Herdr App ${existing_app_ver:-未知}，自动升级到 $APP_VERSION"
    elif [ "$cmp_res" = "0" ]; then
        app_action="keep"
        log "Herdr App 已是 $APP_VERSION，跳过二进制替换（保留配置；加 --force 可强制重装）"
    else
        app_action="keep"
        warn "本机 Herdr App 版本 ${existing_app_ver} 高于离线包的 $APP_VERSION，默认不降级（加 --force 可强制覆盖）"
    fi
fi

if [ "$app_action" = "install" ]; then
    APP_PARENT="$(dirname "$APP_DIR")"
    mkdir -p "$APP_PARENT"
    # Guard default old/new siblings inside parent to avoid touching unrelated directories.
    NEW_APP_DIR="$APP_DIR.new"
    OLD_APP_DIR="$APP_DIR.old"
    rm -rf "$NEW_APP_DIR"
    mkdir -p "$NEW_APP_DIR"
    cp -Rp "$TMP_WORK/app/herdr-app/." "$NEW_APP_DIR/"
    chmod 755 "$NEW_APP_DIR/herdr-app"
    printf '{"app_version":"%s","platform":"%s"}\n' "$APP_VERSION" "$PLATFORM" > "$NEW_APP_DIR/.herdr-offline-install.json"

    rm -rf "$OLD_APP_DIR"
    if [ -d "$APP_DIR" ]; then
        mv "$APP_DIR" "$OLD_APP_DIR" || { rm -rf "$NEW_APP_DIR"; die "无法备份现有 App 目录 $APP_DIR（可能被占用或权限不足）"; }
    fi
    if mv "$NEW_APP_DIR" "$APP_DIR"; then
        rm -rf "$OLD_APP_DIR"
    else
        if [ ! -d "$APP_DIR" ] && [ -d "$OLD_APP_DIR" ]; then
            mv "$OLD_APP_DIR" "$APP_DIR" || true
        fi
        rm -rf "$NEW_APP_DIR"
        die "替换 App 目录失败，已尝试恢复原目录"
    fi
fi

# Ensure command symlink, icon and desktop launcher always point to installed app.
mkdir -p "$BIN_DIR" "$(dirname "$DESKTOP_FILE")" "$(dirname "$ICON_FILE")"
if [ -e "$BIN_DIR/herdr-app" ] && [ ! -L "$BIN_DIR/herdr-app" ]; then
    warn "$BIN_DIR/herdr-app 是已存在的普通文件，已备份为 $BIN_DIR/herdr-app.bak"
    mv -f "$BIN_DIR/herdr-app" "$BIN_DIR/herdr-app.bak"
fi
ln -sfn "$APP_DIR/herdr-app" "$BIN_DIR/herdr-app"
if [ -f "$APP_DIR/herdr-app.svg" ]; then
    cp -f "$APP_DIR/herdr-app.svg" "$ICON_FILE"
fi

desktop_exec_path="$(format_desktop_exec_path "$BIN_DIR/herdr-app")"
if [ "$KEEP_UPDATES" -eq 0 ]; then
    desktop_exec="env HERDR_APP_NO_UPDATE=1 $desktop_exec_path"
else
    desktop_exec="$desktop_exec_path"
fi
tmp_desktop="$DESKTOP_FILE.tmp.$$"
{
    printf '[Desktop Entry]\n'
    printf 'Type=Application\n'
    printf 'Name=Herdr\n'
    printf 'Comment=Terminals and coding agents that keep running\n'
    printf 'Exec=%s\n' "$desktop_exec"
    printf 'Icon=herdr-app\n'
    printf 'Terminal=false\n'
    printf 'Categories=Development;\n'
    printf 'StartupWMClass=herdr-app\n'
} > "$tmp_desktop"
chmod 644 "$tmp_desktop"
mv -f "$tmp_desktop" "$DESKTOP_FILE"

if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$(dirname "$DESKTOP_FILE")" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1 && [ -d "$DATA_HOME/icons/hicolor" ]; then
    gtk-update-icon-cache -q "$DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true
fi
if [ -n "${KDE_FULL_SESSION:-}" ] && command -v dbus-send >/dev/null 2>&1; then
    dbus-send --session --type=signal /KIconLoader org.kde.KIconLoader.iconChanged string:herdr-app >/dev/null 2>&1 || true
fi

# 5. Install / upgrade herdr-core unless disabled.
core_final_version=""
core_result_note=""
CORE_PIN_PATH=""

is_pkg_managed_path() {
    case "$1" in
        */Cellar/*|*/nix/store/*|*/mise/installs/*|/usr/bin/*|/bin/*|/usr/sbin/*|/sbin/*) return 0 ;;
        *) return 1 ;;
    esac
}

core_bin_dir_writable() {
    local d
    d="$(dirname "$1")"
    [ -w "$d" ]
}

upgrade_core_with_official() {
    local bin="$1" force_flag="$2"
    local args=(update --from "$STAGED_CORE")
    local extra_note=""
    if [ "$force_flag" = "1" ]; then
        args+=(--force)
        extra_note=" --force"
    fi
    log "调用官方无损升级命令: $bin update --from <离线包内 herdr-core $CORE_VERSION>$extra_note"
    if run_limited "$bin" "${args[@]}"; then
        return 0
    fi
    local now_ver
    now_ver="$(get_core_version "$bin")"
    if [ "$now_ver" = "$CORE_VERSION" ]; then
        warn "herdr-core 二进制文件已替换为 $CORE_VERSION，但 update 后续重启/状态检查返回非零；终端进程不受影响，下次启动 Herdr 或执行 '$bin server restart' 后生效。"
        return 0
    fi
    return 1
}

ensure_hc_link() {
    local core_target="$1"
    local link_path="$CORE_DIR/hc"
    if ! command -v hc >/dev/null 2>&1 && [ ! -e "$link_path" ] && [ ! -L "$link_path" ]; then
        ln -s "$core_target" "$link_path" 2>/dev/null || true
        log "已创建便捷命令别名: $link_path -> $core_target"
    fi
}

if [ "$NO_CORE" -eq 1 ]; then
    core_result_note="已按 --no-core 跳过 herdr-core"
    log "$core_result_note"
else
    target_core="$CORE_DIR/herdr-core"
    target_core_ver="$(get_core_version "$target_core")"

    if [ -f "$target_core" ] && [ -n "$target_core_ver" ]; then
        cmp_core="$(semver_cmp "$target_core_ver" "$CORE_VERSION")"
        if [ "$cmp_core" = "-1" ]; then
            log "升级现有 herdr-core $target_core_ver -> $CORE_VERSION（正在运行的终端保持不中断）"
            upgrade_core_with_official "$target_core" "0" \
                || die "herdr-core 升级失败，请查看上方输出（当前二进制版本: $(get_core_version "$target_core")）"
        elif [ "$cmp_core" = "0" ] && [ "$FORCE" -eq 1 ]; then
            log "按 --force 重新写入相同版本 herdr-core $CORE_VERSION"
            upgrade_core_with_official "$target_core" "1" || die "herdr-core 强制覆盖失败"
        elif [ "$cmp_core" = "0" ]; then
            log "herdr-core 已是 $CORE_VERSION，跳过替换且不重启后台服务（幂等）"
        else
            if [ "$FORCE" -eq 1 ]; then
                log "按 --force 将本机较新的 herdr-core $target_core_ver 覆盖为离线包版本 $CORE_VERSION"
                upgrade_core_with_official "$target_core" "1" || die "herdr-core 强制降级失败"
            else
                warn "本机 herdr-core 版本 $target_core_ver 高于离线包版本 $CORE_VERSION，默认保留更新版本不降级（加 --force 可强制覆盖）"
            fi
        fi
        ensure_hc_link "$target_core"
        core_final_version="$(get_core_version "$target_core")"
        if [ "$CORE_DIR" != "$HOME/.local/bin" ]; then
            CORE_PIN_PATH="$target_core"
        else
            first_on_path="$(command -v herdr-core 2>/dev/null || true)"
            if [ -n "$first_on_path" ] && [ "$first_on_path" != "$target_core" ]; then
                path_core_ver="$(get_core_version "$first_on_path")"
                if [ -n "$path_core_ver" ] && [ "$(semver_cmp "$path_core_ver" "$CORE_MIN")" = "-1" ]; then
                    CORE_PIN_PATH="$target_core"
                    log "PATH 上存在过旧 herdr-core ($path_core_ver)，将在 settings.json 中固定 core 指向 $target_core"
                fi
            fi
        fi
    else
        # No working core at target path; look for an existing core elsewhere on PATH.
        external_core=""
        IFS=':' read -r -a path_entries <<< "${PATH:-}"
        for pdir in "${path_entries[@]}"; do
            [ -z "$pdir" ] && continue
            [ "$pdir" = "$CORE_DIR" ] && continue
            for cand_name in herdr-core hc; do
                cand="$pdir/$cand_name"
                if [ -x "$cand" ] && [ -f "$cand" ]; then
                    cver="$(get_core_version "$cand")"
                    if [ -n "$cver" ]; then
                        external_core="$cand"
                        break 2
                    fi
                fi
            done
        done

        if [ -n "$external_core" ] && [ "$FORCE" -eq 0 ]; then
            ext_ver="$(get_core_version "$external_core")"
            if [ "$(semver_cmp "$ext_ver" "$CORE_VERSION")" != "-1" ] && [ "$(semver_cmp "$ext_ver" "$CORE_MIN")" != "-1" ]; then
                log "检测到系统已有 herdr-core $ext_ver（路径: $external_core），版本满足 App 要求，保留使用不重复安装"
                core_final_version="$ext_ver"
            else
                log "PATH 上已有较旧的 herdr-core $ext_ver（$external_core），尝试原地无损升级 ..."
                if ! is_pkg_managed_path "$external_core" && core_bin_dir_writable "$external_core" \
                    && upgrade_core_with_official "$external_core" "0"; then
                    core_final_version="$(get_core_version "$external_core")"
                    log "已原地升级外部 herdr-core -> $core_final_version"
                else
                    warn "无法原地升级 $external_core（包管理器管理、目录不可写或升级失败），改为安装到 $CORE_DIR"
                fi
            fi
        fi

        if [ -z "$core_final_version" ]; then
            log "安装 herdr-core $CORE_VERSION 到 $CORE_DIR ..."
            mkdir -p "$CORE_DIR"
            tmp_core_new="$CORE_DIR/.herdr-core.new.$$"
            cp "$STAGED_CORE" "$tmp_core_new"
            chmod 755 "$tmp_core_new"
            mv -f "$tmp_core_new" "$target_core"
            ensure_hc_link "$target_core"
            core_final_version="$(get_core_version "$target_core")"
            [ "$core_final_version" = "$CORE_VERSION" ] || die "安装后 herdr-core --version 校验失败: $core_final_version"
            # If an older external core still shadows ours on PATH, pin app settings to our verified core.
            first_on_path="$(command -v herdr-core 2>/dev/null || true)"
            if [ -n "$first_on_path" ] && [ "$first_on_path" != "$target_core" ] && [ -n "$external_core" ]; then
                CORE_PIN_PATH="$target_core"
                log "PATH 上其他 herdr-core 优先级更高，将在 settings.json 中把 core 显式指向 $target_core 以确保 App 使用兼容核心"
            elif [ "$CORE_DIR" != "$HOME/.local/bin" ]; then
                CORE_PIN_PATH="$target_core"
            fi
        fi
    fi
fi

# 6. Offline update setting: default updates="off" in settings.json (preserving all other keys).
APP_CONFIG_HOME="${HERDR_APP_HOME:-}"
if [ -z "$APP_CONFIG_HOME" ]; then
    APP_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}/herdr-app"
fi
settings_changed=0
if [ "$KEEP_UPDATES" -eq 0 ] || [ -n "$CORE_PIN_PATH" ]; then
    settings_file="$APP_CONFIG_HOME/settings.json"
    raw_content=""
    if [ -f "$settings_file" ]; then
        raw_content="$(cat "$settings_file")"
    fi
    new_content="$raw_content"
    merge_failed=0
    if [ "$KEEP_UPDATES" -eq 0 ]; then
        if merged="$(json_set_string_in_text "$new_content" "updates" "off")"; then
            new_content="$merged"
        else
            merge_failed=1
        fi
    fi
    if [ "$merge_failed" -eq 0 ] && [ -n "$CORE_PIN_PATH" ]; then
        if merged="$(json_set_string_in_text "$new_content" "core" "$CORE_PIN_PATH")"; then
            new_content="$merged"
        else
            merge_failed=1
        fi
    fi
    if [ "$merge_failed" -eq 1 ]; then
        warn "settings.json 不是有效的 JSON 对象格式，为避免破坏个人配置未修改它；建议手动设置 \"updates\": \"off\"。"
    elif [ "$new_content" != "$raw_content" ] || [ ! -f "$settings_file" ]; then
        mkdir -p "$APP_CONFIG_HOME"
        tmp_settings="$settings_file.tmp.$$"
        printf '%s\n' "$new_content" > "$tmp_settings"
        if command -v python3 >/dev/null 2>&1; then
            if ! python3 -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(d, dict)' "$tmp_settings" 2>/dev/null; then
                rm -f "$tmp_settings"
                warn "生成的 settings.json 未通过 JSON 解析自检，已跳过写入（未修改原配置）。"
            else
                settings_changed=1
            fi
        else
            settings_changed=1
        fi
        if [ "$settings_changed" -eq 1 ]; then
            if [ -f "$settings_file" ] && [ ! -f "$settings_file.offline-bak" ]; then
                cp -p "$settings_file" "$settings_file.offline-bak" || true
            fi
            mv -f "$tmp_settings" "$settings_file"
        fi
    fi
fi

# 7. Final report.
final_app_ver="$(get_app_version "$APP_DIR/herdr-app")"
printf '\n==================== Herdr 离线安装/升级结果 ====================\n'
printf '  Herdr App      : %s（安装目录: %s）\n' "${final_app_ver:-版本待确认}" "$APP_DIR"
printf '  启动命令       : %s\n' "$BIN_DIR/herdr-app"
printf '  桌面启动项     : %s\n' "$DESKTOP_FILE"
if [ "$NO_CORE" -eq 1 ]; then
    printf '  herdr-core     : 按 --no-core 跳过\n'
else
    printf '  herdr-core     : %s（%s）\n' "${core_final_version:-未知}" "${core_result_note:-已就绪}"
fi
if [ -n "$MISSING_LIBS" ]; then
    printf '\n【重要警告】检测到 Herdr App 缺少以下动态库，安装界面启动前需补齐：\n'
    printf '%s\n' "$MISSING_LIBS" | sed 's/^/    - /'
    cat <<'EOF'
  Debian / Ubuntu / Kylin / UOS 常见对应包: libxcb1 libxkbcommon0 libstdc++6 libgcc-s1 libvulkan1 mesa-vulkan-drivers（或显卡厂商 Vulkan 驱动）
  Fedora / RHEL /  openEuler / 麒麟 V10   对应包: libxcb libxkbcommon libstdc++ libgcc vulkan-loader（或 mesa-vulkan-drivers / 厂商驱动）
EOF
fi
case ":${PATH:-}:" in
    *:"$BIN_DIR":*) ;;
    *)
        # shellcheck disable=SC2016
        printf '\n提示: %s 不在当前 PATH 中，终端直接运行 herdr-app 前可执行：\n  export PATH="%s:$PATH"\n' "$BIN_DIR" "$BIN_DIR"
        ;;
esac
cat <<'EOF'

使用提示:
  - 从桌面应用菜单启动 Herdr，或运行上方启动命令。
  - 若升级前 Herdr 窗口正在运行，请关闭并重新打开窗口以加载新版界面。
  - 正在运行的终端与 coding agent 由 herdr-core 保持，升级过程不会中断它们。
  - 本离线包默认关闭了 App 的联网自动更新；后续升级只需下载新版离线包再次运行本脚本。
EOF
