package com.xxl.job.executor.pythontask;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

class CommandRunnerTest {

    @TempDir
    Path tempDir;

    @Test
    void tokenizesLegacyParamsAndQuotedSpaces() {
        assertEquals(List.of("--a", "1", "b c", "d e", "f g", "x"),
                CommandRunner.tokenizeArgs("--a 1 \"b c\" 'd e' f\\ g x"));
        assertEquals(List.of(""), CommandRunner.tokenizeArgs("\"\""));
        assertThrows(IllegalArgumentException.class, () -> CommandRunner.tokenizeArgs("'unclosed"));
    }

    @Test
    void runsScriptInWorkingDirWithRedactedSecretsAndExitCodes() throws Exception {
        Path script = tempDir.resolve("run.sh");
        Files.writeString(script, "#!/bin/sh\npwd\necho \"arg1=$1 arg2=$2\"\necho \"leak=$MY_SECRET\"\nexit 0\n");
        script.toFile().setExecutable(true);

        List<String> lines = new ArrayList<>();
        StringBuilder tail = new StringBuilder();
        CommandRunner runner = new CommandRunner();
        CommandRunner.Result r = runner.run(List.of("sh", script.toString(), "one", "two words"), tempDir,
                Map.of("MY_SECRET", "topsecret12345"), 10, List.of("topsecret12345"), lines::add, tail);
        assertFalse(r.timedOut());
        assertFalse(r.interrupted());
        assertEquals(0, r.exitCode());
        String all = String.join("\n", lines);
        assertTrue(all.contains(tempDir.toRealPath().toString()), all);
        assertTrue(all.contains("arg1=one arg2=two words"), all);
        assertTrue(all.contains("leak=***"), all);
        assertFalse(all.contains("topsecret12345"), all);

        Path failScript = tempDir.resolve("fail.sh");
        Files.writeString(failScript, "#!/bin/sh\necho failing\nexit 7\n");
        CommandRunner.Result r2 = runner.run(List.of("sh", failScript.toString()), tempDir, Map.of(), 10,
                List.of(), lines::add, new StringBuilder());
        assertEquals(7, r2.exitCode());
    }

    @Test
    void timesOutAndKillsChildProcessTree() throws Exception {
        Path script = tempDir.resolve("sleep.sh");
        Files.writeString(script, "#!/bin/sh\nsleep 30 &\nwait\n");
        long start = System.currentTimeMillis();
        CommandRunner.Result r = new CommandRunner().run(List.of("sh", script.toString()), tempDir, Map.of(), 1,
                List.of(), line -> { }, new StringBuilder());
        long elapsed = System.currentTimeMillis() - start;
        assertTrue(r.timedOut());
        assertTrue(elapsed < 10000, "timeout cleanup took too long: " + elapsed);
    }
}
