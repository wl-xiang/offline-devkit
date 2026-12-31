"""Resolve latest Herdr App, pick a protocol-compatible herdr-core, verify and inspect archives."""

from __future__ import annotations

import json
import os
import re
import stat
import tarfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .common import (
    PLATFORMS,
    RELEASES_BASE_DEFAULT,
    SHA256_RE,
    BuildError,
    fetch_json,
    http_get_bytes,
    join_url,
    semver_cmp,
    semver_key,
    sha256_file,
)

APP_ARCHIVE_ROOT = "herdr-app"


def get_releases_base(explicit: Optional[str] = None) -> str:
    base = (explicit or os.environ.get("HERDR_RELEASES_BASE") or RELEASES_BASE_DEFAULT).strip()
    if not base:
        raise BuildError("Releases base URL cannot be empty")
    return base.rstrip("/")


def validate_release_manifest(manifest: Dict[str, Any], target: str, label: str) -> Dict[str, Any]:
    version = str(manifest.get("version") or "")
    semver_key(version)
    targets = manifest.get("targets")
    if not isinstance(targets, dict) or target not in targets:
        raise BuildError(f"{label} {version} has no target entry for {target!r}")
    entry = targets[target]
    if not isinstance(entry, dict):
        raise BuildError(f"{label} target {target} entry is not an object")
    url = str(entry.get("url") or "").strip()
    digest = str(entry.get("sha256") or "").strip().lower()
    if not (url.startswith("https://") or url.startswith("http://") or url.startswith("file://")):
        raise BuildError(f"{label} {version} target {target} has invalid url: {url!r}")
    if not SHA256_RE.match(digest):
        raise BuildError(f"{label} {version} target {target} has invalid sha256: {digest!r}")
    manifest["_normalized_target"] = {"url": url, "sha256": digest}
    return manifest


def parse_app_hc_rs(text: str) -> Tuple[int, List[str]]:
    gm = re.search(r"pub\s+const\s+GENERATION\s*:\s*u64\s*=\s*(\d+)\s*;", text)
    if not gm:
        raise BuildError(
            "Could not find `pub const GENERATION: u64 = ...;` in upstream src/hc.rs. "
            "Refusing to guess the core protocol generation."
        )
    um = re.search(r"pub\s+const\s+USES\s*:\s*&\s*\[\s*&str\s*\]\s*=\s*&\s*\[(.*?)\]\s*;", text, re.S)
    uses = re.findall(r'"([^"]+)"', um.group(1)) if um else []
    if not uses:
        raise BuildError("Could not parse non-empty `USES` RPC method list from upstream src/hc.rs")
    return int(gm.group(1)), uses


def fetch_app_hc_rs(app_version: str, token: Optional[str] = None) -> Tuple[str, str]:
    tag = f"v{app_version}"
    quoted_ref = urllib.parse.quote(tag, safe="")
    api_url = f"https://api.github.com/repos/{_upstream_repo()}/contents/src/hc.rs?ref={quoted_ref}"
    raw_url = f"https://raw.githubusercontent.com/{_upstream_repo()}/{quoted_ref}/src/hc.rs"
    errors = []
    for url, accept in ((api_url, "application/vnd.github.raw+json"), (raw_url, "text/plain")):
        try:
            data = http_get_bytes(url, token=token, accept=accept, timeout=45, retries=3)
            return data.decode("utf-8"), tag
        except BuildError as exc:
            errors.append(str(exc))
        except UnicodeDecodeError as exc:
            errors.append(str(exc))
    raise BuildError(
        f"Unable to read src/hc.rs at upstream tag {tag} to determine app core protocol generation: "
        + "; ".join(errors)
    )


def _upstream_repo() -> str:
    return os.environ.get("HERDR_APP_REPO", "herdrdev/herdr-app")


