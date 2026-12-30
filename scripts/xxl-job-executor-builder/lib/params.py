from __future__ import annotations

import os
import re
from typing import Any
from urllib.parse import urlparse

WORKFLOW_INPUTS = [
    "xxljob_version",
    "gitea_endpoint",
    "gitea_token",
    "xxljob_admin_token",
    "xxljob_admin_addresses",
    "xxljob_executor_appname",
    "platforms",
    "executor_port",
    "executor_host_port",
    "pip_packages",
    "apt_packages",
    "enable_e2e_test",
]

assert len(WORKFLOW_INPUTS) <= 25

VALID_VERSION_CHOICES = ("v3.5.0", "latest")
VALID_PLATFORM_CHOICES = ("linux/amd64", "linux/arm64")


class InputError(ValueError):
    pass


def _no_control_chars(name: str, value: str, allow_empty: bool = True) -> None:
    if not allow_empty and not value.strip():
        raise InputError(f"{name} 不能为空")
    for ch in value:
        if ord(ch) < 32 and ch not in ("\t",):
            raise InputError(f"{name} 不能包含换行或控制字符")


def _validate_http_url(name: str, url: str) -> str:
    _no_control_chars(name, url, allow_empty=False)
    url = url.strip().rstrip("/")
    if not url or any(c.isspace() for c in url):
        raise InputError(f"{name} 不能为空或包含空白字符: {url}")
    u = urlparse(url)
    if u.scheme not in ("http", "https") or not u.hostname:
        raise InputError(f"{name} 必须是合法的 http:// 或 https:// 地址: {url}")
    return url


def parse_pip_packages(raw: str) -> list[str]:
    specs: list[str] = []
    for item in re.split(r"[\n$]+", raw or ""):
        s = item.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith("-"):
            raise InputError(f"pip_packages 中的包名/约束不能以 '-' 开头（禁止传入 pip 命令行选项）: {s}")
        if any(ord(c) < 32 for c in s):
            raise InputError(f"pip_packages 包含控制字符: {s}")
        specs.append(s)
    return specs


def parse_apt_packages(raw: str) -> list[str]:
    pkgs = (raw or "").split()
    for p in pkgs:
        if not re.fullmatch(r"[a-z0-9][a-z0-9+.-]*", p):
            raise InputError(f"apt_packages 包含不合法的 Debian 包名（仅允许小写字母/数字/.+-）: {p}")
    return pkgs


