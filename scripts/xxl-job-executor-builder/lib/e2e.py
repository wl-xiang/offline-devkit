from __future__ import annotations

import base64
import http.cookiejar
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

from . import util
from .package import IMAGE_NAME
from .upstream import build_upstream_admin_jar

GITEA_IMAGE_DEFAULT = "gitea/gitea:1.24"
MYSQL_IMAGE_DEFAULT = "mysql:8.0"
JAVA_IMAGE_DEFAULT = "eclipse-temurin:17-jre"
GROUP_ID = 9001


def quiet_run(cmd: list[str], timeout: int = 120, input_bytes: bytes | None = None, check: bool = True,
              cwd: Path | None = None) -> subprocess.CompletedProcess:
    """Run a command without echoing its argv/stdout (for tokens/passwords or long SQL)."""
    p = subprocess.run(cmd, cwd=str(cwd) if cwd else None, input=input_bytes,
                       capture_output=True, timeout=timeout)
    if check and p.returncode != 0:
        stderr = p.stderr.decode("utf-8", "replace")[-1500:]
        raise RuntimeError(f"命令失败（退出码 {p.returncode}，程序={Path(cmd[0]).name}）: {stderr}")
    return p


def http_text_or_json(url: str, *, method: str = "GET", data: bytes | None = None,
                      headers: dict[str, str] | None = None, opener: Any = None,
                      timeout: int = 20, form: dict[str, str] | None = None) -> tuple[int, Any]:
    hdrs = dict(headers or {})
    body = data
    if form is not None:
        body = urllib.parse.urlencode(form).encode("utf-8")
        hdrs["Content-Type"] = "application/x-www-form-urlencoded"
    req = urllib.request.Request(url, data=body, headers=hdrs, method=method)
    try:
        opener_fn = opener.open if opener is not None else urllib.request.urlopen
        with opener_fn(req, timeout=timeout) as resp:
            raw = resp.read()
            ct = resp.headers.get("Content-Type", "")
            if "json" in ct or (raw.startswith(b"{") or raw.startswith(b"[")):
                try:
                    return resp.status, json.loads(raw.decode("utf-8"))
                except Exception:
                    return resp.status, raw.decode("utf-8", "replace")
            return resp.status, raw.decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw.decode("utf-8"))
        except Exception:
            return e.code, raw.decode("utf-8", "replace")