def fetch_app_manifest(releases_base: str) -> Dict[str, Any]:
    url = join_url(releases_base, "app/latest.json")
    manifest = fetch_json(url, token=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN"))
    manifest["_manifest_url"] = url
    return manifest


def fetch_core_latest(releases_base: str) -> Dict[str, Any]:
    url = join_url(releases_base, "core/latest.json")
    manifest = fetch_json(url, token=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN"))
    manifest["_manifest_url"] = url
    return manifest


def fetch_core_version_manifest(releases_base: str, version: str) -> Dict[str, Any]:
    semver_key(version)
    url = join_url(releases_base, f"core/{version}/manifest.json")
    manifest = fetch_json(url, token=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN"))
    manifest["_manifest_url"] = url
    return manifest


def _core_matches(
    core_manifest: Dict[str, Any], target: str, app_generation: int, core_min: str
) -> Tuple[bool, str]:
    version = str(core_manifest.get("version") or "")
    try:
        semver_key(version)
    except BuildError as exc:
        return False, str(exc)
    raw_gen = core_manifest.get("generation")
    if raw_gen is None:
        return False, f"core {version} manifest has no `generation` field"
    try:
        gen = int(raw_gen)
    except (TypeError, ValueError):
        return False, f"core {version} manifest has non-integer generation {raw_gen!r}"
    if gen != app_generation:
        return False, (
            f"core {version} generation {gen} != app generation {app_generation} "
            "(app rejects cores of another protocol generation)"
        )
    if semver_cmp(version, core_min) < 0:
        return False, f"core {version} is older than app core_min {core_min}"
    targets = core_manifest.get("targets") or {}
    entry = targets.get(target) if isinstance(targets, dict) else None
    if not isinstance(entry, dict) or not entry.get("url") or not entry.get("sha256"):
        return False, f"core {version} manifest missing valid archive entry for {target}"
    digest = str(entry.get("sha256") or "")
    if not SHA256_RE.match(digest):
        return False, f"core {version} manifest sha256 for {target} is invalid"
    return True, (
        f"generation {gen} == app generation {app_generation}, "
        f"core {version} >= core_min {core_min}, target {target} published"
    )


def resolve_compatible_core(
    releases_base: str, app_manifest: Dict[str, Any], target: str, app_generation: int
) -> Tuple[Dict[str, Any], str, str]:
    """Return (core_manifest, source_label, human_reason). Never picks wrong generation."""
    core_min = str(app_manifest.get("core_min") or "")
    semver_key(core_min)

    reasons: List[str] = []
    try:
        latest_core = fetch_core_latest(releases_base)
        validate_release_manifest(latest_core, target, "herdr-core latest")
        ok, reason = _core_matches(latest_core, target, app_generation, core_min)
        if ok:
            return latest_core, "core/latest.json", reason
        reasons.append(f"latest core rejected: {reason}")
    except BuildError as exc:
        reasons.append(f"core/latest.json unavailable or invalid: {exc}")

    # Fallback to the app's documented minimum compatible core.
    try:
        pinned_core = fetch_core_version_manifest(releases_base, core_min)
        validate_release_manifest(pinned_core, target, "herdr-core core_min")
        ok, reason = _core_matches(pinned_core, target, app_generation, core_min)
        if ok:
            return (
                pinned_core,
                f"core/{core_min}/manifest.json (app core_min fallback)",
                f"{'; '.join(reasons)} -> selected app-pinned core_min ({reason})",
            )
        reasons.append(f"core_min manifest rejected: {reason}")
    except BuildError as exc:
        reasons.append(f"core_min manifest unavailable or invalid: {exc}")

    raise BuildError(
        f"No compatible herdr-core found for target={target}, app_generation={app_generation}, "
        f"core_min={core_min}. " + "; ".join(reasons)
    )


def download_verified(target_entry: Dict[str, str], dest: Path, label: str) -> str:
    """Download URL to dest and verify SHA-256; retry transient corruption up to 3 times."""
    url = target_entry["url"]
    expected = target_entry["sha256"].lower()
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    last_digest = ""
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "herdr-offline-builder/1.0"})
            with urllib.request.urlopen(req, timeout=240) as resp, open(part, "wb") as out:
                while True:
                    chunk = resp.read(1024 * 1024)
                    if not chunk:
                        break
                    out.write(chunk)
        except (urllib.error.URLError, OSError) as exc:
            if part.exists():
                part.unlink()
            if attempt == 2:
                raise BuildError(f"Failed to download {label} from {url}: {exc}") from exc
            continue
        last_digest = sha256_file(part)
        if last_digest == expected and part.stat().st_size > 0:
            part.replace(dest)
            return last_digest
        if part.exists():
            part.unlink()
    raise BuildError(
        f"SHA-256 mismatch for {label} ({url}): expected {expected}, got {last_digest} (3 attempts)"
    )


def _check_name_safe(name: str) -> None:
    norm = name.replace("\\", "/")
    if not norm or norm.startswith("/") or re.match(r"^[A-Za-z]:", norm):
        raise BuildError(f"Unsafe absolute/drive archive member path: {name!r}")
    parts = [p for p in norm.split("/") if p not in ("", ".")]
    if ".." in parts:
        raise BuildError(f"Archive member contains path traversal `..`: {name!r}")


def glibc_min_from_binary(data: bytes) -> Optional[str]:
    found = re.findall(rb"GLIBC_(\d+\.\d+)", data)
    if not found:
        return None
    nums = sorted({tuple(int(x) for x in item.split(b".")) for item in found})
    return f"{nums[-1][0]}.{nums[-1][1]}"


def _max_glibc(a: Optional[str], b: Optional[str]) -> Optional[str]:
    vals = [v for v in (a, b) if v]
    if not vals:
        return None
    return max(vals, key=lambda v: tuple(int(x) for x in v.split(".")))


def inspect_app_archive(archive_path: Path, platform: str) -> Dict[str, Any]:
    spec = PLATFORMS[platform]
    expected_bin = f"{APP_ARCHIVE_ROOT}/{spec['app_bin']}"
    required = [expected_bin, f"{APP_ARCHIVE_ROOT}/herdr-app.svg"]
    seen = set()
    with tarfile.open(archive_path, "r:*") as tf:
        for m in tf.getmembers():
            _check_name_safe(m.name)
            norm = m.name.rstrip("/")
            if norm in seen:
                raise BuildError(f"Duplicate member in app archive: {norm}")
            seen.add(norm)
            if m.issym() or m.islnk() or m.isdev() or m.isfifo():
                raise BuildError(f"Unexpected non-regular link/device member in app archive: {m.name}")
        for name in required:
            try:
                member = tf.getmember(name)
            except KeyError as exc:
                raise BuildError(f"App archive missing required file {name}") from exc
            if not member.isfile():
                raise BuildError(f"App archive member {name} is not a regular file")
        bin_bytes = tf.extractfile(tf.getmember(expected_bin)).read()
        if platform == "windows-amd64":
            if not bin_bytes.startswith(b"MZ"):
                raise BuildError(f"{expected_bin} in app archive is not a valid PE binary (missing MZ)")
            glibc_min = None
        else:
            if not bin_bytes.startswith(b"\x7fELF"):
                raise BuildError(f"{expected_bin} in app archive is not an ELF binary")
            glibc_min = glibc_min_from_binary(bin_bytes)
    if not glibc_min and platform != "windows-amd64":
        raise BuildError(
            "Could not find GLIBC_x.y version symbols in Linux app binary; refusing to guess minimum glibc"
        )
    return {"glibc_min": glibc_min, "app_member": expected_bin}


def inspect_core_archive(archive_path: Path, platform: str) -> Dict[str, Any]:
    spec = PLATFORMS[platform]
    if platform == "windows-amd64":
        required = [
            "herdr-core.exe",
            "conpty/conpty.dll",
            "conpty/x64/OpenConsole.exe",
        ]
        with zipfile.ZipFile(archive_path) as zf:
            mapping = {}
            for info in zf.infolist():
                _check_name_safe(info.filename)
                norm = info.filename.replace("\\", "/").rstrip("/")
                if stat.S_ISLNK(info.external_attr >> 16):
                    raise BuildError(f"Symlink entry not allowed in core zip: {info.filename}")
                if norm in mapping:
                    raise BuildError(f"Duplicate member in core zip: {norm}")
                mapping[norm] = info.filename
            for name in required:
                if name not in mapping:
                    raise BuildError(f"Core zip missing required entry {name}")
            core_bytes = zf.read(mapping["herdr-core.exe"])
        if not core_bytes.startswith(b"MZ"):
            raise BuildError("herdr-core.exe in core zip is not a valid PE binary")
        return {"glibc_min": None}

    expected_bin = spec["core_bin"]
    with tarfile.open(archive_path, "r:*") as tf:
        seen = set()
        for m in tf.getmembers():
            _check_name_safe(m.name)
            norm = m.name.rstrip("/")
            if norm in seen:
                raise BuildError(f"Duplicate member in core archive: {norm}")
            seen.add(norm)
            if m.issym() or m.islnk() or m.isdev() or m.isfifo():
                raise BuildError(f"Unexpected link/device member in core archive: {m.name}")
        try:
            member = tf.getmember(expected_bin)
        except KeyError as exc:
            raise BuildError(f"Core archive missing {expected_bin}") from exc
        if not member.isfile():
            raise BuildError(f"Core archive member {expected_bin} is not a regular file")
        core_bytes = tf.extractfile(member).read()
    if not core_bytes.startswith(b"\x7fELF"):
        raise BuildError(f"{expected_bin} in core archive is not an ELF binary")
    return {"glibc_min": glibc_min_from_binary(core_bytes)}


def merge_glibc_min(*values: Optional[str]) -> Optional[str]:
    out: Optional[str] = None
    for v in values:
        out = _max_glibc(out, v)
    return out