def load_from_env(env: dict[str, str] | None = None) -> dict[str, Any]:
    e = env if env is not None else os.environ

    def inp(key: str, default: str = "") -> str:
        return e.get(f"INPUT_{key.upper()}", default)

    warnings: list[str] = []

    version_choice = inp("xxljob_version", "v3.5.0").strip()
    if version_choice not in VALID_VERSION_CHOICES:
        raise InputError(f"xxljob_version 仅支持 {list(VALID_VERSION_CHOICES)}，当前为: {version_choice}")

    gitea_endpoint = _validate_http_url("gitea_endpoint", inp("gitea_endpoint"))

    gitea_token = inp("gitea_token")
    token_from_secret = False
    if not gitea_token.strip():
        fallback = e.get("SECRET_GITEA_TOKEN", "")
        if fallback.strip():
            gitea_token = fallback
            token_from_secret = True
            warnings.append("gitea_token 输入为空，已从仓库 Secret GITEA_ACCESS_TOKEN 读取。")
    _no_control_chars("gitea_token", gitea_token, allow_empty=True)
    if not gitea_token:
        warnings.append("gitea_token 为空：仅支持拉取公开仓库归档；私有仓库会返回 HTTP 404。")

    admin_token = inp("xxljob_admin_token")
    if not admin_token.strip():
        admin_token = "default_token"
        warnings.append("xxljob_admin_token 为空：XXL-JOB 3.5+ 的 Executor accessToken 不允许为空，已回退默认值 default_token；请确保与 Admin 执行器组的 Access Token 一致。")
    _no_control_chars("xxljob_admin_token", admin_token, allow_empty=False)
    if len(admin_token) > 255:
        raise InputError("xxljob_admin_token 长度不能超过 255")
    if not re.fullmatch(r"[a-z][a-z0-9_]{3,49}", admin_token):
        warnings.append("xxljob_admin_token 不符合 Admin 网页表单默认规则（^[a-z][a-z0-9_]{3,49}$，长度4-50）：若通过 Admin UI 创建执行器组可能无法保存该 token，建议改为小写字母开头的下划线命名（如 xxl_exec_prod_token）。")

    admin_addr_raw = inp("xxljob_admin_addresses", "http://host.docker.internal:8080").strip()
    addrs = [_validate_http_url("xxljob_admin_addresses", a) for a in admin_addr_raw.split(",") if a.strip()]
    if not addrs:
        raise InputError("xxljob_admin_addresses 至少需要一个 Admin 地址")
    xxljob_admin_addresses = ",".join(addrs)

    appname = inp("xxljob_executor_appname", "xxl-job-executor-python").strip()
    if not re.fullmatch(r"[a-z][a-z0-9-]{3,63}", appname):
        raise InputError(f"xxljob_executor_appname 需满足 Admin 规则 ^[a-z][a-z0-9-]*$ 且长度 4~64，当前为: {appname}")

    platforms_raw = inp("platforms", "linux/amd64").strip()
    if platforms_raw == "linux/amd64,linux/arm64":
        platforms = ["linux/amd64", "linux/arm64"]
    elif platforms_raw in VALID_PLATFORM_CHOICES:
        platforms = [platforms_raw]
    else:
        raise InputError(f"platforms 取值不合法: {platforms_raw}")

    def port(name: str, default: str) -> int:
        try:
            v = int(inp(name, default).strip())
        except ValueError:
            raise InputError(f"{name} 必须是整数端口")
        if v < 1 or v > 65535:
            raise InputError(f"{name} 必须在 1~65535 之间")
        return v

    executor_port = port("executor_port", "9999")
    executor_host_port = port("executor_host_port", "9999")

    pip_raw = inp("pip_packages", "")
    pip_packages = parse_pip_packages(pip_raw)
    apt_raw = inp("apt_packages", "")
    apt_packages = parse_apt_packages(apt_raw)

    e2e_raw = inp("enable_e2e_test", "true").strip().lower()
    if e2e_raw not in ("true", "false", "1", "0"):
        raise InputError(f"enable_e2e_test 必须为 true 或 false，当前为: {e2e_raw}")
    enable_e2e_test = e2e_raw in ("true", "1")

    secrets = [s for s in (gitea_token, admin_token) if s and len(s) >= 4]

    redacted = {
        "xxljob_version": version_choice,
        "gitea_endpoint": gitea_endpoint,
        "gitea_token": "***（已设置）" if gitea_token else "",
        "xxljob_admin_token": "***（已设置）" if admin_token else "",
        "xxljob_admin_addresses": xxljob_admin_addresses,
        "xxljob_executor_appname": appname,
        "platforms": ",".join(platforms),
        "executor_port": executor_port,
        "executor_host_port": executor_host_port,
        "pip_packages": pip_raw,
        "apt_packages": " ".join(apt_packages),
        "enable_e2e_test": enable_e2e_test,
    }

    return {
        "xxljob_version": version_choice,
        "gitea_endpoint": gitea_endpoint,
        "gitea_token": gitea_token,
        "gitea_token_from_secret": token_from_secret,
        "xxljob_admin_token": admin_token,
        "xxljob_admin_addresses": xxljob_admin_addresses,
        "xxljob_executor_appname": appname,
        "platforms": platforms,
        "executor_port": executor_port,
        "executor_host_port": executor_host_port,
        "pip_packages": pip_packages,
        "apt_packages": apt_packages,
        "enable_e2e_test": enable_e2e_test,
        "pip_index_url": e.get("PIP_INDEX_URL", "").strip(),
        "maven_mirror_url": e.get("MAVEN_MIRROR_URL", "").strip(),
        "redacted_inputs": redacted,
        "warnings": warnings,
        "secrets": secrets,
    }
