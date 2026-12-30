package com.xxl.job.executor.pythontask;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.stream.Stream;

/**
 * Orchestrates: Gitea archive download -> safe unzip -> locate task directory
 * -> run startFile -> report result -> cleanup temporary workspace.
 */
public class PythonTaskRunner {

    /**
     * Callbacks provided by the JobHandler (or an in-memory test double).
     * Methods are split into main-thread-only callbacks (log/success/fail) and
     * script-reader-thread-safe callback (logScriptLine).
     */
    public interface Reporter {
        void log(String message);

        void logScriptLine(String line);

        void success(String message);

        void fail(String message);

        long jobId();

        long logId();

        int shardIndex();

        int shardTotal();
    }

    public record Config(
            Path basePath,
            String defaultOwner,
            String defaultRepo,
            String defaultBranch,
            String giteaEndpoint,
            String giteaToken,
            String xxlAccessToken,
            String pythonCommand,
            String shellCommand,
            int connectTimeoutSeconds,
            int requestTimeoutSeconds,
            int maxRetries,
            long maxArchiveMb,
            long maxExtractMb,
            long defaultTimeoutSeconds,
            boolean keepWorkspace
    ) {
    }

    private final Config config;
    private final GiteaArchiveClient archiveClient;
    private final ZipExtractor zipExtractor;

    public PythonTaskRunner(Config config) {
        this.config = config;
        this.archiveClient = new GiteaArchiveClient(config.giteaToken(), config.connectTimeoutSeconds(),
                config.requestTimeoutSeconds(), config.maxRetries(),
                config.maxArchiveMb() * 1024L * 1024L);
        this.zipExtractor = new ZipExtractor(config.maxExtractMb() * 1024L * 1024L, 200000);
    }

