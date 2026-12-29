#!/usr/bin/env bash
# =============================================================================
# DSH Web 镜像冒烟测试（workflow 与本地共用）
#
#   对已构建好的本地镜像用 docker run 启动容器，逐项执行 11 项断言：
#     1. 容器在限定时间内可访问（健康）
#     2. 容器内 dsh / node 版本与镜像内 build-info.json 一致；go / python3 为
#        target_codec 可选组件：build-info.json 记录了版本则必须一致，未记录
#        （target_codec 未预装）则容器内不得存在该命令
#     3. 首次启动 /api/auth/status 的 registered 为 false（镜像未预置账号）
#     4. 用非回环 Host 头经映射端口请求受保护 /api/* 返回 401 或跳转登录页
#     5. POST /api/auth/register 注册成功；再次注册被拒绝
#     6. 正确密码登录成功并拿到会话 cookie；错误密码登录失败
#     7. 容器日志中没有插件被 skipped 的记录
#     8. /workspace 写入文件、docker restart 后文件仍在、账号仍可登录
#     9. 容器内 dsh 主进程以 dsh 用户（uid 1000）运行，不是 root
#    10. --network none 离线启动：登录页可访问且日志无联网失败报错
#    11. 通过接口触发重启：旧进程退出、容器被重新拉起恢复健康、docker logs 有新输出
#   另附：ROOT_PASSWORD 通过 secret 文件注入时 root 已设置密码且 exec 环境不可见；
#         未注入时 root 被锁定（passwd -l）
#
# 输入（环境变量）：
#   IMAGE               本地镜像标签（默认 dsh-web:local）
#   DSH_VERSION_EXPECTED 可选：期望的 dsh 版本（交叉校验 build-info.json）
#   TEST_PORT           可选：宿主机映射端口（默认由 Docker 自动分配）
#   STARTUP_TIMEOUT     等待启动就绪的秒数（默认 120）
#   SMOKE_LOG_DIR       失败时导出容器日志的目录（可选；workflow 会设为临时目录再上传）
#
# 请求优先从宿主机经映射端口发起（模拟真实访问路径）；只有离线启动断言在容器内发起。
# =============================================================================
set -euo pipefail

readonly IMAGE="${IMAGE:-dsh-web:local}"
readonly STARTUP_TIMEOUT="${STARTUP_TIMEOUT:-120}"
readonly ROOT_PASSWORD_VALUE="SmokeRoot@2026"
readonly TEST_USER="smoke_admin"
readonly TEST_PASS="SmokePass@2026"
readonly TEST_HOST="dsh-smoke.test"
readonly DSH_PORT="3080"
readonly SMOKE_LOG_DIR="${SMOKE_LOG_DIR:-}"

PREFIX="smoke-$$"
C_MAIN="${PREFIX}-main"
C_OFFLINE="${PREFIX}-offline"
V_MAIN="${PREFIX}-data"
TMP_DIR="$(mktemp -d)"
HOST_PORT=""
PASS=0
FAIL=0
FAILED_ITEMS=()

