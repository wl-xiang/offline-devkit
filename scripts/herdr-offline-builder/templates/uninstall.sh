#!/usr/bin/env bash
# Uninstall Herdr App desktop integration on Linux. Keeps settings and herdr-core by default
# so running terminals are never disturbed. Safe to run without bundle.conf.
set -euo pipefail

REMOVE_CORE=0
PURGE_SETTINGS=0
APP_DIR=""
CORE_DIR=""

die() { printf '[herdr-uninstall][错误] %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
用法: bash ./uninstall.sh [选项]

默认行为（安全）：卸载 Herdr App、桌面启动项与图标，保留 settings.json/mods 配置、herdr-core 以及正在运行的终端。

选项:
  --remove-core      同时删除本脚本默认位置的 herdr-core 二进制与空闲 hc 符号链接（不会杀死运行中的核心进程）
  --purge-settings   同时删除 settings.json 与 settings.json.offline-bak
  --app-dir DIR      自定义 App 安装目录（需与安装时一致）
  --core-dir DIR     自定义 herdr-core 所在目录（需与安装时一致）
  -h, --help         显示帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --remove-core) REMOVE_CORE=1 ;;
        --purge-settings) PURGE_SETTINGS=1 ;;
        --app-dir)
            [ $# -ge 2 ] || die "--app-dir 需要参数"
            APP_DIR="$2"; shift ;;
        --core-dir)
            [ $# -ge 2 ] || die "--core-dir 需要参数"
            CORE_DIR="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
    shift
done

APP_DIR="${APP_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/herdr-app}"
CORE_DIR="${CORE_DIR:-${HC_INSTALL_DIR:-$HOME/.local/bin}}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_LINK="$HOME/.local/bin/herdr-app"
DESKTOP_FILE="$DATA_HOME/applications/herdr-app.desktop"
ICON_FILE="$DATA_HOME/icons/hicolor/scalable/apps/herdr-app.svg"

case "$APP_DIR" in /*) ;; *) die "App 目录必须为绝对路径: $APP_DIR" ;; esac
if [ "$APP_DIR" = "/" ] || [ "$APP_DIR" = "$HOME" ]; then
    die "拒绝删除危险目录: $APP_DIR"
fi

if [ -L "$BIN_LINK" ]; then
    target="$(readlink "$BIN_LINK" || true)"
    if [ "$target" = "$APP_DIR/herdr-app" ]; then
        rm -f "$BIN_LINK"
        printf '[herdr-uninstall] 已移除命令软链接 %s\n' "$BIN_LINK"
    fi
fi

rm -f "$DESKTOP_FILE" "$ICON_FILE"
if [ -d "$APP_DIR" ]; then
    rm -rf "$APP_DIR"
    printf '[herdr-uninstall] 已删除 App 目录 %s\n' "$APP_DIR"
fi

if [ "$REMOVE_CORE" -eq 1 ]; then
    if [ -f "$CORE_DIR/herdr-core" ]; then
        rm -f "$CORE_DIR/herdr-core"
        printf '[herdr-uninstall] 已删除 herdr-core 二进制 %s（当前已在内存中运行的核心进程不会被强杀）\n' "$CORE_DIR/herdr-core"
    fi
    if [ -L "$CORE_DIR/hc" ] && [ "$(readlink "$CORE_DIR/hc" || true)" = "$CORE_DIR/herdr-core" ]; then
        rm -f "$CORE_DIR/hc"
    fi
fi

if [ "$PURGE_SETTINGS" -eq 1 ]; then
    cfg_home="${HERDR_APP_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/herdr-app}"
    rm -f "$cfg_home/settings.json" "$cfg_home/settings.json.offline-bak"
    printf '[herdr-uninstall] 已删除 settings.json 及其离线安装备份（%s）\n' "$cfg_home"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$(dirname "$DESKTOP_FILE")" >/dev/null 2>&1 || true
fi

printf '[herdr-uninstall] 完成。正在运行的 Herdr 窗口若已打开，关闭后不会再影响其他终端；核心终端进程保持运行。\n'
