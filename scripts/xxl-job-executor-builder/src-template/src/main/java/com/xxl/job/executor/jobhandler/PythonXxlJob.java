package com.xxl.job.executor.jobhandler;

import com.xxl.job.core.context.XxlJobContext;
import com.xxl.job.core.context.XxlJobHelper;
import com.xxl.job.core.handler.annotation.XxlJob;
import com.xxl.job.core.log.XxlJobFileAppender;
import com.xxl.job.executor.pythontask.PythonTaskRunner;
import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;

import java.nio.file.Path;

/**
 * Legacy-compatible XXL JobHandler: {@code pythonTask}.
 *
 * <p>Keeps the original parameter format ({@code owner/repo/branch/taskName/startFile/param}),
 * default values ({@code data-group / python_task / master}), and environment variable
 * conventions ({@code git-url}, {@code git-token}, {@code python-task.git-url}, etc.) while
 * running on official modern {@code xxl-job-core}.
 */
@Component
public class PythonXxlJob {

    private final Environment environment;

    public PythonXxlJob(Environment environment) {
        this.environment = environment;
    }

    @XxlJob("pythonTask")
    public void pythonTask() {
        PythonTaskRunner.Config config = buildConfig();
        PythonTaskRunner runner = new PythonTaskRunner(config);

        XxlJobContext context = XxlJobContext.getXxlJobContext();
        final String capturedLogFile = context != null ? context.getLogFileName() : null;
        final long jobId = context != null ? context.getJobId() : XxlJobHelper.getJobId();
        final long logId = context != null ? context.getLogId() : XxlJobHelper.getLogId();
        final int shardIndex = context != null ? context.getShardIndex() : XxlJobHelper.getShardIndex();
        final int shardTotal = context != null ? context.getShardTotal() : XxlJobHelper.getShardTotal();

        PythonTaskRunner.Reporter reporter = new PythonTaskRunner.Reporter() {
            @Override
            public void log(String message) {
                XxlJobHelper.log(message);
            }

            @Override
            public void logScriptLine(String line) {
                if (capturedLogFile != null && !capturedLogFile.isEmpty()) {
                    try {
                        XxlJobFileAppender.appendLog(capturedLogFile, line);
                        return;
                    } catch (Throwable ignored) {
                        // Fall through to SLF4J below.
                    }
                }
            }

            @Override
            public void success(String message) {
                XxlJobHelper.handleSuccess(message);
            }

            @Override
            public void fail(String message) {
                XxlJobHelper.handleFail(message);
            }

            @Override
            public long jobId() {
                return jobId;
            }

            @Override
            public long logId() {
                return logId;
            }

            @Override
            public int shardIndex() {
                return shardIndex;
            }

            @Override
            public int shardTotal() {
                return shardTotal;
            }
        };

        String param = XxlJobHelper.getJobParam();
        runner.execute(param, reporter);
    }

    private PythonTaskRunner.Config buildConfig() {
        String basePath = firstNonBlank(
                envProp("PYTHON_TASK_BASE_PATH", "python-task.base-path"),
                System.getenv("python-task.base-path")
        );
        if (basePath.isEmpty()) {
            basePath = "/workspace/python-task";
        }

        // Legacy env names kept: "git-url" and "git-token" (used by online custom Compose files).
        String endpoint = firstNonBlank(
                environment.getProperty("GITEA_SERVER_ENDPOINT"),
                environment.getProperty("GITEA_ENDPOINT"),
                System.getenv("git-url"),
                environment.getProperty("python-task.git-url")
        );
        String token = firstNonBlank(
                environment.getProperty("GITEA_ACCESS_TOKEN"),
                environment.getProperty("GITEA_TOKEN"),
                System.getenv("git-token"),
                environment.getProperty("python-task.git-token")
        );
        String accessToken = firstNonBlank(
                environment.getProperty("XXL_JOB_ACCESS_TOKEN"),
                environment.getProperty("xxl.job.executor.accessToken"),
                environment.getProperty("xxl.job.accessToken")
        );

        String defaultOwner = firstNonBlank(envProp("PYTHON_TASK_DEFAULT_OWNER", "python-task.default-owner"), "data-group");
        String defaultRepo = firstNonBlank(envProp("PYTHON_TASK_DEFAULT_REPO", "python-task.default-repo"), "python_task");
        String defaultBranch = firstNonBlank(envProp("PYTHON_TASK_DEFAULT_BRANCH", "python-task.default-branch"), "master");
        String pythonCommand = firstNonBlank(envProp("PYTHON_COMMAND", "python-task.python-command"), "python");
        String shellCommand = firstNonBlank(envProp("SHELL_COMMAND", "python-task.shell-command"), "sh");

        int connectTimeout = intProp("PYTHON_TASK_CONNECT_TIMEOUT_SECONDS", "python-task.connect-timeout-seconds", 10);
        int requestTimeout = intProp("PYTHON_TASK_REQUEST_TIMEOUT_SECONDS", "python-task.request-timeout-seconds", 180);
        int maxRetries = intProp("PYTHON_TASK_DOWNLOAD_RETRIES", "python-task.download-retries", 2);
        long maxArchiveMb = longProp("PYTHON_TASK_MAX_ARCHIVE_MB", "python-task.max-archive-mb", 1024L);
        long maxExtractMb = longProp("PYTHON_TASK_MAX_EXTRACT_MB", "python-task.max-extract-mb", 4096L);
        long defaultTimeout = longProp("PYTHON_TASK_TIMEOUT_SECONDS", "python-task.timeout-seconds", 0L);
        boolean keepWorkspace = Boolean.parseBoolean(firstNonBlank(
                envProp("PYTHON_TASK_KEEP_WORKSPACE", "python-task.keep-workspace"), "false"));

        return new PythonTaskRunner.Config(
                Path.of(basePath), defaultOwner, defaultRepo, defaultBranch,
                endpoint.isEmpty() ? null : endpoint, token.isEmpty() ? null : token,
                accessToken.isEmpty() ? null : accessToken,
                pythonCommand, shellCommand, connectTimeout, requestTimeout, maxRetries,
                maxArchiveMb, maxExtractMb, defaultTimeout, keepWorkspace);
    }

    private String envProp(String envKey, String propKey) {
        String v = environment.getProperty(propKey);
        if (v != null && !v.isBlank()) {
            return v.trim();
        }
        String e = System.getenv(envKey);
        return e == null ? "" : e.trim();
    }

    private int intProp(String envKey, String propKey, int fallback) {
        String raw = envProp(envKey, propKey);
        try {
            return Integer.parseInt(raw);
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private long longProp(String envKey, String propKey, long fallback) {
        String raw = envProp(envKey, propKey);
        try {
            return Long.parseLong(raw);
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private static String firstNonBlank(String... values) {
        for (String v : values) {
            if (v != null && !v.trim().isEmpty()) {
                return v.trim();
            }
        }
        return "";
    }
}