log()  { printf '[smoke] %s\n' "$*"; }
ok()   { PASS=$((PASS + 1)); printf '[smoke] PASS  %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); FAILED_ITEMS+=("$*"); printf '[smoke] FAIL  %s\n' "$*" >&2; }

cleanup() {
  docker rm -f "${C_MAIN}" "${C_OFFLINE}" >/dev/null 2>&1 || true
  docker volume rm -f "${V_MAIN}" >/dev/null 2>&1 || true
  rm -rf "${TMP_DIR}" || true
}
trap cleanup EXIT

dump_logs() {
  local tag="$1" cid="$2"
  log "---- ${tag} 容器日志 ----"
  docker logs "${cid}" 2>&1 | tail -n 120 || true
  log "---- ${tag} 容器日志结束 ----"
  if [ -n "${SMOKE_LOG_DIR}" ]; then
    mkdir -p "${SMOKE_LOG_DIR}"
    docker logs "${cid}" > "${SMOKE_LOG_DIR}/${tag}.log" 2>&1 || true
  fi
}

# 退出前统一失败处理：把失败项与容器日志打出来
finish() {
  if [ "${FAIL}" -ne 0 ]; then
    printf '\n[smoke] 失败项（%d 项）：\n' "${FAIL}" >&2
    printf '  - %s\n' "${FAILED_ITEMS[@]}" >&2
    exit 1
  fi
  printf '\n[smoke] 全部通过（断言 %d 项通过，另有辅助检查一并计入）\n' "${PASS}"
}

# ---- 前置检查 ----------------------------------------------------------------
command -v docker >/dev/null 2>&1 || { echo "[smoke] ERROR: 未找到 docker" >&2; exit 1; }
docker image inspect "${IMAGE}" >/dev/null 2>&1 || { echo "[smoke] ERROR: 本地不存在镜像 ${IMAGE}" >&2; exit 1; }

# JSON 取值小工具：优先 jq，其次 node，再其次 python3
json_get() {
  local file="$1" expr="$2"
  if command -v jq >/dev/null 2>&1; then
    jq -r "${expr}" "${file}" 2>/dev/null
  elif command -v node >/dev/null 2>&1; then
    node -e 'const fs=require("fs");const o=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));const k=process.argv[2];console.log(k.split(".").reduce((a,x)=>a==null?a:a[x],o)??"")' "${file}" "${expr#.}"
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "${file}" "${expr#.}" <<'PY'
import json, sys
o = json.load(open(sys.argv[1], encoding="utf-8"))
for k in sys.argv[2].split("."):
    o = o.get(k) if isinstance(o, dict) else None
print("" if o is None else o)
PY
  else
    return 1
  fi
}

# 宿主机发起的 HTTP 请求：始终带非回环 Host 头
# 用法：http_req METHOD PATH OUT_BODY [curl extra args...]；输出状态码
http_req() {
  local method="$1" path="$2" out="$3"; shift 3
  curl -sS -m 25 -o "${out}" -w '%{http_code}' -X "${method}" \
    -H "Host: ${TEST_HOST}" "$@" "http://127.0.0.1:${HOST_PORT}${path}" || echo "000"
}

# 轮询直到宿主机经映射端口能访问 /api/auth/status
wait_ready_http() {
  local deadline=$((SECONDS + STARTUP_TIMEOUT)) code
  while [ "${SECONDS}" -lt "${deadline}" ]; do
    code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' -H "Host: ${TEST_HOST}" "http://127.0.0.1:${HOST_PORT}/api/auth/status" 2>/dev/null || true)"
    if [ "${code}" = "200" ]; then return 0; fi
    sleep 2
  done
  return 1
}

# =============================================================================
# 准备：启动主测试容器
# =============================================================================
# root 密码只经 secret 文件挂载（不进容器环境变量）
printf '%s' "${ROOT_PASSWORD_VALUE}" > "${TMP_DIR}/root_password"
chmod 644 "${TMP_DIR}/root_password"

log "启动测试容器（镜像 ${IMAGE}，数据卷 ${V_MAIN}）"
docker volume create "${V_MAIN}" >/dev/null
PORT_ARGS=()
if [ -n "${TEST_PORT:-}" ]; then
  PORT_ARGS=(-p "${TEST_PORT}:${DSH_PORT}")
else
  PORT_ARGS=(-p "0:${DSH_PORT}")
fi
docker run -d --name "${C_MAIN}" \
  "${PORT_ARGS[@]}" \
  --restart on-failure:5 \
  -e "DSH_TRUSTED_HOSTS=${TEST_HOST},localhost,127.0.0.1" \
  -v "${V_MAIN}:/data" \
  -v "${TMP_DIR}/root_password:/run/secrets/root_password:ro" \
  "${IMAGE}" >/dev/null

port_info="$(docker port "${C_MAIN}" "${DSH_PORT}/tcp" | head -n1)"
HOST_PORT="${port_info##*:}"
[ -n "${HOST_PORT}" ] || { echo "[smoke] ERROR: 无法获取映射端口（${port_info}）" >&2; exit 1; }
log "映射端口 127.0.0.1:${HOST_PORT} -> 容器 ${DSH_PORT}，测试 Host 头：${TEST_HOST}"

# ---- 断言 1：容器在限定时间内健康 -------------------------------------------
if wait_ready_http; then
  state="$(docker inspect -f '{{.State.Status}}' "${C_MAIN}")"
  if [ "${state}" = "running" ]; then
    ok "1. 容器在 ${STARTUP_TIMEOUT}s 内就绪并可访问（status=running）"
  else
    bad "1. 容器状态异常：${state}"; dump_logs "main" "${C_MAIN}"
  fi
else
  bad "1. 容器未在 ${STARTUP_TIMEOUT}s 内就绪（/api/auth/status 未返回 200）"
  dump_logs "main" "${C_MAIN}"
  finish
fi

# ---- 断言 2：工具链版本与 build-info.json 一致 -------------------------------
docker exec "${C_MAIN}" cat /opt/dsh-image/build-info.json > "${TMP_DIR}/build-info.json" 2>/dev/null || echo '{}' > "${TMP_DIR}/build-info.json"
bi_dsh="$(json_get "${TMP_DIR}/build-info.json" .dshVersion || true)"
bi_node="$(json_get "${TMP_DIR}/build-info.json" .nodeVersion || true)"
bi_go="$(json_get "${TMP_DIR}/build-info.json" .goVersion || true)"
bi_py="$(json_get "${TMP_DIR}/build-info.json" .pythonVersion || true)"

got_dsh="$(docker exec "${C_MAIN}" dsh --version 2>&1 | tr -d '\r' | tr -d '[:space:]')"
got_node="$(docker exec "${C_MAIN}" node -v 2>&1 | tr -d '\r' | tr -d '[:space:]')"
got_go="$(docker exec "${C_MAIN}" go version 2>&1 | tr -d '\r' || true)"
got_py="$(docker exec "${C_MAIN}" python3 --version 2>&1 | tr -d '\r' || true)"

v2_ok=1
case "${got_dsh}" in *"${bi_dsh}"*) ;; *) v2_ok=0; log "dsh 版本不符：期望含 ${bi_dsh}，实际 ${got_dsh}" ;; esac
[ "${got_node}" = "${bi_node}" ] || { v2_ok=0; log "node 版本不符：期望 ${bi_node}，实际 ${got_node}"; }
if [ -n "${bi_go}" ]; then
  case "${got_go}" in *"${bi_go}"*) ;; *) v2_ok=0; log "go 版本不符：期望含 ${bi_go}，实际 ${got_go}" ;; esac
