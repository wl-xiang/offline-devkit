# scripts/xxl-job-executor-builder

GitHub Action Workflow **Build XXL job executor**（`.github/workflows/build-xxl-job-executor.yml`）的实现代码目录。

Workflow YAML 只负责声明参数、按平台选择原生 Runner（`linux/amd64` → `ubuntu-24.04`，`linux/arm64` → `ubuntu-24.04-arm`）、安装 JDK17/buildx、调用本目录的 Python 入口并上传产物；具体构建、测试、E2E、打包逻辑全部在这里实现，便于单测与本地复现。

## 目录结构

```text
scripts/xxl-job-executor-builder/
├── main.py                     # CLI 入口：validate / resolve / build / real-gitea-test
├── lib/
│   ├── params.py               # WORKFLOW_INPUTS（12 个，与 YAML 同步由单测保证 ≤25）与参数校验/注入防护
│   ├── upstream.py             # 上游版本/commit 解析、tarball 下载与安全解压、pom 属性解析、src 工程生成、Maven 执行（自动 Docker 降级）
│   ├── package.py              # Docker 多阶段镜像构建、docker save | gzip 导出 tgz、.env/脱敏 JSON/SHA256SUMS/README 生成与完整性检查
│   ├── e2e.py                  # Docker E2E 编排（MySQL 8 + 同 commit Admin + 临时私有 Gitea / 外部只读 Gitea）与清理
│   └── util.py                 # 子进程日志脱敏、HTTP 重试、经验证的 Compose dotenv 转义、GITHUB_OUTPUT / Step Summary 写入
├── templates/
│   ├── Dockerfile              # 多阶段构建模板（buildx cache mount 缓存 /root/.m2；关闭 provenance/SBOM 由 builder 传参控制）
│   ├── docker-compose.yaml     # 渲染为离线包中的 "Docker Compose.yaml" 与 "docker-compose.yml"
│   ├── docker-entrypoint.sh    # tini 之后 exec java（TZ/JAVA_OPTS/PARAMS 支持）
│   ├── load.sh                 # 离线自动 docker load 并校验 .env 声明的镜像存在
│   ├── clean.sh                # 安全删镜像（--down 先停容器，-f 强制；有容器引用默认拒绝删；保留 volumes）
│   ├── maven-settings.xml      # Maven settings 模板（默认直连 Maven Central，可选 MAVEN_MIRROR_URL）
│   └── install-pip-packages.py # 按行读取 requirements 列表并通过 subprocess 数组调用 pip install（不走 shell）
├── src-template/               # 适配版 Java 工程模板（src/main/...、src/test/...、application.properties、logback.xml、pom.xml.template）
└── tests/
    └── test_builder.py         # Python builder 单元测试（含 YAML ↔ WORKFLOW_INPUTS 参数数量与 env 映射一致性断言）
```

## 本地运行

要求：Python 3.10+、可用的 Docker（含 Docker Compose v2）。本机**不需要**预装 JDK/Maven——若宿主机没有 JDK17+ 与 `mvn`，会自动在 `maven:3.9-eclipse-temurin-17` 容器中执行 Maven（挂载本地 `m2-cache` 目录作为持久缓存，以当前用户 uid/gid 运行避免文件属主污染）。

本机编译遵循“动态探测本机 OS/架构，只构建当前这一个目标，不交叉编译、不跑多平台矩阵”的原则（不显式传 `--platform` 时由 `native_platform()` 从 `uname`/`platform.machine()` 推导）。

```bash
# 1. 参数校验（环境变量名 INPUT_<参数名大写>）
export INPUT_XXLJOB_VERSION=v3.5.0
export INPUT_GITEA_ENDPOINT=http://192.168.1.10:3000
export INPUT_GITEA_TOKEN=<你的token>
export INPUT_XXLJOB_ADMIN_TOKEN=default_token
export INPUT_PLATFORMS=linux/amd64

python3 scripts/xxl-job-executor-builder/main.py validate
python3 scripts/xxl-job-executor-builder/main.py resolve

# 2. 完整构建 + 单元测试 + 镜像导出 tgz + Docker E2E
#    --keep-image：E2E 结束清理临时容器/镜像后，把离线包镜像重新 load 回本地供立即使用
python3 scripts/xxl-job-executor-builder/main.py build --keep-image

# 产物位置：
#   dist/xxl-job-executor-work/XXL-Job-Executor-<version_label>-<linux-arch>/
```

也可指定 Maven 镜像代理或 pip 镜像（仅限显式传环境变量，默认走官方源）：

- `MAVEN_MIRROR_URL`：替换 `maven-settings.xml` 的 `<mirrorOf>central</mirrorOf>` URL。
- `PIP_INDEX_URL`：Docker build arg `PIP_INDEX_URL`，镜像内安装 pip 包时使用。

## Python 单元测试

```bash
python3 -m unittest discover -s scripts/xxl-job-executor-builder/tests -v
```

## 真实 Gitea 只读联动测试（本机专用）

`.github/workflows` 在公网 GitHub Runner 上运行，无法访问局域网 Gitea，因此远端 E2E 在 Runner 本地临时 Gitea 完成。要在本机用真实 Gitea 配置验证“真实拉取私有 zip 并执行”，运行：

