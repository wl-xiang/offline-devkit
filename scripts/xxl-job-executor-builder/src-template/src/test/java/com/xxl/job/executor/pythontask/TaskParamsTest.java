package com.xxl.job.executor.pythontask;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class TaskParamsTest {

    @Test
    void parsesLegacyMultilineParamWithCrlfAndColonsInValue() throws Exception {
        String raw = "owner: org1\r\n"
                + "repo: proj1\r\n"
                + "branch: main\r\n"
                + "taskName: jobs/job_a\r\n"
                + "startFile: run.sh\r\n"
                + "# comment line\r\n"
                + "param: --url http://gitea.internal:3000/api --flag value\r\n";
        TaskParams p = TaskParams.parse(raw);
        assertEquals("org1", p.owner());
        assertEquals("proj1", p.repo());
        assertEquals("main", p.branch());
        assertEquals("jobs/job_a", p.taskName());
        assertEquals("run.sh", p.startFile());
        assertEquals("--url http://gitea.internal:3000/api --flag value", p.param());
        assertEquals(0L, p.taskTimeoutSeconds());
    }

    @Test
    void appliesLegacyDefaultsForMissingOptionalFields() throws Exception {
        TaskParams p = TaskParams.parse("taskName: task001");
        assertEquals("data-group", p.owner());
        assertEquals("python_task", p.repo());
        assertEquals("master", p.branch());
        assertEquals("task001", p.taskName());
        assertEquals("start.sh", p.startFile());
    }

    @Test
    void supportsSlashBranchAndAliasKeys() throws Exception {
        TaskParams p = TaskParams.parse("repo: r\nbranch: feature/test-1\nstart_file: main.py\nargs: --x 1");
        assertEquals("feature/test-1", p.branch());
        assertEquals("main.py", p.startFile());
        assertEquals("--x 1", p.param());
    }

    @Test
    void parsesJsonObjectWithExplicitArgsPreservingSpaces() throws Exception {
        TaskParams p = TaskParams.parse("{\"repo\":\"demo\",\"branch\":\"main\",\"startFile\":\"a.py\",\"args\":[\"--msg\",\"hello world\",\"42\"],\"taskTimeout\":30}");
        assertEquals("demo", p.repo());
        assertEquals(List.of("--msg", "hello world", "42"), p.explicitArgs());
        assertEquals(30L, p.taskTimeoutSeconds());
    }

    @Test
    void rejectsBlankParamAndTraversalAndTokensInParam() {
        assertThrows(TaskParamException.class, () -> TaskParams.parse("  \n "));
        assertThrows(TaskParamException.class, () -> TaskParams.parse("repo: r\ntaskName: ../../etc"));
        assertThrows(TaskParamException.class, () -> TaskParams.parse("repo: r\nstartFile: ../../bin/sh"));
        assertThrows(TaskParamException.class, () -> TaskParams.parse("repo: r\nbranch: feature/../x"));
        assertThrows(TaskParamException.class, () -> TaskParams.parse("repo: r\ngitea_token: secret123456"));
        assertThrows(TaskParamException.class, () -> TaskParams.parse("{\"repo\":\"r\",\"accessToken\":\"secret\"}"));
    }

    @Test
    void acceptsHttpColonEqualsStyleLines() throws Exception {
        TaskParams p = TaskParams.parse("repo = demo\nbranch = main");
        assertEquals("demo", p.repo());
        assertEquals("main", p.branch());
    }
}