else
  # target_codec 未预装 Go：容器内不得存在 go 命令
  if docker exec "${C_MAIN}" sh -c 'command -v go' >/dev/null 2>&1; then
    v2_ok=0; log "build-info 未记录 go（target_codec 未预装），但容器内存在 go 命令"
  fi
fi
if [ -n "${bi_py}" ]; then
  case "${got_py}" in *"${bi_py}"*) ;; *) v2_ok=0; log "python 版本不符：期望含 ${bi_py}，实际 ${got_py}" ;; esac
else
  # target_codec 未预装 Python：容器内不得存在 python3 命令
  if docker exec "${C_MAIN}" sh -c 'command -v python3' >/dev/null 2>&1; then
    v2_ok=0; log "build-info 未记录 python（target_codec 未预装），但容器内存在 python3 命令"
  fi
fi
if [ -n "${DSH_VERSION_EXPECTED:-}" ] && [ "${DSH_VERSION_EXPECTED}" != "latest" ]; then
  case "${got_dsh}" in *"${DSH_VERSION_EXPECTED}"*) ;; *) v2_ok=0; log "dsh 版本与 workflow 解析值不符：期望 ${DSH_VERSION_EXPECTED}，实际 ${got_dsh}" ;; esac
fi
if [ "${v2_ok}" -eq 1 ]; then
  ok "2. 工具链版本一致（dsh=${got_dsh} node=${got_node} go=${bi_go} python=${bi_py}）"
else
  bad "2. 工具链版本与 build-info.json 不一致"
fi

# ---- 断言 3：首次启动未注册账号 ---------------------------------------------
code="$(http_req GET /api/auth/status "${TMP_DIR}/status.json")"
registered="$(json_get "${TMP_DIR}/status.json" .registered || true)"
if [ "${code}" = "200" ] && [ "${registered}" = "false" ]; then
  ok "3. 首次启动 /api/auth/status registered=false（镜像未预置账号）"
else
  bad "3. 首次启动 /api/auth/status 期望 200 且 registered=false，实际 HTTP ${code}，body=$(head -c 200 "${TMP_DIR}/status.json" 2>/dev/null)"