```bash
# 默认读取 ./tmp/xxljob-exec-key.txt（格式为两行 endpoint=... 和 token=...）
# 先决条件：已经构建好 linux/amd64 离线包（上面 build 命令已产出）
python3 scripts/xxl-job-executor-builder/main.py real-gitea-test
```

行为约定（安全保证）：

- 先请求 `GET {endpoint}/api/v1/user`（带 `Authorization: token` 头，超时 15s，最多重试 4 次）。若 Token 无效（401/403）或持续不可达，**打印原因并以退出码 0 跳过 Gitea 联动测试**，报告写入 `dist/real-gitea-integration-report.json`（`status="skipped"`）。
- 若 Token 有效，只执行**只读**操作：不在 Gitea 创建/修改/删除任何仓库、分支或文件，并且只运行已经审查过代码安全性、确认不会写外部数据库/对象存储的演示脚本（例如 `xwl/server` 仓库根目录的 `test_server.py --crash-after 0.5`，它是纯本地演示服务，0.5 秒后打印 `simulated crash` 并以退出码 1 退出）。
  - 覆盖断言：真实私有 zip 下载鉴权与解压 → Python 启动 → 参数传递 → 非零退出码回传 `handle_code=500`（含 `exitCode=1` 与 `demo service started` 日志）→ 所有日志/回调摘要均不含真实 Token。
  - 覆盖真实 Gitea 404 路径（不存在的仓库）。
  - 额外验证旧线上环境变量 `git-url`/`git-token`（清空 `GITEA_SERVER_ENDPOINT`/`GITEA_ACCESS_TOKEN` 后只靠旧变量名从 `.env` 注入）成功拉取私有仓库。
- **绝不会运行**生产数据脚本（如 `xwl/sjcj-tcc-ds/run_xxl.sh`、`xwl/server/server` 守护脚本、`backup.sh` 等）。
- 测试用的 Admin / MySQL / Executor 容器与临时网络在结束时全部清理（`try/finally` 兜底）。

## 关键实现说明

1. **版本标签与镜像命名**
   - `v3.5.0` → 解析上游 tag `3.5.0` 的 commit → `version_label = v3.5.0`。
   - `latest` → 解析上游 `master` 最新 commit SHA → 读取该 commit 根 `pom.xml` 的版本（当前为 `3.5.1-SNAPSHOT`）→ `version_label = <maven_version>-<sha8>`。
   - 离线包文件名：`XXL Job Executor-<version_label>-linux-<arch>.tgz`。
   - 镜像名/tag：`xxl-job-executor:<version_label>-linux-<arch>`（Docker 仓库名全小写，tag 允许大写字母）。
2. **为什么产物 `src/` 里带 `src/upstream/`**
   - 一方面保证 `latest` 的 `3.5.1-SNAPSHOT` core 在 Maven Central 上不存在时也能精确构建到所选 commit 的 core；
   - 另一方面使 Docker 多阶段构建**不依赖外部 `xxl-job-core` 仓库**就能编译出完全匹配所选 commit 的 Executor。
   - 生成方式：从上游源码复制 `xxl-job-core/`（排除 `target`），根 `pom.xml` 的 `<modules>` 裁剪为仅 `xxl-job-core`，并把 `release` profile 的 `<activeByDefault>true</activeByDefault>` 改为 `false`（避免误触发 gpg sign / javadoc / maven central publish 插件）。Maven 命令行仍显式传 `-P '!release'` 双保险；同时因上游把 `<parameters>true</parameters>` 放在 `release` profile 内，裁剪根 POM `<properties>` 与所有 Maven 命令行都显式补上 `maven.compiler.parameters=true`（E2E 构建同 commit `xxl-job-admin` 也依赖它）。
3. **`.env` 特殊字符转义**
   - 已用真实 `docker compose run ... env` 容器环境变量逐项验证：统一写为双引号字符串，内部依次替换 `\` → `\\`、`"` → `\"`、`$` → `$$`（Compose 的 `$$` 在容器环境变量阶段还原为字面单个 `$`，且 `.env` 值不会被二次变量展开破坏 `$VAR` 形式内容）。
   - `.env` 同时配置 `env_file: [.env]` 使额外变量（含旧 `git-url`/`git-token` 连字符键）进入容器环境，`environment:` 再覆盖标准键，两者结合既保证标准键与 `.env` 一致又允许用户追加业务环境变量。
   - 同时在 `.env` 写入 `COMPOSE_PROJECT_NAME=xxl-job-executor-python`，保证用户执行 `docker compose ... up -d` 和 `./clean.sh --down` 使用同一个 Compose 项目名（不会停不到容器）。
4. **Token 脱敏边界**
   - 镜像 `Dockerfile` 不接收任何 Token 构建参数或环境变量，Token 仅存在于交付包 `.env`。
   - `workflow-params.json`、`build-info.json`、Python 日志与 `GITHUB_STEP_SUMMARY` 中 Token 一律打码为 `***` 或 `***（已设置）`。
   - Java 层对 Gitea Token 与长度 ≥4 的 XXL access token 做输出脱敏；E2E 专门用脚本 `echo` Token 的用例验证 Admin 读取到的执行日志里是 `***`。
