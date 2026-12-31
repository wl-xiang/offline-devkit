#!/usr/bin/env python3
"""Entry point for scripts/herdr-offline-builder (build / test).

Usage in GitHub Actions (or locally):
  python3 scripts/herdr-offline-builder/main.py test
  python3 scripts/herdr-offline-builder/main.py build --platform linux-amd64 --out dist
"""

from __future__ import annotations

import argparse
import sys
import unittest
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from herdr_builder.common import (  # noqa: E402
    PLATFORM_CHOICES,
    BuildError,
    append_step_summary,
    validate_platform,
    write_github_output,
)
from herdr_builder.package import build_bundle  # noqa: E402
from herdr_builder.summary import render_build_summary  # noqa: E402


def cmd_test(args: argparse.Namespace) -> int:
    loader = unittest.TestLoader()
    suite = loader.discover(str(ROOT_DIR / "tests"), top_level_dir=str(ROOT_DIR))
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    return 0 if result.wasSuccessful() else 1


def cmd_build(args: argparse.Namespace) -> int:
    platform = validate_platform(args.platform)
    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    cache_dir = Path(args.cache_dir).resolve() if args.cache_dir else None
    info = build_bundle(
        platform,
        out_dir,
        releases_base=args.releases_base,
        downloads_cache=cache_dir,
    )
    write_github_output(
        {
            "artifact_name": info["artifact_name"],
            "runner_label": info["runner"],
            "app_version": info["app_version"],
            "core_version": info["core_version"],
        }
    )
    summary = render_build_summary(info)
    append_step_summary(summary)
    print(summary)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Build and test Herdr offline installation bundles")
    sub = parser.add_subparsers(dest="command", required=True)

    p_test = sub.add_parser("test", help="Run unit and local Linux installer behavior tests")
    p_test.set_defaults(func=cmd_test)

    p_build = sub.add_parser("build", help="Build an offline bundle for one platform")
    p_build.add_argument("--platform", required=True, help=f"One of: {', '.join(PLATFORM_CHOICES)}")
    p_build.add_argument("--out", default="dist", help="Output directory containing bundle/")
    p_build.add_argument("--releases-base", default=None, help="Override official releases base URL")
    p_build.add_argument("--cache-dir", default=None, help="Optional download cache directory")
    p_build.set_defaults(func=cmd_build)
    return parser


def main(argv=None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except BuildError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