fi

# ---- 断言 4：远程访问受保护（非回环 Host 头 + 映射端口）---------------------
code="$(http_req GET /api/threads "${TMP_DIR}/protected.json")"
if [ "${code}" = "401" ] || [ "${code}" = "302" ] || [ "${code}" = "303" ]; then
  ok "4. 未登录访问受保护 /api/* 返回 HTTP ${code}（远程访问受保护）"
else
  bad "4. 未登录访问 /api/threads 期望 401 或跳转登录页，实际 HTTP ${code}，body=$(head -c 200 "${TMP_DIR}/protected.json" 2>/dev/null)"
fi

# ---- 断言 5：注册成功，再次注册被拒绝 ---------------------------------------
code="$(http_req POST /api/auth/register "${TMP_DIR}/register.json" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"${TEST_USER}\",\"password\":\"${TEST_PASS}\"}")"
reg_ok="$(json_get "${TMP_DIR}/register.json" .ok || true)"
if [ "${code}" = "200" ] || [ "${code}" = "201" ]; then
  if [ "${reg_ok}" = "true" ] || [ "${reg_ok}" = "True" ]; then
    ok "5a. 注册测试账号成功（HTTP ${code}）"
  else
    bad "5a. 注册返回 HTTP ${code} 但 body 缺少 ok=true：$(head -c 200 "${TMP_DIR}/register.json")"
  fi
else
  bad "5a. 注册期望 200/201，实际 HTTP ${code}：$(head -c 200 "${TMP_DIR}/register.json" 2>/dev/null)"
fi
code2="$(http_req POST /api/auth/register "${TMP_DIR}/register2.json" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"other_user\",\"password\":\"OtherPass@2026\"}")"
if [ "${code2}" = "400" ] || [ "${code2}" = "409" ] || [ "${code2}" = "403" ]; then
  ok "5b. 已注册后再次注册被拒绝（HTTP ${code2}，注册入口已关闭）"
else
  bad "5b. 已注册后再次注册期望 400/409/403，实际 HTTP ${code2}：$(head -c 200 "${TMP_DIR}/register2.json" 2>/dev/null)"
fi

# ---- 断言 6：登录成功拿 cookie；错误密码失败 --------------------------------
rm -f "${TMP_DIR}/cookies.txt"
code="$(http_req POST /api/auth/login "${TMP_DIR}/login.json" \
  -c "${TMP_DIR}/cookies.txt" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"${TEST_USER}\",\"password\":\"${TEST_PASS}\"}")"
# cookie jar 里 HttpOnly cookie 以 "#HttpOnly_" 开头，不能简单当作注释行过滤
has_cookie=0
if [ -f "${TMP_DIR}/cookies.txt" ] && awk '!/^#/ || /^#HttpOnly_/ {found=1} END{exit found?0:1}' "${TMP_DIR}/cookies.txt"; then
  has_cookie=1
fi
if [ "${code}" = "200" ] && [ "${has_cookie}" -eq 1 ]; then
  # 带 cookie 访问受保护接口应不再被 401 拦截（任何非 401 都说明会话生效）
  code_auth="$(http_req GET /api/threads "${TMP_DIR}/protected-auth.json" -b "${TMP_DIR}/cookies.txt")"
  if [ "${code_auth}" != "401" ]; then
    ok "6a. 正确密码登录成功并拿到会话 cookie（受保护接口带 cookie 返回 HTTP ${code_auth}）"
  else
    bad "6a. 登录成功但带 cookie 访问受保护接口仍返回 401"
  fi
else
  bad "6a. 正确密码登录失败：HTTP ${code}，cookie=$([ "${has_cookie}" -eq 1 ] && echo 有 || echo 无)，body=$(head -c 200 "${TMP_DIR}/login.json" 2>/dev/null)"
fi
code="$(http_req POST /api/auth/login "${TMP_DIR}/login-bad.json" \
  -H 'Content-Type: application/json' \
  --data "{\"username\":\"${TEST_USER}\",\"password\":\"WrongPass@000\"}")"
if [ "${code}" -ge 400 ] 2>/dev/null; then
  ok "6b. 错误密码登录被拒绝（HTTP ${code}）"
