from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

from . import util

UPSTREAM_REPO = "xuxueli/xxl-job"
NS = {"p": "http://maven.apache.org/POM/4.0.0"}
MAVEN_IMAGE_DEFAULT = "maven:3.9-eclipse-temurin-17"


def _github_headers() -> dict[str, str]:
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def resolve_upstream(choice: str) -> dict[str, Any]:
    branch_or_tag = "3.5.0" if choice == "v3.5.0" else "master"
    api_url = f"https://api.github.com/repos/{UPSTREAM_REPO}/commits/{branch_or_tag}"
    info = util.http_json(api_url, headers=_github_headers(), timeout=30, retries=4, redact=[os.environ.get("GH_TOKEN", "")])
    sha = info["sha"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise RuntimeError(f"无法解析上游 commit SHA: {sha}")

    raw_pom_url = f"https://raw.githubusercontent.com/{UPSTREAM_REPO}/{sha}/pom.xml"
    status, _, pom_bytes = util.http_request(raw_pom_url, timeout=30, retries=4)
    if status != 200:
        raise RuntimeError(f"获取上游 pom.xml 失败 HTTP {status}: {raw_pom_url}")
    pom_props = parse_root_pom_bytes(pom_bytes)
    version = pom_props["project_version"]

    if choice == "v3.5.0":
        version_label = f"v{version}"
    else:
        version_label = f"{version}-{sha[:8]}"
    version_label = re.sub(r"[^A-Za-z0-9_.-]", "-", version_label)

    return {
        "requested_choice": choice,
        "branch_or_tag": branch_or_tag,
        "commit_sha": sha,
        "maven_version": version,
        "version_label": version_label,
        "java_version": pom_props["java_version"],
        "spring_boot_version": pom_props["spring_boot_version"],
        "netty_version": pom_props["netty_version"],
        "gson_version": pom_props["gson_version"],
        "groovy_version": pom_props["groovy_version"],
        "pom_properties": pom_props["properties"],
    }


def parse_root_pom_bytes(pom_bytes: bytes) -> dict[str, Any]:
    root = ET.fromstring(pom_bytes)
    ver_el = root.find("p:version", NS)
    version = ver_el.text.strip() if ver_el is not None and ver_el.text else ""
    if not version:
        raise RuntimeError("上游根 pom.xml 缺少 project.version")

    props_el = root.find("p:properties", NS)
    props: dict[str, str] = {}
    if props_el is not None:
        for child in props_el:
            tag = child.tag.split("}")[-1]
            if child.text and child.text.strip():
                props[tag] = child.text.strip()

    def prop(name: str, fallback: str = "") -> str:
        v = props.get(name, fallback)
        if not re.fullmatch(r"[0-9A-Za-z.+-]+", v):
            raise RuntimeError(f"上游 POM 属性 {name} 值异常: {v}")
        return v

    java_version = prop("maven.compiler.source", "17")
    spring_boot_version = prop("spring-boot.version")
    if not spring_boot_version:
        raise RuntimeError("上游根 pom.xml 缺少 spring-boot.version 属性")

    return {
        "project_version": version,
        "java_version": java_version,
        "spring_boot_version": spring_boot_version,
        "netty_version": prop("netty.version", "4.2.19.Final"),
        "gson_version": prop("gson.version", "2.14.0"),
        "groovy_version": prop("groovy.version", "6.0.0"),
        "properties": props,
    }


def download_and_extract_upstream(work_dir: Path, sha: str) -> tuple[Path, str]:
    archive_path = work_dir / f"xxl-job-{sha[:12]}.tar.gz"
    url = f"https://codeload.github.com/{UPSTREAM_REPO}/tar.gz/{sha}"
    if not archive_path.exists() or archive_path.stat().st_size < 100_000:
        util.log(f"下载上游源码归档（commit {sha[:12]}）...")
        status, _, data = util.http_request(url, timeout=120, retries=4)
        if status != 200 or len(data) < 100_000:
            raise RuntimeError(f"下载上游源码归档失败 HTTP {status}（大小 {len(data)} 字节）")
        if len(data) > 300 * 1024 * 1024:
            raise RuntimeError("上游源码归档大小异常，超过 300MB")
        tmp = archive_path.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(archive_path)

    sha256 = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    extract_root = work_dir / f"upstream-extract-{sha[:12]}"
    src_dir = extract_root / f"xxl-job-{sha}"
    if not (src_dir / "pom.xml").is_file():
        util.safe_rmtree(extract_root)
        extract_root.mkdir(parents=True, exist_ok=True)
        with tarfile.open(archive_path, "r:gz") as tf:
            # Python 3.12+ data filter blocks path traversal/symlinks outside destination.
            try:
                tf.extractall(extract_root, filter="data")
            except TypeError:
                safe_members = []
                base = extract_root.resolve()
                for m in tf.getmembers():
                    dest = (extract_root / m.name).resolve()
                    if not str(dest).startswith(str(base) + os.sep):
                        raise RuntimeError(f"tar 包含越界路径: {m.name}")
                    if m.issym() or m.islnk():
                        continue
                    safe_members.append(m)
                tf.extractall(extract_root, members=safe_members)
    if not (src_dir / "pom.xml").is_file():
        candidates = [p for p in extract_root.iterdir() if p.is_dir() and (p / "pom.xml").is_file()]
        if len(candidates) == 1:
            src_dir = candidates[0]
        else:
            raise RuntimeError("解压上游源码后未找到根 pom.xml")
    return src_dir.resolve(), sha256


def render_maven_settings(mirror_url: str) -> str:
    tpl = (Path(__file__).resolve().parent.parent / "templates" / "maven-settings.xml").read_text(encoding="utf-8")
    mirror = ""
    if mirror_url.strip():
        mu = mirror_url.strip()
        if not mu.startswith(("http://", "https://")) or any(c.isspace() for c in mu):
            raise ValueError(f"MAVEN_MIRROR_URL 不合法: {mu}")
        mirror = (
            "  <mirrors>\n"
            "    <mirror>\n"
            "      <id>custom-mirror</id>\n"
            f"      <url>{mu.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')}</url>\n"
            "      <mirrorOf>central</mirrorOf>\n"
            "    </mirror>\n"
            "  </mirrors>"
        )
    return tpl.replace("__MAVEN_MIRRORS__", mirror)


def materialize_src_project(src_dir_out: Path, resolved: dict[str, Any], upstream_root: Path) -> None:
    script_root = Path(__file__).resolve().parent.parent
    tpl_root = script_root / "src-template"
    util.safe_rmtree(src_dir_out)
    src_dir_out.mkdir(parents=True)

    shutil.copytree(tpl_root / "src", src_dir_out / "src")
    pom_tpl = (tpl_root / "pom.xml.template").read_text(encoding="utf-8")
    replacements = {
        "__JAVA_VERSION__": resolved["java_version"],
        "__SPRING_BOOT_VERSION__": resolved["spring_boot_version"],
        "__XXLJOB_VERSION__": resolved["maven_version"],
        "__NETTY_VERSION__": resolved["netty_version"],
        "__GSON_VERSION__": resolved["gson_version"],
        "__GROOVY_VERSION__": resolved["groovy_version"],
    }
    for k, v in replacements.items():
        pom_tpl = pom_tpl.replace(k, v)
    if "__" in re.sub(r"<[^>]+>", "", pom_tpl).replace("__", "__") and any(k in pom_tpl for k in replacements):
        raise RuntimeError("pom.xml 模板占位符替换不完整")
    (src_dir_out / "pom.xml").write_text(pom_tpl, encoding="utf-8")

    shutil.copyfile(tpl_root / "README.md", src_dir_out / "README.md")
    shutil.copyfile(tpl_root / "gitignore.template", src_dir_out / ".gitignore")

    # Minimal upstream source bundle for xxl-job-core so SNAPSHOT / exact-commit builds always work.
    up_dir = src_dir_out / "upstream"
    up_dir.mkdir()
    ignore = shutil.ignore_patterns("target", ".git", "*.iml")
    shutil.copytree(upstream_root / "xxl-job-core", up_dir / "xxl-job-core", ignore=ignore)
    for extra in ("LICENSE", "NOTICE", "LICENSE.txt"):
        p = upstream_root / extra
        if p.is_file():
            shutil.copyfile(p, up_dir / extra)

    root_pom_text = (upstream_root / "pom.xml").read_text(encoding="utf-8")
    head, sep, tail = root_pom_text.partition("<profiles>")
    head_new, n = re.subn(r"<modules>.*?</modules>", "<modules>\n\t\t<module>xxl-job-core</module>\n\t</modules>",
                          head, count=1, flags=re.S)
    if n != 1 or not sep:
        raise RuntimeError("裁剪上游根 pom.xml modules 失败，结构发生变化")
    up_root = (head_new + sep + tail).replace("<activeByDefault>true</activeByDefault>",
                                              "<activeByDefault>false</activeByDefault>")
    # Keep javac -parameters enabled even when the release profile (which carries compiler config upstream) is off.
    if "<properties>" in up_root:
        up_root = up_root.replace(
            "<properties>",
            "<properties>\n\t\t<maven.compiler.parameters>true</maven.compiler.parameters>",
            1,
        )
    (up_dir / "pom.xml").write_text(up_root, encoding="utf-8")

    info = {
        "upstream_repository": f"https://github.com/{UPSTREAM_REPO}",
        "branch_or_tag": resolved["branch_or_tag"],
        "commit_sha": resolved["commit_sha"],
        "maven_version": resolved["maven_version"],
        "version_label": resolved["version_label"],
        "spring_boot_version": resolved["spring_boot_version"],
        "java_version": resolved["java_version"],
        "netty_version": resolved["netty_version"],
        "gson_version": resolved["gson_version"],
        "groovy_version": resolved["groovy_version"],
    }
    (src_dir_out / "UPSTREAM_BUILD_INFO.json").write_text(
        json.dumps(info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _host_maven_usable(min_java_major: int = 17) -> bool:
    if not shutil.which("mvn") or not shutil.which("java"):
        return False
    try:
        out = subprocess.check_output(["java", "-version"], stderr=subprocess.STDOUT, text=True, timeout=15)
        m = re.search(r'version "([0-9]+)', out)
        if not m:
            return False
        major = int(m.group(1))
        return major >= min_java_major
    except Exception:
        return False


def run_maven(args: list[str], cwd: Path, work_dir: Path, settings_xml: Path | None = None) -> None:
    """Run Maven on host if JDK>=17+Maven present, otherwise in Docker Maven image."""
    settings_args = ["-s", str(settings_xml)] if settings_xml and settings_xml.is_file() else []
    full_args = ["-B", "-ntp"] + settings_args + args

    if _host_maven_usable():
        util.log("使用宿主机 Maven 执行构建/测试...")
        util.run(["mvn"] + full_args, cwd=cwd, timeout=3600)
        return

    util.log("宿主机无 JDK17+Maven，自动改用 Docker Maven 镜像执行...")
    m2_cache = work_dir / "m2-cache"
    m2_cache.mkdir(parents=True, exist_ok=True)
    os.chmod(m2_cache, 0o777)

    # Run Maven image's bash directly (skip maven-entrypoint) and map a persistent local repository.
    cwd_prefix = str(cwd.resolve())
    mapped_args: list[str] = []
    for a in full_args:
        if a == cwd_prefix:
            mapped_args.append("/work")
        elif a.startswith(cwd_prefix + "/"):
            mapped_args.append("/work" + a[len(cwd_prefix):])
        else:
            mapped_args.append(a)
    container_args = ["mvn", "-Dmaven.repo.local=/m2cache"] + mapped_args
    image = os.environ.get("MAVEN_IMAGE", MAVEN_IMAGE_DEFAULT)
    settings_docker_arg = settings_xml is not None
    cmd = [
        "docker", "run", "--rm",
        "--entrypoint", "bash",
        "-u", f"{os.getuid()}:{os.getgid()}" if hasattr(os, "getuid") else "0:0",
        "-e", "HOME=/tmp/m2home",
        "-e", "MAVEN_OPTS=-Duser.home=/tmp/m2home",
        "-v", f"{cwd.resolve()}:/work",
        "-v", f"{m2_cache.resolve()}:/m2cache",
    ]
    if settings_docker_arg and settings_xml is not None:
        cmd += ["-v", f"{settings_xml.resolve()}:/m2settings/settings.xml:ro"]
    cmd += ["-w", "/work", image, "-c", " ".join(_shell_quote(a) for a in _rewrite_settings_for_container(container_args, settings_docker_arg))]

    # Non-root created target files belong to current user (uid mapped above).
    util.run(cmd, timeout=3600)


def _rewrite_settings_for_container(args: list[str], has_mount: bool) -> list[str]:
    out: list[str] = []
    skip_next = False
    for i, a in enumerate(args):
        if skip_next:
            skip_next = False
            continue
        if a == "-s" and i + 1 < len(args):
            if has_mount:
                out.extend(["-s", "/m2settings/settings.xml"])
            else:
                out.extend(["-s", args[i + 1]])
            skip_next = True
            continue
        out.append(a)
    return out


def _shell_quote(s: str) -> str:
    return "'" + s.replace("'", "'\\''") + "'"


def build_upstream_admin_jar(upstream_root: Path, work_dir: Path, mirror_url: str, sha: str) -> Path:
    # Cache key suffix "-p1" marks build with -parameters enabled and release profile disabled.
    cache_key = f"{sha}-p1"
    cache_dir = work_dir / "admin-jar-cache" / cache_key
    cached_jar = cache_dir / "xxl-job-admin.jar"
    if cached_jar.is_file() and cached_jar.stat().st_size > 10_000_000:
        util.log(f"复用已编译的上游 Admin jar: {cached_jar}")
        return cached_jar

    # Build in a writable copy under work_dir so upstream extraction stays clean.
    build_src = work_dir / f"admin-build-src-{sha[:12]}-p1"
    if not (build_src / "pom.xml").is_file():
        util.safe_rmtree(build_src)
        ignore = shutil.ignore_patterns(".git")
        shutil.copytree(upstream_root, build_src, ignore=ignore)

    settings_file = work_dir / "maven-settings-admin.xml"
    settings_file.write_text(render_maven_settings(mirror_url), encoding="utf-8")

    run_maven([
        "-f", str(build_src / "pom.xml"),
        "-pl", "xxl-job-admin", "-am",
        "clean", "package", "-P", "!release", "-Dmaven.test.skip=true", "-Dmaven.compiler.parameters=true",
    ], cwd=build_src, work_dir=work_dir, settings_xml=settings_file)

    jars = [p for p in (build_src / "xxl-job-admin" / "target").glob("xxl-job-admin-*.jar")
            if not p.name.endswith(".original")]
    if len(jars) != 1:
        raise RuntimeError(f"编译后未唯一找到 Admin fat jar: {jars}")
    cache_dir.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(jars[0], cached_jar)
    return cached_jar
