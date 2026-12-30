#!/usr/bin/env python3
"""Build entrypoint for GitHub Action Workflow 'Build XXL job executor' (and local runs).

Subcommands:
  validate         Validate workflow inputs and print redacted summary.
  resolve          Resolve xxljob_version to upstream commit SHA, Maven version and platform matrix.
  build            Download upstream at pinned commit -> materialize src -> run unit tests ->
                   build Docker image for one native platform -> export tgz bundle -> run Docker E2E.
  real-gitea-test  Local-only: run safe READ-ONLY tests against the real Gitea in tmp/xxljob-exec-key.txt.
                   If the token is invalid/unauthorized, skips Gitea integration testing cleanly (exit 0).
"""
from __future__ import annotations

import argparse
import json
import os
import platform as pyplatform
import shutil
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from lib import util  # noqa: E402
from lib.e2e import E2E, run_e2e  # noqa: E402
from lib.package import (  # noqa: E402
    build_bundle,
    build_docker_image,
    image_ref_for,
    make_docker_context,
    verify_bundle,
    write_sha256s,
)
from lib.params import InputError, load_from_env  # noqa: E402
from lib.upstream import (  # noqa: E402
    download_and_extract_upstream,
    materialize_src_project,
    render_maven_settings,
    resolve_upstream,
    run_maven,
)


def resolve_platform_arg(args: argparse.Namespace, config: dict[str, Any]) -> str:
    p = args.platform or os.environ.get("PLATFORM", "").strip() or util.native_platform()
    if p not in ("linux/amd64", "linux/arm64"):
        raise InputError(f"platform 只支持 linux/amd64 或 linux/arm64，当前为: {p}")
    if p not in config["platforms"]:
        raise InputError(f"platform={p} 不在本次配置的 platforms 列表 {config['platforms']} 内")
    return p


def read_surefire_summary(src_project: Path) -> dict[str, Any]:
    report_dir = src_project / "target" / "surefire-reports"
    totals = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
    files = sorted(report_dir.glob("TEST-*.xml"))
    if not files:
        raise RuntimeError(f"未找到 Surefire 测试报告 XML（目录 {report_dir}），无法确认单测已执行")
    for f in files:
        root = ET.parse(f).getroot()
        totals["tests"] += int(float(root.attrib.get("tests", "0")))
        totals["failures"] += int(float(root.attrib.get("failures", "0")))
        totals["errors"] += int(float(root.attrib.get("errors", "0")))
        totals["skipped"] += int(float(root.attrib.get("skipped", "0")))
    if totals["tests"] <= 0 or totals["failures"] > 0 or totals["errors"] > 0:
        raise RuntimeError(f"单元测试未全部通过: {totals}")
    return totals


def cmd_validate(args: argparse.Namespace) -> int:
    config = load_from_env()
    for w in config["warnings"]:
        util.log("WARNING: " + w)
    util.log("参数校验通过：" + json.dumps(config["redacted_inputs"], ensure_ascii=False, indent=2))
    return 0