else
  bad "6b. 错误密码登录期望 4xx，实际 HTTP ${code}：$(head -c 200 "${TMP_DIR}/login-bad.json" 2>/dev/null)"
fi

# ---- 断言 7：容器日志中没有插件 skipped -------------------------------------
docker logs "${C_MAIN}" > "${TMP_DIR}/main.log" 2>&1 || true
if grep -qi 'skipped' "${TMP_DIR}/main.log"; then
  bad "7. 容器日志中出现 skipped：$(grep -i 'skipped' "${TMP_DIR}/main.log" | head -n 3)"
else
  ok "7. 容器日志中无插件 skipped 记录"
fi

# ---- 辅助：root 密码与 exec 环境隔离 ----------------------------------------
root_hash="$(docker exec "${C_MAIN}" sh -c "getent shadow root | cut -d: -f2" 2>/dev/null | tr -d '\r\n')"
case "${root_hash}" in
  ''|'!'*|'*'*) bad "辅助. root 未设置密码（shadow=${root_hash:-空}）" ;;
  *) ok "辅助. ROOT_PASSWORD 已生效（root 已设置密码哈希）" ;;
esac
if docker exec "${C_MAIN}" sh -c 'env' 2>/dev/null | grep -q '^ROOT_PASSWORD='; then
  bad "辅助. docker exec 环境中仍可见 ROOT_PASSWORD"
else
  ok "辅助. docker exec 环境中不可见 ROOT_PASSWORD（经 secret 文件注入）"
fi

# ---- 断言 8：重启后 /workspace 文件仍在、账号仍可登录 ------------------------
docker exec -u dsh "${C_MAIN}" sh -c 'echo smoke-persist > /workspace/smoke-persist.txt'
docker restart "${C_MAIN}" >/dev/null
if wait_ready_http; then
  persisted="$(docker exec -u dsh "${C_MAIN}" cat /workspace/smoke-persist.txt 2>/dev/null | tr -d '\r\n')"
  code="$(http_req POST /api/auth/login "${TMP_DIR}/login2.json" \
    -H 'Content-Type: application/json' \
    --data "{\"username\":\"${TEST_USER}\",\"password\":\"${TEST_PASS}\"}")"
  status_reg="$(curl -sS -m 10 -H "Host: ${TEST_HOST}" "http://127.0.0.1:${HOST_PORT}/api/auth/status" | head -c 300)"
  if [ "${persisted}" = "smoke-persist" ] && [ "${code}" = "200" ]; then
    ok "8. docker restart 后 /workspace 文件仍在且账号仍可登录（status=${status_reg}）"
  else
    bad "8. docker restart 后校验失败：文件=${persisted:-空} 登录 HTTP ${code}"
  fi
else
  bad "8. docker restart 后未在 ${STARTUP_TIMEOUT}s 内恢复可访问"
  dump_logs "main-after-restart" "${C_MAIN}"
fi

# ---- 断言 9：dsh 主进程以 dsh（uid 1000）运行，非 root -----------------------
# Node 26 的主线程进程 comm 为 node-MainThread，这里按前缀 node 匹配；只认带 --port 的 dsh web 主进程
uuids="$(docker exec "${C_MAIN}" sh -c "ps -eo uid,comm,args | awk '\$2 ~ /^node/ && /--port/ {print \$1}'" 2>/dev/null | tr -d '\r' | sort -u | tr '\n' ' ')"
if [ "${uuids}" = "1000 " ]; then
  ok "9. dsh 主进程以 uid 1000（dsh 用户）运行，不是 root"
else
  bad "9. dsh 主进程 uid 期望 1000，实际：[${uuids:-未找到进程}]"
fi

# ---- 断言 11（放在重启新容器之前做 8 之后也可；此处先做 11 再启动离线容器）----
# 说明：执行顺序 11 放在 10 之前，便于复用主容器；编号与设计文档一致。
# 11. 界面上的重启：POST /api/remote/restart（需会话 + 同源）
login_before_logs="$(docker logs "${C_MAIN}" 2>&1 | wc -l | tr -d ' ')"
code="$(http_req POST /api/remote/restart "${TMP_DIR}/restart.json" \
  -b "${TMP_DIR}/cookies.txt" \
  -H 'Content-Type: application/json' \
  -H "Origin: http://${TEST_HOST}" \
  -H "Referer: http://${TEST_HOST}/" \
  --data '{}')"
