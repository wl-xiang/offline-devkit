"""Offline unit tests for builder helpers, core selection, archive safety and templates."""

from __future__ import annotations

import io
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

import sys

ROOT_DIR = Path(__file__).resolve().parents[1]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from herdr_builder.common import BuildError, semver_cmp, semver_key  # noqa: E402
from herdr_builder.package import TEMPLATE_DIR, ps1_bundle_bytes, render_template, write_bundle_conf  # noqa: E402
from herdr_builder.upstream import (  # noqa: E402
    _core_matches,
    glibc_min_from_binary,
    inspect_app_archive,
    inspect_core_archive,
    parse_app_hc_rs,
    resolve_compatible_core,
    validate_release_manifest,
)

FAKE_HC_RS = """
pub const GENERATION: u64 = 1;
pub const USES: &[&str] = &[
    "terminal.run",
    "terminal.list",
    "doc.get",
];
"""


def make_core_manifest(version: str, generation: int, sha_char: str = "a") -> dict:
    return {
        "version": version,
        "generation": generation,
        "targets": {
            "linux-x86_64": {
                "url": f"https://releases.herdr.dev/core/{version}/herdr-core-linux-x86_64.tar.gz",
                "sha256": sha_char * 64,
            }
        },
    }


class TestSemverAndProtocol(unittest.TestCase):
    def test_semver_ordering(self):
        self.assertLess(semver_key("0.1.9"), semver_key("0.1.11"))
        self.assertLess(semver_key("0.2.0-rc.1"), semver_key("0.2.0"))
        self.assertLess(semver_key("1.0.0-alpha.2"), semver_key("1.0.0-alpha.10"))
        self.assertEqual(semver_cmp("v1.2.3", "1.2.3"), 0)
        self.assertGreater(semver_cmp("0.1.11", "0.1.9"), 0)
        with self.assertRaises(BuildError):
            semver_key("not-a-version")

    def test_parse_app_hc_rs(self):
        gen, uses = parse_app_hc_rs(FAKE_HC_RS)
        self.assertEqual(gen, 1)
        self.assertEqual(uses, ["terminal.run", "terminal.list", "doc.get"])
        with self.assertRaises(BuildError):
            parse_app_hc_rs("pub const GENERATION: u64 = 1;")
        with self.assertRaises(BuildError):
            parse_app_hc_rs(FAKE_HC_RS.replace("pub const GENERATION: u64 = 1;", ""))

    def test_core_generation_and_core_min_filtering(self):
        latest = make_core_manifest("0.1.23", 1)
        ok, _ = _core_matches(latest, "linux-x86_64", 1, "0.1.11")
        self.assertTrue(ok)

        wrong_gen = make_core_manifest("0.2.0", 2)
        ok, reason = _core_matches(wrong_gen, "linux-x86_64", 1, "0.1.11")
        self.assertFalse(ok)
        self.assertIn("generation", reason)

        older_than_min = make_core_manifest("0.1.10", 1)
        ok, reason = _core_matches(older_than_min, "linux-x86_64", 1, "0.1.11")
        self.assertFalse(ok)
        self.assertIn("core_min", reason)

    def test_resolve_core_prefers_latest_then_falls_back_to_core_min(self):
        app_manifest = {"version": "0.1.21", "core_min": "0.1.11"}
        latest = make_core_manifest("0.1.23", 1)
        pinned = make_core_manifest("0.1.11", 1)

        with mock.patch("herdr_builder.upstream.fetch_core_latest", return_value=latest), mock.patch(
            "herdr_builder.upstream.fetch_core_version_manifest", return_value=pinned
        ) as m_pin:
            sel, source, _ = resolve_compatible_core("https://example.invalid", app_manifest, "linux-x86_64", 1)
            self.assertEqual(sel["version"], "0.1.23")
            self.assertEqual(source, "core/latest.json")
            m_pin.assert_not_called()

        # Future generation-2 core in core/latest.json must never be paired with generation-1 app.
        latest_gen2 = make_core_manifest("0.2.0", 2)
        with mock.patch("herdr_builder.upstream.fetch_core_latest", return_value=latest_gen2), mock.patch(
            "herdr_builder.upstream.fetch_core_version_manifest", return_value=pinned
        ):
            sel, source, reason = resolve_compatible_core(
                "https://example.invalid", app_manifest, "linux-x86_64", 1
            )
            self.assertEqual(sel["version"], "0.1.11")
            self.assertIn("fallback", source)
            self.assertIn("generation 2", reason)

        # Both incompatible -> fail closed.
        with mock.patch("herdr_builder.upstream.fetch_core_latest", return_value=latest_gen2), mock.patch(
            "herdr_builder.upstream.fetch_core_version_manifest", return_value=make_core_manifest("0.1.11", 2)
        ):
            with self.assertRaises(BuildError):
                resolve_compatible_core("https://example.invalid", app_manifest, "linux-x86_64", 1)

    def test_validate_release_manifest(self):
        bad_sha = make_core_manifest("0.1.23", 1, "z")
        with self.assertRaises(BuildError):
            validate_release_manifest(bad_sha, "linux-x86_64", "test")
        good = make_core_manifest("0.1.23", 1)
        validate_release_manifest(good, "linux-x86_64", "test")
        self.assertEqual(good["_normalized_target"]["sha256"], "a" * 64)


