package com.xxl.job.executor.pythontask;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/**
 * Runs an external script with ProcessBuilder (no shell string concatenation),
 * working directory set to the script's directory, and timeout/interrupt-safe
 * process tree termination.
 */
public class CommandRunner {

    public record Result(int exitCode, boolean timedOut, boolean interrupted, long elapsedMillis) {
    }

    /**
     * Tokenizes legacy {@code param} strings into argv elements.
     * Unquoted whitespace splits arguments exactly like legacy Runtime.exec(String),
     * while single/double quotes and backslash escapes allow values containing spaces.
     */
    public static List<String> tokenizeArgs(String input) {
        List<String> tokens = new ArrayList<>();
        if (input == null || input.isEmpty()) {
            return tokens;
        }
        StringBuilder current = new StringBuilder();
        boolean inSingle = false;
        boolean inDouble = false;
        boolean escaped = false;
        boolean started = false;

        for (int i = 0; i < input.length(); i++) {
            char c = input.charAt(i);
            if (escaped) {
                current.append(c);
                escaped = false;
                started = true;
                continue;
            }
            if (inSingle) {
                if (c == '\'') {
                    inSingle = false;
                } else {
                    current.append(c);
                }
                continue;
            }
            if (inDouble) {
                if (c == '"') {
                    inDouble = false;
                } else if (c == '\\' && i + 1 < input.length()
                        && (input.charAt(i + 1) == '"' || input.charAt(i + 1) == '\\')) {
                    escaped = true;
                } else {
                    current.append(c);
                }
                continue;
            }

            if (Character.isWhitespace(c)) {
                if (started) {
                    tokens.add(current.toString());
                    current.setLength(0);
                    started = false;
                }
            } else if (c == '\\') {
                escaped = true;
                started = true;
            } else if (c == '\'') {
                inSingle = true;
                started = true;
            } else if (c == '"') {
                inDouble = true;
                started = true;
            } else {
                current.append(c);
                started = true;
            }
        }
        if (inSingle || inDouble) {
            throw new IllegalArgumentException("param 中引号未闭合，请检查单引号/双引号配对");
        }
        if (escaped) {
            current.append('\\');
        }
        if (started) {
            tokens.add(current.toString());
        }
        return tokens;
    }

    public Result run(List<String> command, Path workingDir, Map<String, String> extraEnv,
                      long timeoutSeconds, List<String> secretsToRedact,
                      Consumer<String> scriptLineConsumer, StringBuilder tailBuffer) throws IOException {
        if (command == null || command.isEmpty()) {
            throw new IllegalArgumentException("执行命令不能为空");
        }
        ProcessBuilder pb = new ProcessBuilder(command);
        pb.directory(workingDir.toFile());
        pb.redirectErrorStream(true);

        Map<String, String> env = new LinkedHashMap<>(pb.environment());
        env.put("LANG", "C.UTF-8");
        env.put("LC_ALL", "C.UTF-8");
        env.put("PYTHONIOENCODING", "utf-8");
        env.put("PYTHONUNBUFFERED", "1");
        if (extraEnv != null) {
            env.putAll(extraEnv);
        }
        pb.environment().clear();
        pb.environment().putAll(env);

        long start = System.currentTimeMillis();
        Process process = pb.start();

        Thread reader = new Thread(() -> {
            try (BufferedReader br = new BufferedReader(new InputStreamReader(process.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = br.readLine()) != null) {
                    String clean = redact(line, secretsToRedact);
                    synchronized (tailBuffer) {
                        tailBuffer.append(clean).append('\n');
                        if (tailBuffer.length() > 12000) {
                            tailBuffer.delete(0, tailBuffer.length() - 8000);
                        }
                    }
                    try {
                        scriptLineConsumer.accept(clean);
                    } catch (Throwable ignored) {
                        // Logging failure must never kill the script reader pipe and deadlock the child.
                    }
                }
            } catch (IOException ignored) {
                // Stream closed on process termination.
            }
        }, "xxl-python-script-stdout");
        reader.setDaemon(true);
        reader.start();

        try {
            boolean finished;
            if (timeoutSeconds > 0) {
                finished = process.waitFor(timeoutSeconds, TimeUnit.SECONDS);
            } else {
                process.waitFor();
                finished = true;
            }
            if (!finished) {
                destroyProcessTree(process);
                joinQuietly(reader, 3000);
                return new Result(-1, true, false, System.currentTimeMillis() - start);
            }
            joinQuietly(reader, 5000);
            return new Result(process.exitValue(), false, false, System.currentTimeMillis() - start);
        } catch (InterruptedException e) {
            destroyProcessTree(process);
            joinQuietly(reader, 2000);
            Thread.currentThread().interrupt();
            return new Result(-1, false, true, System.currentTimeMillis() - start);
        }
    }

    private static void destroyProcessTree(Process process) {
        ProcessHandle root = process.toHandle();
        List<ProcessHandle> descendants = root.descendants().toList();
        for (int i = descendants.size() - 1; i >= 0; i--) {
            descendants.get(i).destroy();
        }
        process.destroy();
        try {
            Thread.sleep(300);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        for (int i = descendants.size() - 1; i >= 0; i--) {
            ProcessHandle ph = descendants.get(i);
            if (ph.isAlive()) {
                ph.destroyForcibly();
            }
        }
        if (process.isAlive()) {
            process.destroyForcibly();
        }
    }

    private static void joinQuietly(Thread t, long millis) {
        try {
            t.join(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    public static String redact(String line, List<String> secrets) {
        String out = line == null ? "" : line;
        if (secrets != null) {
            for (String secret : secrets) {
                if (secret != null && secret.length() >= 4) {
                    out = out.replace(secret, "***");
                }
            }
        }
        return out;
    }
}
