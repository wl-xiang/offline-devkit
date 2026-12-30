package com.xxl.job.executor.pythontask;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Job parameter model compatible with both legacy {@code key: value} multiline
 * parameters and JSON object parameters.
 *
 * Legacy example (kept working unchanged):
 * <pre>
 * owner: data-group
 * repo: python_task
 * branch: master
 * taskName: task001
 * startFile: start.sh
 * param: --mode daily hello
 * </pre>
 *
 * JSON example (new capability):
 * <pre>
 * {"owner":"data-group","repo":"python_task","branch":"main","startFile":"run.py",
 *  "args":["--msg","hello world"]}
 * </pre>
 */
public class TaskParams {

    /** Defaults inherited from the legacy custom executor. */
    public record Defaults(String owner, String repo, String branch, long taskTimeoutSeconds) {
        public static Defaults legacy() {
            return new Defaults("data-group", "python_task", "master", 0L);
        }
    }

    private static final Set<String> SECRET_KEYS = Set.of(
            "token", "giteatoken", "gitea_token", "git-token", "git_token",
            "accesstoken", "access_token", "gitea_access_token"
    );

    private final String owner;
    private final String repo;
    private final String branch;
    private final String taskName;
    private final String startFile;
    private final String param;
    private final List<String> explicitArgs;
    private final String giteaEndpoint;
    private final long taskTimeoutSeconds;

    private TaskParams(String owner, String repo, String branch, String taskName, String startFile,
                       String param, List<String> explicitArgs, String giteaEndpoint, long taskTimeoutSeconds) {
        this.owner = owner;
        this.repo = repo;
        this.branch = branch;
        this.taskName = taskName;
        this.startFile = startFile;
        this.param = param;
        this.explicitArgs = explicitArgs;
        this.giteaEndpoint = giteaEndpoint;
        this.taskTimeoutSeconds = taskTimeoutSeconds;
    }

    public static TaskParams parse(String rawParam) throws TaskParamException {
        return parse(rawParam, Defaults.legacy());
    }

    public static TaskParams parse(String rawParam, Defaults defaults) throws TaskParamException {
        if (rawParam == null || rawParam.trim().isEmpty()) {
            throw new TaskParamException("任务参数为空：请至少填写 repo 或使用旧格式 key: value 指定任务（例如 repo: my-project\\nbranch: main\\nstartFile: start.sh）");
        }

        Map<String, String> values = new LinkedHashMap<>();
        List<String> explicitArgs = null;

        String trimmed = rawParam.trim();
        if (trimmed.startsWith("{")) {
            JsonObject obj;
            try {
                JsonElement parsed = JsonParser.parseString(trimmed);
                if (!parsed.isJsonObject()) {
                    throw new TaskParamException("JSON 任务参数必须是对象（{}）");
                }
                obj = parsed.getAsJsonObject();
            } catch (TaskParamException e) {
                throw e;
            } catch (Exception e) {
                throw new TaskParamException("JSON 任务参数解析失败: " + e.getMessage(), e);
            }
            for (Map.Entry<String, JsonElement> entry : obj.entrySet()) {
                String key = entry.getKey();
                JsonElement value = entry.getValue();
                if (value == null || value.isJsonNull()) {
                    values.put(key, "");
                } else if ("args".equalsIgnoreCase(key) && value.isJsonArray()) {
                    JsonArray arr = value.getAsJsonArray();
                    explicitArgs = new ArrayList<>();
                    for (JsonElement item : arr) {
                        if (item.isJsonNull()) {
                            explicitArgs.add("");
                        } else if (item.isJsonPrimitive()) {
                            explicitArgs.add(item.getAsString());
                        } else {
                            throw new TaskParamException("JSON 参数 args 数组元素只能是字符串或数字");
                        }
                    }
                } else if (value.isJsonPrimitive()) {
                    values.put(key, value.getAsString());
                } else {
                    throw new TaskParamException("JSON 参数字段 " + key + " 的值必须是字符串/数字/布尔值");
                }
            }
        } else {
            for (String rawLine : rawParam.split("\\r?\\n", -1)) {
                String line = rawLine.trim();
                if (line.isEmpty() || line.startsWith("#")) {
                    continue;
                }
                int idx = line.indexOf(':');
                if (idx <= 0) {
                    idx = line.indexOf('=');
                }
                if (idx <= 0) {
                    // Match legacy param2Map behaviour: ignore non key-value lines.
                    continue;
                }
                String key = line.substring(0, idx).trim();
                String value = line.substring(idx + 1).trim();
                if (!key.isEmpty()) {
                    values.put(key, value);
                }
            }
        }

        Map<String, String> lower = new LinkedHashMap<>();
        for (Map.Entry<String, String> entry : values.entrySet()) {
            lower.put(entry.getKey().toLowerCase(Locale.ROOT), entry.getValue());
            if (SECRET_KEYS.contains(entry.getKey().toLowerCase(Locale.ROOT).replace("-", "").replace("_", ""))
                    || SECRET_KEYS.contains(entry.getKey().toLowerCase(Locale.ROOT))) {
                throw new TaskParamException("安全限制：禁止在任务参数中传递 Token（" + entry.getKey()
                        + "）。XXL 调度日志会记录原始任务参数，请改用 Executor 环境变量 GITEA_ACCESS_TOKEN 配置 Token。");
            }
        }

        String owner = firstNonBlank(lookup(lower, "owner"), defaults.owner());
        String repo = firstNonBlank(lookup(lower, "repo"), defaults.repo());
        String branch = firstNonBlank(lookup(lower, "branch"), defaults.branch());
        String taskName = normalizeRelative(firstNonBlank(lookup(lower, "taskName", "task_name", "taskdir"), ""), "taskName", true);
        String startFileRaw = firstNonBlank(lookup(lower, "startFile", "start_file", "script", "entry"), "");
        String startFile = startFileRaw.isEmpty()
                ? (isWindows() ? "start.bat" : "start.sh")
                : normalizeRelative(startFileRaw, "startFile", false);

        String param = firstNonBlank(lookup(lower, "param", "params", "scriptparam", "args"), "");
        String giteaEndpoint = firstNonBlank(lookup(lower, "giteaEndpoint", "gitea_endpoint", "gitUrl", "git_url"), "");
        long timeoutSeconds = defaults.taskTimeoutSeconds();
        String timeoutRaw = lookup(lower, "taskTimeout", "task_timeout", "taskTimeoutSeconds");
        if (timeoutRaw != null && !timeoutRaw.trim().isEmpty()) {
            try {
                timeoutSeconds = Long.parseLong(timeoutRaw.trim());
            } catch (NumberFormatException e) {
                throw new TaskParamException("taskTimeout 必须是非负整数秒数: " + timeoutRaw);
            }
        }
        if (timeoutSeconds < 0 || timeoutSeconds > 86400) {
            throw new TaskParamException("taskTimeout 必须在 0~86400 秒之间（0 表示不额外限制，仍受 Admin 超时时间控制）");
        }

        validateOwner(owner);
        validateRepo(repo);
        validateBranch(branch);

        List<String> safeArgs = explicitArgs == null ? null : List.copyOf(explicitArgs);
        return new TaskParams(owner, repo, branch, taskName, startFile, param, safeArgs,
                giteaEndpoint.isEmpty() ? null : stripTrailingSlashes(giteaEndpoint), timeoutSeconds);
    }

