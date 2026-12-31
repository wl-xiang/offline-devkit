"""Behavioral tests for Linux install.sh / uninstall.sh using isolated HOME and stub binaries.

No network access is used. All child processes receive a clean environment and PATH that
excludes the real user's ~/.local/bin, so tests never touch a real Herdr installation.
"""

from __future__ import annotations

import io
import json
import os
import platform as py_platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[1]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from herdr_builder.common import sha256_file  # noqa: E402
from herdr_builder.package import TEMPLATE_DIR, write_bundle_conf  # noqa: E402


CORE_STUB_TEMPLATE = r'''#!/usr/bin/env python3
import os, sys, shutil
VER = "__VER__"
LOG = os.environ.get("STUB_CORE_LOG", "")
def log_line(s):
    if LOG:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(s + "\n")
args = sys.argv[1:]
if args and args[0] in ("--version", "-V"):
    print("hc " + VER)
    sys.exit(0)
if args and args[0] == "update":
    log_line("update " + " ".join(args))
    src = None
    i = 1
    while i < len(args):
        if args[i] == "--from" and i + 1 < len(args):
            src = args[i + 1]
            i += 2
        else:
            i += 1
    if not src or not os.path.isfile(src):
        sys.stderr.write("missing --from\n")
        sys.exit(2)
    me = os.path.abspath(__file__)
    tmp = me + ".newtmp"
    shutil.copyfile(src, tmp)
    os.chmod(tmp, 0o755)
    os.replace(tmp, me)
    print('{"now":"hc __VER__","restarted":true}')
    sys.exit(0)
print("hc stub " + VER)
'''


def make_app_script(version: str) -> bytes:
    return (
        "#!/usr/bin/env bash\n"
        'if [ "${1:-}" = "--version" ] || [ "${1:-}" = "-V" ]; then\n'
        f"    printf 'herdr-app %s\\n' '{version}'\n"
        "    exit 0\n"
        "fi\n"
        f"printf 'stub herdr-app {version}\\n'\n"
    ).encode("utf-8")


def make_core_script(version: str) -> bytes:
    return CORE_STUB_TEMPLATE.replace("__VER__", version).encode("utf-8")


def _tar_add_bytes(tf: tarfile.TarFile, name: str, data: bytes, mode: int = 0o644) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    tf.addfile(info, io.BytesIO(data))


