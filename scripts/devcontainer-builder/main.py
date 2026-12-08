#!/usr/bin/env python3
"""离线 Python 开发环境镜像构建入口。

执行序列（对应计划书 4.6）:
    1. 读取环境变量 → lib/params.py 解析与校验
    2. lib/render.py 渲染 Dockerfile / docker-compose.yml.tpl / Makefile /
       requirements.txt / main.py 占位 / install.sh / readme.html /
       .dockerignore / .gitignore
    3. lib/pip.py 复用 pip_download 逻辑下载 wheels/
    4. lib/docker.py buildx 构建 prod(/dev)、拉取外挂镜像、docker save 直出 gzip
    5. lib/package.py 打包 devcontainer-src_<arch>_<ts>.tgz；镜像归档
       devcontainer-docker-images_<arch>_<ts>.tgz 已在上一步直出；
       install.sh、readme.html 与 devcontainer.json（本次 workflow 输入
       参数快照，由 lib/params.py 的 workflow_inputs_snapshot 生成）写入 dist/
    6. lib/summary.py 写 GITHUB_STEP_SUMMARY / GITHUB_OUTPUT，
       上传唯一 Artifact：<image_prefix>_devcontainer_<arch>_<ts>（zip，内含镜像归档
       tgz、src tgz、install.sh、clean.sh（一键清理，按 images.txt 删容器/镜像）、
       check.sh（按 images.txt 自检镜像导入情况）、images.txt、readme.html
       与 devcontainer.json；
       css_framework_install=*_pack_in_artifact 时额外包含
       <框架标签>-<version>.tgz）

本地联调可设置 DEVCONTAINER_SKIP_DOCKER=1 跳过 docker 步骤。
"""

import os
import shutil
import sys
import traceback
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from lib import docker as docker_mod  # noqa: E402
from lib import framework as framework_mod  # noqa: E402
from lib import package as package_mod  # noqa: E402
from lib import params as params_mod  # noqa: E402
from lib import pip as pip_mod  # noqa: E402
from lib import render as render_mod  # noqa: E402
from lib import summary as summary_mod  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]

SKIP_DOCKER_VALUES = {"1", "true", "yes"}


def _annotation(message):
    one_line = " ".join(str(message).split())
    print(f"::error::{one_line}", file=sys.stderr)


