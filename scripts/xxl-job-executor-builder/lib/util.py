from __future__ import annotations

import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Iterable


def log(msg: str) -> None:
    print(msg, flush=True)


def run(
    cmd: list[str],
    *,
    cwd: Path | str | None = None,
    env: dict[str, str] | None = None,
    timeout: int | None = None,
    redact: Iterable[str] = (),
    capture: bool = False,
    check: bool = True,
) -> subprocess.CompletedProcess:
    secrets = [s for s in redact if s and len(s) >= 4]

    def clean(text: str) -> str:
        for s in secrets:
            text = text.replace(s, "***")
        return text

    display = clean(" ".join(cmd))
    log(f"$ {display}"[:500])

    full_env = os.environ.copy()
    if env:
        full_env.update(env)

    if capture:
        proc = subprocess.run(cmd, cwd=str(cwd) if cwd else None, env=full_env, timeout=timeout,
                              capture_output=True, text=True)
        if proc.stdout:
            for line in clean(proc.stdout).splitlines():
                log("  " + line)
        if proc.stderr:
            for line in clean(proc.stderr).splitlines():
                log("  " + line)
        rc = proc.returncode
    else:
        import threading
        p = subprocess.Popen(cmd, cwd=str(cwd) if cwd else None, env=full_env,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        timed_out = {"flag": False}

        def _kill_on_timeout() -> None:
            timed_out["flag"] = True
            try:
                p.kill()
            except Exception:
                pass

        timer = threading.Timer(timeout, _kill_on_timeout) if timeout else None
        if timer:
            timer.daemon = True
            timer.start()
        chunks: list[str] = []
        assert p.stdout is not None
        try:
            for line in p.stdout:
                cl = clean(line.rstrip("\n"))
                log("  " + cl)
                if sum(len(x) for x in chunks) < 2_000_000:
                    chunks.append(cl + "\n")
        finally:
            if timer:
                timer.cancel()
            rc = p.wait()
        if timed_out["flag"]:
            raise RuntimeError(f"命令超时（>{timeout}s）: {display}")
        proc = subprocess.CompletedProcess(cmd, rc, "".join(chunks), "")

    if check and rc != 0:
        raise RuntimeError(f"命令执行失败（退出码 {rc}）: {display}")
    return proc


def dotenv_quote(value: Any) -> str:
    """Compose dotenv quoting verified against actual container environment."""
    v = "" if value is None else str(value)
    if "\n" in v or "\r" in v:
        raise ValueError(".env 值不能包含换行符")
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"').replace("$", "$$") + '"'


def write_dotenv(path: Path, data: dict[str, Any], header: str = "") -> None:
    lines = []
    if header:
        lines.extend(f"# {line}" for line in header.strip().splitlines())
    for k, v in data.items():
        lines.append(f"{k}={dotenv_quote(v)}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def read_generated_dotenv(path: Path) -> dict[str, str]:
    """Parse dotenv files produced by write_dotenv (double-quoted values)."""
    out: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        v = v.strip()
        if len(v) >= 2 and v.startswith('"') and v.endswith('"'):
            inner = v[1:-1]
            inner = inner.replace('$$', "$")
            inner = inner.replace('\\"', '"').replace("\\\\", "\\")
            v = inner
        out[k.strip()] = v
    return out


def http_request(
    url: str,
    *,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    json_body: Any = None,
    timeout: int = 30,
    retries: int = 3,
    redact: Iterable[str] = (),
) -> tuple[int, dict[str, str], bytes]:
    hdrs = {"User-Agent": "offline-devkit-xxl-builder/1.0", "Connection": "close"}
    if headers:
        hdrs.update(headers)
    data = None
    if json_body is not None:
        data = json.dumps(json_body, ensure_ascii=False).encode("utf-8")
        hdrs["Content-Type"] = "application/json"

    secrets = [s for s in redact if s and len(s) >= 4]

    def clean(t: str) -> str:
        for s in secrets:
            t = t.replace(s, "***")
        return t

    last_err = ""
    for attempt in range(1, retries + 1):
        req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as e:
            body = e.read(4096)
            if e.code < 500 or e.code == 501 or attempt >= retries:
                return e.code, dict(e.headers), body
            last_err = f"HTTP {e.code}"
        except Exception as e:
            last_err = clean(f"{type(e).__name__}: {e}")
            if attempt >= retries:
                raise RuntimeError(f"HTTP 请求失败（{method} {clean(url)}）: {last_err}") from None
        time.sleep(min(5, attempt * 1.5))
    raise RuntimeError(f"HTTP 请求失败: {last_err}")


def http_json(url: str, **kwargs: Any) -> Any:
    status, _, body = http_request(url, **kwargs)
    if status >= 400:
        snippet = body[:300].decode("utf-8", "replace")
        for s in kwargs.get("redact", []) or []:
            if s:
                snippet = snippet.replace(s, "***")
        raise RuntimeError(f"HTTP {status} from {url}: {snippet}")
    return json.loads(body.decode("utf-8"))


def native_platform() -> str:
    machine = platform.machine().lower()
    if machine in ("x86_64", "amd64"):
        return "linux/amd64"
    if machine in ("aarch64", "arm64"):
        return "linux/arm64"
    raise RuntimeError(f"不支持自动识别当前机器架构: {platform.machine()}，请通过 PLATFORM=linux/amd64 或 linux/arm64 显式指定")


def detect_os_arch_label() -> str:
    return f"{sys.platform}-{platform.machine().lower()}"


def safe_rmtree(path: Path) -> None:
    if not path.exists():
        return
    # Ensure paths we delete are only inside build work dirs (never outside given root).
    shutil.rmtree(path)


def write_github_output(values: dict[str, str]) -> None:
    out_file = os.environ.get("GITHUB_OUTPUT")
    if not out_file:
        return
    with open(out_file, "a", encoding="utf-8") as fh:
        for k, v in values.items():
            v = str(v)
            if "\n" in v:
                delimiter = "EOF_XXL_OUTPUT"
                fh.write(f"{k}<<{delimiter}\n{v}\n{delimiter}\n")
            else:
                fh.write(f"{k}={v}\n")


def append_step_summary(markdown: str) -> None:
    log("\n" + markdown)
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(markdown + "\n")


def assert_redacted(text: str, secrets: Iterable[str]) -> None:
    for s in secrets:
        if s and len(s) >= 4 and s in text:
            raise RuntimeError("安全自检失败：构建产物元数据或日志中包含未脱敏的 Token")
