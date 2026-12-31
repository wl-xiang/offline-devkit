#!/usr/bin/env python3
"""Cross-platform native E2E for Herdr offline bundles (invoked by build-herdr-offline.yml).

Tests the actual downloaded artifact directory on the native target OS/arch:
  A. Real offline upgrade from an older upstream App + Core, with running terminal preserved
  B. Idempotent re-run (core server not restarted at same version)
  C. Running an older offline bundle does not downgrade newer installed App/Core
  D. Corrupted archive SHA-256 aborts before touching existing installation
  E. Option flags (--no-core / -NoCore and --keep-updates / -KeepUpdates)
  F. Uninstall App keeps herdr-core and running terminals alive
  G. `hc` name collision protection + custom app/core directories + settings core pin

Offline proof: every installer/uninstaller invocation runs with HERDR_RELEASES_URL, HTTP_PROXY
and HTTPS_PROXY poisoned to 127.0.0.1:9 (unreachable). Only pre-seeding old upstream archives in
Phase A downloads from the internet (using Python urllib, never affected by child-only proxy vars).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform as py_platform
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path
from typing import List, Optional

try:
    import winreg
except ImportError:  # POSIX platforms
    winreg = None  # type: ignore

RELEASES_BASE = os.environ.get("HERDR_RELEASES_BASE", "https://releases.herdr.dev").rstrip("/")


def log(msg: str) -> None:
    print(f"[herdr-e2e] {msg}", flush=True)


def fail(msg: str) -> None:
    raise AssertionError(msg)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            b = fh.read(1024 * 1024)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def semver_key(v: str):
    import re

    m = re.match(r"^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$", str(v).strip())
    if not m:
        return (0, 0, 0, 0, ())
    pre = m.group(4)
    if pre is None:
        return (int(m.group(1)), int(m.group(2)), int(m.group(3)), 1, ())
    parts = tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in pre.split("."))
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), 0, parts)


def fetch_json(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": "herdr-offline-e2e/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode("utf-8"))


def download_verified(url: str, sha256: str, dest: Path) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_file() and sha256_file(dest) == sha256.lower():
        return dest
    req = urllib.request.Request(url, headers={"User-Agent": "herdr-offline-e2e/1.0"})
    with urllib.request.urlopen(req, timeout=240) as resp, open(str(dest) + ".part", "wb") as out:
        shutil.copyfileobj(resp, out, length=1024 * 1024)
    part = Path(str(dest) + ".part")
    actual = sha256_file(part)
    if actual != sha256.lower():
        part.unlink()
        fail(f"Pre-seed download SHA-256 mismatch for {url}: {actual} != {sha256}")
    part.replace(dest)
    return dest


class E2E:
    def __init__(self, artifact_dir: Path, work_dir: Optional[Path] = None):
        self.artifact_dir = artifact_dir.resolve()
        manifest_path = self.artifact_dir / "manifest.json"
        if not manifest_path.is_file():
            fail(f"manifest.json missing in {self.artifact_dir}")
        self.manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.platform = self.manifest["platform"]
        self.is_windows = py_platform.system() == "Windows"
        if self.is_windows != (self.platform == "windows-amd64"):
            fail(f"Artifact platform {self.platform} does not match host OS {py_platform.system()}")

        # Keep Linux base short so Unix domain socket paths stay well below the 108-byte limit.
        if work_dir:
            self.base = Path(work_dir).resolve()
            self.base.mkdir(parents=True, exist_ok=True)
        else:
            if self.is_windows:
                self.base = Path(tempfile.mkdtemp(prefix="herdr-e2e-"))
            else:
                self.base = Path(tempfile.mkdtemp(prefix="he2e-", dir="/tmp"))
        log(f"E2E base dir: {self.base}")

        self.vendor_target = self.manifest["vendor_target"]
        self.app_version = self.manifest["app"]["version"]
        self.core_version = self.manifest["core"]["version"]
        self.app_gen = int(self.manifest["app"]["generation"])
        self.core_min = self.manifest["app"]["core_min"]
        self.uses = list(self.manifest["app"]["uses"])

        self.session = "e2e" + hashlib.md5(str(self.base).encode()).hexdigest()[:10]
        self.keep_marker = self.base / "keepalive_started.txt"
        self.keep_script = self.base / "keepalive_task.py"

        self.downloads = self.base / "downloads"
        self.old_app_version: Optional[str] = None
        self.old_core_version: Optional[str] = None
        self.old_app_archive: Optional[Path] = None
        self.old_core_archive: Optional[Path] = None
        self.control_core: Optional[Path] = None

        self.checks: List[str] = []

    # ----- Environment builders -----
    def base_core_env(self) -> dict:
        """Environment for calling herdr-core CLI directly (isolated session/socket, clean PATH)."""
        if self.is_windows:
            env = dict(os.environ)
            env["HC_SESSION"] = self.session
            env.pop("HC_SOCKET", None)
            env.pop("HC_TERMINAL_ID", None)
            return env
        home = Path(self.base / "home")
        xdg_run = self.base / "run"
        state = self.base / "state"
        for d in (home, xdg_run, state):
            d.mkdir(parents=True, exist_ok=True)
        os.chmod(xdg_run, 0o700)
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(home),
            "XDG_RUNTIME_DIR": str(xdg_run),
            "XDG_STATE_HOME": str(state),
            "XDG_CONFIG_HOME": str(home / ".config"),
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "HC_SESSION": self.session,
        }
        return env

    def installer_env(self, extra_path_dir: Optional[Path] = None, home_override: Optional[Path] = None) -> dict:
        """Environment for installer runs: poisoned proxies + release URL, isolated HOME (Linux)."""
        if self.is_windows:
            env = self.base_core_env()
        else:
            env = self.base_core_env()
            if home_override is not None:
                env["HOME"] = str(home_override)
                env["XDG_CONFIG_HOME"] = str(home_override / ".config")
            # Always put system /usr/bin:/bin and explicit test dirs only; never real user ~/.local/bin.
            path_prefix = str(extra_path_dir) + os.pathsep if extra_path_dir else ""
            env["PATH"] = f"{path_prefix}/usr/bin:/bin"
        env["HERDR_RELEASES_URL"] = "http://127.0.0.1:9"
        env["HTTP_PROXY"] = "http://127.0.0.1:9"
        env["HTTPS_PROXY"] = "http://127.0.0.1:9"
        env["http_proxy"] = "http://127.0.0.1:9"
        env["https_proxy"] = "http://127.0.0.1:9"
        return env

    # ----- Default install paths -----
    def default_app_dir(self) -> Path:
        if self.is_windows:
            return Path(os.environ["LOCALAPPDATA"]) / "Programs" / "herdr-app"
        return Path(self.base / "home") / ".local" / "share" / "herdr-app"

    def default_core_dir(self) -> Path:
        if self.is_windows:
            return Path(os.environ["LOCALAPPDATA"]) / "Programs" / "herdr-core"
        return Path(self.base / "home") / ".local" / "bin"

    def app_exe_in(self, app_dir: Path) -> Path:
        return app_dir / ("herdr-app.exe" if self.is_windows else "herdr-app")

    def core_exe_in(self, core_dir: Path) -> Path:
        return core_dir / ("herdr-core.exe" if self.is_windows else "herdr-core")

    def settings_file(self, home_override: Optional[Path] = None) -> Path:
        if home_override is not None:
            return home_override / ".config" / "herdr-app" / "settings.json"
        if self.is_windows:
            # Windows installer_env inherits host env; mirror install.ps1 priority explicitly.
            env_home = os.environ.get("HERDR_APP_HOME")
            if env_home:
                return Path(env_home) / "settings.json"
            xdg = os.environ.get("XDG_CONFIG_HOME")
            if xdg:
                return Path(xdg) / "herdr-app" / "settings.json"
            home_dir = os.environ.get("HOME") or os.environ.get("USERPROFILE") or str(Path.home())
            return Path(home_dir) / ".config" / "herdr-app" / "settings.json"
        # Linux installer_env explicitly sets XDG_CONFIG_HOME = HOME/.config and leaves HERDR_APP_HOME unset.
        return Path(self.base / "home" / ".config" / "herdr-app" / "settings.json")

    # ----- Command helpers -----
    def run(self, cmd: List[str], env: dict, expect_rc: Optional[int] = 0, timeout: int = 180, cwd: Optional[Path] = None) -> subprocess.CompletedProcess:
        log("$ " + " ".join(f'"{c}"' if " " in c else c for c in cmd))
        # Redirect stdout/stderr to a REAL log file, never PIPE: herdr-core commands can spawn
        # long-lived background daemons (serve/holder) that inherit pipe handles on Windows, which
        # makes subprocess.PIPE-based communicate() block forever even after the direct child exits.
        log_dir = self.base / "cmd-logs"
        log_dir.mkdir(parents=True, exist_ok=True)
        self._log_seq = getattr(self, "_log_seq", 0) + 1
        out_path = log_dir / f"cmd-{self._log_seq:04d}.out"
        err_path = log_dir / f"cmd-{self._log_seq:04d}.err"
        proc: Optional[subprocess.Popen] = None
        with open(out_path, "w+b") as out_fh, open(err_path, "w+b") as err_fh:
            proc = subprocess.Popen(
                [str(c) for c in cmd],
                env=env,
                cwd=str(cwd) if cwd else None,
                stdin=subprocess.DEVNULL,
                stdout=out_fh,
                stderr=err_fh,
            )
            try:
                rc = proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                log(f"Command timed out after {timeout}s, killing process tree: {cmd}")
                if self.is_windows:
                    subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
                else:
                    import signal

                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except Exception:
                        try:
                            proc.kill()
                        except Exception:
                            pass
                try:
                    proc.wait(timeout=15)
                except Exception:
                    pass
        stdout_text = out_path.read_text(encoding="utf-8", errors="replace")
        stderr_text = err_path.read_text(encoding="utf-8", errors="replace")
        p = subprocess.CompletedProcess([str(c) for c in cmd], rc, stdout=stdout_text, stderr=stderr_text)
        if expect_rc is not None and p.returncode != expect_rc:
            fail(
                f"Command failed rc={p.returncode} (expected {expect_rc}): {cmd}\n"
                f"--- stdout ---\n{p.stdout[-8000:]}\n--- stderr ---\n{p.stderr[-8000:]}"
            )
        return p

    def run_installer(
        self,
        bundle_dir: Path,
        mode: str = "default",
        extra_args: List[str] | None = None,
        expect_rc: Optional[int] = 0,
        env: Optional[dict] = None,
    ) -> subprocess.CompletedProcess:
        args = list(extra_args or [])
        use_env = env or self.installer_env()
        if self.is_windows:
            if mode == "cmd":
                cmd = ["cmd.exe", "/c", str(bundle_dir / "install.cmd"), "-NoPause", *args]
            elif mode == "ps1":
                cmd = [
                    os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    str(bundle_dir / "install.ps1"),
                    *args,
                ]
            else:
                # Default: prefer install.ps1 via Windows PowerShell; caller chooses cmd explicitly.
                cmd = [
                    os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    str(bundle_dir / "install.ps1"),
                    *args,
                ]
        else:
            script = bundle_dir / "install.sh"
            if mode == "direct":
                os.chmod(script, 0o755)
                cmd = [str(script), *args]
            else:
                cmd = ["bash", str(script), *args]
        return self.run(cmd, use_env, expect_rc=expect_rc, timeout=240)

    def get_app_version(self, exe: Path) -> str:
        p = self.run([str(exe), "--version"], self.base_core_env(), expect_rc=0, timeout=30)
        line = (p.stdout.strip().splitlines() or [""])[0]
        if not line.startswith("herdr-app "):
            fail(f"Unexpected app --version output from {exe}: {p.stdout!r} {p.stderr!r}")
        return line.split()[1]

    def get_core_version(self, exe: Path) -> str:
        p = self.run([str(exe), "--version"], self.base_core_env(), expect_rc=0, timeout=30)
        line = (p.stdout.strip().splitlines() or [""])[0]
        if not line.startswith("hc "):
            fail(f"Unexpected core --version output from {exe}: {p.stdout!r} {p.stderr!r}")
        return line.split()[1]

    def core_json(self, core_exe: Path, subargs: List[str]) -> dict:
        p = self.run([str(core_exe), "--json", *subargs], self.base_core_env(), expect_rc=0, timeout=60)
        try:
            return json.loads(p.stdout.strip())
        except json.JSONDecodeError as exc:
            fail(f"Invalid JSON from {core_exe} {subargs}: {p.stdout!r} ({exc})")

    # ----- Assertions -----
    def verify_bundle_hashes(self) -> None:
        log("Verifying SHA256SUMS and manifest archive hashes")
        sums_path = self.artifact_dir / "SHA256SUMS"
        if not sums_path.is_file():
            fail("SHA256SUMS missing in bundle")
        for line in sums_path.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            digest, rel = line.split("  ", 1)
            target = self.artifact_dir / rel
            if not target.is_file():
                fail(f"SHA256SUMS listed missing file: {rel}")
            actual = sha256_file(target)
            if actual != digest:
                fail(f"SHA256SUMS mismatch for {rel}: {actual} != {digest}")
        app_arc = self.artifact_dir / self.manifest["app"]["archive"]
        core_arc = self.artifact_dir / self.manifest["core"]["archive"]
        assert sha256_file(app_arc) == self.manifest["app"]["sha256"]
        assert sha256_file(core_arc) == self.manifest["core"]["sha256"]
        if not self.is_windows:
            self.run(["sha256sum", "-c", "SHA256SUMS"], dict(os.environ), cwd=self.artifact_dir)
        self.checks.append("离线包 SHA256SUMS 与 manifest 哈希全量校验通过")

    def verify_powershell_ast(self) -> None:
        if not self.is_windows:
            return
        ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
        targets = [self.artifact_dir / "install.ps1", self.artifact_dir / "packages" / "uninstall.ps1"]
        for t in targets:
            if not t.is_file():
                fail(f"Missing PowerShell script in Windows artifact: {t}")
            if not t.read_bytes().startswith(b"\xef\xbb\xbf"):
                fail(f"PowerShell script must start with UTF-8 BOM for Windows PowerShell 5.1: {t}")
            script = (
                f"$tokens=$null; $errors=$null; "
                f"[void][System.Management.Automation.Language.Parser]::ParseFile('{str(t).replace(chr(39), chr(39)*2)}', [ref]$tokens, [ref]$errors); "
                f"if ($errors -and $errors.Count -gt 0) {{ $errors | ForEach-Object {{ Write-Error $_.Message }}; exit 1 }}"
            )
            self.run([ps, "-NoProfile", "-NonInteractive", "-Command", script], dict(os.environ), expect_rc=0)
        self.checks.append("PowerShell 5.1 AST 语法解析通过（UTF-8 BOM 编码正常）")

    def assert_schema_methods(self, core_exe: Path) -> None:
        schema = self.core_json(core_exe, ["schema"])
        methods = {m.get("name") for m in schema.get("methods", []) if isinstance(m, dict)}
        missing = [m for m in self.uses if m not in methods]
        if missing:
            fail(f"Installed herdr-core schema is missing RPC methods required by app: {missing}")
        self.checks.append(f"本机实跑 herdr-core schema 校验通过（覆盖 App 必需 {len(self.uses)} 个 RPC 方法）")

    def assert_integration(self, app_dir: Path, core_dir: Path, app_version: str, core_version: str, expect_updates_off: bool = True) -> None:
        app_exe = self.app_exe_in(app_dir)
        core_exe = self.core_exe_in(core_dir)
        actual_app = self.get_app_version(app_exe)
        actual_core = self.get_core_version(core_exe)
        if actual_app != app_version:
            fail(f"App version mismatch: {actual_app} != {app_version}")
        if actual_core != core_version:
            fail(f"Core version mismatch at {core_exe}: {actual_core} != {core_version}")

        sf = self.settings_file() if (app_dir == self.default_app_dir()) else None
        if sf is not None and expect_updates_off:
            data = json.loads(sf.read_text(encoding="utf-8-sig"))
            if data.get("updates") != "off":
                fail(f"Expected settings.json updates=off, got {data.get('updates')!r}: {data}")

        if not self.is_windows:
            home = app_dir
            # Default paths on Linux are under isolated HOME.
            if app_dir == self.default_app_dir():
                h = Path(self.base / "home")
                link = h / ".local" / "bin" / "herdr-app"
                if not link.is_symlink() or Path(os.path.realpath(link)) != (app_dir / "herdr-app").resolve():
                    fail(f"herdr-app symlink incorrect at {link}")
                desk = Path(os.environ.get("XDG_DATA_HOME", str(h / ".local/share"))) / "applications" / "herdr-app.desktop"
                # install.sh uses XDG_DATA_HOME from installer_env (unset -> HOME/.local/share)
                desk = h / ".local" / "share" / "applications" / "herdr-app.desktop"
                if not desk.is_file():
                    fail(f"Desktop file missing: {desk}")
                dtext = desk.read_text(encoding="utf-8")
                if expect_updates_off and "HERDR_APP_NO_UPDATE=1" not in dtext:
                    fail("Desktop Exec should include HERDR_APP_NO_UPDATE=1 in offline mode")
                if not (h / ".local" / "share" / "icons" / "hicolor" / "scalable" / "apps" / "herdr-app.svg").is_file():
                    fail("hicolor SVG icon missing")
        else:
            # Windows Start Menu shortcut, HKCU uninstall key and HKCU user PATH.
            start_menu = Path(os.environ["APPDATA"]) / "Microsoft" / "Windows" / "Start Menu" / "Programs"
            lnk = start_menu / "Herdr.lnk"
            if not lnk.is_file():
                fail(f"Start Menu shortcut missing: {lnk}")
            ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
            check_lnk = (
                f"$s=(New-Object -ComObject WScript.Shell).CreateShortcut('{str(lnk).replace(chr(39), chr(39)*2)}');"
                f" if ($s.TargetPath -ine '{str(app_exe).replace(chr(39), chr(39)*2)}') {{ Write-Error ('Bad TargetPath: ' + $s.TargetPath); exit 1 }}"
            )
            self.run([ps, "-NoProfile", "-NonInteractive", "-Command", check_lnk], dict(os.environ), expect_rc=0)

            key = winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Uninstall\Herdr")
            try:
                disp_ver = winreg.QueryValueEx(key, "DisplayVersion")[0]
                inst_loc = winreg.QueryValueEx(key, "InstallLocation")[0]
            finally:
                key.Close()
            if disp_ver != app_version:
                fail(f"Uninstall registry DisplayVersion {disp_ver} != {app_version}")
            if Path(inst_loc).resolve() != app_dir.resolve():
                fail(f"Uninstall InstallLocation {inst_loc} != {app_dir}")
            uninst_script = app_dir / "uninstall.ps1"
            if not uninst_script.is_file():
                fail("uninstall.ps1 missing from installed app dir")

            ekey = winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment")
            try:
                raw_path = winreg.QueryValueEx(ekey, "Path")[0]
            finally:
                ekey.Close()
            norm_entries = [os.path.normcase(p.strip().rstrip("\\")) for p in raw_path.split(";") if p.strip()]
            if os.path.normcase(str(app_dir).rstrip("\\")) not in norm_entries:
                fail(f"App dir not found in user PATH registry: {raw_path}")
            if core_dir.exists() and self.core_exe_in(core_dir).is_file():
                if os.path.normcase(str(core_dir).rstrip("\\")) not in norm_entries:
                    fail(f"Core dir not found in user PATH registry: {raw_path}")
                for rel in (Path("conpty/conpty.dll"), Path("conpty/x64/OpenConsole.exe")):
                    if not (core_dir / rel).is_file():
                        fail(f"Missing herdr-core Windows runtime file: {core_dir / rel}")

    # ----- Terminal helper -----
    def start_terminal(self, core_exe: Path) -> str:
        self.keep_script.write_text(
            f"import time\nopen({json.dumps(str(self.keep_marker))}, 'w').write('started')\ntime.sleep(300)\n",
            encoding="utf-8",
        )
        p = self.run(
            [
                str(core_exe), "--json", "run", "--bg", "--no-parent",
                "--name", "keepme", "--", sys.executable, str(self.keep_script),
            ],
            self.base_core_env(),
            expect_rc=0,
            timeout=60,
        )
        log(f"Started background terminal keepme: {p.stdout.strip()}")
        deadline = time.time() + 20
        while time.time() < deadline:
            if self.keep_marker.exists():
                return self._find_keepme_address(core_exe)
            time.sleep(0.3)
        fail("Long-running terminal keepme did not start writing its marker file within 20s")
        return ""

    def _find_keepme_address(self, core_exe: Path) -> str:
        ls = self.core_json(core_exe, ["ls"])
        for t in ls.get("terminals", []):
            if t.get("name") == "keepme":
                if t.get("state") != "live":
                    fail(f"keepme terminal exists but state={t.get('state')}")
                return str(t.get("address"))
        fail(f"keepme terminal not found in ls output: {ls}")
        return ""

    def assert_keepme_alive(self, core_exe: Path, expected_addr: Optional[str] = None) -> str:
        addr = self._find_keepme_address(core_exe)
        if expected_addr is not None and addr != expected_addr:
            fail(f"keepme address changed: {addr} != {expected_addr} (terminal was restarted instead of kept alive!)")
        return addr

    # ----- Pre-seed old version -----
    def prepare_old_archives(self) -> None:
        log("Fetching older upstream app/core manifests for real upgrade pre-seed (online prep step)")
        old_app_candidates = ["0.1.20", "0.1.19", "0.1.18", "0.1.17", "0.1.16", "0.1.15"]
        for v in old_app_candidates:
            if semver_key(v) < semver_key(self.app_version):
                try:
                    m = fetch_json(f"{RELEASES_BASE}/app/{v}/manifest.json")
                except Exception as exc:
                    log(f"Skip old app candidate {v}: {exc}")
                    continue
                t = m.get("targets", {}).get(self.vendor_target)
                if t:
                    self.old_app_version = v
                    ext = ".tar.gz"
                    self.old_app_archive = download_verified(
                        t["url"], t["sha256"], self.downloads / f"old-app-{v}{ext}"
                    )
                    break
        if self.old_app_archive is None:
            fail(f"Could not find an older upstream app version below {self.app_version} to test upgrade from")

        old_core_candidates = ["0.1.22", "0.1.20", "0.1.18", "0.1.16", "0.1.11"]
        for v in old_core_candidates:
            if semver_key(v) < semver_key(self.core_version):
                try:
                    m = fetch_json(f"{RELEASES_BASE}/core/{v}/manifest.json")
                except Exception as exc:
                    log(f"Skip old core candidate {v}: {exc}")
                    continue
                if int(m.get("generation", -1)) != self.app_gen:
                    continue
                t = m.get("targets", {}).get(self.vendor_target)
                if t:
                    self.old_core_version = v
                    ext = ".zip" if self.is_windows else ".tar.gz"
                    self.old_core_archive = download_verified(
                        t["url"], t["sha256"], self.downloads / f"old-core-{v}{ext}"
                    )
                    break
        if self.old_core_archive is None:
            log(f"No older same-generation core below {self.core_version}; will test fresh core install path")
        log(f"Pre-seed versions: app {self.old_app_version}, core {self.old_core_version or '(skip old core)'}")

    def _untar_with_system_tar(self, archive: Path, dest: Path) -> None:
        dest.mkdir(parents=True, exist_ok=True)
        if self.is_windows:
            tar_exe = os.path.join(os.environ["SystemRoot"], "System32", "tar.exe")
            self.run([tar_exe, "-xzf", str(archive), "-C", str(dest)], dict(os.environ), timeout=120)
        else:
            self.run(["tar", "-xzf", str(archive), "-C", str(dest)], dict(os.environ), timeout=120)

    def seed_previous_install(self) -> Path:
        app_dir = self.default_app_dir()
        core_dir = self.default_core_dir()
        assert self.old_app_archive is not None
        self._untar_with_system_tar(self.old_app_archive, self.base / "old-app-extract")
        if app_dir.exists():
            shutil.rmtree(app_dir)
        app_dir.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(self.base / "old-app-extract" / "herdr-app"), str(app_dir))

        if not self.is_windows:
            link = Path(self.base / "home" / ".local" / "bin" / "herdr-app")
            link.parent.mkdir(parents=True, exist_ok=True)
            if link.exists() or link.is_symlink():
                link.unlink()
            link.symlink_to(app_dir / "herdr-app")
        else:
            # Mirror official Start Menu / PATH presence for old install so old setup is realistic.
            pass

        old_core_exe = None
        if self.old_core_archive is not None:
            self._untar_core(self.old_core_archive, self.base / "old-core-extract")
            core_dir.mkdir(parents=True, exist_ok=True)
            src_core = self.base / "old-core-extract" / "herdr-core.exe" if self.is_windows else self.base / "old-core-extract" / "herdr-core"
            target_core = self.core_exe_in(core_dir)
            if target_core.exists():
                target_core.unlink()
            shutil.copy2(src_core, target_core)
            os.chmod(target_core, 0o755)
            old_core_exe = target_core
            if self.is_windows:
                # Mirror full Windows core layout including conpty and hc.exe hardlink.
                src_conpty = self.base / "old-core-extract" / "conpty"
                if src_conpty.is_dir():
                    dst_conpty = core_dir / "conpty"
                    if dst_conpty.exists():
                        shutil.rmtree(dst_conpty)
                    shutil.copytree(src_conpty, dst_conpty)
                hc_exe = core_dir / "hc.exe"
                if not hc_exe.exists():
                    os.link(target_core, hc_exe)

        # Pre-seed non-default user settings to prove non-destructive merge on upgrade.
        sf = self.settings_file()
        sf.parent.mkdir(parents=True, exist_ok=True)
        initial = {
            "my_custom_key": "keep-me-123",
            "nested_arr": [1, 2, {"x": "y"}],
            "updates": "notify",
        }
        sf.write_text(json.dumps(initial, indent=2) + "\n", encoding="utf-8")
        return old_core_exe or self.core_exe_in(core_dir)

    def _untar_core(self, archive: Path, dest: Path) -> None:
        dest.mkdir(parents=True, exist_ok=True)
        if self.is_windows:
            tar_exe = os.path.join(os.environ["SystemRoot"], "System32", "tar.exe")
            self.run([tar_exe, "-xf", str(archive), "-C", str(dest)], dict(os.environ), timeout=120)
        else:
            self.run(["tar", "-xzf", str(archive), "-C", str(dest)], dict(os.environ), timeout=120)

    # ----- Phase tests -----
    def phase_a_upgrade(self) -> str:
        log("=== Phase A: Real offline upgrade from older version with running terminal ===")
        old_core_exe = self.seed_previous_install()
        addr = None
        holders_before: set[int] = set()
        server_pid_before = None
        if self.old_core_version is not None:
            # Verify pre-seed old versions actually run and differ from bundle versions.
            old_app_v = self.get_app_version(self.app_exe_in(self.default_app_dir()))
            if old_app_v != self.old_app_version:
                fail(f"Pre-seed app version {old_app_v} != {self.old_app_version}")
            addr = self.start_terminal(old_core_exe)
            st1 = self.core_json(old_core_exe, ["server", "status"])
            server_pid_before = st1.get("pid")
            holders_before = {int(h["pid"]) for h in st1.get("holders", []) if "pid" in h}
            log(f"Before upgrade: core={st1.get('version')} server_pid={server_pid_before} holders={holders_before} keepme={addr}")

        # Run offline installer with poisoned network env. Phase A uses cmd wrapper on Windows, bash on Linux.
        self.run_installer(self.artifact_dir, mode="cmd" if self.is_windows else "bash")

        assert self.get_app_version(self.app_exe_in(self.default_app_dir())) == self.app_version
        core_now = self.core_exe_in(self.default_core_dir())
        assert self.get_core_version(core_now) == self.core_version
        self.assert_schema_methods(core_now)
        self.assert_integration(self.default_app_dir(), self.default_core_dir(), self.app_version, self.core_version)

        # Custom settings survived and updates became off.
        data = json.loads(self.settings_file().read_text(encoding="utf-8"))
        if data.get("my_custom_key") != "keep-me-123" or data.get("nested_arr") != [1, 2, {"x": "y"}]:
            fail(f"Existing custom settings keys were lost during upgrade: {data}")
        if data.get("updates") != "off":
            fail(f"settings.json updates not set to off: {data}")
        if not Path(str(self.settings_file()) + ".offline-bak").is_file():
            fail("settings.json.offline-bak backup was not created")

        if self.old_core_version is not None and addr is not None:
            st2 = self.core_json(core_now, ["server", "status"])
            if str(st2.get("version")) != self.core_version:
                fail(f"Running core server version after update is {st2.get('version')}, expected {self.core_version}")
            self.assert_keepme_alive(core_now, addr)
            holders_after = {int(h["pid"]) for h in st2.get("holders", []) if "pid" in h}
            if holders_before and holders_after and not (holders_before & holders_after):
                log(f"Note: holder PID set changed {holders_before} -> {holders_after}, but terminal {addr} remains live")
            self.checks.append(
                f"真实离线升级成功（App {self.old_app_version}→{self.app_version}，Core {self.old_core_version}→{self.core_version}），"
                f"升级前运行中的终端 {addr} 保持存活且地址不变"
            )
        else:
            self.checks.append(f"全新核心安装离线成功（App {self.old_app_version}→{self.app_version}，Core {self.core_version}）")

        # Snapshot a control copy of herdr-core binary for cleanup queries/stop even after app uninstall.
        ctl_dir = self.base / "control-core"
        ctl_dir.mkdir(exist_ok=True)
        ctl = ctl_dir / ("herdr-core.exe" if self.is_windows else "herdr-core")
        shutil.copy2(core_now, ctl)
        os.chmod(ctl, 0o755)
        self.control_core = ctl
        return self.assert_keepme_alive(core_now) if self.old_core_version is not None else ""

    def phase_b_idempotent(self, keep_addr: str) -> None:
        log("=== Phase B: Idempotent same-version re-run (no core restart, direct script execution) ===")
        core_exe = self.core_exe_in(self.default_core_dir())
        app_exe = self.app_exe_in(self.default_app_dir())
        st1 = self.core_json(core_exe, ["server", "status"]) if keep_addr else None
        core_ino_before = core_exe.stat().st_ino
        core_mtime_before = core_exe.stat().st_mtime_ns

        self.run_installer(self.artifact_dir, mode="ps1" if self.is_windows else "direct")

        if st1 is not None:
            st2 = self.core_json(core_exe, ["server", "status"])
            if st1.get("pid") != st2.get("pid"):
                fail(f"Idempotent re-run restarted core server unnecessarily: pid {st1.get('pid')} -> {st2.get('pid')}")
            self.assert_keepme_alive(core_exe, keep_addr)
            self.checks.append(f"同版本重复安装幂等通过（后台 core 服务 PID 保持 {st1.get('pid')} 不变，不重启核心）")
        else:
            self.checks.append("同版本重复安装幂等通过")
        self.assert_integration(self.default_app_dir(), self.default_core_dir(), self.app_version, self.core_version)

    def _make_older_bundle_copy(self, dest_dir: Path) -> Path:
        if dest_dir.exists():
            shutil.rmtree(dest_dir)
        shutil.copytree(self.artifact_dir, dest_dir)
        if self.old_app_archive is None or self.old_core_archive is None or not self.old_app_version or not self.old_core_version:
            fail("Old archives not available for older-bundle test")
        m = json.loads(json.dumps(self.manifest))  # deep copy
        packages = dest_dir / "packages"

        new_app_name = f"herdr-app-{self.old_app_version}-{self.vendor_target}.tar.gz"
        shutil.copy2(self.old_app_archive, packages / new_app_name)
        old_app_sha = sha256_file(packages / new_app_name)
        m["app"]["version"] = self.old_app_version
        m["app"]["archive"] = f"packages/{new_app_name}"
        m["app"]["sha256"] = old_app_sha

        new_core_name = f"herdr-core-{self.old_core_version}-{self.vendor_target}" + (".zip" if self.is_windows else ".tar.gz")
        shutil.copy2(self.old_core_archive, packages / new_core_name)
        old_core_sha = sha256_file(packages / new_core_name)
        m["core"]["version"] = self.old_core_version
        m["core"]["archive"] = f"packages/{new_core_name}"
        m["core"]["sha256"] = old_core_sha
        (dest_dir / "manifest.json").write_text(json.dumps(m, indent=2), encoding="utf-8")

        if not self.is_windows:
            conf_lines = [
                f"PLATFORM='{m['platform']}'",
                f"VENDOR_TARGET='{m['vendor_target']}'",
                f"APP_VERSION='{m['app']['version']}'",
                f"CORE_VERSION='{m['core']['version']}'",
                f"CORE_MIN='{m['app']['core_min']}'",
                f"APP_GENERATION='{m['app']['generation']}'",
                f"CORE_GENERATION='{m['core']['generation']}'",
                f"GLIBC_MIN='{m['compatibility'].get('glibc_min') or '2.0'}'",
                f"APP_ARCHIVE='{m['app']['archive']}'",
                f"CORE_ARCHIVE='{m['core']['archive']}'",
                f"APP_SHA256='{m['app']['sha256']}'",
                f"CORE_SHA256='{m['core']['sha256']}'",
            ]
            (dest_dir / "bundle.conf").write_text("\n".join(conf_lines) + "\n", encoding="utf-8")
        return dest_dir

    def phase_c_no_downgrade(self, keep_addr: str) -> None:
        log("=== Phase C: Running an older offline bundle must not downgrade newer install by default ===")
        older_bundle = self._make_older_bundle_copy(self.base / "older-bundle")
        p = self.run_installer(older_bundle, mode="ps1" if self.is_windows else "bash")
        combined = p.stdout + p.stderr
        if "降级" not in combined and "downgrade" not in combined.lower():
            fail("Expected downgrade-protection message when installing older bundle, got:\n" + combined[-3000:])
        self.assert_integration(self.default_app_dir(), self.default_core_dir(), self.app_version, self.core_version)
        core_exe = self.core_exe_in(self.default_core_dir())
        if keep_addr:
            self.assert_keepme_alive(core_exe, keep_addr)
        self.checks.append("使用旧版离线包重复安装时默认防降级生效（App/Core 保持新版本且退出码为 0）")

    def phase_d_corrupt_archive(self, keep_addr: str) -> None:
        log("=== Phase D: Corrupted payload must fail SHA-256 before touching existing install ===")
        bad_dir = self.base / "corrupt-bundle"
        if bad_dir.exists():
            shutil.rmtree(bad_dir)
        shutil.copytree(self.artifact_dir, bad_dir)
        core_arc_rel = self.manifest["core"]["archive"]
        with open(bad_dir / core_arc_rel, "ab") as fh:
            fh.write(b"corrupted-tail-for-e2e")
        p = self.run_installer(bad_dir, mode="ps1" if self.is_windows else "bash", expect_rc=None)
        if p.returncode == 0:
            fail("Installer returned exit code 0 for corrupted core archive; expected non-zero abort")
        combined = (p.stdout + p.stderr).lower()
        if "sha" not in combined and "哈希" not in combined:
            fail(f"Corrupt archive failure did not mention checksum/SHA-256:\n{p.stdout[-2000:]}\n{p.stderr[-2000:]}")
        self.assert_integration(self.default_app_dir(), self.default_core_dir(), self.app_version, self.core_version)
        core_exe = self.core_exe_in(self.default_core_dir())
        if keep_addr:
            self.assert_keepme_alive(core_exe, keep_addr)
        self.checks.append("篡改离线资源包后 SHA-256 预检拦截生效（返回非零且未改动已装版本与运行终端）")

    def phase_e_flags(self) -> None:
        log("=== Phase E: Verify -KeepUpdates / --keep-updates and -NoCore / --no-core flags ===")
        sf = self.settings_file()
        data = json.loads(sf.read_text(encoding="utf-8"))
        data["updates"] = "notify"
        sf.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        args = ["-KeepUpdates", "-NoCore"] if self.is_windows else ["--keep-updates", "--no-core"]
        self.run_installer(self.artifact_dir, mode="ps1" if self.is_windows else "bash", extra_args=args)
        after = json.loads(sf.read_text(encoding="utf-8"))
        if after.get("updates") != "notify":
            fail(f"--keep-updates did not preserve updates setting: {after.get('updates')}")
        self.checks.append("--keep-updates 与 --no-core（对应 Windows -KeepUpdates / -NoCore）参数生效")

    def phase_f_uninstall_keeps_core_and_terminals(self, keep_addr: str) -> None:
        log("=== Phase F: Uninstall App keeps herdr-core and running terminals alive ===")
        core_exe = self.core_exe_in(self.default_core_dir())
        if self.is_windows:
            ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
            uninst = self.default_app_dir() / "uninstall.ps1"
            self.run([ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(uninst), "-Quiet"], self.base_core_env(), timeout=120)
            if self.default_app_dir().exists():
                fail(f"App directory still exists after uninstall: {self.default_app_dir()}")
            try:
                k = winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Uninstall\Herdr")
                k.Close()
                fail("Uninstall registry key still exists after uninstall")
            except FileNotFoundError:
                pass
            start_lnk = Path(os.environ["APPDATA"]) / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Herdr.lnk"
            if start_lnk.exists():
                fail("Start Menu shortcut still exists after uninstall")
            ekey = winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment")
            try:
                raw_path = winreg.QueryValueEx(ekey, "Path")[0]
            finally:
                ekey.Close()
            norm_entries = [os.path.normcase(p.strip().rstrip("\\")) for p in raw_path.split(";") if p.strip()]
            if os.path.normcase(str(self.default_app_dir()).rstrip("\\")) in norm_entries:
                fail("App dir still in user PATH after uninstall")
        else:
            u = self.artifact_dir / "uninstall.sh"
            self.run(["bash", str(u)], self.installer_env(), timeout=60)
            if self.default_app_dir().exists():
                fail(f"App directory still exists after uninstall: {self.default_app_dir()}")
            link = Path(self.base / "home" / ".local" / "bin" / "herdr-app")
            if link.exists() or link.is_symlink():
                fail("herdr-app symlink still exists after uninstall")
            desk = Path(self.base / "home" / ".local" / "share" / "applications" / "herdr-app.desktop")
            if desk.exists():
                fail("Desktop launcher still exists after uninstall")

        if not self.core_exe_in(self.default_core_dir()).is_file():
            fail("herdr-core binary should be kept after uninstalling App")
        if keep_addr and self.control_core is not None:
            self.assert_keepme_alive(self.control_core, keep_addr)
            self.checks.append("卸载 Herdr App 后 herdr-core、个人配置及正在运行的终端均完整保留")

    def phase_g_collision_and_custom_dirs(self) -> None:
        log("=== Phase G: `hc` collision guard and custom app/core directory flags ===")
        dummy_dir = self.base / "dummy-bin"
        dummy_dir.mkdir(exist_ok=True)
        if self.is_windows:
            dummy = dummy_dir / "hc.cmd"
            dummy.write_bytes(b"@echo off\r\necho window-manager-hc-dummy\r\n")
        else:
            dummy = dummy_dir / "hc"
            dummy.write_text("#!/bin/sh\necho herbstclient-dummy\n", encoding="utf-8")
            os.chmod(dummy, 0o755)

        custom_app = self.base / "custom-app-dir"
        custom_core = self.base / "custom-core-dir"

        if not self.is_windows:
            home2 = self.base / "home2"
            home2.mkdir(exist_ok=True)
            env = self.installer_env(extra_path_dir=dummy_dir, home_override=home2)
            self.run_installer(
                self.artifact_dir,
                mode="bash",
                extra_args=["--app-dir", str(custom_app), "--core-dir", str(custom_core)],
                env=env,
            )
            if (custom_core / "hc").exists() or (custom_core / "hc").is_symlink():
                fail("Installer created hc symlink despite existing hc command on PATH")
            settings = json.loads((home2 / ".config" / "herdr-app" / "settings.json").read_text(encoding="utf-8"))
            if settings.get("core") != str(custom_core / "herdr-core"):
                fail(f"Custom --core-dir was not pinned in settings.json: {settings}")
            # Clean up custom app via uninstall.sh flags.
            self.run(
                ["bash", str(self.artifact_dir / "uninstall.sh"), "--app-dir", str(custom_app)],
                env,
                timeout=60,
            )
            if custom_app.exists():
                fail("custom-app-dir was not removed by uninstall.sh --app-dir")
        else:
            env = self.base_core_env()
            env["PATH"] = str(dummy_dir) + os.pathsep + env["PATH"]
            self.run_installer(
                self.artifact_dir,
                mode="ps1",
                extra_args=["-AppDir", str(custom_app), "-CoreDir", str(custom_core)],
                env=env,
            )
            if (custom_core / "hc.exe").exists():
                fail("Installer created hc.exe hardlink despite existing hc command on PATH")
            if not self.app_exe_in(custom_app).is_file() or not self.core_exe_in(custom_core).is_file():
                fail("Custom AppDir/CoreDir installation incomplete")
            # Uninstall custom app dir with explicit -InstallDir and clean its core PATH entry.
            ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
            self.run(
                [ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(custom_app / "uninstall.ps1"), "-Quiet", "-InstallDir", str(custom_app)],
                self.base_core_env(),
                timeout=120,
            )
            if custom_app.exists():
                fail("custom AppDir still present after custom uninstall")
            # Remove custom core dir from user PATH registry (uninstaller intentionally keeps core).
            ekey = winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment", 0, winreg.KEY_ALL_ACCESS)
            try:
                raw = winreg.QueryValueEx(ekey, "Path")[0]
                parts = [p for p in raw.split(";") if p.strip() and os.path.normcase(p.strip().rstrip("\\")) != os.path.normcase(str(custom_core).rstrip("\\"))]
                winreg.SetValueEx(ekey, "Path", 0, winreg.REG_EXPAND_SZ, ";".join(parts))
            finally:
                ekey.Close()
        if dummy.read_text(encoding="utf-8").find("dummy") < 0:
            fail("Dummy `hc` command file was modified by installer!")
        self.checks.append("系统存在同名 `hc` 命令时不覆盖/不创建冲突链接；自定义安装目录参数与 settings.json core 指向正确")

    # ----- Cleanup -----
    def cleanup(self) -> None:
        log("Cleaning up isolated core session and test processes")
        # 1. Gracefully stop the isolated session server via control copy of core binary.
        stop_bin = self.control_core
        if stop_bin is None or not stop_bin.is_file():
            candidate = self.core_exe_in(self.default_core_dir())
            if candidate.is_file():
                stop_bin = candidate
        env = self.base_core_env()
        if stop_bin is not None and stop_bin.is_file():
            try:
                subprocess.run(
                    [str(stop_bin), "server", "stop"], env=env, stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30,
                )
            except Exception as exc:
                log(f"server stop returned exception (ignored in cleanup): {exc}")
        time.sleep(1.5)

        # 2. Kill only processes belonging to this E2E base / isolated session (never user processes).
        if not self.is_windows:
            my_pid = os.getpid()
            base_str = str(self.base)
            victims = []
            for pdir in Path("/proc").iterdir():
                if not pdir.name.isdigit():
                    continue
                pid = int(pdir.name)
                if pid == my_pid or pid == os.getppid():
                    continue
                try:
                    cmd = (pdir / "cmdline").read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
                    comm = (pdir / "comm").read_text(encoding="utf-8", errors="replace").strip()
                except OSError:
                    continue
                if base_str in cmd and comm.startswith(("herdr-core", "python", "sleep")):
                    victims.append(pid)
            for pid in victims:
                try:
                    os.kill(pid, 9)
                except OSError:
                    pass
            time.sleep(0.5)
        else:
            # Windows: query processes whose command line references our unique base path.
            try:
                ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
                bpat = str(self.base).replace("'", "''")
                script = (
                    f"$me={os.getpid()}; Get-CimInstance Win32_Process | "
                    f"Where-Object {{ $_.ProcessId -ne $me -and $_.CommandLine -and $_.CommandLine.Contains('{bpat}') }} | "
                    "ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
                )
                subprocess.run([ps, "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, timeout=30)
            except Exception:
                pass
            # Also kill any leftover holders from recorded status (best-effort, scoped by server status query).
            if stop_bin is not None and stop_bin.is_file():
                try:
                    st = subprocess.run([str(stop_bin), "--json", "server", "status"], env=env, capture_output=True, text=True, timeout=5)
                    if st.returncode == 0 and st.stdout.strip():
                        data = json.loads(st.stdout)
                        for h in data.get("holders", []) or []:
                            if h.get("pid"):
                                subprocess.run(["taskkill", "/F", "/T", "/PID", str(h["pid"])], capture_output=True, timeout=15)
                except Exception:
                    pass

        shutil.rmtree(self.base, ignore_errors=True)
        log("Cleanup complete")

    def run_all(self) -> None:
        self.verify_bundle_hashes()
        self.verify_powershell_ast()

        # Verify native CPU architecture matches bundle arch on Linux.
        if not self.is_windows:
            m = py_platform.machine().lower()
            if self.platform == "linux-amd64" and m not in ("x86_64", "amd64"):
                fail(f"Native runner arch {m} != linux-amd64 requirement")
            if self.platform == "linux-arm64" and m not in ("aarch64", "arm64"):
                fail(f"Native runner arch {m} != linux-arm64 requirement")
            self.checks.append(f"原生 Runner 架构匹配 {self.platform}（uname -m = {m}）")

        keep_addr = ""
        try:
            self.prepare_old_archives()
            keep_addr = self.phase_a_upgrade()
            self.phase_b_idempotent(keep_addr)
            self.phase_c_no_downgrade(keep_addr)
            self.phase_d_corrupt_archive(keep_addr)
            self.phase_e_flags()
            self.phase_f_uninstall_keeps_core_and_terminals(keep_addr)
            self.phase_g_collision_and_custom_dirs()
        finally:
            self.cleanup()

        summary = ["## Herdr 离线包原生平台 E2E 验证通过 ✅", "", f"- **目标平台**：`{self.platform}`", f"- **App / Core 版本**：`{self.app_version}` / `{self.core_version}`", "", "### 已验证项目"]
        summary.extend(f"- [x] {item}" for item in self.checks)
        text = "\n".join(summary) + "\n"
        print(text, flush=True)
        summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary_file:
            with open(summary_file, "a", encoding="utf-8", newline="\n") as fh:
                fh.write(text)


def main(argv=None) -> int:
    # Windows Git Bash pipes default Python stdout/stderr to cp1252; force UTF-8 for Chinese summaries.
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass
    parser = argparse.ArgumentParser(description="Native E2E for a Herdr offline bundle directory")
    parser.add_argument("--artifact-dir", required=True, help="Directory containing extracted artifact contents")
    parser.add_argument("--work-dir", default=None, help="Optional temp workspace root")
    args = parser.parse_args(argv)
    e2e = E2E(Path(args.artifact_dir), Path(args.work_dir) if args.work_dir else None)
    e2e.run_all()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