def cmd_resolve(args: argparse.Namespace) -> int:
    config = load_from_env()
    for w in config["warnings"]:
        util.log("WARNING: " + w)
    resolved = resolve_upstream(config["xxljob_version"])
    util.log(f"上游解析结果: choice={resolved['requested_choice']} ref={resolved['branch_or_tag']} "
             f"commit={resolved['commit_sha'][:12]} version={resolved['maven_version']} label={resolved['version_label']}")

    out_dir = Path(args.work_root).resolve() / "resolve"
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "resolved.json").write_text(json.dumps(resolved, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    outputs = {
        "version_label": resolved["version_label"],
        "maven_version": resolved["maven_version"],
        "commit_sha": resolved["commit_sha"],
        "branch_or_tag": resolved["branch_or_tag"],
        "java_version": resolved["java_version"],
        "platforms_json": json.dumps(config["platforms"]),
    }
    util.write_github_output(outputs)
    util.append_step_summary(
        "### Build XXL job executor — 输入与上游版本解析\n\n"
        f"- 版本选项：`{config['xxljob_version']}` → 上游 ref `{resolved['branch_or_tag']}` → commit `{resolved['commit_sha']}`\n"
        f"- XXL-JOB Maven 版本：`{resolved['maven_version']}`；Spring Boot：`{resolved['spring_boot_version']}`；Java 编译基线：`{resolved['java_version']}`\n"
        f"- 构建平台矩阵：`{', '.join(config['platforms'])}`\n"
        + ("\n".join(f"- ⚠️ {w}" for w in config["warnings"]) if config["warnings"] else "")
    )
    return 0


def cmd_build(args: argparse.Namespace) -> int:
    config = load_from_env()
    platform_name = resolve_platform_arg(args, config)
    for w in config["warnings"]:
        util.log("WARNING: " + w)

    work_root = Path(args.work_root).resolve()
    work_dir = work_root / f"work-{platform_name.replace('/', '-')}"
    work_dir.mkdir(parents=True, exist_ok=True)
    arch = platform_name.split("/", 1)[1]

    util.log(f"=== [1/6] 解析上游版本（本机系统 {util.detect_os_arch_label()}，本镜像目标平台 {platform_name}）===")
    resolved = resolve_upstream(config["xxljob_version"])
    image_ref = image_ref_for(resolved["version_label"], platform_name)
    (work_dir / "resolved.json").write_text(json.dumps(resolved, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    util.log(f"上游 commit={resolved['commit_sha']} version={resolved['maven_version']} image={image_ref}")

    util.log("=== [2/6] 下载上游源码并生成独立 src 工程（含同 commit xxl-job-core）===")
    upstream_src, tar_sha256 = download_and_extract_upstream(work_dir, resolved["commit_sha"])
    src_project = work_dir / "src-project"
    materialize_src_project(src_project, resolved, upstream_src)
    settings_xml = work_dir / "maven-settings.xml"
    settings_xml.write_text(render_maven_settings(config.get("maven_mirror_url", "")), encoding="utf-8")

    util.log("=== [3/6] 运行 xxl-job-core 安装与适配版单元测试 + fat jar 打包 ===")
    run_maven([
        "-f", str(src_project / "upstream" / "pom.xml"),
        "-pl", "xxl-job-core", "-am", "clean", "install",
        "-P", "!release", "-Dmaven.test.skip=true", "-Dmaven.compiler.parameters=true",
    ], cwd=src_project / "upstream", work_dir=work_dir, settings_xml=settings_xml)

    run_maven(["-f", str(src_project / "pom.xml"), "clean", "package"],
              cwd=src_project, work_dir=work_dir, settings_xml=settings_xml)
    unit_summary = read_surefire_summary(src_project)
    jar_file = src_project / "target" / "xxl-job-executor-python.jar"
    if not jar_file.is_file() or jar_file.stat().st_size < 10_000_000:
        raise RuntimeError("Maven package 完成但未生成可执行 fat jar")
    util.log(f"单元测试通过：{json.dumps(unit_summary)}；fat jar 大小 {jar_file.stat().st_size // 1024 // 1024}MB")

    util.log(f"=== [4/6] 构建 Docker 镜像 {image_ref}（平台 {platform_name}）===")
    context_dir = work_dir / "docker-context"
    make_docker_context(context_dir, src_project, config)
    build_docker_image(context_dir, image_ref, platform_name, config, resolved)

    util.log("=== [5/6] 组装离线交付包并导出 tgz 镜像归档 ===")
    bundle_dir = work_dir / "bundle"
    tests_meta: dict[str, Any] = {"unit_tests": unit_summary}
    build_bundle(bundle_dir, src_project, context_dir, image_ref, platform_name, config, resolved, tar_sha256, tests_meta)

    e2e_summary: dict[str, Any] = {"status": "skipped_by_input"}
    if config["enable_e2e_test"]:
        util.log("=== [6/6] 运行 Docker E2E（MySQL + 上游 Admin + 临时私有 Gitea + Executor）===")
        e2e_summary = run_e2e(config, resolved, bundle_dir, upstream_src, work_dir)
        if e2e_summary.get("status") != "passed":
            raise RuntimeError(f"E2E 未通过: {e2e_summary}")
    else:
        util.log("=== [6/6] enable_e2e_test=false，跳过 Docker E2E ===")

    tests_meta["docker_e2e"] = e2e_summary
    build_info_path = bundle_dir / "build-info.json"
    build_info = json.loads(build_info_path.read_text(encoding="utf-8"))
    build_info["tests"] = tests_meta
    build_info_path.write_text(json.dumps(build_info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    write_sha256s(bundle_dir)
    verify_bundle(bundle_dir, platform_name, resolved["version_label"])
    E2E.checksums_verify(bundle_dir)

    # Keep a convenient human-facing copy directly under dist/.
    out_bundle = work_root / f"XXL-Job-Executor-{resolved['version_label']}-linux-{arch}"
    util.safe_rmtree(out_bundle)
    shutil.copytree(bundle_dir, out_bundle)
    verify_bundle(out_bundle, platform_name, resolved["version_label"])

    if args.keep_image:
        # E2E cleanup removes the tagged image to prove clean.sh/load.sh; restore it for local use.
        p = __import__("subprocess").run(["docker", "image", "inspect", image_ref], capture_output=True)
        if p.returncode != 0:
            util.run(["docker", "load", "-i", str(bundle_dir / f"XXL Job Executor-{resolved['version_label']}-linux-{arch}.tgz")], timeout=300)

    tgz_name = f"XXL Job Executor-{resolved['version_label']}-linux-{arch}.tgz"
    artifact_name = f"build-xxl-job-executor-{resolved['version_label']}-linux-{arch}"
    outputs = {
        "version_label": resolved["version_label"],
        "maven_version": resolved["maven_version"],
        "image_ref": image_ref,
        "bundle_dir": str(out_bundle),
        "tgz_name": tgz_name,
        "artifact_name": artifact_name,
    }
    util.write_github_output(outputs)
    (work_dir / "build-summary.json").write_text(
        json.dumps({"outputs": outputs, "tests": tests_meta, "resolved": resolved}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8")

    tgz_size_mb = round((out_bundle / tgz_name).stat().st_size / 1024 / 1024, 1)
    e2e_cases_md = "\n".join(f"  - ✅ {c}" for c in e2e_summary.get("cases", []))
    summary_md = (
        f"## Build XXL job executor — `{resolved['version_label']}` (`{platform_name}`)\n\n"
        f"| 项目 | 结果 |\n| --- | --- |\n"
        f"| 上游 ref / commit | `{resolved['branch_or_tag']}` / `{resolved['commit_sha'][:12]}` |\n"
        f"| XXL-JOB core 版本 | `{resolved['maven_version']}`（Spring Boot `{resolved['spring_boot_version']}`） |\n"
        f"| 镜像 | `{image_ref}` |\n"
        f"| 镜像归档 | `{tgz_name}`（{tgz_size_mb} MB） |\n"
        f"| 单元测试 | ✅ {unit_summary['tests']} 个通过，0 失败 |\n"
        f"| Docker E2E | {'✅ 通过' if e2e_summary.get('status') == 'passed' else '⏭️ 跳过（enable_e2e_test=false）'} |\n"
        f"| Artifact | `{artifact_name}` |\n\n"
        + (f"**E2E 覆盖场景：**\n{e2e_cases_md}\n\n" if e2e_cases_md else "")
        + "**部署提醒**：请先在 Admin 3.5+ 创建 AppName=`"
        + config["xxljob_executor_appname"]
        + "` 的执行器组，并把该组的 Access Token 设置为与 Executor 一致（本包 `.env` 已预填输入的 token；`.env` 含密钥，请妥善保管离线包）。\n"
    )
    util.append_step_summary(summary_md)
    return 0


def check_real_gitea_token(endpoint: str, token: str) -> tuple[bool, str]:
    url = endpoint.rstrip("/") + "/api/v1/user"
    headers = {"Authorization": f"token {token}", "Accept": "application/json"}
    for attempt in range(1, 5):
        try:
            st, _, _ = util.http_request(url, headers=headers, timeout=15, retries=1, redact=[token])
            if st == 200:
                return True, "GET /api/v1/user 返回 200"
            if st in (401, 403):
                return False, f"Token 鉴权失败（HTTP {st}），按要求跳过 Gitea 联动测试"
            last = f"HTTP {st}"
        except Exception as e:
            last = f"{type(e).__name__}: {e}"
        time.sleep(attempt * 2)
    return False, f"Token 校验多次请求失败（最后一次 {last[:80]}），按要求跳过 Gitea 联动测试"


def cmd_real_gitea_test(args: argparse.Namespace) -> int:
    key_path = Path(args.key_file).resolve()
    if not key_path.is_file():
        util.log(f"未找到 {key_path}，按要求跳过 Gitea 联动测试")
        return 0
    kv = {}
    for line in key_path.read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.strip().startswith("#"):
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    endpoint = kv.get("endpoint", "")
    token = kv.get("token", "")
    if not endpoint or not token:
        util.log("key 文件缺少 endpoint 或 token，按要求跳过 Gitea 联动测试")
        return 0

    ok, reason = check_real_gitea_token(endpoint, token)
    util.log(f"真实 Gitea Token 检查: {reason}（endpoint={endpoint}）")
    if not ok:
        report = {"status": "skipped", "reason": reason, "endpoint": endpoint}
        Path(args.report).parent.mkdir(parents=True, exist_ok=True)
        Path(args.report).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        return 0

    # Build a temporary config where gitea_token is the real token so ALL redaction paths protect it.
    env = dict(os.environ)
    env["INPUT_GITEA_ENDPOINT"] = endpoint
    env["INPUT_GITEA_TOKEN"] = token
    env["INPUT_XXLJOB_ADMIN_TOKEN"] = "default_token"
    config = load_from_env(env)

    work_root = Path(args.work_root).resolve()
    # Locate an already built bundle (matching args.version_label if given), or build one if absent.
    candidates = sorted(work_root.glob(f"XXL-Job-Executor-{args.version_label}*-linux-amd64"),
                        key=lambda p: p.stat().st_mtime, reverse=True)
    platform_name = "linux/amd64"
    bundle_dir: Path | None = None
    for c in candidates:
        if (c / "src" / "UPSTREAM_BUILD_INFO.json").is_file():
            bundle_dir = c
            break
    if bundle_dir is None:
        raise RuntimeError(f"在 {work_root} 下未找到已构建的 linux/amd64 离线包，请先运行 build 子命令")

    info = json.loads((bundle_dir / "build-info.json").read_text(encoding="utf-8"))
    resolved = {
        "commit_sha": info["upstream_commit_sha"],
        "branch_or_tag": info["upstream_branch_or_tag"],
        "maven_version": info["xxljob_maven_version"],
        "version_label": info["version_label"],
    }
    platform_name = "linux/amd64"
    shared_work_dir = work_root / f"work-{platform_name.replace('/', '-')}"
    upstream_src, _ = download_and_extract_upstream(shared_work_dir, resolved["commit_sha"])
    runner_work = shared_work_dir
    runner = E2E(config, resolved, bundle_dir, upstream_src, runner_work, external_gitea={
        "endpoint": endpoint, "token": token, "owner": "xwl", "repo": "server",
    })
    # Keep built image on machine after real-Gitea test finishes for user convenience.
    try:
        result = runner.run()
    except Exception as e:
        safe_err = str(e).replace(token, "***")
        report = {"status": "failed", "error": safe_err, "cases_completed": runner.cases}
        Path(args.report).parent.mkdir(parents=True, exist_ok=True)
        Path(args.report).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        raise RuntimeError(safe_err) from None
    finally:
        tgzs = list(bundle_dir.glob("*.tgz"))
        if tgzs:
            import subprocess as _sp
            _sp.run(["docker", "load", "-i", str(tgzs[0])], capture_output=True, timeout=300)
    Path(args.report).parent.mkdir(parents=True, exist_ok=True)
    Path(args.report).write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    util.log("真实 Gitea 只读联动测试报告：" + json.dumps(result, ensure_ascii=False, indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="XXL Job Executor Docker 离线包构建与 E2E 测试")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("validate")

    p_res = sub.add_parser("resolve")
    p_res.add_argument("--work-root", default=str(REPO_ROOT / "dist" / "xxl-job-executor-work"))

    p_build = sub.add_parser("build")
    p_build.add_argument("--platform", default="")
    p_build.add_argument("--work-root", default=str(REPO_ROOT / "dist" / "xxl-job-executor-work"))
    p_build.add_argument("--keep-image", action="store_true")

    p_rg = sub.add_parser("real-gitea-test")
    p_rg.add_argument("--key-file", default=str(REPO_ROOT / "tmp" / "xxljob-exec-key.txt"))
    p_rg.add_argument("--work-root", default=str(REPO_ROOT / "dist" / "xxl-job-executor-work"))
    p_rg.add_argument("--version-label", default="v3.5.0")
    p_rg.add_argument("--report", default=str(REPO_ROOT / "dist" / "real-gitea-integration-report.json"))

    args = parser.parse_args()
    try:
        if args.command == "validate":
            return cmd_validate(args)
        if args.command == "resolve":
            return cmd_resolve(args)
        if args.command == "build":
            return cmd_build(args)
        if args.command == "real-gitea-test":
            return cmd_real_gitea_test(args)
        parser.error(f"未知子命令 {args.command}")
        return 2
    except InputError as e:
        util.log(f"输入参数错误: {e}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