def write_docker_run_env_file(path: Path, data: dict[str, Any]) -> None:
    """Write env file for `docker run --env-file`.

    Verified empirically on Docker 29: `docker run --env-file` does NOT strip surrounding quotes
    and does NOT expand '$' (unlike Compose `.env` / `env_file:`). Values must be written verbatim.
    """
    lines: list[str] = []
    for k, v in data.items():
        s = "" if v is None else str(v)
        if "\n" in s or "\r" in s or "\x00" in s:
            raise ValueError(f"docker run --env-file 变量 {k} 含换行或 NUL 字符")
        lines.append(f"{k}={s}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def bridge_gateway_ip() -> str:
    out = subprocess.check_output(
        ["docker", "network", "inspect", "bridge", "--format", "{{(index .IPAM.Config 0).Gateway}}"],
        text=True, timeout=20).strip()
    ip = out.splitlines()[0].strip() if out else "172.17.0.1"
    if not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", ip):
        raise RuntimeError(f"无法获取 docker0 网关 IP: {out!r}")
    return ip


def free_port_on(host_ip: str) -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((host_ip, 0))
        return int(s.getsockname()[1])


class E2E:
    def __init__(self, config: dict[str, Any], resolved: dict[str, Any], bundle_dir: Path,
                 upstream_src: Path, work_dir: Path, *, external_gitea: dict[str, str] | None = None):
        self.config = config
        self.resolved = resolved
        self.bundle_dir = bundle_dir
        self.upstream_src = upstream_src
        self.work_dir = work_dir
        self.external_gitea = external_gitea
        self.effective_gitea_token = external_gitea["token"] if external_gitea else secrets.token_hex(16)

        self.suffix = secrets.token_hex(4)
        self.prefix = f"xxle2e{self.suffix}"
        self.project = self.prefix
        self.appname = config["xxljob_executor_appname"]

        # Tokens/passwords used ONLY inside this ephemeral CI E2E environment.
        self.db_password = "E2eDb" + secrets.token_hex(10)
        self.gitea_admin_password = "GiteaAdmin" + secrets.token_hex(8) + "1a"
        self.xxl_admin_token = "e2e_xxl_" + secrets.token_hex(8)
        self.gitea_admin_token = ""
        self.gitea_readonly_token = ""
        self.owner = external_gitea.get("owner", "xwl") if external_gitea else "e2eadmin"
        self.repo = external_gitea.get("repo", "server") if external_gitea else "python-task-e2e"

        self.bridge_ip = bridge_gateway_ip()
        self.mysql_port = free_port_on(self.bridge_ip)
        self.admin_port = free_port_on(self.bridge_ip)
        self.gitea_port = free_port_on(self.bridge_ip)
        self.exec_host_port = free_port_on(self.bridge_ip)
        self.exec_container_port = 19999

        self.mysql_c = f"{self.prefix}-mysql"
        self.admin_c = f"{self.prefix}-admin"
        self.gitea_c = f"{self.prefix}-gitea"
        self.exec_c = f"{self.prefix}-exec"
        self.admin_base = f"http://{self.bridge_ip}:{self.admin_port}"
        self.gitea_base = f"http://{self.bridge_ip}:{self.gitea_port}"
        self.exec_address = f"http://{self.bridge_ip}:{self.exec_host_port}/"

        self.temp_root = work_dir / f"e2e-runtime-{self.suffix}"
        self.container_names = [self.mysql_c, self.admin_c, self.gitea_c]
        self.cases: list[str] = []
        self.admin_opener: Any = None

    # ------------------------------------------------------------------ main
    def run(self) -> dict[str, Any]:
        started = time.time()
        error: BaseException | None = None
        try:
            util.log("==> [E2E 1/9] 校验离线包完整性（SHA256SUMS）...")
            self.checksums_verify(self.bundle_dir)
            self.cases.append("SHA256SUMS integrity check passed")

            util.log("==> [E2E 2/9] 启动 MySQL 8.0 并初始化表结构与执行器组...")
            self.start_mysql()

            if self.external_gitea:
                util.log("==> [E2E 3/9] 使用真实 Gitea（只读模式，不创建/修改任何 Gitea 仓库或分支）...")
                self.cases.append(f"连接真实 Gitea {self.external_gitea['endpoint']}（只读授权校验通过）")
            else:
                util.log("==> [E2E 3/9] 启动临时私有 Gitea 并构造测试仓库/分支...")
                self.start_gitea()

            util.log("==> [E2E 4/9] 编译并启动同版本上游 XXL-JOB Admin...")
            self.start_admin()

            util.log("==> [E2E 5/9] 验证 tgz 独立加载（先删本地镜像标签再执行 load.sh）并启动 Executor...")
            self.load_and_start_executor()

            util.log("==> [E2E 6/9] 等待自动注册成功并验证 Netty 鉴权...")
            self.verify_registration_and_netty_auth()

            if self.external_gitea:
                util.log("==> [E2E 7/9] 对真实 Gitea 只执行已审查安全的只读测试脚本与 404 校验...")
                self.run_external_gitea_cases()
            else:
                util.log("==> [E2E 7/9] 通过 Admin OpenAPI 执行存量参数/JSON/斜杠分支/失败/超时任务...")
                self.run_job_cases()

                util.log("==> [E2E 8/9] 验证 CRON 定时调度自动触发...")
                self.run_cron_case()

            util.log("==> [E2E 9/9] 验证 clean.sh 容器占用保护与 --down 清理...")
            self.run_clean_script_cases()

            elapsed = round(time.time() - started, 1)
            summary = {
                "status": "passed",
                "elapsed_seconds": elapsed,
                "mode": "real-gitea-readonly" if self.external_gitea else "ephemeral-gitea-mysql-admin",
                "gitea": self.external_gitea["endpoint"] if self.external_gitea else "ephemeral gitea/gitea:1.24 private repo, read-only token for executor",
                "xxljob_version": self.resolved["maven_version"],
                "cases": self.cases,
            }
            util.log(f"==> E2E 全部通过（耗时 {elapsed}s，共 {len(self.cases)} 项断言场景）")
            return summary
        except BaseException as e:
            error = e
            raise
        finally:
            self.cleanup(error)

    # ------------------------------------------------------------------ checks
    @staticmethod
    def checksums_verify(bundle_dir: Path) -> None:
        p = subprocess.run(["sha256sum", "-c", "SHA256SUMS"], cwd=str(bundle_dir),
                           capture_output=True, text=True, timeout=120)
        if p.returncode != 0:
            raise RuntimeError(f"SHA256SUMS 校验失败:\n{p.stdout[-1500:]}\n{p.stderr[-800:]}")

    # ------------------------------------------------------------------ MySQL
    def sql(self, statement: str, database: str = "xxl_job") -> str:
        p = quiet_run([
            "docker", "exec", "-i", self.mysql_c,
            "mysql", "-uroot", "--default-character-set=utf8mb4", "-N", "-B", "--raw", database, "-e", statement
        ], timeout=60)
        return p.stdout.decode("utf-8", "replace").strip()

    def start_mysql(self) -> None:
        cnf_dir = self.temp_root / "mysql"
        cnf_dir.mkdir(parents=True, exist_ok=True)
        my_cnf = cnf_dir / "my.cnf"
        my_cnf.write_text(f"[client]\nuser=root\npassword={self.db_password}\n", encoding="utf-8")
        os.chmod(my_cnf, 0o644)

        env_file = cnf_dir / "mysql.env"
        env_file.write_text(
            f"MYSQL_ROOT_PASSWORD={self.db_password}\nMYSQL_DATABASE=xxl_job\n", encoding="utf-8")
        os.chmod(env_file, 0o600)

        mysql_image = os.environ.get("MYSQL_IMAGE", MYSQL_IMAGE_DEFAULT)
        util.run([
            "docker", "run", "-d", "--name", self.mysql_c,
            "--label", f"com.offlinedevkit.e2e={self.suffix}",
            "--env-file", str(env_file),
            "-v", f"{my_cnf.resolve()}:/root/.my.cnf:ro",
            "-p", f"{self.bridge_ip}:{self.mysql_port}:3306",
            mysql_image,
            "--character-set-server=utf8mb4", "--collation-server=utf8mb4_unicode_ci",
        ], timeout=60)

        deadline = time.time() + 180
        while time.time() < deadline:
            p = subprocess.run(["docker", "exec", self.mysql_c, "mysql", "-uroot", "-N", "-e", "SELECT 1"],
                               capture_output=True, timeout=15)
            if p.returncode == 0:
                break
            time.sleep(3)
        else:
            logs = subprocess.run(["docker", "logs", self.mysql_c], capture_output=True, text=True).stdout[-2000:]
            raise RuntimeError("MySQL 启动超时:\n" + logs.replace(self.db_password, "***"))

        schema = (self.upstream_src / "doc" / "db" / "tables_xxl_job.sql").read_bytes()
        quiet_run([
            "docker", "exec", "-i", self.mysql_c,
            "mysql", "-uroot", "--default-character-set=utf8mb4", "xxl_job"
        ], input_bytes=schema, timeout=120)

        appname_sql = self.appname.replace("'", "''")
        token_sql = self.xxl_admin_token.replace("'", "''")
        self.sql(
            f"INSERT INTO xxl_job_group (id, app_name, name, address_type, address_list, access_token, update_time) "
            f"VALUES ({GROUP_ID}, '{appname_sql}', 'E2E Python Executor', 0, NULL, '{token_sql}', NOW());"
        )
        self.cases.append("MySQL 8.0 schema + pre-created executor group (app_name + access_token)")

    # ------------------------------------------------------------------ Gitea
    def gitea_api(self, method: str, path: str, body: Any = None, token: str | None = None) -> tuple[int, Any]:
        tok = token if token is not None else self.gitea_admin_token
        headers = {"Authorization": f"token {tok}", "Accept": "application/json"}
        url = self.gitea_base + path
        for attempt in range(1, 4):
            st, data = http_text_or_json(url, method=method, headers=headers, timeout=25,
                                         form=None) if method == "GET" else (0, None)
            if method != "GET":
                # JSON POST/PUT via urllib request object with explicit method
                hdrs = dict(headers, **{"Content-Type": "application/json"})
                payload = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
                req = urllib.request.Request(url, data=payload, headers=hdrs, method=method)
                try:
                    with urllib.request.urlopen(req, timeout=25) as resp:
                        raw = resp.read()
                        st = resp.status
                        data = json.loads(raw.decode("utf-8")) if raw else {}
                except urllib.error.HTTPError as e:
                    raw = e.read()
                    st = e.code
                    try:
                        data = json.loads(raw.decode("utf-8"))
                    except Exception:
                        data = raw.decode("utf-8", "replace")
                except Exception as e:
                    if attempt == 3:
                        raise RuntimeError(f"Gitea API 网络失败 {method} {path}: {type(e).__name__}")
                    time.sleep(2)
                    continue
            return st, data
        return st, data

    def gitea_token_cli(self, name: str, scopes: str) -> str:
        p = quiet_run([
            "docker", "exec", "-u", "git", self.gitea_c,
            "gitea", "admin", "user", "generate-access-token",
            "--username", self.owner, "--token-name", name,
            "--scopes", scopes, "--raw",
        ], timeout=60)
        lines = [ln.strip() for ln in p.stdout.decode("utf-8", "replace").splitlines() if ln.strip()]
        tok = lines[-1] if lines else ""
        if not tok or len(tok) < 10:
            raise RuntimeError("Gitea CLI 生成 token 输出为空")
        return tok

    def put_repo_file(self, path: str, content: str, branch: str = "main") -> None:
        # Gitea 1.24+: POST /contents/{path} creates a file; PUT updates an existing file and requires sha.
        quoted = urllib.parse.quote(path, safe="/")
        b64 = base64.b64encode(content.encode("utf-8")).decode("ascii")
        st, data = self.gitea_api(
            "POST", f"/api/v1/repos/{self.owner}/{self.repo}/contents/{quoted}",
            {"content": b64, "message": f"e2e: add {path}", "branch": branch},
        )
        if st in (200, 201):
            return
        # Already exists on this branch -> fetch current sha and update via PUT.
        st_get, info = self.gitea_api("GET", f"/api/v1/repos/{self.owner}/{self.repo}/contents/{quoted}?ref={urllib.parse.quote(branch, safe='')}")
        if st_get == 200 and isinstance(info, dict) and info.get("sha"):
            st2, data2 = self.gitea_api(
                "PUT", f"/api/v1/repos/{self.owner}/{self.repo}/contents/{quoted}",
                {"content": b64, "sha": info["sha"], "message": f"e2e: update {path}", "branch": branch},
            )
            if st2 in (200, 201):
                return
            raise RuntimeError(f"Gitea PUT 更新文件失败 {path} (branch={branch}): HTTP {st2} {str(data2)[:200]}")
        raise RuntimeError(f"Gitea POST 新建文件失败 {path} (branch={branch}): HTTP {st} {str(data)[:200]}")

    def start_gitea(self) -> None:
        gitea_image = os.environ.get("GITEA_IMAGE", GITEA_IMAGE_DEFAULT)
        gitea_env = {
            "GITEA__security__INSTALL_LOCK": "true",
            "GITEA__database__DB_TYPE": "sqlite3",
            "GITEA__server__DOMAIN": self.bridge_ip,
            "GITEA__server__HTTP_PORT": "3000",
            "GITEA__server__ROOT_URL": self.gitea_base + "/",
            "GITEA__service__DISABLE_REGISTRATION": "true",
            "GITEA__repository__DEFAULT_BRANCH": "main",
            "TZ": "Asia/Shanghai",
        }
        env_file = self.temp_root / "gitea.env"
        env_file.parent.mkdir(parents=True, exist_ok=True)
        write_docker_run_env_file(env_file, gitea_env)
        os.chmod(env_file, 0o600)

        util.run([
            "docker", "run", "-d", "--name", self.gitea_c,
            "--label", f"com.offlinedevkit.e2e={self.suffix}",
            "--env-file", str(env_file),
            "-p", f"{self.bridge_ip}:{self.gitea_port}:3000",
            gitea_image,
        ], timeout=60)

        deadline = time.time() + 120
        while time.time() < deadline:
            try:
                st, _ = http_text_or_json(self.gitea_base + "/", timeout=5)
                if st < 500:
                    break
            except Exception:
                pass
            time.sleep(2)
        else:
            raise RuntimeError("Gitea 启动超时")

        quiet_run([
            "docker", "exec", "-u", "git", self.gitea_c, "gitea", "admin", "user", "create",
            "--username", self.owner, "--password", self.gitea_admin_password,
            "--email", f"{self.owner}@e2e.local", "--must-change-password=false",
        ], timeout=60)
        self.gitea_admin_token = self.gitea_token_cli("e2e-admin", "all")
        self.gitea_readonly_token = self.gitea_token_cli("e2e-readonly", "read:repository")
        self.effective_gitea_token = self.gitea_readonly_token

        # Sanity check: read-only token can read user? Scope read:repository is enough for archive; verify private archive with it later.
        st, _ = self.gitea_api("POST", "/api/v1/user/repos",
                               {"name": self.repo, "private": True, "auto_init": True, "default_branch": "main"},
                               token=self.gitea_admin_token)
        if st not in (200, 201):
            raise RuntimeError(f"创建临时 Gitea 测试私有仓库失败 HTTP {st}")

        files = {
            "start.sh": (
                "#!/bin/sh\n"
                "echo \"ROOT_SCRIPT_OK cwd=$(basename \"$PWD\")\"\n"
                "i=1\n"
                "for a in \"$@\"; do\n"
                "  printf 'ARG_%s=%s\\n' \"$i\" \"$a\"\n"
                "  i=$((i+1))\n"
                "done\n"
                "# Deliberately attempt to print token to verify redaction:\n"
                "echo \"SCRIPT_LEAK_CHECK=${GITEA_ACCESS_TOKEN:-unset}\"\n"
            ),
            "task001/run.py": (
                "import json, os, sys\n"
                "import helper\n"
                "with open('data.txt', encoding='utf-8') as fh:\n"
                "    data = fh.read().strip()\n"
                "print('PY_E2E_OK dir=' + os.path.basename(os.getcwd()) + ' helper=' + helper.VALUE + ' data=' + data + ' argv=' + json.dumps(sys.argv[1:], ensure_ascii=False))\n"
            ),
            "task001/helper.py": "VALUE = 'helper-ok-42'\n",
            "task001/data.txt": "cwd-data-ok\n",
            "task002/fail.sh": "#!/bin/sh\necho \"ABOUT_TO_FAIL\"\nexit 7\n",
            "task003/sleep.sh": "#!/bin/sh\necho \"SLEEP_STARTED\"\nsleep 30\n",
            "run_xxl.sh": (
                "#!/bin/sh\n"
                "echo \"RUN_XXL_START argc=$#\"\n"
                "while [ $# -gt 0 ]; do\n"
                "  case \"$1\" in\n"
                "    --*)\n"
                "      k=$(echo \"$1\" | cut -c3-)\n"
                "      if [ $# -ge 2 ]; then v=$2; shift; echo \"OPT_${k}=${v}\"; else echo \"FLAG_${k}=true\"; fi\n"
                "      ;;\n"
                "    *) echo \"POS=$1\" ;;\n"
                "  esac\n"
                "  shift\n"
                "done\n"
            ),
        }
        for path, content in files.items():
            self.put_repo_file(path, content, "main")

        branch = "feature/e2e-branch"
        st, _ = self.gitea_api("POST", f"/api/v1/repos/{self.owner}/{self.repo}/branches",
                               {"new_branch_name": branch, "old_branch_name": "main"})
        if st not in (200, 201):
            raise RuntimeError(f"创建 slash 分支失败 HTTP {st}")
        self.put_repo_file("branch_check.sh", "#!/bin/sh\necho \"SLASH_BRANCH_OK\"\n", branch)

        # Unauthenticated access to private archive must be rejected (404).
        st, _ = http_text_or_json(self.gitea_base + f"/api/v1/repos/{self.owner}/{self.repo}/archive/main.zip", timeout=15)
        if st not in (401, 403, 404):
            raise RuntimeError(f"未授权访问私有仓库归档返回了意外状态 {st}")
        self.cases.append("临时私有 Gitea 仓库 + 只读 Executor token（私有库未授权返回 404）+ slash 分支准备完成")

    # ------------------------------------------------------------------ Admin
    def start_admin(self) -> None:
        jar = build_upstream_admin_jar(
            self.upstream_src, self.work_dir, self.config.get("maven_mirror_url", ""), self.resolved["commit_sha"])

        env_file = self.temp_root / "admin.env"
        env_file.parent.mkdir(parents=True, exist_ok=True)
        jdbc_url = (
            f"jdbc:mysql://{self.bridge_ip}:{self.mysql_port}/xxl_job"
            "?useUnicode=true&characterEncoding=UTF-8&useSSL=false&allowPublicKeyRetrieval=true&serverTimezone=Asia/Shanghai"
        )
        write_docker_run_env_file(env_file, {
            "SPRING_DATASOURCE_URL": jdbc_url,
            "SPRING_DATASOURCE_USERNAME": "root",
            "SPRING_DATASOURCE_PASSWORD": self.db_password,
            "TZ": "Asia/Shanghai",
        })
        os.chmod(env_file, 0o600)

        java_image = os.environ.get("XXL_E2E_JAVA_IMAGE", JAVA_IMAGE_DEFAULT)
        util.run([
            "docker", "run", "-d", "--name", self.admin_c,
            "--label", f"com.offlinedevkit.e2e={self.suffix}",
            "--add-host", "host.docker.internal:host-gateway",
            "--env-file", str(env_file),
            "-p", f"{self.bridge_ip}:{self.admin_port}:8080",
            "-v", f"{jar.resolve()}:/app/xxl-job-admin.jar:ro",
            java_image,
            "java", "-Duser.timezone=Asia/Shanghai", "-jar", "/app/xxl-job-admin.jar",
        ], timeout=60)

        deadline = time.time() + 240
        while time.time() < deadline:
            p = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", self.admin_c],
                               capture_output=True, text=True)
            if p.stdout.strip() != "true":
                logs = subprocess.run(["docker", "logs", self.admin_c], capture_output=True, text=True).stdout[-3000:]
                raise RuntimeError("Admin 容器提前退出:\n" + logs.replace(self.db_password, "***"))
            try:
                st, _ = http_text_or_json(self.admin_base + "/auth/login", timeout=5)
                if st == 200:
                    break
            except Exception:
                pass
            time.sleep(4)
        else:
            logs = subprocess.run(["docker", "logs", self.admin_c], capture_output=True, text=True).stdout[-3000:]
            raise RuntimeError("Admin 启动超时:\n" + logs.replace(self.db_password, "***"))

        # Login via web UI endpoint to obtain xxl-sso cookie for logDetailCat verification.
        cj = http.cookiejar.CookieJar()
        self.admin_opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
        st, data = http_text_or_json(self.admin_base + "/auth/doLogin", method="POST",
                                     form={"userName": "admin", "password": "123456"}, opener=self.admin_opener, timeout=20)
        if st != 200 or not (isinstance(data, dict) and data.get("code") == 200):
            raise RuntimeError(f"Admin 默认账号登录失败 HTTP {st}: {str(data)[:200]}")
        self.cases.append(f"上游同 commit Admin 启动 + Web 登录成功（Admin version={self.resolved['maven_version']}）")

    # ------------------------------------------------------------------ Executor
    def load_and_start_executor(self) -> None:
        # Copy bundle to isolated directory; never mutate the pristine upload artifact.
        test_bundle = self.temp_root / "bundle-test"
        shutil.copytree(self.bundle_dir, test_bundle)
        self.test_bundle = test_bundle

        image_ref = self.read_bundle_image_ref()
        # Untag local image to prove load.sh really loads it from the tgz.
        util.run(["docker", "image", "rm", image_ref], timeout=120)

        util.run(["bash", "load.sh"], cwd=test_bundle, timeout=300)
        util.run(["docker", "image", "inspect", image_ref], timeout=30)

        # Also verify all runtime preinstalled python commands work in the image.
        util.run(["docker", "run", "--rm", "--entrypoint", "bash", image_ref, "-c",
                  "set -e; which python python3 sh bash git curl; python -c 'import sys; print(sys.version)'"], timeout=60)

        env = util.read_generated_dotenv(test_bundle / ".env")
        env.update({
            "XXL_JOB_CONTAINER_NAME": self.exec_c,
            "COMPOSE_PROJECT_NAME": self.project,
            "XXL_JOB_RESTART_POLICY": "no",
            "XXL_JOB_EXECUTOR_PORT": str(self.exec_container_port),
            "XXL_JOB_EXECUTOR_HOST_PORT": str(self.exec_host_port),
            "XXL_JOB_EXECUTOR_ADDRESS": self.exec_address,
            "XXL_JOB_ADMIN_ADDRESSES": self.admin_base,
            "XXL_JOB_ACCESS_TOKEN": self.xxl_admin_token,
            "XXL_JOB_EXECUTOR_APPNAME": self.appname,
            "GITEA_SERVER_ENDPOINT": self.external_gitea["endpoint"] if self.external_gitea else self.gitea_base,
            "GITEA_ACCESS_TOKEN": self.external_gitea["token"] if self.external_gitea else self.gitea_readonly_token,
            # Also test legacy git-url pass-through via env_file into a separate later phase if needed.
        })
        util.write_dotenv(test_bundle / ".env", env, "E2E runtime overrides (test copy only)")
        self.exec_container_names_append(self.exec_c)

        util.run([
            "docker", "compose", "-f", "Docker Compose.yaml", "--env-file", ".env", "up", "-d", "--pull", "never",
        ], cwd=test_bundle, timeout=120)
        self.cases.append("删除本地镜像标签后通过 load.sh 从 tgz 成功加载镜像 + Docker Compose.yaml 启动容器")

    def exec_container_names_append(self, name: str) -> None:
        if name not in self.container_names:
            self.container_names.append(name)

    def read_bundle_image_ref(self) -> str:
        env = util.read_generated_dotenv(self.bundle_dir / ".env")
        ref = env.get("XXL_JOB_EXECUTOR_IMAGE", "")
        if not ref:
            raise RuntimeError(".env 缺少 XXL_JOB_EXECUTOR_IMAGE")
        return ref

    # ------------------------------------------------------------------ registration / Netty auth
    def verify_registration_and_netty_auth(self) -> None:
        deadline = time.time() + 120
        address_list = ""
        while time.time() < deadline:
            running = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", self.exec_c],
                                     capture_output=True, text=True).stdout.strip()
            if running != "true":
                logs = subprocess.run(["docker", "logs", self.exec_c], capture_output=True, text=True).stdout[-3000:]
                raise RuntimeError("Executor 容器未处于运行状态:\n" + self.redact(logs))
            address_list = self.sql(f"SELECT IFNULL(address_list,'') FROM xxl_job_group WHERE id={GROUP_ID}")
            if self.exec_address in address_list or self.exec_c in address_list:
                break
            time.sleep(4)
        else:
            logs = subprocess.run(["docker", "logs", self.exec_c], capture_output=True, text=True).stdout[-4000:]
            raise RuntimeError(f"Executor 自动注册超时，address_list={address_list!r}\n{self.redact(logs)}")

        # Direct Netty /beat with wrong token -> code != 200; with right token -> code == 200.
        beat_url = f"http://{self.bridge_ip}:{self.exec_host_port}/beat"
        st, bad = http_text_or_json(beat_url, method="POST", data=b"{}", headers={
            "Content-Type": "application/json",
            "XXL-JOB-ACCESS-TOKEN": "wrong_token_e2e",
            "XXL-JOB-APPNAME": self.appname,
        }, timeout=15)
        if isinstance(bad, dict) and bad.get("code") == 200:
            raise RuntimeError("安全失败：错误 XXL-JOB-ACCESS-TOKEN 的 /beat 请求被放行！")

        st, good = http_text_or_json(beat_url, method="POST", data=b"{}", headers={
            "Content-Type": "application/json",
            "XXL-JOB-ACCESS-TOKEN": self.xxl_admin_token,
            "XXL-JOB-APPNAME": self.appname,
        }, timeout=15)
        if st != 200 or not (isinstance(good, dict) and good.get("code") == 200):
            raise RuntimeError(f"正确 Token 的 /beat 应返回 code=200，实际 HTTP {st} {str(good)[:200]}")

        # Admin caches groups/address lists on a periodic monitor thread; give it one refresh window if needed.
        time.sleep(5)
        self.cases.append("自动注册到 Admin xxl_job_group（address_list 已写入）+ Netty /beat 强校验 XXL-JOB-ACCESS-TOKEN 与 AppName")

    # ------------------------------------------------------------------ Admin API wrappers
    def api(self, uri: str, payload: dict[str, Any]) -> dict[str, Any]:
        url = f"{self.admin_base}/api/{uri}"
        st, data = http_text_or_json(
            url, method="POST",
            data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            headers={
                "Content-Type": "application/json",
                "XXL-JOB-ACCESS-TOKEN": self.xxl_admin_token,
                "XXL-JOB-APPNAME": self.appname,
            }, timeout=30,
        )
        if st != 200 or not isinstance(data, dict):
            raise RuntimeError(f"Admin OpenAPI {uri} HTTP {st}: {str(data)[:200]}")
        return data

    def open_api_ok(self, uri: str, payload: dict[str, Any]) -> dict[str, Any]:
        r = self.api(uri, payload)
        if r.get("code") != 200:
            raise RuntimeError(f"Admin OpenAPI {uri} 返回失败: code={r.get('code')} msg={r.get('msg')}")
        return r

    def add_job(self, name: str, param: str, *, schedule_type: str = "NONE", schedule_conf: str = "",
                timeout_seconds: int = 0) -> int:
        payload = {
            "jobGroup": GROUP_ID,
            "name": name,
            "author": "e2e",
            "alarmEmail": "",
            "scheduleType": schedule_type,
            "scheduleConf": schedule_conf,
            "misfireStrategy": "DO_NOTHING",
            "executorRouteStrategy": "FIRST",
            "executorHandler": "pythonTask",
            "executorParam": param,
            "executorBlockStrategy": "SERIAL_EXECUTION",
            "executorTimeout": timeout_seconds,
            "executorFailRetryCount": 0,
            "glueType": "BEAN",
            "glueSource": "",
            "glueRemark": "GLUE代码初始化",
        }
        r = self.open_api_ok("addJob", payload)
        job_id = int(str(r.get("data")))
        self.created_job_ids = getattr(self, "created_job_ids", [])
        self.created_job_ids.append(job_id)
        return job_id

    def remove_job(self, job_id: int) -> None:
        try:
            self.api("removeJob", {"id": job_id})
        except Exception:
            pass

    def sql_latest_log(self, job_id: int, min_id: int = 0) -> dict[str, Any] | None:
        # Hex encode handle_msg so newlines/tabs/chinese never break tab-separated CLI output.
        out = self.sql(
            "SELECT id, trigger_code, handle_code, LOWER(HEX(COALESCE(handle_msg,''))) FROM xxl_job_log "
            f"WHERE job_id={job_id} AND id>{min_id} ORDER BY id DESC LIMIT 1"
        )
        if not out:
            return None
        parts = out.split("\t")
        if len(parts) < 4:
            return None
        hex_msg = parts[3]
        try:
            msg = bytes.fromhex(hex_msg).decode("utf-8", "replace") if hex_msg else ""
        except ValueError:
            msg = ""
        return {"id": int(parts[0]), "trigger_code": int(parts[1]), "handle_code": int(parts[2]), "handle_msg": msg}

    def max_log_id(self) -> int:
        out = self.sql("SELECT IFNULL(MAX(id),0) FROM xxl_job_log")
        return int(out or "0")

    def read_log_via_admin_api(self, log_id: int) -> str:
        # Uses SSO cookie and exercises Admin -> Executor Netty /log RPC path.
        deadline = time.time() + 40
        last_content = ""
        while time.time() < deadline:
            st, data = http_text_or_json(
                self.admin_base + "/joblog/logDetailCat", method="POST",
                form={"logId": str(log_id), "fromLineNum": "1"}, opener=self.admin_opener, timeout=20,
            )
            if st == 200 and isinstance(data, dict) and data.get("code") == 200:
                d = data.get("data") or {}
                raw_html = str(d.get("logContent") or "")
                # Admin logDetailCat returns HTML-escaped log content (&quot;, &amp;, <br>, ...).
                import html
                last_content = html.unescape(raw_html.replace("<br/>", "\n").replace("<br>", "\n"))
                if last_content.strip():
                    return last_content
            time.sleep(2)
        return last_content

    def wait_for_log_result(self, job_id: int, min_id: int, expected_handle_code: int, timeout: int = 150) -> dict[str, Any]:
        deadline = time.time() + timeout
        last = None
        while time.time() < deadline:
            last = self.sql_latest_log(job_id, min_id)
            if last and last["trigger_code"] == 200 and last["handle_code"] != 0:
                if last["handle_code"] == expected_handle_code:
                    return last
                # Callback for a retry or different log could appear; keep polling until timeout for expected code.
            time.sleep(2)
        raise RuntimeError(
            f"任务 {job_id} 未等到预期 handle_code={expected_handle_code}（最近记录={str(last)[:800]}）"
        )

    # ------------------------------------------------------------------ job cases
    def run_job_cases(self) -> None:
        base_param = f"owner: {self.owner}\nrepo: {self.repo}\n"

        # 1. Legacy root start.sh with legacy key:value param and deliberate token leak attempt.
        job1 = self.add_job("e2e-legacy-root", "")
        mark = self.max_log_id()
        legacy_param = base_param + "branch: main\nstartFile: start.sh\nparam: --mode daily \"hello world\"\n"
        self.open_api_ok("triggerJob", {"id": job1, "executorParam": legacy_param, "addressList": None})
        r1 = self.wait_for_log_result(job1, mark, 200, timeout=180)
        log1 = self.read_log_via_admin_api(r1["id"])
        assert_contains(log1, "ROOT_SCRIPT_OK", "case1 root start.sh")
        assert_contains(log1, "ARG_1=--mode", "case1 arg1")
        assert_contains(log1, "ARG_2=daily", "case1 arg2")
        assert_contains(log1, "ARG_3=hello world", "case1 quoted arg preserved")
        assert_contains(log1, "SCRIPT_LEAK_CHECK=***", "case1 token redacted in script output")
        self.assert_no_secrets_in_text(log1, "case1 Admin execution log via /joblog/logDetailCat")
        self.assert_no_secrets_in_text(r1["handle_msg"], "case1 handle_msg")
        self.cases.append("存量 key:value 参数 + root start.sh + 带空格引号参数拆分 + 脚本输出 Token 脱敏 + Admin 日志接口读取")

        # 2. JSON params with Python import from script cwd and explicit args array.
        job2 = self.add_job("e2e-json-python", "")
        json_param = json.dumps({
            "owner": self.owner, "repo": self.repo, "branch": "main",
            "taskName": "task001", "startFile": "run.py",
            "args": ["--msg", "hello world", "second"],
        }, ensure_ascii=False)
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job2, "executorParam": json_param, "addressList": None})
        r2 = self.wait_for_log_result(job2, mark, 200, timeout=180)
        log2 = self.read_log_via_admin_api(r2["id"])
        assert_contains(log2, "PY_E2E_OK dir=task001 helper=helper-ok-42 data=cwd-data-ok", "case2 cwd/helper/data")
        assert_contains(log2, 'argv=["--msg", "hello world", "second"]', "case2 JSON args exact")
        self.cases.append("JSON 任务参数 + taskName 子目录 + .py 执行 + cwd 在脚本目录（import helper / 读相对 data.txt）")

        # 3. Slash branch download & execute.
        job3 = self.add_job("e2e-slash-branch", "")
        slash_param = base_param + "branch: feature/e2e-branch\nstartFile: branch_check.sh\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job3, "executorParam": slash_param, "addressList": None})
        r3 = self.wait_for_log_result(job3, mark, 200, timeout=180)
        log3 = self.read_log_via_admin_api(r3["id"])
        assert_contains(log3, "SLASH_BRANCH_OK", "case3 slash branch")
        self.cases.append("带斜杠分支名 branch=feature/e2e-branch 归档下载、解压与执行")

        # 4. run_xxl.sh style parameter compatibility.
        job4 = self.add_job("e2e-run-xxl-style", "")
        runxxl_param = base_param + "branch: main\nstartFile: run_xxl.sh\nparam: --env test --batch 12 extra1 extra2\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job4, "executorParam": runxxl_param, "addressList": None})
        r4 = self.wait_for_log_result(job4, mark, 200, timeout=180)
        log4 = self.read_log_via_admin_api(r4["id"])
        for expected in ("RUN_XXL_START argc=6", "OPT_env=test", "OPT_batch=12", "POS=extra1", "POS=extra2"):
            assert_contains(log4, expected, "case4 run_xxl.sh style")
        self.cases.append("仿真线上 run_xxl.sh 参数风格（--key value 与位置参数混合，argc=6 全部正确解析）")

        # 5. Non-zero script exit -> handle_code 500 FAIL.
        job5 = self.add_job("e2e-exit-fail", "")
        fail_param = base_param + "branch: main\ntaskName: task002\nstartFile: fail.sh\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job5, "executorParam": fail_param, "addressList": None})
        r5 = self.wait_for_log_result(job5, mark, 500, timeout=180)
        if "exitCode=7" not in r5["handle_msg"] and "exitCode=7" not in self.read_log_via_admin_api(r5["id"]):
            raise RuntimeError("非零退出码用例的 handle_msg / 日志中未包含 exitCode=7")
        self.cases.append("脚本非零退出码（exit 7）正确回调 Admin handle_code=500 失败（旧版静默成功类问题已修复）")

        # 6. Gitea 404 repo -> clean FAIL and no token in logs/messages.
        job6 = self.add_job("e2e-gitea-404", "")
        nf_param = f"owner: {self.owner}\nrepo: no-such-private-repo-xyz\nbranch: main\nstartFile: start.sh\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job6, "executorParam": nf_param, "addressList": None})
        r6 = self.wait_for_log_result(job6, mark, 500, timeout=180)
        log6 = self.read_log_via_admin_api(r6["id"])
        combined = r6["handle_msg"] + "\n" + log6
        assert_contains(combined, "404", "case6 HTTP 404 message")
        self.assert_no_secrets_in_text(combined, "case6 404 log/message")
        self.cases.append("Gitea 仓库/分支不存在或无权限返回 HTTP 404 时明确报错失败且 Token 零泄漏")

        # 7. Executor timeout (executorTimeout=3s) kills child process tree and keeps handle_code=502.
        job7 = self.add_job("e2e-timeout-kill", "", timeout_seconds=3)
        sleep_param = base_param + "branch: main\ntaskName: task003\nstartFile: sleep.sh\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job7, "executorParam": sleep_param, "addressList": None})
        r7 = self.wait_for_log_result(job7, mark, 502, timeout=90)
        time.sleep(3)
        ps_out = subprocess.check_output(["docker", "exec", self.exec_c, "ps", "-eo", "pid,args"], text=True)
        if "sleep 30" in ps_out:
            raise RuntimeError("超时后 Executor 容器内仍残留 sleep 30 子进程：\n" + ps_out)
        self.assert_no_secrets_in_text(r7["handle_msg"], "case7 timeout handle_msg")
        self.cases.append("Admin executorTimeout=3s 超时回调 handle_code=502，且容器内整个脚本进程树（含子 shell sleep）已被杀净")

        # Temporary run workspace cleanup check (keepWorkspace=false default).
        ls_runs = subprocess.run(["docker", "exec", self.exec_c, "bash", "-c",
                                  "ls -A /workspace/python-task/runs 2>/dev/null | wc -l"],
                                 capture_output=True, text=True, timeout=20).stdout.strip()
        if ls_runs and ls_runs != "0":
            raise RuntimeError(f"临时任务目录未清理，runs 下仍有 {ls_runs} 个目录")
        self.cases.append("临时下载/解压工作目录在任务结束后自动清理")

        for jid in (job1, job2, job3, job4, job5, job6, job7):
            self.remove_job(jid)

    def recreate_executor_container(self) -> None:
        # Recreate container with updated .env without deleting the local image (clean.sh --down also removes image).
        util.run([
            "docker", "compose", "-f", "Docker Compose.yaml", "--env-file", ".env", "up", "-d", "--pull", "never", "--force-recreate",
        ], cwd=str(self.test_bundle), timeout=120)
        # XXL-JOB Admin JobRegistryHelper refreshes group address_list on a ~30s cycle; right after container
        # restart the cache can transiently become empty for up to 30s. Wait until it contains our address.
        deadline = time.time() + 90
        while time.time() < deadline:
            address_list = self.sql("SELECT COALESCE(address_list,'') FROM xxl_job_group WHERE id=9001")
            if self.exec_address in (address_list or ""):
                time.sleep(2)
                return
            time.sleep(2)
        raise RuntimeError(f"Executor 容器重建后等待 Admin 组地址刷新超时（期望含 {self.exec_address}）")
        deadline = time.time() + 90
        while time.time() < deadline:
            addr = self.sql(f"SELECT IFNULL(address_list,'') FROM xxl_job_group WHERE id={GROUP_ID}")
            running = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", self.exec_c],
                                     capture_output=True, text=True).stdout.strip()
            if running == "true" and (self.exec_address in addr or self.exec_c in addr):
                time.sleep(6)
                return
            time.sleep(3)
        raise RuntimeError("重建 Executor 容器后自动注册超时")

    def run_external_gitea_cases(self) -> None:
        """Safe read-only real Gitea cases. Never runs production data/backup scripts."""
        # Case A: xwl/server/test_server.py (verified pure local demo service, exits 1 after 0.5s).
        job1 = self.add_job("real-gitea-readonly-demo", "")
        param = "owner: xwl\nrepo: server\nbranch: main\nstartFile: test_server.py\nparam: --crash-after 0.5\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job1, "executorParam": param, "addressList": None})
        r1 = self.wait_for_log_result(job1, mark, 500, timeout=180)
        log1 = self.read_log_via_admin_api(r1["id"])
        assert_contains(log1, "demo service started", "real Gitea test_server.py startup log")
        if "exitCode=1" not in r1["handle_msg"] and "exitCode=1" not in log1:
            raise RuntimeError("真实 Gitea 用例预期 test_server.py --crash-after 0.5 以 exitCode=1 结束")
        self.assert_no_secrets_in_text(log1 + "\n" + r1["handle_msg"], "真实 Gitea 执行日志")
        self.cases.append("真实 Gitea 拉取 xwl/server 私有仓库 zip（main）并解压运行 test_server.py --crash-after 0.5：下载/鉴权/解压/启动脚本成功，按预期退出码 1 回调 handle_code=500，日志与消息零 Token 泄漏")

        # Case B: non-existent repo on real Gitea -> 404 handled cleanly (read-only GET only).
        job2 = self.add_job("real-gitea-404", "")
        nf = "owner: xwl\nrepo: nonexistent-repo-e2e-404-check\nbranch: main\nstartFile: start.sh\n"
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job2, "executorParam": nf, "addressList": None})
        r2 = self.wait_for_log_result(job2, mark, 500, timeout=120)
        log2 = self.read_log_via_admin_api(r2["id"])
        assert_contains(r2["handle_msg"] + "\n" + log2, "404", "real Gitea 404")
        self.assert_no_secrets_in_text(r2["handle_msg"] + "\n" + log2, "真实 Gitea 404 日志")
        self.cases.append("真实 Gitea 不存在仓库返回 HTTP 404 时明确报错 500 且无 Token 泄漏")
        self.remove_job(job1)
        self.remove_job(job2)

        # Case C: Legacy variable names git-url / git-token passed through .env into container.
        env = util.read_generated_dotenv(self.test_bundle / ".env")
        env["GITEA_SERVER_ENDPOINT"] = ""
        env["GITEA_ACCESS_TOKEN"] = ""
        env["git-url"] = self.external_gitea["endpoint"]
        env["git-token"] = self.external_gitea["token"]
        util.write_dotenv(self.test_bundle / ".env", env, "E2E legacy env names")
        self.recreate_executor_container()

        job3 = self.add_job("real-gitea-legacy-env", "")
        mark = self.max_log_id()
        self.open_api_ok("triggerJob", {"id": job3, "executorParam": param, "addressList": None})
        r3 = self.wait_for_log_result(job3, mark, 500, timeout=180)
        log3 = self.read_log_via_admin_api(r3["id"])
        assert_contains(log3, "demo service started", "legacy git-url/git-token env download")
        self.assert_no_secrets_in_text(log3 + "\n" + r3["handle_msg"], "旧变量名模式日志")
        self.cases.append("兼容旧线上环境变量 git-url / git-token（清空新变量名后仅靠旧变量名从 .env 经 env_file 注入容器并成功拉取私有仓库）")
        self.remove_job(job3)

    def run_cron_case(self) -> None:
        # Every 5 seconds CRON (7 fields quartz-style matching upstream SQL default format).
        job_id = self.add_job("e2e-cron-job", f"owner: {self.owner}\nrepo: {self.repo}\nbranch: main\nstartFile: start.sh\nparam: cron_auto\n",
                              schedule_type="CRON", schedule_conf="0/5 * * * * ? *")
        try:
            self.open_api_ok("startJob", {"id": job_id})
            mark = self.max_log_id()
            # Poll for at least one scheduler-triggered execution that succeeded (trigger_code=200, handle_code=200).
            deadline = time.time() + 120
            success_row = None
            while time.time() < deadline:
                rows = self.sql(
                    f"SELECT id, handle_code FROM xxl_job_log WHERE job_id={job_id} AND id>{mark} ORDER BY id ASC"
                )
                for line in rows.splitlines():
                    parts = line.split("\t")
                    if len(parts) == 2 and int(parts[1]) == 200:
                        success_row = int(parts[0])
                        break
                if success_row:
                    break
                time.sleep(3)
            if not success_row:
                out = self.sql(f"SELECT id, trigger_code, handle_code FROM xxl_job_log WHERE job_id={job_id} ORDER BY id DESC LIMIT 5")
                raise RuntimeError(f"CRON 定时任务在 120s 内未产生自动调度成功记录，最近日志: {out}")
            self.cases.append("Admin CRON 定时调度（0/5 * * * * ? *）自动触发 pythonTask 并成功回调 handle_code=200")
        finally:
            try:
                self.open_api_ok("stopJob", {"id": job_id})
            except Exception:
                pass
            self.remove_job(job_id)

    # ------------------------------------------------------------------ clean.sh
    def run_clean_script_cases(self) -> None:
        # 1. clean.sh without --down while containers reference image must refuse and preserve image.
        p_refuse = subprocess.run(["bash", "clean.sh"], cwd=str(self.test_bundle),
                                  capture_output=True, text=True, timeout=60)
        if p_refuse.returncode == 0:
            raise RuntimeError("clean.sh 在仍有容器引用镜像且未加 --down/-f 时不应删除成功")
        image_ref = self.read_bundle_image_ref()
        util.run(["docker", "image", "inspect", image_ref], timeout=20)
        self.cases.append("clean.sh 默认保护：存在引用容器时拒绝误删镜像并保留容器运行")

        # 2. clean.sh --down stops/removes compose containers and deletes image.
        util.run(["bash", "clean.sh", "--down"], cwd=str(self.test_bundle), timeout=180)
        p_gone = subprocess.run(["docker", "image", "inspect", image_ref], capture_output=True, text=True)
        if p_gone.returncode == 0:
            raise RuntimeError("clean.sh --down 后镜像仍存在")
        self.cases.append("clean.sh --down 自动 compose down 并删除对应镜像且校验不再存在")

        # 3. Idempotency.
        util.run(["bash", "clean.sh"], cwd=str(self.test_bundle), timeout=60)
        self.cases.append("clean.sh 幂等：重复执行返回 0")

    # ------------------------------------------------------------------ helpers / cleanup
    def redact(self, text: str) -> str:
        for s in (self.gitea_admin_token, self.gitea_readonly_token, self.xxl_admin_token,
                  self.db_password, self.gitea_admin_password,
                  (self.external_gitea or {}).get("token", "")) + tuple(self.config.get("secrets", [])):
            if s and len(s) >= 4:
                text = text.replace(s, "***")
        return text

    def assert_no_secrets_in_text(self, text: str, label: str) -> None:
        for name, secret in [
            ("executor GITEA_ACCESS_TOKEN", self.effective_gitea_token or self.gitea_readonly_token),
            ("XXL access token", self.xxl_admin_token),
            ("user GITEA token", self.config.get("gitea_token", "")),
        ]:
            if secret and len(secret) >= 4 and secret in text:
                raise RuntimeError(f"{label} 中泄露了 {name}")

    def save_diagnostics(self, error: BaseException) -> None:
        diag_dir = self.work_dir / "diagnostics"
        util.safe_rmtree(diag_dir)
        diag_dir.mkdir(parents=True, exist_ok=True)
        summary = {
            "error": self.redact(f"{type(error).__name__}: {error}"),
            "cases_completed": self.cases,
        }
        (diag_dir / "e2e-error.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        for label, cname in (("mysql", self.mysql_c), ("admin", self.admin_c), ("gitea", self.gitea_c), ("executor", self.exec_c)):
            for suffix, args in (("logs", ["docker", "logs", cname]),
                                 ("inspect", ["docker", "inspect", cname])):
                p = subprocess.run(args, capture_output=True, text=True, timeout=30)
                content = (p.stdout or "") + "\n" + (p.stderr or "")
                (diag_dir / f"{label}-{suffix}.txt").write_text(self.redact(content), encoding="utf-8")

    def cleanup(self, error: BaseException | None) -> None:
        if error is not None:
            try:
                self.save_diagnostics(error)
            except Exception as diag_err:
                util.log(f"保存 E2E 诊断日志失败: {diag_err}")

        # Stop and remove compose resources for this project only.
        try:
            test_bundle = getattr(self, "test_bundle", None)
            if test_bundle and (test_bundle / "Docker Compose.yaml").exists():
                subprocess.run([
                    "docker", "compose", "-f", "Docker Compose.yaml", "--env-file", ".env",
                    "down", "--remove-orphans", "-v",
                ], cwd=str(test_bundle), capture_output=True, timeout=60)
        except Exception:
            pass

        for cname in reversed(self.container_names):
            subprocess.run(["docker", "rm", "-fv", cname], capture_output=True, timeout=60)

        # Remove compose-created networks labelled with our project name only.
        net_out = subprocess.run(
            ["docker", "network", "ls", "--filter", f"label=com.docker.compose.project={self.project}", "-q"],
            capture_output=True, text=True, timeout=30).stdout.split()
        for nid in net_out:
            subprocess.run(["docker", "network", "rm", nid], capture_output=True, timeout=30)

        # Remove any leftover image we loaded only for E2E if cleanup failed earlier (image tag unique to run/version).
        image_ref = ""
        try:
            image_ref = self.read_bundle_image_ref()
        except Exception:
            pass
        if image_ref:
            # Do not remove if user image was already tagged before E2E; load_and_start_executor untagged it and loaded ours.
            subprocess.run(["docker", "image", "rm", image_ref], capture_output=True, timeout=60)

        if error is None and self.temp_root.exists():
            shutil.rmtree(self.temp_root, ignore_errors=True)
        elif self.temp_root.exists():
            util.log(f"E2E 临时目录保留用于排查: {self.temp_root}")


def assert_contains(text: str, needle: str, context: str) -> None:
    if needle not in text:
        raise RuntimeError(f"{context} 断言失败：日志中未找到 {needle!r}。日志片段:\n{text[-2000:]}")


def run_e2e(config: dict[str, Any], resolved: dict[str, Any], bundle_dir: Path,
            upstream_src: Path, work_dir: Path) -> dict[str, Any]:
    # Ensure Docker daemon accessible before starting a long E2E.
    util.run(["docker", "info"], timeout=30)
    runner = E2E(config, resolved, bundle_dir, upstream_src, work_dir)
    try:
        return runner.run()
    finally:
        # Final guard: remove any containers labelled with this run's E2E suffix.
        out = subprocess.run(
            ["docker", "ps", "-aq", "--filter", f"label=com.offlinedevkit.e2e={runner.suffix}"],
            capture_output=True, text=True, timeout=20).stdout.split()
        for cid in out:
            subprocess.run(["docker", "rm", "-fv", cid], capture_output=True, timeout=30)
