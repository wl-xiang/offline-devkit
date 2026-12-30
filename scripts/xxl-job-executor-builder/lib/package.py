from __future__ import annotations

import datetime
import hashlib
import json
import os
import platform as pyplatform
import shutil
import subprocess
from pathlib import Path
from typing import Any

from . import util
from .upstream import render_maven_settings

IMAGE_NAME = "xxl-job-executor"


def image_ref_for(version_label: str, platform_name: str) -> str:
    arch = platform_name.split("/", 1)[1]
    tag = f"{version_label}-linux-{arch}"
    return f"{IMAGE_NAME}:{tag}"


def tarball_name_for(version_label: str, platform_name: str) -> str:
    arch = platform_name.split("/", 1)[1]
    return f"XXL Job Executor-{version_label}-linux-{arch}.tgz"


def write_env_files(bundle: Path, config: dict[str, Any], image_ref: str, for_example: bool = False) -> None:
    data = {
        "XXL_JOB_EXECUTOR_IMAGE": image_ref,
        "COMPOSE_PROJECT_NAME": "xxl-job-executor-python",
        "XXL_JOB_CONTAINER_NAME": "xxl-job-executor-python",
        "XXL_JOB_RESTART_POLICY": "unless-stopped",
        "TZ": "Asia/Shanghai",
        "JAVA_OPTS": "-Xms256m -Xmx512m",
        "XXL_JOB_ADMIN_ADDRESSES": config["xxljob_admin_addresses"],
        "XXL_JOB_ACCESS_TOKEN": "default_token" if for_example else config["xxljob_admin_token"],
        "XXL_JOB_EXECUTOR_APPNAME": config["xxljob_executor_appname"],
        "XXL_JOB_EXECUTOR_IP": "",
        "XXL_JOB_EXECUTOR_PORT": config["executor_port"],
        "XXL_JOB_EXECUTOR_ADDRESS": "",
        "XXL_JOB_EXECUTOR_HOST_PORT": config["executor_host_port"],
        "XXL_JOB_SERVER_PORT": 8081,
        "XXL_JOB_LOG_RETENTION_DAYS": 30,
        "GITEA_SERVER_ENDPOINT": config["gitea_endpoint"],
        "GITEA_ACCESS_TOKEN": "" if for_example else config["gitea_token"],
        "PYTHON_TASK_BASE_PATH": "/workspace/python-task",
        "PYTHON_TASK_DEFAULT_OWNER": "data-group",
        "PYTHON_TASK_DEFAULT_REPO": "python_task",
        "PYTHON_TASK_DEFAULT_BRANCH": "master",
        "PYTHON_TASK_KEEP_WORKSPACE": "false",
    }
    if for_example:
        data["GITEA_SERVER_ENDPOINT"] = "http://your-gitea-server:3000"
    header = (
        "XXL Job Executor 离线部署环境变量\n"
        "1) XXL_JOB_ADMIN_ADDRESSES：XXL-JOB Admin 地址，如带 context path（如 /xxl-job-admin）请写完整。\n"
        "2) XXL_JOB_ACCESS_TOKEN：必须与 Admin 中该执行器组（AppName）配置的 Access Token 完全一致；3.5+ 不能为空。\n"
        "3) GITEA_ACCESS_TOKEN：保存在本文件，不会写入 Docker 镜像层；请妥善保管本目录和离线包。\n"
        "4) XXL_JOB_EXECUTOR_ADDRESS：若 Admin 无法通过自动注册的容器 IP:端口 访问本 Executor（跨主机/跨网段/端口映射），\n"
        "   请填写 Admin 可达的地址，例如 http://<宿主机IP>:<XXL_JOB_EXECUTOR_HOST_PORT>/ 。"
    )
    util.write_dotenv(bundle / (".env.example" if for_example else ".env"), data, header)