@unittest.skipUnless(py_platform.system() == "Linux", "install.sh behavioral tests require Linux")
class TestLinuxInstallSh(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp(prefix="htest-", dir="/tmp"))
        self.home = self.base / "home"
        self.xdg_data = self.base / "xdg-data"
        self.xdg_cfg = self.base / "xdg-cfg"
        self.app_cfg = self.base / "app-cfg"
        self.tmp_dir = self.base / "tmp"
        self.stub_log = self.base / "core-calls.log"
        for d in (self.home, self.xdg_data, self.xdg_cfg, self.app_cfg, self.tmp_dir):
            d.mkdir(parents=True, exist_ok=True)
        self.clean_path = "/usr/bin:/bin"

    def tearDown(self):
        # Restore write permissions on any directories made read-only in tests.
        for root, dirs, _ in os.walk(self.base):
            for d in dirs:
                try:
                    os.chmod(os.path.join(root, d), 0o755)
                except OSError:
                    pass
        shutil.rmtree(self.base, ignore_errors=True)

    def _make_bundle(self, name: str, app_ver: str, core_ver: str, glibc_min: str = "2.0") -> Path:
        bdir = self.base / name
        (bdir / "packages").mkdir(parents=True, exist_ok=True)
        app_arc = bdir / "packages" / f"app-{app_ver}.tar.gz"
        core_arc = bdir / "packages" / f"core-{core_ver}.tar.gz"
        with tarfile.open(app_arc, "w:gz") as tf:
            _tar_add_bytes(tf, "herdr-app/herdr-app", make_app_script(app_ver), 0o755)
            _tar_add_bytes(tf, "herdr-app/herdr-app.svg", b"<svg/>", 0o644)
        with tarfile.open(core_arc, "w:gz") as tf:
            _tar_add_bytes(tf, "herdr-core", make_core_script(core_ver), 0o755)

        shutil.copyfile(TEMPLATE_DIR / "install.sh", bdir / "install.sh")
        shutil.copyfile(TEMPLATE_DIR / "uninstall.sh", bdir / "uninstall.sh")
        os.chmod(bdir / "install.sh", 0o755)
        os.chmod(bdir / "uninstall.sh", 0o755)

        write_bundle_conf(
            bdir,
            {
                "PLATFORM": "linux-amd64",
                "VENDOR_TARGET": "linux-x86_64",
                "APP_VERSION": app_ver,
                "CORE_VERSION": core_ver,
                "CORE_MIN": "0.1.11",
                "APP_GENERATION": "1",
                "CORE_GENERATION": "1",
                "GLIBC_MIN": glibc_min,
                "APP_ARCHIVE": f"packages/{app_arc.name}",
                "CORE_ARCHIVE": f"packages/{core_arc.name}",
                "APP_SHA256": sha256_file(app_arc),
                "CORE_SHA256": sha256_file(core_arc),
            },
        )
        return bdir

    def _env(self, extra_path: str = "", home: Path | None = None) -> dict:
        h = home or self.home
        env = {
            "HOME": str(h),
            "XDG_DATA_HOME": str(h / ".local" / "share") if home else str(self.xdg_data),
            "XDG_CONFIG_HOME": str(h / ".config") if home else str(self.xdg_cfg),
            "HERDR_APP_HOME": str(h / ".config" / "herdr-app") if home else str(self.app_cfg),
            "TMPDIR": str(self.tmp_dir),
            "PATH": (extra_path + ":" if extra_path else "") + self.clean_path,
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "STUB_CORE_LOG": str(self.stub_log),
        }
        return env

    def _run_install(self, bdir: Path, args=(), expect_rc: int = 0, env=None):
        p = subprocess.run(
            ["bash", str(bdir / "install.sh"), *args],
            env=env or self._env(),
            capture_output=True,
            text=True,
            timeout=60,
        )
        if p.returncode != expect_rc:
            self.fail(
                f"install.sh rc={p.returncode}, expected {expect_rc}\n"
                f"args={args}\n--- stdout ---\n{p.stdout}\n--- stderr ---\n{p.stderr}"
            )
        return p

    def _app_bin(self) -> Path:
        return self.xdg_data / "herdr-app" / "herdr-app"

    def _core_bin(self) -> Path:
        return self.home / ".local" / "bin" / "herdr-core"

    def _stub_version(self, exe: Path) -> str:
        return subprocess.check_output([str(exe), "--version"], env=self._env(), text=True).strip()

    def _read_update_calls(self) -> list[str]:
        if not self.stub_log.exists():
            return []
        return [line for line in self.stub_log.read_text(encoding="utf-8").splitlines() if line.strip()]

    def test_01_fresh_install_idempotent_and_settings_preserved(self):
        self.app_cfg.mkdir(parents=True, exist_ok=True)
        original_settings = '{\n  "theme": "my-dark",\n  "updates": "auto",\n  "nested": {"k": [1, 2, 3]}\n}\n'
        (self.app_cfg / "settings.json").write_text(original_settings, encoding="utf-8")

        bdir = self._make_bundle("b1", "1.2.3", "4.5.6")
        self._run_install(bdir)

        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.2.3")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.5.6")
        self.assertTrue((self.home / ".local" / "bin" / "herdr-app").is_symlink())
        self.assertTrue((self.home / ".local" / "bin" / "hc").is_symlink())
        desktop = (self.xdg_data / "applications" / "herdr-app.desktop").read_text(encoding="utf-8")
        self.assertIn("Exec=env HERDR_APP_NO_UPDATE=1 ", desktop)
        self.assertIn("Icon=herdr-app", desktop)
        self.assertTrue((self.xdg_data / "icons" / "hicolor" / "scalable" / "apps" / "herdr-app.svg").is_file())

        merged = json.loads((self.app_cfg / "settings.json").read_text(encoding="utf-8"))
        self.assertEqual(merged["theme"], "my-dark")
        self.assertEqual(merged["nested"], {"k": [1, 2, 3]})
        self.assertEqual(merged["updates"], "off")
        backup = (self.app_cfg / "settings.json.offline-bak").read_text(encoding="utf-8")
        self.assertEqual(backup, original_settings)

        # Idempotent re-run via direct ./install.sh execution (tests executable bit): no core update call.
        calls_before = self._read_update_calls()
        self.assertEqual(calls_before, [], f"Fresh install should not run update --from, got {calls_before}")
        inode_before = self._core_bin().stat().st_ino
        (self.xdg_data / "applications" / "herdr-app.desktop").unlink()
        subprocess.run(
            [str(bdir / "install.sh")], env=self._env(), check=True, capture_output=True, text=True, timeout=60
        )
        self.assertEqual(self._read_update_calls(), calls_before)
        self.assertEqual(self._core_bin().stat().st_ino, inode_before)
        self.assertTrue((self.xdg_data / "applications" / "herdr-app.desktop").is_file())

    def test_02_upgrade_from_older_and_downgrade_protection(self):
        old_b = self._make_bundle("old", "1.0.0", "4.0.0")
        new_b = self._make_bundle("new", "1.2.3", "4.5.6")
        self._run_install(old_b)
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.0.0")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.0.0")

        self.stub_log.write_text("", encoding="utf-8")
        self._run_install(new_b)
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.2.3")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.5.6")
        self.assertEqual(len(self._read_update_calls()), 1, "Core upgrade should call update --from once")

        # Re-running older bundle must not downgrade newer app/core.
        p = self._run_install(old_b)
        self.assertIn("默认不降级", p.stdout + p.stderr)
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.2.3")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.5.6")

        # Explicit --force allows rollback to older offline bundle.
        self._run_install(old_b, args=["--force"])
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.0.0")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.0.0")

    def test_03_corrupt_archive_aborts_before_changes(self):
        bdir = self._make_bundle("good", "1.2.3", "4.5.6")
        self._run_install(bdir)
        bad_b = self._make_bundle("bad", "9.9.9", "9.9.9")
        core_arc = list((bad_b / "packages").glob("core-*.tar.gz"))[0]
        with open(core_arc, "ab") as f:
            f.write(b"corruption")
        p = self._run_install(bad_b, expect_rc=1)
        self.assertIn("SHA-256", p.stderr)
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.2.3")
        self.assertEqual(self._stub_version(self._core_bin()), "hc 4.5.6")

    def test_04_hc_name_collision_not_clobbered_and_glibc_floor(self):
        fake_bin = self.base / "fake-path-bin"
        fake_bin.mkdir()
        dummy_hc = fake_bin / "hc"
        dummy_hc.write_text("#!/bin/sh\necho herbstclient-dummy\n", encoding="utf-8")
        os.chmod(dummy_hc, 0o755)

        bdir = self._make_bundle("b4", "1.2.3", "4.5.6")
        self._run_install(bdir, env=self._env(extra_path=str(fake_bin)))
        self.assertEqual(dummy_hc.read_text(encoding="utf-8"), "#!/bin/sh\necho herbstclient-dummy\n")
        self.assertFalse((self.home / ".local" / "bin" / "hc").exists(), "hc symlink must not be created when hc exists on PATH")
        self.assertTrue(self._core_bin().is_file())

        # glibc floor check fails before replacing an already installed app.
        high_glibc = self._make_bundle("glibc-high", "8.8.8", "8.8.8", glibc_min="999.0")
        p = self._run_install(high_glibc, expect_rc=1)
        self.assertIn("glibc", p.stderr.lower())
        self.assertEqual(self._stub_version(self._app_bin()), "herdr-app 1.2.3")

    def test_05_external_shadowing_core_pinned_in_settings(self):
        ext_dir = self.base / "ext-protected"
        ext_dir.mkdir()
        ext_core = ext_dir / "herdr-core"
        ext_core.write_bytes(make_core_script("4.0.0"))
        os.chmod(ext_core, 0o755)
        # Make directory non-writable so installer cannot upgrade it in place and falls back to CORE_DIR.
        os.chmod(ext_dir, 0o555)
        try:
            bdir = self._make_bundle("b5", "1.2.3", "4.5.6")
            self._run_install(bdir, env=self._env(extra_path=str(ext_dir)))
            self.assertTrue(self._core_bin().is_file())
            self.assertEqual(self._stub_version(ext_core), "hc 4.0.0")
            settings = json.loads((self.app_cfg / "settings.json").read_text(encoding="utf-8"))
            self.assertEqual(settings.get("core"), str(self._core_bin()))
            self.assertEqual(settings.get("updates"), "off")
        finally:
            os.chmod(ext_dir, 0o755)

    def test_06_wrong_arch_bundle_rejected_and_uninstall_keeps_core(self):
        bdir = self._make_bundle("b6", "1.2.3", "4.5.6")
        # Flip PLATFORM in bundle.conf to simulate an arm64 bundle on amd64 machine.
        conf = bdir / "bundle.conf"
        conf.write_text(conf.read_text(encoding="utf-8").replace("PLATFORM='linux-amd64'", "PLATFORM='linux-arm64'"), encoding="utf-8")
        p = self._run_install(bdir, expect_rc=1)
        self.assertIn("平台", p.stderr)

        # Rebuild valid bundle, install, then run uninstall.sh (keeps core and settings by default).
        good = self._make_bundle("b6-good", "1.2.3", "4.5.6")
        self._run_install(good)
        u = subprocess.run(["bash", str(good / "uninstall.sh")], env=self._env(), capture_output=True, text=True, timeout=30)
        self.assertEqual(u.returncode, 0, u.stderr)
        self.assertFalse(self._app_bin().exists())
        self.assertFalse((self.xdg_data / "applications" / "herdr-app.desktop").exists())
        self.assertTrue(self._core_bin().is_file())
        self.assertTrue((self.app_cfg / "settings.json").is_file())


if __name__ == "__main__":
    unittest.main()
