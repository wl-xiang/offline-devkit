# 适配版 XXL-JOB Executor 源码（`pythonTask`）

本目录是一个**可独立用 Maven 构建**的 XXL-JOB 3.5+ 协议适配版 Executor 工程（Spring Boot 版本跟随所选上游 `xxl-job`，如上游 `3.5.0` 对应 Spring Boot `4.1.1`、Java 17+），不内嵌任何私有修改过的 `xxl-job-core`，而是使用所选 commit 对应的官方 `xxl-job-core`：

- 线上存量 `JobHandler = pythonTask` 及 `key: value` 多行参数原样保留；
- 兼容旧版环境变量 `git-url`、`git-token`、`python-task.git-url`、`python-task.git-token`；
- 新增 JSON 格式任务参数与 `args` 数组（保留参数内空格）；
- Token 通过 `Authorization: token ...` 请求头发送，不写 URL query，不打印到日志，子进程输出中的 Token 也会脱敏。

## 目录说明

- `pom.xml`：独立可构建模块 POM（父 POM 为 `spring-boot-starter-parent`）。
- `src/main/java/com/xxl/job/executor/`：启动类、`XxlJobConfig`、`PythonXxlJob`（JobHandler）及 `pythontask/` 实现。
- `src/test/java/`：JUnit 单元/集成测试（本地 mock HTTP zip 服务、安全解压、进程执行与超时）。
- `upstream/`：构建该版本 Executor 所需的同 commit 上游 `xxl-job-core` 源码（最小裁剪父 POM + core 模块），保证 `latest`（SNAPSHOT）或离线构建时也能编译出**精确匹配版本**的 core，而非依赖 Maven Central 可能不存在的 SNAPSHOT 构件。
- `UPSTREAM_BUILD_INFO.json`：上游仓库、commit SHA、分支/tag、Maven 版本与关键属性快照。

## 本地编译

需要 JDK 17+（以 `pom.xml` 的 `java.version` 为准）和 Maven 3.9+：

```bash
# 1. 将同 commit 的官方 xxl-job-core 安装到本地 Maven 仓库（确保 SNAPSHOT 也可构建）
mvn -B -f upstream/pom.xml -pl xxl-job-core -am clean install -P '!release' -Dmaven.test.skip=true -Dmaven.compiler.parameters=true

# 2. 编译并运行本模块单元测试、打 Spring Boot fat jar
mvn -B -f pom.xml clean package
# 产物：target/xxl-job-executor-python.jar
```

## 运行（容器外调试用）

```bash
export XXL_JOB_ADMIN_ADDRESSES=http://127.0.0.1:8080
export XXL_JOB_EXECUTOR_APPNAME=xxl-job-executor-python
export XXL_JOB_ACCESS_TOKEN=default_token
export GITEA_SERVER_ENDPOINT=http://127.0.0.1:3000
export GITEA_ACCESS_TOKEN=<your-gitea-token>
export PYTHON_TASK_BASE_PATH=/tmp/python-task
java -jar target/xxl-job-executor-python.jar
```

> 注意：XXL-JOB 3.5+ 的 `accessToken` 不能为空，且必须与 Admin 侧 `xxl_job_group.access_token`（该执行器组的 Access Token）一致，否则注册会被 Admin 拒绝。