def make_docker_context(context_dir: Path, src_project_dir: Path, config: dict[str, Any]) -> None:
    script_root = Path(__file__).resolve().parent.parent
    tpl = script_root / "templates"
    util.safe_rmtree(context_dir)
    context_dir.mkdir(parents=True)

    shutil.copytree(src_project_dir, context_dir / "src",
                    ignore=shutil.ignore_patterns("target", ".git"))
    for name in ("Dockerfile", "docker-entrypoint.sh", "install-pip-packages.py"):
        shutil.copyfile(tpl / name, context_dir / name)
    os.chmod(context_dir / "docker-entrypoint.sh", 0o755)

    (context_dir / "maven-settings.xml").write_text(
        render_maven_settings(config.get("maven_mirror_url", "")), encoding="utf-8")
    (context_dir / "pip-packages.txt").write_text(
        "\n".join(config.get("pip_packages", [])) + ("\n" if config.get("pip_packages") else ""), encoding="utf-8")
    (context_dir / ".dockerignore").write_text(
        "src/target\nsrc/upstream/**/target\n*.tgz\n*.tar.gz\nvolumes\n.env\n", encoding="utf-8")


def build_docker_image(context_dir: Path, image_ref: str, platform_name: str, config: dict[str, Any], resolved: dict[str, Any]) -> None:
    base_env = dict(os.environ, DOCKER_BUILDKIT="1")
    build_args = [
        "--build-arg", f"PIP_INDEX_URL={config.get('pip_index_url', '')}",
    ] + ([ "--build-arg", "APT_PACKAGES=" + " ".join(config.get("apt_packages", []))] if config.get("apt_packages") else [])

    labels = [
        "--label", f"org.opencontainers.image.version={resolved['maven_version']}",
        "--label", f"org.opencontainers.image.revision={resolved['commit_sha']}",
        "--label", f"com.offlinedevkit.xxljob.upstream={resolved['branch_or_tag']}",
    ]

    has_buildx = subprocess.run(["docker", "buildx", "version"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    if has_buildx:
        cmd = ["docker", "buildx", "build", "--load", "--provenance=false", "--sbom=false",
               "--platform", platform_name,
               "-t", image_ref, "-f", str(context_dir / "Dockerfile")] + build_args + labels + [str(context_dir)]
    else:
        cmd = ["docker", "build", "--platform", platform_name,
               "-t", image_ref, "-f", str(context_dir / "Dockerfile")] + build_args + labels + [str(context_dir)]
    util.run(cmd, cwd=context_dir, env=base_env, timeout=3600, redact=config["secrets"])

    # Verify image architecture matches requested platform natively.
    out = subprocess.check_output(["docker", "image", "inspect", image_ref, "--format", "{{.Os}}/{{.Architecture}}"], text=True).strip()
    if out != platform_name:
        raise RuntimeError(f"构建出的镜像平台为 {out}，与期望 {platform_name} 不一致")


def save_image_tgz(image_ref: str, tgz_path: Path) -> None:
    tmp_path = tgz_path.with_suffix(".tgz.part")
    with open(tmp_path, "wb") as raw_out:
        p_save = subprocess.Popen(["docker", "save", image_ref], stdout=subprocess.PIPE)
        assert p_save.stdout is not None
        p_gz = subprocess.Popen(["gzip", "-c"], stdin=p_save.stdout, stdout=raw_out)
        p_save.stdout.close()
        rc_gz = p_gz.wait()
        rc_save = p_save.wait()
    if rc_save != 0 or rc_gz != 0:
        tmp_path.unlink(missing_ok=True)
        raise RuntimeError(f"docker save | gzip 失败（docker save={rc_save}, gzip={rc_gz}）")
    tmp_path.replace(tgz_path)


def render_bundle_readme(bundle_name: str, image_ref: str, resolved: dict[str, Any], config: dict[str, Any], platform_name: str) -> str:
    return f"""# XXL Job Executor 离线部署包

- 镜像文件：`{bundle_name}`
- 镜像名（已写入 `.env`）：`{image_ref}`
- 目标平台：`{platform_name}`（Java 17+ / Spring Boot {resolved['spring_boot_version']}）
- XXL-JOB 上游：分支/Tag `{resolved['branch_or_tag']}`，commit `{resolved['commit_sha'][:12]}`，core 版本 `{resolved['maven_version']}`
- JobHandler：**`pythonTask`**（兼容线上存量参数格式与环境变量）

## 快速开始（目标 Linux 服务器，需已安装 Docker 与 Docker Compose v2）

1. 将整个离线包目录上传并解压到服务器（目录路径建议不含空格；脚本本身已兼容含空格路径）。
2. 加载镜像：

   ```bash
   bash ./load.sh
   ```

3. 编辑 `.env`，至少核对以下项：

   - `XXL_JOB_ADMIN_ADDRESSES`：私有化 XXL-JOB Admin 地址（若有 context path，例如 `http://IP:28080/xxl-job-admin`，请完整填写）。
   - `XXL_JOB_EXECUTOR_APPNAME`：执行器 AppName，必须与 Admin「执行器管理」中执行器组的 **AppName** 完全一致。
   - `XXL_JOB_ACCESS_TOKEN`：必须与 Admin 该执行器组的 **Access Token** 完全一致。XXL-JOB 3.5+ 强制非空，留空无法启动/注册。
   - `XXL_JOB_EXECUTOR_ADDRESS`：如果 Admin 与 Executor 不在同一个 Docker 网络，或跨主机/通过宿主机端口映射访问，建议显式填写 `http://<Admin能访问到的宿主机IP>:{config['executor_host_port']}/`（默认值留空时会自动注册容器内网 IP 与 `XXL_JOB_EXECUTOR_PORT`）。
   - `GITEA_SERVER_ENDPOINT`、`GITEA_ACCESS_TOKEN`：Gitea 地址与访问 Token（本包已按 Action 输入预填）。

4. 启动与查看日志：

   ```bash
   docker compose -f "Docker Compose.yaml" --env-file .env up -d
   docker compose -f "Docker Compose.yaml" logs -f
   ```

5. 卸载容器并删除对应镜像：

   ```bash
   bash ./clean.sh --down
   # 若只想在容器已停止后单独删镜像（有容器引用时默认保护拒绝删除）：
   bash ./clean.sh
   ```

## 在 XXL-JOB Admin 3.5+ 中配置执行器组（关键）

在 Admin Web 页面「执行器管理」→「新增执行器」：

- **AppName**：填 `.env` 的 `XXL_JOB_EXECUTOR_APPNAME`（默认 `xxl-job-executor-python`，规则：小写字母开头、小写字母/数字/短横线，长度 4~64）。
- **名称**：任意 4~12 字符名称，如 `Python脚本执行器`。
- **注册方式**：自动注册（地址类型选「自动注册」）。
- **Access Token**：必须与 `.env` 的 `XXL_JOB_ACCESS_TOKEN` 相同。Admin 3.5 网页表单默认要求 `^[a-z][a-z0-9_]{{3,49}}$`（长度 4~50），例如 `xxl_exec_prod_token`；若数据库中直接维护了其他字符形式的 token，以数据库 `xxl_job_group.access_token` 为准。

> Admin 3.5 的 `/api/registry`、`/api/addJob`、`/api/triggerJob` 等开放接口会校验 `xxl_job_group` 记录必须已存在且 `access_token` 匹配；也就是说**必须先有该 AppName 的执行器组，自动注册才能成功**，Admin 不会为陌生 AppName 自动建组。

## 存量任务迁移（兼容说明）

保持原有任务的 `JobHandler = pythonTask` 不变，任务参数支持原有格式：

```text
owner: data-group
repo: python_task
branch: master
taskName: task001
startFile: start.sh
param: --mode daily hello
```

- 默认缺省值与旧定制版一致：`owner=data-group`、`repo=python_task`、`branch=master`、`startFile=start.sh`（Windows 下 `start.bat`）。
- 环境变量兼容：`GITEA_SERVER_ENDPOINT`（新）→ `GITEA_ENDPOINT` → `git-url`（旧）；`GITEA_ACCESS_TOKEN`（新）→ `GITEA_TOKEN` → `git-token`（旧）。旧 `python-task.*` Spring 属性仍支持。
- 新增可选字段：`giteaEndpoint`（单次任务覆盖 Gitea 地址）、`taskTimeout`（秒，脚本超时强杀整个进程树）。也支持 JSON 对象格式（可用 `"args": ["--msg", "hello world"]` 精确保留带空格参数）。
- 参数传递：`param` 按旧版空白拆分习惯传参，并额外支持单/双引号包裹含空格的参数。脚本工作目录为入口脚本所在目录。
- 脚本输出：实时写入 XXL 执行日志文件，可在 Admin「调度日志 → 查看执行日志」查看；若输出内容包含 Gitea Token 或 XXL Access Token，会自动替换为 `***`。

## 新版协议与旧版 Admin 的关系（重要）

- `v3.5.0` 与 `latest` 均使用所选版本官方 `xxl-job-core`：
  - Executor 内嵌 Netty 端点从旧版 `/run` 升级为 `/trigger`，鉴权请求头为 `XXL-JOB-ACCESS-TOKEN` + `XXL-JOB-APPNAME`。
  - 注册/回调 Admin 地址为 `<admin地址>/api/...`（因此 `XXL_JOB_ADMIN_ADDRESSES` 填 Admin 根地址，**不要**再拼 `/api`）。
- 本适配版的「兼顾」是指：**保留存量 `pythonTask` 业务参数与脚本目录/传参习惯，升级到新版官方 core 与新版 Admin 协议**。旧版 2.x / 3.4 及更早的 Admin 调度器调用的是 `/run` 旧协议，不能直接调度本 3.5 core Executor；若要保留旧 Admin 上的业务，可将存量任务迁移到 3.5 Admin 的 `pythonTask` 执行器组后切流（或让新旧两套 Executor 并行一段时间灰度切换）。

## 目录与文件说明

| 文件 | 说明 |
| --- | --- |
| `{bundle_name}` | `docker save` 导出的 gzip 压缩镜像包（tgz） |
| `load.sh` / `clean.sh` | 自动加载镜像 / 安全删除对应镜像（`--down` 先停容器，`-f` 强制） |
| `Dockerfile` | 多阶段 Dockerfile，上下文就是本目录，可直接 `docker build -t ... .` 重建 |
| `Docker Compose.yaml` / `docker-compose.yml` | 内容完全一致；前者按要求命名，后者方便 compose 默认识别 |
| `src/` | 适配版完整 Maven 源码 + 同 commit `xxl-job-core` 源码（`src/upstream/`）+ 单测 |
| `.env` / `.env.example` | 预填运行参数（`.env` 含 Token，请注意保密）与空白模板 |
| `workflow-params.json` / `build-info.json` | 脱敏后的构建输入参数与非敏感构建元数据 |
| `SHA256SUMS` | 文件完整性校验（不含 `.env`，方便后续修改配置） |

## 在线环境从源码重建镜像

在本目录（含 `Dockerfile` 与 `src/`）执行：

```bash
docker build -t xxl-job-executor:rebuild .
```

内网完全离线且没有 Maven 依赖缓存的机器请直接使用 `load.sh` 加载镜像；如需离线改 Java 代码重新编译，请预先在有网机器缓存 `m2` 仓库并挂载到 Docker 构建缓存目录 `/root/.m2`。
"""


def build_bundle(
    bundle_dir: Path,
    src_project_dir: Path,
    context_dir: Path,
    image_ref: str,
    platform_name: str,
    config: dict[str, Any],
    resolved: dict[str, Any],
    upstream_tar_sha256: str,
    tests_summary: dict[str, Any],
) -> Path:
    util.safe_rmtree(bundle_dir)
    bundle_dir.mkdir(parents=True)

    # 1. Ship source & build files identical to what produced the image.
    shutil.copytree(src_project_dir, bundle_dir / "src",
                    ignore=shutil.ignore_patterns("target", ".git"))
    tpl = Path(__file__).resolve().parent.parent / "templates"
    shutil.copyfile(context_dir / "Dockerfile", bundle_dir / "Dockerfile")
    shutil.copyfile(context_dir / "maven-settings.xml", bundle_dir / "maven-settings.xml")
    shutil.copyfile(context_dir / "docker-entrypoint.sh", bundle_dir / "docker-entrypoint.sh")
    shutil.copyfile(context_dir / "install-pip-packages.py", bundle_dir / "install-pip-packages.py")
    shutil.copyfile(context_dir / "pip-packages.txt", bundle_dir / "pip-packages.txt")
    shutil.copyfile(context_dir / ".dockerignore", bundle_dir / ".dockerignore")
    os.chmod(bundle_dir / "docker-entrypoint.sh", 0o755)

    shutil.copyfile(tpl / "docker-compose.yaml", bundle_dir / "Docker Compose.yaml")
    shutil.copyfile(tpl / "docker-compose.yaml", bundle_dir / "docker-compose.yml")
    shutil.copyfile(tpl / "load.sh", bundle_dir / "load.sh")
    shutil.copyfile(tpl / "clean.sh", bundle_dir / "clean.sh")
    os.chmod(bundle_dir / "load.sh", 0o755)
    os.chmod(bundle_dir / "clean.sh", 0o755)

    # 2. Environment files.
    write_env_files(bundle_dir, config, image_ref, for_example=False)
    write_env_files(bundle_dir, config, image_ref, for_example=True)

    # 3. Metadata (redacted).
    redacted_meta = {
        "workflow": "Build XXL job executor",
        "platform": platform_name,
        "image": image_ref,
        "image_name": IMAGE_NAME,
        "version_label": resolved["version_label"],
        "xxljob_maven_version": resolved["maven_version"],
        "upstream_branch_or_tag": resolved["branch_or_tag"],
        "upstream_commit_sha": resolved["commit_sha"],
        "upstream_source_sha256": upstream_tar_sha256,
        "inputs": config["redacted_inputs"],
        "validation_warnings": config["warnings"],
        "tests": tests_summary,
        "built_at_utc8": datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=8))).isoformat(timespec="seconds"),
        "builder_host_os_arch": f"{pyplatform.system()}-{pyplatform.machine()}",
    }
    (bundle_dir / "workflow-params.json").write_text(
        json.dumps(config["redacted_inputs"], ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (bundle_dir / "build-info.json").write_text(
        json.dumps(redacted_meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    assert not config["gitea_token"] or config["gitea_token"] not in (bundle_dir / "build-info.json").read_text(encoding="utf-8")
    assert not config["gitea_token"] or config["gitea_token"] not in (bundle_dir / "workflow-params.json").read_text(encoding="utf-8")

    # 4. Save Docker image tgz (filename literally includes "XXL Job Executor" and version).
    tgz_name = tarball_name_for(resolved["version_label"], platform_name)
    tgz_path = bundle_dir / tgz_name
    util.log(f"导出镜像包: {tgz_name}")
    save_image_tgz(image_ref, tgz_path)

    # 5. README & checksums.
    (bundle_dir / "README.md").write_text(
        render_bundle_readme(tgz_name, image_ref, resolved, config, platform_name), encoding="utf-8")
    write_sha256s(bundle_dir)
    verify_bundle(bundle_dir, platform_name, resolved["version_label"])
    return tgz_path


def write_sha256s(bundle_dir: Path) -> None:
    lines = []
    files = sorted(
        p for p in bundle_dir.rglob("*")
        if p.is_file() and p.name not in ("SHA256SUMS", ".env") and "volumes" not in p.relative_to(bundle_dir).parts
    )
    for p in files:
        digest = hashlib.sha256(p.read_bytes()).hexdigest()
        lines.append(f"{digest}  {p.relative_to(bundle_dir).as_posix()}")
    (bundle_dir / "SHA256SUMS").write_text("\n".join(lines) + "\n", encoding="utf-8")


def verify_bundle(bundle_dir: Path, platform_name: str, version_label: str) -> None:
    required = [
        "Dockerfile", "Docker Compose.yaml", "docker-compose.yml",
        "src/pom.xml",
        "src/src/main/java/com/xxl/job/executor/jobhandler/PythonXxlJob.java",
        "src/src/main/resources/application.properties",
        "src/upstream/pom.xml",
        "load.sh", "clean.sh",
        ".env", ".env.example", "README.md", "SHA256SUMS",
        "workflow-params.json", "build-info.json",
    ]
    for rel in required:
        if not (bundle_dir / rel).exists():
            raise RuntimeError(f"离线包缺少必需文件: {rel}")
    tgz_name = tarball_name_for(version_label, platform_name)
    tgz = bundle_dir / tgz_name
    if not tgz.is_file() or tgz.stat().st_size < 10_000_000:
        raise RuntimeError(f"镜像 tgz 不存在或过小: {tgz}")
    if not (bundle_dir / "Docker Compose.yaml").read_bytes() == (bundle_dir / "docker-compose.yml").read_bytes():
        raise RuntimeError("Docker Compose.yaml 与 docker-compose.yml 内容不一致")
