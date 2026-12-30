package com.xxl.job.executor.pythontask;

import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.*;

class PythonTaskRunnerTest {

    @TempDir
    Path tempDir;

    private HttpServer server;
    private String endpoint;

    @BeforeEach
    void start() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.start();
        endpoint = "http://127.0.0.1:" + server.getAddress().getPort();
    }

    @AfterEach
    void stop() {
        server.stop(0);
    }

    private static class MemReporter implements PythonTaskRunner.Reporter {
        final List<String> logs = new ArrayList<>();
        final List<String> scriptLines = new ArrayList<>();
        String result = "none";
        String resultMsg = "";

        @Override public void log(String message) { logs.add(message); }
        @Override public void logScriptLine(String line) { scriptLines.add(line); }
        @Override public void success(String message) { result = "success"; resultMsg = message; }
        @Override public void fail(String message) { result = "fail"; resultMsg = message; }
        @Override public long jobId() { return 42L; }
        @Override public long logId() { return 1001L; }
        @Override public int shardIndex() { return 0; }
        @Override public int shardTotal() { return 1; }

        String allText() {
            return String.join("\n", logs) + "\n" + String.join("\n", scriptLines) + "\n" + resultMsg;
        }
    }

    private PythonTaskRunner.Config config(Path pythonStub) {
        return new PythonTaskRunner.Config(tempDir.resolve("work"), "data-group", "python_task", "master",
                endpoint, "gitea-secret-token-abcdef", "xxl-secret-token-123456",
                pythonStub.toString(), "sh", 5, 20, 1, 50L, 100L, 0L, false);
    }

    @Test
    void endToEndDownloadUnzipAndRunShellAndPythonWithCleanup() throws Exception {
        Path pythonStub = tempDir.resolve("python-stub");
        Files.writeString(pythonStub, "#!/bin/sh\nprintf 'PY_ARGC=%s\\n' \"$#\"\nshift\nprintf 'PY_REST=%s\\n' \"$*\"\n");
        pythonStub.toFile().setExecutable(true);

        byte[] zip = zipOf(
                "demo/task1/start.sh", "#!/bin/sh\necho \"SH:$1:$2\"\n",
                "demo/task2/job.py", "print('hello')\n"
        );
        server.createContext("/api/v1/repos/o/demo/archive/main.zip", ex -> {
            ex.sendResponseHeaders(200, zip.length);
            ex.getResponseBody().write(zip);
            ex.close();
        });

        PythonTaskRunner runner = new PythonTaskRunner(config(pythonStub));

        MemReporter r1 = new MemReporter();
        runner.execute("owner: o\nrepo: demo\nbranch: main\ntaskName: task1\nstartFile: start.sh\nparam: alpha \"beta gamma\"\n", r1);
        assertEquals("success", r1.result, r1.allText());
        assertTrue(r1.scriptLines.stream().anyMatch(l -> l.equals("SH:alpha:beta gamma")), r1.allText());

        MemReporter r2 = new MemReporter();
        runner.execute("owner: o\nrepo: demo\nbranch: main\ntaskName: task2\nstartFile: job.py\nparam: x \"y z\"\n", r2);
        assertEquals("success", r2.result, r2.allText());
        assertTrue(r2.scriptLines.stream().anyMatch(l -> l.equals("PY_ARGC=3")), r2.allText());
        assertTrue(r2.scriptLines.stream().anyMatch(l -> l.equals("PY_REST=x y z")), r2.allText());

        // Workspace cleaned up after every run.
        Path runs = tempDir.resolve("work/runs");
        if (Files.exists(runs)) {
            try (var s = Files.list(runs)) {
                assertEquals(0, s.count(), "temporary run dirs must be removed");
            }
        }
    }

    @Test
    void reportsFailureForNonZeroExitAndMissingScriptAndHttp404() throws Exception {
        byte[] zip = zipOf("demo/fail.sh", "#!/bin/sh\necho boom\nexit 9\n");
        server.createContext("/api/v1/repos/o/demo/archive/main.zip", ex -> {
            ex.sendResponseHeaders(200, zip.length);
            ex.getResponseBody().write(zip);
            ex.close();
        });
        PythonTaskRunner runner = new PythonTaskRunner(config(Path.of("python")));

        MemReporter r1 = new MemReporter();
        runner.execute("owner: o\nrepo: demo\nbranch: main\nstartFile: fail.sh", r1);
        assertEquals("fail", r1.result);
        assertTrue(r1.resultMsg.contains("exitCode=9"), r1.resultMsg);

        MemReporter r2 = new MemReporter();
        runner.execute("owner: o\nrepo: demo\nbranch: main\nstartFile: not-there.sh", r2);
        assertEquals("fail", r2.result);
        assertTrue(r2.resultMsg.contains("不存在"), r2.resultMsg);

        MemReporter r3 = new MemReporter();
        runner.execute("repo: missing-repo\nstartFile: start.sh", r3);
        assertEquals("fail", r3.result);
        assertTrue(r3.resultMsg.contains("404"), r3.resultMsg);
        assertFalse(r3.allText().contains("gitea-secret-token-abcdef"));
    }

    private static byte[] zipOf(String... kv) throws IOException {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        try (ZipOutputStream zos = new ZipOutputStream(bos, StandardCharsets.UTF_8)) {
            for (int i = 0; i < kv.length; i += 2) {
                zos.putNextEntry(new ZipEntry(kv[i]));
                zos.write(kv[i + 1].getBytes(StandardCharsets.UTF_8));
                zos.closeEntry();
            }
        }
        return bos.toByteArray();
    }
}
