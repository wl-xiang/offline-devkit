# Build XXL job executor（XXL-JOB Python/Gitea 定制 Executor 构建）

- 工作流文件：[`.github/workflows/build-xxl-job-executor.yml`](../.github/workflows/build-xxl-job-executor.yml)
- 显示名：**Build XXL job executor**（手动 `workflow_dispatch` 触发，共 12 个输入参数，不超过 25 个上限）
- 实现代码：[`scripts/xxl-job-executor-builder/`](../scripts/xxl-job-executor-builder/README.md)

## 1. 这个 Action 做什么

针对“线上已经大量运行 `pythonTask` 定制 Executor（从 Gitea 拉 zip → 解压 → 执行 Python/shell），但希望升级到新版 XXL-JOB 协议、同时支持新版 Admin 的 Access Token 鉴权”的场景：

1. 从 [`xuxueli/xxl-job`](https://github.com/xuxueli/xxl-job) 拉取所选版本的**确切 commit** 源码（`v3.5.0` 对应上游 tag `3.5.0`，`latest` 对应上游 `master` 最新 commit 并锁定 SHA）。
2. 使用同 commit 的官方 `xxl-job-core` 编译**适配版 Executor**：
   - JobHandler 仍为 **`pythonTask`**；任务参数格式、默认值、`git-url`/`git-token` 等旧环境变量与线上定制版兼容。
   - 底层通信、注册、回调、日志接口全部走**官方新版协议**（支持新版 Admin 强制要求的 Executor `accessToken` 与请求头 `XXL-JOB-ACCESS-TOKEN` / `XXL-JOB-APPNAME`）。
   - 修复旧定制版的一批安全与可靠性隐患（见 [第 7 节](#7-相对线上定制版的改进与安全边界)）。
3. 自动跑 JUnit 单元测试，并在 **Docker E2E** 中拉起 `MySQL 8.0` + 同版本 `XXL-JOB Admin` + 临时私有 `Gitea` + 本 Executor 容器，用真实调度、真实 Gitea 归档下载验证后，才导出离线镜像包上传 Artifact。
4. `platforms` 选择双架构时，`linux/amd64` 和 `linux/arm64` 分别在**对应原生 GitHub Runner**（`ubuntu-24.04` 与 `ubuntu-24.04-arm`）上构建，不使用 QEMU 交叉模拟，保证本地 Maven/Spring Boot 测试和 E2E 结果与目标服务器真实运行一致。

### 重要协议边界（先读）

- **`v3.5.0` / `latest` 产出的 Executor 使用新版 XXL-JOB core 协议**（内嵌 Netty 路由为 `/beat`、`/trigger`、`/kill`、`/log`，调用 Admin 的 `/api/registry`、`/api/callback`）。
- 官方旧版 Admin（如 2.x、3.4 及更早）调度 Executor 走的是旧 `/run` 协议、旧注册接口，**不能直接调度本 3.5 core Executor**。
- 这里“兼顾存量业务”的含义是：**保留 `pythonTask` 业务契约（参数格式、默认值、环境变量、脚本目录习惯）不变，把运行底座升级为官方 3.5 core**，让你在迁移到 **XXL-JOB Admin 3.5+** 时无需重写存量脚本参数。建议生产切流时让旧 Executor 与新 Executor 并行灰度一段时间后再下线旧容器。

## 2. Workflow 输入参数

| 参数 | 类型 / 默认 | 必填 | 说明 |
|---|---|---|---|
| `xxljob_version` | choice，`v3.5.0` | 是 | 可选 `v3.5.0`（上游稳定 tag `3.5.0`）或 `latest`（上游 `master` 最新 commit，锁定 commit SHA 构建；当前解析结果写入 `build-info.json` 与 Job Summary） |
| `gitea_endpoint` | string | 是 | Gitea 服务地址，如 `http://192.168.1.10:3000`。支持子路径（如 `https://git.example.com/gitea`），若末尾误带 `/api/v1` 会自动去重。写入 `.env` |
| `gitea_token` | string，`''` | 否 | Gitea Access Token，**只写入离线包 `.env`**，不会进入 Docker 镜像层 / Dockerfile / 镜像 `ENV`。留空时自动回退仓库 Secret `GITEA_ACCESS_TOKEN`；公开仓库也可留空 |
| `xxljob_admin_token` | string，`default_token` | 否（选填） | **XXL-JOB Admin 执行器组的 Access Token**。XXL-JOB 3.5+ 的 Executor 在 `accessToken` 为空时会**拒绝启动**；若显式传空串则回退 `default_token` 并在 Summary 警告。必须与 Admin 侧该组 `access_token` 一致 |
| `xxljob_admin_addresses` | string，`http://host.docker.internal:8080` | 否 | Admin 地址，多个用英文逗号分隔；若 Admin 有 context path（如 `/xxl-job-admin`）请写完整，但**不要**拼 `/api`（SDK 会自动拼） |
| `xxljob_executor_appname` | string，`xxl-job-executor-python` | 否 | Executor AppName。规则与 Admin 表单一致：`^[a-z][a-z0-9-]*$` 且长度 4~64；必须与 Admin 执行器组的 AppName 相同 |
| `platforms` | choice，`linux/amd64` | 是 | `linux/amd64`、`linux/arm64` 或 `linux/amd64,linux/arm64`（双架构并行两个 Job、各自产出一个离线包 Artifact） |
| `executor_port` | string，`9999` | 否 | Executor 容器内 Netty 监听端口（1~65535） |
| `executor_host_port` | string，`9999` | 否 | 映射到宿主机的端口（1~65535） |
| `pip_packages` | string，`''` | 否 | 额外预装到镜像 `/opt/venv` 的 Python 包，用换行或 `$` 分隔（如 `requests==2.32.3$pandas`）。防止参数注入，拒绝以 `-` 开头的 pip 选项 |
| `apt_packages` | string，`''` | 否 | 额外 apt 包名，空格分隔（如 `jq vim`）；每个名字严格匹配 `^[a-z0-9][a-z0-9+.-]*$` |
| `enable_e2e_test` | boolean，`true` | 是 | 默认 `true`：构建后在隔离的临时 Docker 环境中完成 E2E，全部通过才上传交付 Artifact |

### 建议配置仓库 Secret

如果仓库经常拉同一个私有 Gitea，建议在 GitHub **Settings → Secrets and variables → Actions** 添加 Secret `GITEA_ACCESS_TOKEN`，手动运行时 `gitea_token` 留空即可自动使用，避免在 workflow_dispatch 表单输入记录里留下 Token。

> 即便把 Token 作为输入传入，构建脚本也会做脱敏处理：`workflow-params.json`、`build-info.json`、日志和 Step Summary 里不会写入 Token 明文；只有交付包里的 `.env` 含有你输入的真实 Token（方便内网直接部署，因此**离线包本身要当密钥文件保管**）。

## 3. 离线包 Artifact 内容

每个平台产出一个 Artifact，命名形如 `build-xxl-job-executor-v3.5.0-linux-amd64`。解压后目录直接包含：

| 文件 / 目录 | 说明 |
|---|---|
| `XXL Job Executor-<version_label>-linux-<arch>.tgz` | `docker save` 导出的 gzip 镜像归档，文件名**字面包含 `XXL Job Executor` 与版本号**（例如 `XXL Job Executor-v3.5.0-linux-amd64.tgz`、`XXL Job Executor-3.5.1-SNAPSHOT-a1b2c3d4-linux-amd64.tgz`） |
| `Dockerfile` | 多阶段构建 Dockerfile（先构建同 commit `xxl-job-core` 再构建 fat jar，运行阶段含 Python 3 / venv / git / curl / tini）。构建上下文就是离线包根目录，可直接 `docker build -t ... .` 重建 |
| `Docker Compose.yaml` | 按需求指定文件名（含空格和大写）的 Compose 配置 |
| `docker-compose.yml` | 与 `Docker Compose.yaml` 逐字节一致，方便不指定 `-f` 时 Compose 默认识别 |
| `src/` | 适配版完整源码与 JUnit 测试、独立 `pom.xml`、构建说明，以及 `src/upstream/`（裁剪为仅 `xxl-job-core` 的同 commit 上游源码）与 `src/UPSTREAM_BUILD_INFO.json` |
| `load.sh` | 自动加载镜像：`bash ./load.sh`（自动找目录里的 `*.tgz`）或 `bash ./load.sh "其他路径.tgz"`；加载后自动用 `.env` 的 `XXL_JOB_EXECUTOR_IMAGE` 校验镜像确实存在 |
| `clean.sh` | 删除对应镜像：`bash ./clean.sh [--down] [-f]`。默认有容器引用该镜像时拒绝误删；`--down` 先 Compose 停容器再删镜像；`-f` 强制；镜像不存在时幂等返回 0。默认**保留** `./volumes` 业务/日志目录 |
| `.env` / `.env.example` | 预填了本次 Action 输入的运行参数（`.env` 含 Token 密钥；`.env.example` 为无密钥模板） |
| `docker-entrypoint.sh`、`install-pip-packages.py`、`maven-settings.xml`、`pip-packages.txt` | 重建镜像所需的辅助文件（与 `Dockerfile` 同目录） |
| `.dockerignore`、`README.md` | Docker 构建上下文忽略规则；离线包内的部署说明 |
| `build-info.json`、`workflow-params.json`、`SHA256SUMS` | 非敏感构建信息（commit、镜像名、单测与 E2E 结果）、脱敏参数快照、SHA-256 校验清单（不含 `.env`，方便修改 `.env` 后仍可用 `sha256sum -c SHA256SUMS` 校验包完整性） |

镜像在 Docker 内的标签形如：`xxl-job-executor:v3.5.0-linux-amd64`（与 `.env` 中 `XXL_JOB_EXECUTOR_IMAGE` 完全一致）。构建时关闭了 BuildKit 的 provenance/SBOM 附加清单，兼容内网老版本 Docker `docker load`。

## 4. 内网部署步骤（Admin 3.5+）

### 4.1 在 XXL-JOB Admin 中先建执行器组（必须先做）

XXL-JOB 3.5 有一个关键机制变化：**自动注册不会自动创建新的执行器组（`xxl_job_group` 行）**。Admin 收到 `/api/registry` 时要求该 `appname` 对应的 `xxl_job_group` 记录**已存在**且组上的 `access_token` 非空并与 Executor 一致。

在 Admin Web 页面「执行器管理 → 新增执行器」填写：

1. **AppName**：填 `.env` 中 `XXL_JOB_EXECUTOR_APPNAME`（默认 `xxl-job-executor-python`）。
2. **名称**：例如 `Python脚本执行器`（UI 一般要求 4~12 字符）。
3. **注册方式 / 地址类型**：选**自动注册**。
4. **Access Token**：必须与 `.env` 中 `XXL_JOB_ACCESS_TOKEN`（即 Action 参数 `xxljob_admin_token`）**完全一致**。
   - Admin UI 前端表单默认校验 `^[a-z][a-z0-9_]*$` 长度 4~50（如 `default_token` 或 `xxl_exec_prod_token`）。如果你希望用带连字符/大写的复杂 Token，UI 表单可能拦下，可以直接在 MySQL 更新 `xxl_job_group.access_token`（底层鉴权比较不做正则限制）。

### 4.2 上传离线包并加载启动

```bash
# 1. 上传 GitHub Artifact 解压后的整个目录到目标服务器，进入该目录
cd "/path/to/xxl-job-executor-bundle"

# 2. 保护含密钥的 .env
chmod 600 .env

# 3. 编辑 .env，重点核对：
#    XXL_JOB_ADMIN_ADDRESSES    Admin 地址
#    XXL_JOB_EXECUTOR_APPNAME   执行器组 AppName
#    XXL_JOB_ACCESS_TOKEN       执行器组 Access Token
#    XXL_JOB_EXECUTOR_ADDRESS   若 Admin 跨主机访问，见 4.3
#    GITEA_SERVER_ENDPOINT / GITEA_ACCESS_TOKEN
vi .env

# 4. 加载 Docker 镜像（不需要外网）
bash ./load.sh

# 5. 启动容器
docker compose -f "Docker Compose.yaml" --env-file .env up -d
# （docker-compose.yml 也在同目录，所以直接 docker compose up -d 也可）

# 6. 查看运行日志，确认注册成功
docker logs -f xxl-job-executor-python
```

停止并清理镜像：

```bash
# 停止并删除容器 + 删除 .env 中对应的镜像（保留 ./volumes 数据）
bash ./clean.sh --down

# 只删镜像（有容器在用时默认拒绝删并提示）
bash ./clean.sh
```

### 4.3 网络互通（最容易配错的地方）

Executor 和 Admin 之间需要**双向 HTTP 通信**：

- Executor → Admin：回调、注册，访问 `XXL_JOB_ADMIN_ADDRESSES`。
- Admin → Executor：触发任务、终止、拉日志，访问 `xxl_job_group.address_list`（即 Executor 注册上去的地址）。

默认注册地址规则：

- 留空 `XXL_JOB_EXECUTOR_ADDRESS`：Executor 自动上报**容器自身 IP:端口**（如 `http://172.18.0.4:9999/`）。只有当 Admin 容器和 Executor 容器在**同一个 Docker 自定义网络**（可用 Docker DNS/容器名或 IP 互访）时，Admin 才访问得到！如果 Admin 部署在另一台机器或另一个 bridge 网络里，自动上报的容器内网 IP 一定不通。
- 推荐在跨主机或独立部署时**显式设置** `.env` 中的 `XXL_JOB_EXECUTOR_ADDRESS`：
  ```dotenv
  # 例：Executor 跑在 192.168.11.50，宿主机映射端口为 9999，Admin 在另一台机器
  XXL_JOB_ADMIN_ADDRESSES="http://192.168.11.10:8080"
  XXL_JOB_EXECUTOR_ADDRESS="http://192.168.11.50:9999/"
  ```
  同时保证防火墙/安全组放行 `XXL_JOB_EXECUTOR_HOST_PORT`（默认 `9999`），并且这个端口上响应的确实是该 Executor 的 Netty 服务（有 `XXL-JOB-ACCESS-TOKEN` 鉴权保护，但仍建议内网 ACL 限制只有 Admin 能访问 9999）。
- 如果 Admin 通过**公网域名 + 反向代理**暴露，不要在 Executor 的 `XXL_JOB_EXECUTOR_ADDRESS` 上填公网代理（会造成 Admin 回连绕公网甚至打到自己）；让 Admin 直连 Executor 的内网 IP 或宿主机映射地址。
- 想让 Admin 容器通过容器名访问 Executor（同一 Compose/自定义网络）：在 Compose 部署时把两个服务放到同一 `networks` 下，并将 `XXL_JOB_EXECUTOR_ADDRESS` 设为 `http://<executor服务名或容器名>:<executor_port>/`，例如 `http://xxl-job-executor-python:9999/`。
- `XXL_JOB_ACCESS_TOKEN` 除 3.5+ 协议鉴权外，还用于 Executor 对 Netty 接口（`/trigger`、`/beat`、`/log` 等）的鉴权——**不要把它设置成公开可猜的值用于生产**，同时确保 Admin UI 允许该字符串（见 4.1 第 4 点）。

## 5. `pythonTask` 任务参数说明

### 5.1 参数格式

支持**旧版多行 `key: value`**（推荐，兼容存量）或 **JSON 对象**（新参数可用）：

```text
# 存量格式（支持 # 开头注释行、空行；分隔符用第一个 ':'，兼容 '='；键名大小写不敏感）
owner: data-group
repo: python_task
branch: master
taskName: task001
startFile: start.sh
param: --mode daily --name "hello world"
```

```json
{
  "owner": "data-group",
  "repo": "python_task",
  "branch": "feature/v2",
  "taskName": "task001",
  "startFile": "run.py",
  "args": ["--msg", "hello world", "第二个 参数"],
  "taskTimeout": 600
}
```

字段与兼容别名：

| 字段（别名） | 默认值 | 说明 |
|---|---|---|
| `owner` | `data-group` | Gitea 用户/组织名（字母数字 `._-`，非 `.`/`..`） |
| `repo` | `python_task` | 仓库名（同上；必须在 Gitea 已存在且 Token 有读权限） |
| `branch` | `master` | 分支/tag 名，支持 `main`、`master` 以及 `feature/xxx` 带斜杠分支（默认分支若是 `main` 需显式写 `branch: main`） |
| `taskName`（`task_name`/`taskdir`） | 空（仓库根目录） | 入口脚本在仓库中的子目录（防目录穿越，拒绝 `..`、绝对路径） |
| `startFile`（`start_file`/`script`/`entry`） | Linux 为 `start.sh`（Windows `start.bat`） | 入口文件名或相对 `taskName` 的路径 |
| `param`（`params`/`scriptparam`；字符串 `args`） | 空 | 传给脚本的参数。按空白拆词兼容旧习惯，并支持单/双引号与反斜杠保留空格；**请用 `key: value` 格式**（如果写成 `param: a=b` 外层按第一个 `:` 切分，值是 `a=b`，正常可用） |
| `args`（JSON 数组，优先于 `param`） | 无 | 字符串数组，每个元素原样作为 `argv` 的一个参数，最适合含空格/特殊字符的参数 |
| `giteaEndpoint`（`gitea_endpoint`/`gitUrl`） | 用 Executor 的 `GITEA_SERVER_ENDPOINT` | 单次任务临时指定另一个 Gitea 地址（Token 仍取 Executor 的 `GITEA_ACCESS_TOKEN`） |
| `taskTimeout`（`task_timeout`/`taskTimeoutSeconds`） | 环境变量 `PYTHON_TASK_TIMEOUT_SECONDS` 或 `0` | 任务级超时秒数（0~86400，0 表示不额外限制，但仍受 Admin 任务 `executorTimeout` 控制）。超时强杀整个脚本进程树并回调失败 |

**显式失败规则（与部分旧行为差异）**：
- 任务参数为**空白字符串**会被判为参数错误（`handle_code=500`），不再静默成功（旧逻辑空参数可能直接 return 并返回默认成功）。存量任务原本填了参数的完全不受影响；若某任务参数为空，请在 Admin 补上如 `repo: <你的仓库>\nbranch: main\nstartFile: start.sh`。
- 下载失败（401/403/404/5xx 重试耗尽）、非 zip 内容、解压安全失败、脚本文件不存在、非零退出码、`taskTimeout` 超时均返回失败并附脱敏摘要。

### 5.2 环境变量（推荐统一在 `.env` 配置）

Compose 通过 `env_file: .env` 把 `.env` 中的所有变量传入容器，同时用 `environment:` 覆盖标准项，因此你往 `.env` 里**直接添加自定义环境变量**（如脚本需要的 `JAVA_HOME`、`ORACLE_HOME`、业务开关）也会传给 Python/shell 子进程！

| 环境变量（优先在前） | 用途 |
|---|---|
| `GITEA_SERVER_ENDPOINT` / `GITEA_ENDPOINT` / `git-url` | Gitea 地址。完全兼容旧变量名 `git-url`（已实测连字符变量经 `.env` `env_file` 注入容器） |
| `GITEA_ACCESS_TOKEN` / `GITEA_TOKEN` / `git-token` | Gitea Token，同理兼容旧变量 `git-token` |
| `PYTHON_TASK_BASE_PATH` | 临时任务工作根目录（容器内默认 `/workspace/python-task`，Compose 已挂载 `./volumes/work:/workspace`） |
| `PYTHON_TASK_DEFAULT_OWNER` / `PYTHON_TASK_DEFAULT_REPO` / `PYTHON_TASK_DEFAULT_BRANCH` | 任务未写 `owner`/`repo`/`branch` 时的默认仓库 |
| `PYTHON_TASK_KEEP_WORKSPACE` | 默认 `false`：每次任务在 `runs/job<jobId>-log<logId>-<uuid8>/` 独立目录下载解压执行，`finally` 自动清理；设为 `true` 可保留现场排查 |
| `PYTHON_COMMAND`（兼容属性 `python-task.python-command`） | Python 入口启动命令（默认 `python`，容器 PATH 已把 `/opt/venv/bin` 放最前，指向预装依赖的虚拟环境 Python） |
| `SHELL_COMMAND`（兼容属性 `python-task.shell-command`） | Shell 脚本解释器（默认 `sh`） |
| `PYTHON_TASK_CONNECT_TIMEOUT_SECONDS` / `PYTHON_TASK_REQUEST_TIMEOUT_SECONDS` | Gitea 连接超时秒数（默认 10）/ 请求读取超时秒数（默认 180） |
| `PYTHON_TASK_DOWNLOAD_RETRIES` | 下载遇到网络异常或 5xx 时的额外重试次数（默认 2；401/403/404 不重试） |
| `PYTHON_TASK_MAX_ARCHIVE_MB` / `PYTHON_TASK_MAX_EXTRACT_MB` | 单个 zip 包大小上限（默认 1024 MB）/ 解压总大小上限（默认 4096 MB，防 zip bomb） |

### 5.3 脚本运行行为

- **工作目录（cwd）**：入口脚本所在目录（解决脚本里 `import 同目录模块`、`open("相对路径")` 找不到的问题）。
- **解释器选择**：`.py` → `python`（容器内为 `/opt/venv/bin/python`）；`.sh` → `sh`；`.bat`/`.cmd` → `cmd /c`；其他 → 直接执行文件（解压时已 `chmod +x`）。
- **日志**：脚本的 stdout/stderr 逐行脱敏后写入 XXL 执行日志文件，Admin「调度日志 → 执行日志」中可查看；脚本退出码非 0 时回调 `handle_code=500` 并附末尾输出摘要。
- **超时与终止**：`executorTimeout`（Admin 任务超时）超时后框架中断执行线程并回 `handle_code=502`，同时本适配版捕获中断并杀掉整个子进程树（含 shell 派生的孙进程），不会留下后台野进程继续写库。Admin 页面点「终止任务」（`JobThread.toStop`）在官方 3.5 core 中只置标志位不中断正在运行的 Java handler，需要脚本自己响应或配合 `taskTimeout` 使用（上游 core 行为，非定制层可单独改变）。

## 6. E2E 测试做了什么

`enable_e2e_test=true`（默认）时，每次构建都会在与上传产物隔离的临时目录副本里执行以下链路（绝不改动上传包里的 `.env`）：

1. `sha256sum -c SHA256SUMS` 校验离线包完整性。
2. 启动临时 `mysql:8.0`，导入所选上游版本 `doc/db/tables_xxl_job.sql`，预建一个测试执行器组（`app_name`、组级 `access_token`）。
3. 启动临时 `gitea/gitea:1.24`（SQLite，测试结束彻底销毁），创建测试管理员、生成两个 Token（管理员 `all` scope 只用于造测试数据；**Executor 拿到的是仅 `read:repository` scope 的只读 Token**），创建**私有仓库**、带斜杠分支 `feature/...` 和多种测试脚本；确认未授权请求私有归档返回 404。
4. 编译并启动**同 commit 上游 `xxl-job-admin`**，用默认账号登录拿 Cookie。
5. **把本地刚构建好的镜像 tag 删除**，在离线包副本里执行 `./load.sh` 证明 tgz 独立可恢复镜像并匹配 `.env` 里的镜像名，再通过 `Docker Compose.yaml` 启动 Executor。
6. 断言自动注册成功（`xxl_job_group.address_list` 写入注册地址）；直接对 Executor Netty `/beat` 发**错误 token** 被拒（code≠200），发**正确 token + AppName** 返回 200。
7. 通过 Admin OpenAPI（`XXL-JOB-ACCESS-TOKEN` + `XXL-JOB-APPNAME`）真实调度并断言：
   - 存量 `key:value` 格式 + 根目录 `start.sh` + 引号包裹含空格参数拆分 + 脚本故意打印 `$GITEA_ACCESS_TOKEN` 时日志显示 `***`（用 Admin 登录后的 `/joblog/logDetailCat` 真实读取日志，覆盖 Netty `/log` 链路）。
   - JSON 参数 + `args` 数组精确保留含空格参数 + `taskName` 子目录 + `.py` 脚本 `import` 同目录模块和读取相对文件。
   - `feature/e2e-branch` 带斜杠分支下载解压执行。
   - 仿真 `run_xxl.sh` 风格 `--key value` 与位置参数混合拆分（argc 与值全对）。
   - 脚本 `exit 7` → Admin `handle_code=500` 且摘要含 `exitCode=7`（旧版可能误报成功的坑已堵住）。
   - 不存在仓库 → HTTP 404 明确报错、`handle_code=500`、日志/消息无 Token。
   - `executorTimeout=3` 跑 `sleep 30` → 回调 `handle_code=502`，且 Executor 容器内**无残留 `sleep 30` 进程**；临时运行目录自动清理。
8. CRON `0/5 * * * * ? *` 定时任务 `startJob` 后 120 秒内产生非手动自动调度的 `handle_code=200` 成功记录，随后 `stopJob` 并清理任务。
9. 验证 `clean.sh` 三种行为：容器还在时裸跑 `clean.sh` 拒绝删镜像（返回非 0 且镜像保留）→ `clean.sh --down` 停删容器并删掉镜像 → 再跑一次 `clean.sh` 幂等返回 0。
10. `finally` 兜底清理所有本 E2E 创建的容器、网络、临时镜像和临时目录；失败时把已脱敏的各容器日志尾部上传到 `e2e-diagnostics-<platform>` Artifact（保留 7 天）。

另外，本机（非 GitHub Runner，因为 Runner 访问不到局域网 Gitea）提供了对**真实 Gitea 的只读联动测试**命令，见 `scripts/xxl-job-executor-builder/README.md`。远端 Workflow 本身**不会去连、也连不到**你的内网 `gitea_endpoint`（只把它原样写入离线包 `.env`），E2E 用的是 Runner 本地临时 Gitea。

## 7. 相对线上定制版的改进与安全边界

| 项 | 线上旧定制版 | 本适配版 |
|---|---|---|
| 底层 core | 源码内嵌私有拷贝的 `com.xxl.job.core` | 官方所选 commit 的 `xxl-job-core`（3.5+ 协议、新版 Admin 分组 `access_token` 支持） |
| Token 放哪 | URL query `?access_token=...`，且整条 URL 打 stdout 日志 | HTTP 头 `Authorization: token ...`；URL 不含 Token；日志/异常/子进程输出里的 Gitea Token 与 XXL Token 一律替换为 `***` |
| Token 泄露面 | 请求日志可见 | 禁止在任务参数传 `token`/`git-token`/`access_token` 等键（因为 Admin 会把原始 jobParam 写进调度日志），强制走容器环境变量 |
| HTTP 状态检查 | 不检查状态码，404 JSON 存成 zip 晚点抛 ZipException | 检查状态码 + `PK` zip magic；401/403/404 不重试立即给中文原因（提示 Gitea 对无权限私有库也回 404），5xx/网络超时有限退避重试；写 `.part` 后原子改名 |
| 并发隔离 | 按 taskId 固定目录，并发跑同任务互相覆盖 | 每次调度独立 `runs/...uuid` 目录，默认执行完清理 |
| 安全解压 | 基础解压 | 防 ZipSlip 目录穿越、限制单包/解压大小 |
| 失败语义 | 参数空、部分失败场景可能返回默认成功 | 明确区分 200/500/502，退出码非零即失败；中断时不覆盖框架已写的 502 超时状态 |
| 镜像安全 | 手工打包 | Token 不入镜像层；预装 `/opt/venv` 隔离 Python 依赖；非交互式安装；构建关闭 provenance/SBOM 兼容老 Docker load |

## 8. 常见问题排查

- **Executor 日志报 `xxl-job executor accessToken empty.`**：`XXL_JOB_ACCESS_TOKEN` 为空。3.5+ 强制非空，在 `.env` 填上与 Admin 执行器组一致的 token 并重建容器（`docker compose -f "Docker Compose.yaml" --env-file .env up -d --force-recreate`）。
- **Admin「调度日志」一直显示调度失败 / 找不到可用执行器地址**：99% 是 `xxl_job_group.address_list` 为空（注册没成功）或注册地址 Admin 不可达。检查顺序：① AppName 与执行器组是否完全一致；② 组 Access Token 与 Executor 是否一致；③ `.env` 的 `XXL_JOB_EXECUTOR_ADDRESS` 是否填了 Admin 能访问到的地址（跨主机不要用容器 172.x IP）；④ `docker logs xxl-job-executor-python` 中 `xxl-job registry` 相关日志。
- **下载报 404，但仓库确实存在**：Gitea 对**没有权限的私有仓库**故意返回 404（不泄露仓库存在性）。检查 Executor 的 `GITEA_ACCESS_TOKEN` 是否有该仓库读权限、scope 是否含 `read:repository`，以及 `owner`/`repo`/`branch` 是否拼对（很多 Gitea 默认分支已改为 `main`，旧默认 `master` 不存在就 404）。
- **脚本里 `import` 同目录其他模块或读配置文件失败**：本适配版 cwd 已设为 `startFile` 所在目录；如果 `startFile` 本身写了子路径（如 `bin/run.py` 而引用在根目录），把脚本放同一目录或显式把仓库根加入 `sys.path`。
- **想改镜像名或另起容器名**：改 `.env` 的 `XXL_JOB_EXECUTOR_IMAGE`（前提镜像已存在）或 `XXL_JOB_CONTAINER_NAME`，或者改 `.env` 前记得 `clean.sh` 与 `load.sh` 读的是同一行 `XXL_JOB_EXECUTOR_IMAGE`。
- **刚重启 Executor 容器后立刻手动触发报“执行器地址为空 / 找不到可用执行器”，过一会儿自己恢复**：这是上游 XXL-JOB `JobRegistryHelper` 的机制，不是适配版 bug。Executor 重启时会先注销旧注册记录、再写入新注册记录，而 Admin 的注册监控线程默认 **每 30 秒**刷新一次执行器组的 `address_list` 与内存缓存。若 Admin 恰好在“旧记录已删、新记录尚未刷新进缓存”的中间点扫描，组地址会在最长约 30 秒内处于空窗期。`xxl_job_registry` 里已有新记录但手动触发失败时，稍等最多 30 秒让组地址刷新（或到 Admin「执行器管理」确认 `OnLine` 机器地址已显示）再触发即可；周期 CRON 调度下一轮会自动恢复。