class TestArchiveSafety(unittest.TestCase):
    def _write_tar(self, path: Path, entries: list[tuple[str, bytes, str]]) -> None:
        with tarfile.open(path, "w:gz") as tf:
            for name, data, kind in entries:
                info = tarfile.TarInfo(name)
                if kind == "dir":
                    info.type = tarfile.DIRTYPE
                    tf.addfile(info)
                elif kind == "sym":
                    info.type = tarfile.SYMTYPE
                    info.linkname = "/tmp/evil"
                    tf.addfile(info)
                else:
                    info.size = len(data)
                    info.mode = 0o755
                    tf.addfile(info, io.BytesIO(data))

    def test_glibc_scan(self):
        self.assertEqual(glibc_min_from_binary(b"xx\x00GLIBC_2.2.5\x00GLIBC_2.35\x00GLIBC_2.17"), "2.35")
        self.assertIsNone(glibc_min_from_binary(b"no glibc strings"))

    def test_app_archive_glibc_and_tar_traversal_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            good = tmp_path / "app.tar.gz"
            elf = b"\x7fELF fake binary with GLIBC_2.35 and GLIBC_2.17\x00"
            self._write_tar(
                good,
                [
                    ("herdr-app/", b"", "dir"),
                    ("herdr-app/herdr-app", elf, "file"),
                    ("herdr-app/herdr-app.svg", b"<svg/>", "file"),
                ],
            )
            info = inspect_app_archive(good, "linux-amd64")
            self.assertEqual(info["glibc_min"], "2.35")

            bad = tmp_path / "bad.tar.gz"
            self._write_tar(bad, [("../evil", b"x", "file")])
            with self.assertRaises(BuildError):
                inspect_app_archive(bad, "linux-amd64")

            symlink_tar = tmp_path / "sym.tar.gz"
            self._write_tar(symlink_tar, [("herdr-app/link", b"", "sym")])
            with self.assertRaises(BuildError):
                inspect_app_archive(symlink_tar, "linux-amd64")

            dup = tmp_path / "dup.tar.gz"
            self._write_tar(
                dup,
                [("herdr-app/herdr-app", elf, "file"), ("herdr-app/herdr-app", elf, "file")],
            )
            with self.assertRaises(BuildError):
                inspect_app_archive(dup, "linux-amd64")

    def test_windows_core_zip_requires_conpty_for_update_swap(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            zp = tmp_path / "core.zip"
            with zipfile.ZipFile(zp, "w") as zf:
                zf.writestr("herdr-core.exe", b"MZfake-pe")
                zf.writestr("conpty/conpty.dll", b"MZdll")
            with self.assertRaises(BuildError) as ctx:
                inspect_core_archive(zp, "windows-amd64")
            self.assertIn("OpenConsole.exe", str(ctx.exception))

            good = tmp_path / "core-good.zip"
            with zipfile.ZipFile(good, "w") as zf:
                # Backslash separators from a Windows archiver must normalize cleanly.
                zf.writestr("herdr-core.exe", b"MZfake-pe")
                zf.writestr(r"conpty\conpty.dll", b"MZdll")
                zf.writestr(r"conpty\x64\OpenConsole.exe", b"MZconsole")
            inspect_core_archive(good, "windows-amd64")


class TestTemplatesAndConf(unittest.TestCase):
    def test_render_template_completeness_and_leftover_guard(self):
        template = (TEMPLATE_DIR / "README.template.md").read_text(encoding="utf-8")
        tokens = set(re.findall(r"\{\{([A-Z0-9_]+)\}\}", template))
        mapping = {tok: f"VAL_{tok}" for tok in tokens}
        rendered = render_template(template, mapping)
        self.assertNotIn("{{", rendered)

        incomplete = dict(mapping)
        incomplete.pop(next(iter(tokens)))
        with self.assertRaises(BuildError):
            render_template(template, incomplete)

        bad_map = dict(mapping)
        bad_map[next(iter(tokens))] = "{{INJECTED}}"
        with self.assertRaises(BuildError):
            render_template(template, bad_map)

    def test_bundle_conf_rejects_shell_metacharacters(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            write_bundle_conf(tmp_path, {"APP_VERSION": "0.1.21", "APP_ARCHIVE": "packages/a.tar.gz"})
            content = (tmp_path / "bundle.conf").read_text(encoding="utf-8")
            self.assertIn("APP_VERSION='0.1.21'", content)
            # Parse via shell instead of python exec (single quotes are shell syntax).
            out = subprocess.check_output(
                ["bash", "-c", f"set -eu; . '{tmp_path}/bundle.conf'; printf '%s|%s' \"$APP_VERSION\" \"$APP_ARCHIVE\""],
                text=True,
            )
            self.assertEqual(out, "0.1.21|packages/a.tar.gz")

            for evil in ("0.1.21'; touch pwn; #", "$(touch pwn)", "`touch pwn`", "a b"):
                with self.assertRaises(BuildError):
                    write_bundle_conf(tmp_path, {"APP_VERSION": evil})

    def test_template_encodings_and_syntax(self):
        ps1 = (TEMPLATE_DIR / "install.ps1").read_bytes()
        unps1 = (TEMPLATE_DIR / "uninstall.ps1").read_bytes()
        self.assertTrue(ps1.startswith(b"\xef\xbb\xbf"), "install.ps1 must carry UTF-8 BOM for PowerShell 5.1")
        self.assertTrue(unps1.startswith(b"\xef\xbb\xbf"), "uninstall.ps1 must carry UTF-8 BOM")
        cmd_bytes = (TEMPLATE_DIR / "install.cmd").read_bytes()
        self.assertTrue(all(b < 128 for b in cmd_bytes), "install.cmd must be pure ASCII")
        self.assertIn(b"\r\n", cmd_bytes)
        self.assertIn(b"-ExecutionPolicy Bypass", cmd_bytes)

        shellcheck = shutil.which("shellcheck")
        for name in ("install.sh", "uninstall.sh"):
            p = TEMPLATE_DIR / name
            subprocess.run(["bash", "-n", str(p)], check=True)
            if shellcheck:
                subprocess.run([shellcheck, str(p)], check=True)

        # install.ps1 must never call a native command with 2>&1 (PS 5.1 turns stderr lines into errors).
        ps_text = ps1.decode("utf-8-sig")
        self.assertNotIn("2>&1", ps_text)
        # Must not contain bash-isms accidentally left in PowerShell strings.
        self.assertNotRegex(ps_text, r"\$\{\w+:-")

    def test_ps1_bundle_bytes_produces_bom_and_crlf(self):
        out = ps1_bundle_bytes("# 中文注释\r\nWrite-Host 'hi'\n".encode("utf-8"))
        self.assertTrue(out.startswith(b"\xef\xbb\xbf"))
        body = out[3:]
        self.assertEqual(body.count(b"\n"), body.count(b"\r\n"))
        self.assertIn("中文注释".encode("utf-8"), body)