    public void execute(String rawParam, Reporter reporter) {
        StringBuilder tail = new StringBuilder();
        Path runDir = null;
        List<String> secrets = secretList();
        boolean resultReported = false;

        try {
            TaskParams params;
            try {
                TaskParams.Defaults defaults = new TaskParams.Defaults(
                        config.defaultOwner(), config.defaultRepo(), config.defaultBranch(),
                        config.defaultTimeoutSeconds());
                params = TaskParams.parse(rawParam, defaults);
            } catch (TaskParamException e) {
                reportFail(reporter, "任务参数校验失败: " + e.getMessage(), secrets);
                resultReported = true;
                return;
            }

            String endpoint = params.giteaEndpoint() != null ? params.giteaEndpoint() : config.giteaEndpoint();
            if (endpoint == null || endpoint.isBlank()) {
                reportFail(reporter, "未配置 Gitea 服务地址：请设置环境变量 GITEA_SERVER_ENDPOINT（兼容旧变量 git-url）", secrets);
                resultReported = true;
                return;
            }

            long jobId = reporter.jobId();
            long logId = reporter.logId();
            String unique = "job" + jobId + "-log" + logId + "-" + UUID.randomUUID().toString().substring(0, 8);
            runDir = config.basePath().toAbsolutePath().normalize().resolve("runs").resolve(unique);
            Path zipFile = runDir.resolve("source.zip");
            Path extractDir = runDir.resolve("extract");
            Files.createDirectories(runDir);

            reporter.log("pythonTask 开始: repo=" + params.owner() + "/" + params.repo() + ", branch=" + params.branch()
                    + (params.taskName().isEmpty() ? "" : ", taskName=" + params.taskName())
                    + ", startFile=" + params.startFile()
                    + ", endpoint=" + safeEndpoint(endpoint));

            long size;
            try {
                size = archiveClient.download(endpoint, params.owner(), params.repo(), params.branch(), zipFile,
                        line -> reporter.log(line));
            } catch (IOException e) {
                if (Thread.currentThread().isInterrupted() || e instanceof java.io.InterruptedIOException) {
                    appendPlainLog(reporter, "下载被中断（任务超时或被取消），结束处理。", secrets);
                    resultReported = true;
                    return;
                }
                reportFail(reporter, "从 Gitea 拉取项目归档失败: " + archiveClient.redact(e.getMessage()), secrets);
                resultReported = true;
                return;
            }
            reporter.log("Gitea 归档下载完成，大小 " + size + " 字节，开始解压");
            try {
                zipExtractor.extract(zipFile, extractDir);
            } catch (IOException e) {
                reportFail(reporter, "解压项目归档失败: " + archiveClient.redact(e.getMessage()), secrets);
                resultReported = true;
                return;
            }

            Path repoRoot = locateRepoRoot(extractDir, params.repo());
            if (repoRoot == null) {
                reportFail(reporter, "解压后未找到仓库根目录（预期子目录 " + params.repo() + "）", secrets);
                resultReported = true;
                return;
            }

            Path taskDir = params.taskName().isEmpty()
                    ? repoRoot
                    : repoRoot.resolve(params.taskName()).normalize();
            if (!taskDir.startsWith(repoRoot)) {
                reportFail(reporter, "taskName 越界（超出仓库目录），已拒绝执行", secrets);
                resultReported = true;
                return;
            }
            if (!Files.isDirectory(taskDir)) {
                reportFail(reporter, "仓库中不存在 taskName 对应目录: " + params.taskName(), secrets);
                resultReported = true;
                return;
            }

            Path taskDirReal = taskDir.toRealPath();
            Path startFilePath = taskDirReal.resolve(params.startFile()).normalize();
            if (!startFilePath.startsWith(taskDirReal) || !Files.isRegularFile(startFilePath)) {
                reportFail(reporter, "任务入口脚本不存在: " + params.startFile() + "（目录=" + params.taskName() + "）。目录内容: "
                        + listDirectoryBrief(taskDirReal), secrets);
                resultReported = true;
                return;
            }
            Path startFileReal = startFilePath.toRealPath();
            if (!startFileReal.startsWith(taskDirReal)) {
                reportFail(reporter, "入口脚本符号链接指向目录之外，出于安全限制已拒绝执行", secrets);
                resultReported = true;
                return;
            }
            startFileReal.toFile().setExecutable(true, false);

            List<String> scriptArgs;
            if (params.explicitArgs() != null) {
                scriptArgs = params.explicitArgs();
            } else {
                try {
                    scriptArgs = CommandRunner.tokenizeArgs(params.param());
                } catch (IllegalArgumentException e) {
                    reportFail(reporter, "param 参数解析失败: " + e.getMessage(), secrets);
                    resultReported = true;
                    return;
                }
            }

            List<String> command = buildCommand(startFileReal.toString(), params.startFile(), scriptArgs);
            Map<String, String> childEnv = new HashMap<>();
            childEnv.put("XXL_JOB_ID", String.valueOf(jobId));
            childEnv.put("XXL_JOB_LOG_ID", String.valueOf(logId));
            childEnv.put("XXL_SHARD_INDEX", String.valueOf(reporter.shardIndex()));
            childEnv.put("XXL_SHARD_TOTAL", String.valueOf(reporter.shardTotal()));
            if (params.giteaEndpoint() == null && config.giteaEndpoint() != null) {
                childEnv.put("GITEA_SERVER_ENDPOINT", config.giteaEndpoint());
            }

            reporter.log("开始执行脚本，cwd=" + startFileReal.getParent() + "，参数个数=" + scriptArgs.size()
                    + "（脚本标准输出/错误输出写入本日志下方）");
            CommandRunner runner = new CommandRunner();
            CommandRunner.Result result;
            try {
                result = runner.run(command, startFileReal.getParent(), childEnv, params.taskTimeoutSeconds(), secrets,
                        line -> appendPlainLog(reporter, line, null), tail);
            } catch (IOException e) {
                reportFail(reporter, "启动脚本进程失败（请检查 python/sh 解释器是否可用）: "
                        + archiveClient.redact(e.getMessage()), secrets);
                resultReported = true;
                return;
            }

            if (result.interrupted() || Thread.currentThread().isInterrupted()) {
                // XXL timeout handling already set handleCode=502 on the JobThread; do not overwrite it with 500/200.
                appendPlainLog(reporter, "子进程收到中断信号（通常为 Admin 任务超时），已清理进程树。", secrets);
                resultReported = true;
                return;
            }
            if (result.timedOut()) {
                reportFail(reporter, "脚本执行超过 taskTimeout=" + params.taskTimeoutSeconds()
                        + "s，已终止整个子进程树。最近输出:\n" + lastLines(tail, 1500), secrets);
                resultReported = true;
                return;
            }
            if (result.exitCode() == 0) {
                reporter.success("pythonTask 执行成功，exitCode=0，耗时 " + result.elapsedMillis() + " ms");
                resultReported = true;
            } else {
                reportFail(reporter, "脚本退出码非 0: exitCode=" + result.exitCode()
                        + "，耗时 " + result.elapsedMillis() + " ms。最近输出:\n" + lastLines(tail, 2000), secrets);
                resultReported = true;
            }
        } catch (Throwable t) {
            if (Thread.currentThread().isInterrupted()) {
                return;
            }
            reportFail(reporter, "pythonTask 未预期异常: " + t.getClass().getSimpleName() + ": "
                    + archiveClient.redact(String.valueOf(t.getMessage())), secrets);
            resultReported = true;
        } finally {
            if (runDir != null && !config.keepWorkspace()) {
                try {
                    ZipExtractor.deleteRecursively(runDir);
                    reporter.log("临时工作目录已清理");
                } catch (IOException cleanupError) {
                    reporter.log("临时工作目录清理失败（不影响本次任务结果）: " + cleanupError.getMessage());
                }
            } else if (runDir != null) {
                reporter.log("按 keepWorkspace 配置保留工作目录: " + runDir);
            }
            if (!resultReported && Thread.currentThread().isInterrupted()) {
                appendPlainLog(reporter, "任务因中断提前结束，未覆盖框架执行结果。", secrets);
            }
        }
    }

