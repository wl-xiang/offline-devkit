#!/usr/bin/env python3
"""Install one pip requirement per line without invoking a shell (safe for extras/version specs)."""
import os
import subprocess
import sys


def main() -> int:
    path = sys.argv[1] if len(sys.argv) > 1 else "/tmp/pip-packages.txt"
    packages = []
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if line and not line.startswith("#"):
                packages.append(line)
    if not packages:
        print("No extra pip packages requested; Python venv ready.")
        return 0
    cmd = [sys.executable, "-m", "pip", "install", "--no-cache-dir"]
    index_url = os.environ.get("PIP_INDEX_URL", "").strip()
    if index_url:
        cmd += ["--index-url", index_url]
    cmd.extend(packages)
    print(f"Installing {len(packages)} Python package spec(s) into /opt/venv ...")
    subprocess.check_call(cmd)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