    private static String lookup(Map<String, String> lowerMap, String... keys) {
        for (String key : keys) {
            String v = lowerMap.get(key.toLowerCase(Locale.ROOT));
            if (v != null) {
                return v;
            }
        }
        return null;
    }

    private static String firstNonBlank(String... values) {
        for (String v : values) {
            if (v != null && !v.trim().isEmpty()) {
                return v.trim();
            }
        }
        return "";
    }

    private static String normalizeRelative(String input, String fieldName, boolean allowEmpty) throws TaskParamException {
        String s = input == null ? "" : input.trim().replace('\\', '/');
        while (s.startsWith("./")) {
            s = s.substring(2);
        }
        while (s.startsWith("/")) {
            s = s.substring(1);
        }
        while (s.endsWith("/") && !s.isEmpty()) {
            s = s.substring(0, s.length() - 1);
        }
        if (s.isEmpty()) {
            if (allowEmpty) {
                return "";
            }
            throw new TaskParamException(fieldName + " 不能为空");
        }
        if (s.length() > 300 || s.indexOf('\0') >= 0) {
            throw new TaskParamException(fieldName + " 长度非法或包含非法字符");
        }
        for (String seg : s.split("/", -1)) {
            if (seg.isEmpty() || seg.equals(".") || seg.equals("..")) {
                throw new TaskParamException(fieldName + " 不能包含空路径段、'.' 或 '..'（防目录穿越）: " + input);
            }
        }
        if (s.length() >= 2 && Character.isLetter(s.charAt(0)) && s.charAt(1) == ':') {
            throw new TaskParamException(fieldName + " 不能是绝对盘符路径: " + input);
        }
        return s;
    }

    private static void validateOwner(String owner) throws TaskParamException {
        if (!owner.matches("^[A-Za-z0-9_.-]{1,100}$") || owner.equals(".") || owner.equals("..")) {
            throw new TaskParamException("owner（Gitea 用户或组织名）格式不合法: " + owner);
        }
    }

    private static void validateRepo(String repo) throws TaskParamException {
        if (!repo.matches("^[A-Za-z0-9_.-]{1,100}$") || repo.equals(".") || repo.equals("..")) {
            throw new TaskParamException("repo（Gitea 仓库名）格式不合法: " + repo);
        }
    }

    private static void validateBranch(String branch) throws TaskParamException {
        if (!branch.matches("^[A-Za-z0-9_][A-Za-z0-9._/-]{0,199}$")
                || branch.contains("..") || branch.contains("//")
                || branch.endsWith("/") || branch.endsWith(".lock")) {
            throw new TaskParamException("branch 格式不合法（支持 master/main 或 feature/xxx 等合法分支名）: " + branch);
        }
    }

    private static String stripTrailingSlashes(String s) {
        String r = s.trim();
        while (r.endsWith("/")) {
            r = r.substring(0, r.length() - 1);
        }
        return r;
    }

    private static boolean isWindows() {
        return System.getProperty("os.name", "").toLowerCase(Locale.ROOT).contains("win");
    }

    public String owner() {
        return owner;
    }

    public String repo() {
        return repo;
    }

    public String branch() {
        return branch;
    }

    public String taskName() {
        return taskName;
    }

    public String startFile() {
        return startFile;
    }

    public String param() {
        return param;
    }

    public List<String> explicitArgs() {
        return explicitArgs;
    }

    public String giteaEndpoint() {
        return giteaEndpoint;
    }

    public long taskTimeoutSeconds() {
        return taskTimeoutSeconds;
    }
}