log "11. 触发重启接口返回 HTTP ${code}：$(head -c 200 "${TMP_DIR}/restart.json" 2>/dev/null)"
if [ "${code}" = "200" ] || [ "${code}" = "202" ] || [ "${code}" = "204" ]; then
  restarted=0
  deadline=$((SECONDS + STARTUP_TIMEOUT))
  while [ "${SECONDS}" -lt "${deadline}" ]; do
    sleep 2
    state="$(docker inspect -f '{{.State.Status}}' "${C_MAIN}" 2>/dev/null || echo missing)"
    restarts="$(docker inspect -f '{{.RestartCount}}' "${C_MAIN}" 2>/dev/null || echo 0)"
    if [ "${state}" = "running" ] && [ "${restarts}" -ge 1 ] && wait_ready_http; then
      restarted=1; break
    fi
    [ "${state}" = "running" ] && restarts_check=1
  done
  after_logs="$(docker logs "${C_MAIN}" 2>&1 | wc -l | tr -d ' ')"
  restarts="$(docker inspect -f '{{.RestartCount}}' "${C_MAIN}" 2>/dev/null || echo 0)"
  if [ "${restarted}" -eq 1 ] && [ "${after_logs:-0}" -gt "${login_before_logs:-0}" ]; then
    ok "11. 接口触发重启后容器被重新拉起并恢复健康（RestartCount=${restarts}，日志行数 ${login_before_logs} -> ${after_logs}）"
  else
    bad "11. 重启后未恢复：restarted=${restarted} RestartCount=${restarts} 日志行数 ${login_before_logs} -> ${after_logs}"
    dump_logs "main-after-api-restart" "${C_MAIN}"
  fi
else
  bad "11. POST /api/remote/restart 期望 200/202/204，实际 HTTP ${code}：$(head -c 200 "${TMP_DIR}/restart.json" 2>/dev/null)"
fi

# ---- 断言 10：离线启动（--network none）-------------------------------------
log "启动离线容器（--network none，全新空卷）"
docker run -d --name "${C_OFFLINE}" --network none \
  -v "${PREFIX}-offline-data:/data" \
  "${IMAGE}" >/dev/null
offline_ready=0
deadline=$((SECONDS + STARTUP_TIMEOUT))
while [ "${SECONDS}" -lt "${deadline}" ]; do
  # 容器内访问 127.0.0.1 属于本机回环：/ 会先 303 设置会话 cookie 再跳回 /，
  # 因此带 cookie jar 跟随重定向，最终拿到 200 的登录页（标题 DeepSeek Harness）
  code_in="$(docker exec "${C_OFFLINE}" curl -sS -L -m 8 -c /tmp/offline-cookie -b /tmp/offline-cookie \
    -o /tmp/offline-index.html -w '%{http_code}' http://127.0.0.1:${DSH_PORT}/ 2>/dev/null || true)"
  if [ "${code_in}" = "200" ] && docker exec "${C_OFFLINE}" grep -q 'DeepSeek Harness' /tmp/offline-index.html 2>/dev/null; then
    offline_ready=1; break
  fi
  state="$(docker inspect -f '{{.State.Status}}' "${C_OFFLINE}")"
  [ "${state}" = "running" ] || break
  sleep 2
done
docker logs "${C_OFFLINE}" > "${TMP_DIR}/offline.log" 2>&1 || true
net_err="$(grep -iE 'ENOTFOUND|EAI_AGAIN|ECONNREFUSED|ETIMEDOUT|ECONNRESET|getaddrinfo|fetch failed' "${TMP_DIR}/offline.log" | head -n 3 || true)"
if [ "${offline_ready}" -eq 1 ] && [ -z "${net_err}" ]; then
  ok "10. 离线启动（--network none）登录页可访问（HTTP 200）且日志无联网失败报错"
else
  bad "10. 离线启动失败：ready=${offline_ready} net_err=${net_err:-无}"
  dump_logs "offline" "${C_OFFLINE}"
fi
docker rm -f "${C_OFFLINE}" >/dev/null 2>&1 || true
docker volume rm -f "${PREFIX}-offline-data" >/dev/null 2>&1 || true

finish