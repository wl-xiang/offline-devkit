"""Shared constants, platform table, semver helpers, HTTP and file utilities."""

from __future__ import annotations

import hashlib
import json
import os
import re
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Dict, Iterable, Optional

RELEASES_BASE_DEFAULT = "https://releases.herdr.dev"
UPSTREAM_APP_REPO = "herdrdev/herdr-app"

# User-facing platform choices; keep aligned with build-herdr-offline.yml inputs.
PLATFORM_CHOICES = ("linux-amd64", "linux-arm64", "windows-amd64")

PLATFORMS: Dict[str, Dict[str, Any]] = {
    "linux-amd64": {
        "platform": "linux-amd64",
        "os": "linux",
        "arch": "amd64",
        "vendor_target": "linux-x86_64",
        "uname_m": ("x86_64", "amd64"),
        # ubuntu-22.04 matches the upstream Ubuntu 22.04 build / glibc 2.35 baseline.
        "runner": "ubuntu-22.04",
        "app_ext": ".tar.gz",
        "core_ext": ".tar.gz",
        "app_bin": "herdr-app",
        "core_bin": "herdr-core",
    },
    "linux-arm64": {
        "platform": "linux-arm64",
        "os": "linux",
        "arch": "arm64",
        "vendor_target": "linux-aarch64",
        "uname_m": ("aarch64", "arm64"),
        "runner": "ubuntu-24.04-arm",
        "app_ext": ".tar.gz",
        "core_ext": ".tar.gz",
        "app_bin": "herdr-app",
        "core_bin": "herdr-core",
    },
    "windows-amd64": {
        "platform": "windows-amd64",
        "os": "windows",
        "arch": "amd64",
        "vendor_target": "windows-x86_64",
        "uname_m": (),
        "runner": "windows-2022",
        "app_ext": ".tar.gz",
        "core_ext": ".zip",
        "app_bin": "herdr-app.exe",
        "core_bin": "herdr-core.exe",
    },
}

SEMVER_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$")
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
SAFE_TOKEN_RE = re.compile(r"^[0-9A-Za-z][0-9A-Za-z.+-]*$")


class BuildError(Exception):
    """Raised for actionable build/validation failures."""


def validate_platform(platform: str) -> str:
    value = (platform or "").strip()
    if value not in PLATFORMS:
        raise BuildError(
            f"Invalid platform {platform!r}; expected one of: {', '.join(PLATFORM_CHOICES)}"
        )
    return value


def semver_key(version: str):
    """Return a semver-compatible comparison key for X.Y.Z[-pre][+build]."""
    text = str(version or "").strip()
    m = SEMVER_RE.match(text)
    if not m:
        raise BuildError(f"Invalid semantic version: {version!r}")
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    pre = m.group(4)
    if pre is None:
        # A release sorts after its own prereleases.
        return (major, minor, patch, 1, ())
    pre_tokens = []
    for part in pre.split("."):
        if part.isdigit():
            pre_tokens.append((0, int(part), ""))
        else:
            pre_tokens.append((1, 0, part))
    return (major, minor, patch, 0, tuple(pre_tokens))


def semver_cmp(a: str, b: str) -> int:
    ka, kb = semver_key(a), semver_key(b)
    return -1 if ka < kb else (1 if ka > kb else 0)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def http_get_bytes(
    url: str,
    *,
    token: Optional[str] = None,
    accept: Optional[str] = None,
    timeout: int = 60,
    retries: int = 4,
) -> bytes:
    """Fetch URL bytes with bounded retry on transient errors (stdlib only)."""
    last_err: Optional[BaseException] = None
    for attempt in range(retries):
        headers = {"User-Agent": "herdr-offline-builder/1.0"}
        if accept:
            headers["Accept"] = accept
        if token and "api.github.com" in url:
            headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(url, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except urllib.error.HTTPError as exc:
            last_err = exc
            # 404/403 are non-transient (except GitHub API secondary rate limits on 403).
            is_rate_limit = exc.code == 403 and "rate limit" in exc.read().decode("utf-8", "ignore").lower()
            if not (500 <= exc.code <= 599 or exc.code == 429 or is_rate_limit):
                raise BuildError(f"HTTP {exc.code} while fetching {url}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_err = exc
        if attempt < retries - 1:
            time.sleep(1.5 * (2 ** attempt))
    raise BuildError(f"Failed to fetch {url} after {retries} attempts: {last_err}") from last_err


def fetch_json(url: str, token: Optional[str] = None) -> Dict[str, Any]:
    raw = http_get_bytes(url, token=token, accept="application/json")
    try:
        data = json.loads(raw.decode("utf-8-sig"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise BuildError(f"Invalid JSON from {url}: {exc}") from exc
    if not isinstance(data, dict):
        raise BuildError(f"Expected JSON object from {url}")
    return data


def write_text(path: Path, text: str, *, newline: str = "\n", encoding: str = "utf-8") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding=encoding, newline=newline) as fh:
        fh.write(text)


def write_json(path: Path, data: Any) -> None:
    # ensure_ascii=True keeps JSON pure ASCII so Windows PowerShell 5.1 parses it
    # identically on any system locale, and BOM is never emitted (serde_json safe).
    write_text(path, json.dumps(data, ensure_ascii=True, indent=2) + "\n")


def sha256sums_text(bundle_dir: Path) -> str:
    lines = []
    for path in sorted(bundle_dir.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(bundle_dir).as_posix()
        if rel == "SHA256SUMS":
            continue
        lines.append(f"{sha256_file(path)}  {rel}")
    return "\n".join(lines) + "\n"


def write_github_output(values: Dict[str, str]) -> None:
    out_file = os.environ.get("GITHUB_OUTPUT")
    lines = []
    for key, value in values.items():
        text = str(value)
        if "\n" in text or "\r" in text:
            raise BuildError(f"GitHub output {key} must be single-line")
        lines.append(f"{key}={text}")
    if out_file:
        with open(out_file, "a", encoding="utf-8", newline="\n") as fh:
            fh.write("\n".join(lines) + "\n")
    else:
        for line in lines:
            print(f"[github-output] {line}")


def append_step_summary(markdown: str) -> None:
    summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_file:
        with open(summary_file, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(markdown.rstrip() + "\n")
    else:
        print(markdown)


def join_url(base: str, rel: str) -> str:
    return base.rstrip("/") + "/" + rel.lstrip("/")


def assert_safe_token(value: str, label: str) -> str:
    text = str(value)
    if not SAFE_TOKEN_RE.match(text) or "/" in text or "\\" in text:
        raise BuildError(f"Unsafe {label}: {value!r}")
    return text


def assert_safe_archive_name(name: str) -> str:
    text = str(name)
    if not re.match(r"^packages/[A-Za-z0-9][A-Za-z0-9._-]*$", text):
        raise BuildError(f"Unsafe archive relative path: {name!r}")
    return text


def first_line(text: str) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return ""


def clean_old_temp_artifacts(patterns: Iterable[Path]) -> None:
    import shutil

    for p in patterns:
        try:
            if p.is_dir() and not p.is_symlink():
                shutil.rmtree(p)
            elif p.exists() or p.is_symlink():
                p.unlink()
        except OSError:
            pass
