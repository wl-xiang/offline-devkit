#!/usr/bin/env bash
set -euo pipefail

export TZ="${TZ:-Asia/Shanghai}"

# Word splitting is intentional for JVM flags and Spring Boot CLI overrides (same convention as upstream Docker images).
# shellcheck disable=SC2206
JAVA_OPTS_ARRAY=(${JAVA_OPTS:-})
# shellcheck disable=SC2206
PARAMS_ARRAY=(${PARAMS:-})

exec java -Duser.timezone="${TZ}" "${JAVA_OPTS_ARRAY[@]}" -jar /app/xxl-job-executor-python.jar "${PARAMS_ARRAY[@]}"
