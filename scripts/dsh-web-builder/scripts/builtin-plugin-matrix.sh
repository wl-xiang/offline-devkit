#!/usr/bin/env bash
# =============================================================================
# 内置插件版本组合映射（被其他脚本 source 引用，也可直接执行打印结果）
#
# 为什么需要按 dsh 版本联动插件版本：
#   dsh-better-sidebar 的版本与宿主 dsh minor 线严格绑定（一个插件构建只服务一条宿主线）：
#     - dsh 0.3 线（0.3.0-rc.1 ~ 0.3.x）→ sidebar 0.36.0（engines.dsh >=0.3.0-rc.1 <0.4.0）
#     - dsh 0.4 线（0.4.0-rc.1 起）     → sidebar 0.37.0（engines.dsh >=0.4.0-rc.1 <0.5.0）
#   dsh-web-startup-auth 目前最高发布版为 0.2.2（peer >=0.1.7-rc.1 <0.4.0-0），
#   作者尚未发布声明支持 0.4 的版本（官方仓库 issue #64）。对于 0.4 线，我们显式使用
#   dsh 0.4 自带的 `dsh plugin allow-version` 精确版本豁免进行「试验性实测」，
#   是否真正可用由 Dockerfile 的 --dump-config 预检和运行时 11 项冒烟测试共同裁决。
#
# 直接执行：bash builtin-plugin-matrix.sh <dsh版本号>
#   输出 key=value：sidebar_version / auth_plugin_version / allow_auth_version_exemption
# =============================================================================

select_builtin_plugins() {
  local target="${1:-0.3.0-rc.5}"
  case "${target}" in
    0.4.*)
      BUILTIN_SIDEBAR_VERSION="0.37.0"
      BUILTIN_AUTH_PLUGIN_VERSION="0.2.2"
      BUILTIN_ALLOW_AUTH_EXEMPTION="true"
      ;;
    *)
      BUILTIN_SIDEBAR_VERSION="0.36.0"
      BUILTIN_AUTH_PLUGIN_VERSION="0.2.2"
      BUILTIN_ALLOW_AUTH_EXEMPTION="false"
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  set -euo pipefail
  select_builtin_plugins "${1:-0.3.0-rc.5}"
  printf 'sidebar_version=%s\nauth_plugin_version=%s\nallow_auth_version_exemption=%s\n' \
    "${BUILTIN_SIDEBAR_VERSION}" "${BUILTIN_AUTH_PLUGIN_VERSION}" "${BUILTIN_ALLOW_AUTH_EXEMPTION}"
fi