    private static Path locateRepoRoot(Path extractDir, String repo) throws IOException {
        Path expected = extractDir.resolve(repo);
        if (Files.isDirectory(expected)) {
            return expected.toRealPath();
        }
        List<Path> dirs = new ArrayList<>();
        try (Stream<Path> children = Files.list(extractDir)) {
            for (Path p : children.filter(Files::isDirectory).toList()) {
                if (!p.getFileName().toString().startsWith("__")) {
                    dirs.add(p);
                }
            }
        }
        if (dirs.size() == 1) {
            return dirs.get(0).toRealPath();
        }
        // Fallback when archive has no single wrapper directory.
        try (Stream<Path> children = Files.list(extractDir)) {
            if (dirs.isEmpty() && children.findAny().isPresent()) {
                return extractDir.toRealPath();
            }
        }
        return null;
    }

    private List<String> buildCommand(String scriptPath, String displayStartFile, List<String> scriptArgs) {
        List<String> command = new ArrayList<>();
        String lower = displayStartFile.toLowerCase(java.util.Locale.ROOT);
        if (lower.endsWith(".py")) {
            command.add(config.pythonCommand());
            command.add(scriptPath);
        } else if (lower.endsWith(".sh")) {
            command.add(config.shellCommand());
            command.add(scriptPath);
        } else if (lower.endsWith(".bat") || lower.endsWith(".cmd")) {
            command.add("cmd");
            command.add("/c");
            command.add(scriptPath);
        } else {
            command.add(scriptPath);
        }
        command.addAll(scriptArgs);
        return command;
    }

    private static String listDirectoryBrief(Path dir) {
        try (Stream<Path> s = Files.list(dir)) {
            List<String> names = s.limit(20).map(p -> p.getFileName().toString()).sorted().toList();
            return String.join(", ", names);
        } catch (IOException e) {
            return "(无法读取目录)";
        }
    }

    private static String lastLines(StringBuilder tail, int maxChars) {
        synchronized (tail) {
            String s = tail.toString().stripTrailing();
            if (s.isEmpty()) {
                return "(无输出)";
            }
            return s.length() > maxChars ? s.substring(s.length() - maxChars) : s;
        }
    }

    private List<String> secretList() {
        List<String> list = new ArrayList<>();
        if (config.giteaToken() != null && !config.giteaToken().isBlank()) {
            list.add(config.giteaToken());
        }
        if (config.xxlAccessToken() != null && config.xxlAccessToken().length() >= 4) {
            list.add(config.xxlAccessToken());
        }
        return list;
    }

    private static void reportFail(Reporter reporter, String message, List<String> secrets) {
        String clean = CommandRunner.redact(message, secrets);
        reporter.log("pythonTask 执行失败: " + clean);
        reporter.fail(clean);
    }

    private static void appendPlainLog(Reporter reporter, String line, List<String> secrets) {
        String clean = secrets == null ? line : CommandRunner.redact(line, secrets);
        reporter.logScriptLine(clean);
    }

    private static String safeEndpoint(String endpoint) {
        // Strip user-info (user:pass@) if a URL ever contains it.
        try {
            java.net.URI u = java.net.URI.create(endpoint);
            if (u.getUserInfo() != null) {
                return u.getScheme() + "://" + u.getHost() + (u.getPort() > 0 ? ":" + u.getPort() : "") + u.getPath();
            }
        } catch (Exception ignored) {
        }
        return endpoint.replaceAll("(?i)(access_token=)[^&\\s]+", "$1***");
    }
}