def main():
    try:
        p = params_mod.load()
    except params_mod.ParamError as e:
        _annotation(f"参数校验失败: {e}")
        return 2

    print("== 参数 ==")
    print(f"  platform={p.docker_platform} target_codec={p.target_codec} "
          f"source_layout={p.source_layout} nginx_mode={p.nginx_mode} "
          f"enable_db={p.db_service} glibc={p.glibc_version} ({p.pip_platform_tag}) "
          f"mirror={p.pip_mirror} ts={p.ts} (UTC+8) image_tag={p.tag}")
    print(f"  pip_packages={p.pip_package_list} apt_packages={p.apt_package_list} "
          f"build_dev_image={p.build_dev_image} dev_image_only={p.dev_image_only}")
    if p.go_enabled:
        print(f"  golang={p.go_version} golang_mods={p.golang_mod_list}")
    print(f"  db service (enable_db={p.db_service}) "
          f"postgres={p.enable_postgres} mysql={p.enable_mysql} "
          f"mongo={p.enable_mongo} db_depends={p.has_db_service}")
    if p.source_layout == "febe_separation" and not p.enable_nginx:
        print("  注意: source_layout=febe_separation 且 nginx_mode=none —— web/ 的静态产物"
              "（web/dist/）没有 nginx 托管，请自行分发或改选 nginx_mode")
    print(f"  playwright={p.enable_playwright} "
          f"oracle_instantclient={p.oracle_instantclient_mode}")
    print(f"  preset_envs={[k for k, _v in p.preset_env_pairs]}")
    print(f"  node={p.enable_node}(v{p.node_version}) npm_packages={p.npm_package_list} "
          f"npm_packages_dir={p.npm_packages_dir}")
    print(f"  css_framework_install={p.css_framework_install}")
    print(f"  enable_fe_framework={p.fe_framework}"
          + (f" ({p.fe_framework.capitalize()} stack: dev only, dir={p.fe_dir}/, "
             f"source_layout 联动 febe_separation, "
             f"node_dev_only={p.node_dev_only})" if p.fe_enabled else ""))
    if p.fe_enabled and not p.node_in_target:
        print(f"  注意: enable_fe_framework={p.fe_framework} 自动启用 Node 24，"
              "且前端依赖只安装进 dev 镜像（prod 仅保留后端依赖）")
    print(f"  enable_sync_tool={p.enable_sync_tool}"
          + (f" (push image={p.sync_image})" if p.enable_sync_tool else ""))

    work_dir = REPO_ROOT / "dist" / "devcontainer"
    if work_dir.exists():
        shutil.rmtree(work_dir)
    staging = work_dir / "src"
    staging.mkdir(parents=True)

    # 1. 模板渲染（requirements.txt 供下一步 pip download 使用）
    render_mod.render_all(p, staging)

    # 1.5 前端框架 pack_in_artifact：构建期下载离线 tgz（随 Artifact 分发，
    #     install.sh 在离线机器上解压到 <项目根>/src/vendor/<框架标签>-<version>）
    framework_tgz = None
    if p.framework_pack:
        framework_tgz = framework_mod.download_framework_tgz(
            p, REPO_ROOT / "dist"
        )

    # 2. pip download → wheels/
    wheels_count = pip_mod.download_wheels(p, staging)

    # 3. docker 构建 / 拉取 / 导出
    skip_docker = os.environ.get("DEVCONTAINER_SKIP_DOCKER", "").strip().lower() in SKIP_DOCKER_VALUES
    images = []
    images_tgz = None
    if skip_docker:
        print("== DEVCONTAINER_SKIP_DOCKER=1，跳过 docker 构建/保存（本地联调用）==")
    else:
        if p.dev_image_only:
            # 只构建 dev 镜像：部署与开发共用，镜像归档也仅包含这一个镜像
            print("== docker build (dev only) ==")
            docker_mod.build_image(p, staging, "dev", p.dev_image)
        else:
            print("== docker build (prod) ==")
            docker_mod.build_image(p, staging, "prod", p.prod_image)
            if p.build_dev_image:
                print("== docker build (dev) ==")
                docker_mod.build_image(p, staging, "dev", p.dev_image)
        if p.enable_sync_tool:
            # 代码同步工具运行环境：独立最小 python 镜像（构建期联网安装 paramiko）
            print("== docker build (push runtime) ==")
            push_ctx = work_dir / "push"
            push_ctx.mkdir(parents=True, exist_ok=True)
            (push_ctx / "Dockerfile").write_text(
                render_mod.render_dockerfile_push(p), encoding="utf-8"
            )
            docker_mod.build_push_image(p, push_ctx, p.sync_image)
        docker_mod.pull_service_images(p)
        images = docker_mod.image_list(p)
        images_tgz = (
            REPO_ROOT / "dist"
            / f"devcontainer-docker-images_{p.arch_label}_{p.ts}.tgz"
        )
        print("== docker save (gzip) ==")
        docker_mod.save_images(images, images_tgz)

    # 4. 打包产物
    # wheels/ 已在镜像构建阶段安装（BuildKit bind mount，不落入任何镜像层），
    # 不再随 src 产物分发；同时把 Dockerfile 改写为不含 wheels/ 的联网重建版本，
    # 避免引用不存在的目录
    shutil.rmtree(staging / "wheels", ignore_errors=True)
    render_mod.render_src_dockerfile(p, staging)
    # .dockerignore 供 src 产物分发（install.sh 安装/合并到用户项目根目录）。
    # 必须在 docker 构建之后才写入：staging 即构建上下文，若在构建前写入，
    # 其 wheels/ 排除规则会导致构建期引用 wheels 失败（Copy ignored file）
    (staging / ".dockerignore").write_text(
        render_mod.render_dockerignore(p), encoding="utf-8"
    )
    src_tgz = REPO_ROOT / "dist" / f"devcontainer-src_{p.arch_label}_{p.ts}.tgz"
    package_mod.make_src_tgz(staging, src_tgz)
    print(f"== src 产物: {src_tgz} "
          f"({package_mod.human_size(src_tgz.stat().st_size)}) ==")

    # install.sh 与安装说明：独立文件（与两个 tgz 一同放进唯一的 bundle Artifact zip）
    install_sh = render_mod.render_install_sh(
        p, REPO_ROOT / "dist" / "install.sh"
    )
    print(f"== install 脚本: {install_sh} ==")
    # clean.sh（一键清理：compose down + 按 images.txt 删除容器/镜像）与
    # images.txt（镜像清单）：与 install.sh 同级分发（zip 顶层），
    # 不安装进项目，留在 downloads/ 供卸载/清理使用
    clean_sh = render_mod.render_clean_sh(p, REPO_ROOT / "dist" / "clean.sh")
    print(f"== 清理脚本: {clean_sh} ==")
    # check.sh（镜像导入自检：按 images.txt 逐镜像 docker image inspect）：
    # 与 install.sh / clean.sh 同级分发（zip 顶层），留在 downloads/ 供导入校验
    check_sh = render_mod.render_check_sh(p, REPO_ROOT / "dist" / "check.sh")
    print(f"== 自检脚本: {check_sh} ==")
    images_txt = REPO_ROOT / "dist" / "images.txt"
    images_txt.write_text(render_mod.render_images_txt(p), encoding="utf-8")
    print(f"== 镜像清单: {images_txt} ==")
    readme_html = render_mod.render_readme_html(
        p, REPO_ROOT / "dist" / "readme.html"
    )
    print(f"== 安装说明: {readme_html} ==")

    # workflow 输入参数快照：与 install.sh / readme.html 同级（zip 顶层），
    # 随 Artifact 分发，install.sh 会把它安装到 <项目根>/devcontainer.json。
    # 输出为纯 JSON 文件（minimal / normal / full 三层参数快照 + meta
    # 构建来源信息，无注释）。
    devcontainer_json = REPO_ROOT / "dist" / "devcontainer.json"
    workflow_params_snapshot = params_mod.workflow_inputs_snapshot()
    devcontainer_json.write_text(
        params_mod.workflow_params_json(workflow_params_snapshot),
        encoding="utf-8",
    )
    print(f"== workflow 参数快照: {devcontainer_json} ==")

    if images_tgz is not None:
        print(f"== 镜像归档产物: {images_tgz} "
              f"({package_mod.human_size(images_tgz.stat().st_size)}) ==")

    # 5. Summary / Outputs
    results = {
        "src_tgz": src_tgz,
        "images_tgz": images_tgz,
        "install_sh": install_sh,
        "clean_sh": clean_sh,
        "check_sh": check_sh,
        "images_txt": images_txt,
        "readme_html": readme_html,
        "devcontainer_json": devcontainer_json,
        "framework_tgz": framework_tgz,
        # minimal 只含用户实际改动过的输入，直接展示在构建摘要中
        "workflow_params_minimal": workflow_params_snapshot["minimal"],
        "images": images,
        "wheels_count": wheels_count,
        "skipped_docker": skip_docker,
    }
    summary_mod.emit(p, results)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception as e:  # noqa: BLE001
        traceback.print_exc()
        _annotation(f"构建失败: {e}")
        sys.exit(1)
