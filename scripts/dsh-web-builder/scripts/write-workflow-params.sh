#!/usr/bin/env bash
# =============================================================================
# 把一次 workflow run 的全部参数与解析结果写成 JSON 文件
#
# 输出文件由 OUT_FILE 指定（默认 dist/workflow-params.json），结构：
#   {
#     "schemaVersion": 1,
#     "generatedAt": "...",
#     "github": { event/repository/ref/refType/sha/runId/runAttempt/actor },
#     "inputs": { ...原始 workflow_dispatch 入参（完整保留所有字段）... },
#     "parameters": { ...规范化后的全部输入参数... },
#     "resolved": { ...预检/校验脚本解析得到的版本、插件、镜像等派生结果... }
#   }
#
# 读取环境变量（全部由 workflow 注入）：
#   OUT_FILE
#   PARAMS_EVENT_NAME / PARAMS_REPOSITORY / PARAMS_REF / PARAMS_REF_TYPE
#   PARAMS_SHA / PARAMS_RUN_ID / PARAMS_RUN_ATTEMPT / PARAMS_ACTOR
#   PARAMS_RAW_INPUTS_JSON       toJSON(inputs) 的原始入参对象
#   PARAMS_DSH_VERSION ... 等   validate-inputs.sh / check-latest-compat.sh 的输出
# =============================================================================
set -euo pipefail

readonly OUT_FILE="${OUT_FILE:-dist/workflow-params.json}"
command -v jq >/dev/null 2>&1 || { echo '[workflow-params] ERROR: 需要 jq' >&2; exit 1; }

raw_inputs="${PARAMS_RAW_INPUTS_JSON:-}"
if [ -z "${raw_inputs}" ] || [ "${raw_inputs}" = "null" ]; then
  raw_inputs='{}'
fi
printf '%s' "${raw_inputs}" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || { echo '[workflow-params] ERROR: PARAMS_RAW_INPUTS_JSON 不是合法 JSON 对象' >&2; exit 1; }

mkdir -p "$(dirname "${OUT_FILE}")"

jq -n \
  --arg schemaVersion "1" \
  --arg generatedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg event "${PARAMS_EVENT_NAME:-}" \
  --arg repository "${PARAMS_REPOSITORY:-}" \
  --arg ref "${PARAMS_REF:-}" \
  --arg refType "${PARAMS_REF_TYPE:-}" \
  --arg sha "${PARAMS_SHA:-}" \
  --arg runId "${PARAMS_RUN_ID:-}" \
  --arg runAttempt "${PARAMS_RUN_ATTEMPT:-}" \
  --arg actor "${PARAMS_ACTOR:-}" \
  --argjson inputs "${raw_inputs}" \
  --arg dsh_version "${PARAMS_DSH_VERSION:-}" \
  --arg dsh_extra_plugins "${PARAMS_DSH_EXTRA_PLUGINS:-}" \
  --arg release_type "${PARAMS_RELEASE_TYPE:-}" \
  --arg platforms "${PARAMS_PLATFORMS:-}" \
  --arg target_codec "${PARAMS_TARGET_CODEC:-}" \
  --arg pip_packages "${PARAMS_PIP_PACKAGES:-}" \
  --arg npm_packages "${PARAMS_NPM_PACKAGES:-}" \
  --arg golang_mods "${PARAMS_GOLANG_MODS:-}" \
  --arg apt_packages "${PARAMS_APT_PACKAGES:-}" \
  --arg custom_install_cmd "${PARAMS_CUSTOM_INSTALL_CMD:-}" \
  --arg enable_playwright "${PARAMS_ENABLE_PLAYWRIGHT:-false}" \
  --arg enable_oracle_instantclient "${PARAMS_ENABLE_ORACLE_INSTANTCLIENT:-none}" \
  --arg enable_fe_framework "${PARAMS_ENABLE_FE_FRAMEWORK:-none}" \
  --arg dsh_default_version "${PARAMS_DSH_DEFAULT_VERSION:-}" \
  --arg resolved_version "${PARAMS_RESOLVED_VERSION:-}" \
  --arg sidebar_version "${PARAMS_SIDEBAR_VERSION:-}" \
  --arg auth_plugin_version "${PARAMS_AUTH_PLUGIN_VERSION:-}" \
  --arg allow_auth_version_exemption "${PARAMS_ALLOW_AUTH_VERSION_EXEMPTION:-false}" \
  --arg plugins_label "${PARAMS_PLUGINS_LABEL:-}" \
  --arg python_enabled "${PARAMS_PYTHON_ENABLED:-false}" \
  --arg go_enabled "${PARAMS_GO_ENABLED:-false}" \
  --arg base_image "${PARAMS_BASE_IMAGE:-}" \
  --arg archs "${PARAMS_ARCHS:-}" \
  --arg fe_global_packages "${PARAMS_FE_GLOBAL_PACKAGES:-}" \
  --arg image_name "${PARAMS_IMAGE_NAME:-}" \
  --arg date "${PARAMS_DATE:-}" \
  --arg short_sha "${PARAMS_SHORT_SHA:-}" \
  --arg git_tag "${PARAMS_GIT_TAG:-}" \
  '
  def as_bool: if . == "true" then true else false end;
  {
    schemaVersion: ($schemaVersion | tonumber),
    generatedAt: $generatedAt,
    github: {
      event: $event,
      repository: $repository,
      ref: $ref,
      refType: $refType,
      sha: $sha,
      runId: $runId,
      runAttempt: $runAttempt,
      actor: $actor
    },
    inputs: $inputs,
    parameters: {
      dsh_version: $dsh_version,
      dsh_extra_plugins: $dsh_extra_plugins,
      release_type: $release_type,
      platforms: $platforms,
      target_codec: $target_codec,
      pip_packages: $pip_packages,
      npm_packages: $npm_packages,
      golang_mods: $golang_mods,
      apt_packages: $apt_packages,
      custom_install_cmd: $custom_install_cmd,
      enable_playwright: ($enable_playwright | as_bool),
      enable_oracle_instantclient: $enable_oracle_instantclient,
      enable_fe_framework: $enable_fe_framework
    },
    resolved: {
      dsh_version_default: $dsh_default_version,
      dsh_version_requested: $dsh_version,
      dsh_version: $resolved_version,
      sidebar_version: $sidebar_version,
      auth_plugin_version: $auth_plugin_version,
      allow_auth_version_exemption: ($allow_auth_version_exemption | as_bool),
      plugins_label: $plugins_label,
      archs: $archs,
      python_enabled: ($python_enabled | as_bool),
      go_enabled: ($go_enabled | as_bool),
      base_image: $base_image,
      fe_global_packages: $fe_global_packages,
      image_name: $image_name,
      date: $date,
      short_sha: $short_sha,
      git_tag: $git_tag
    }
  }' > "${OUT_FILE}"

printf '[workflow-params] 已写入 %s\n' "${OUT_FILE}"
cat "${OUT_FILE}"