package com.xxl.job.executor.pythontask;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Duration;
import java.util.function.Consumer;

/**
 * Minimal Gitea archive downloader.
 *
 * <p>Security properties:
 * <ul>
 *   <li>Authenticates with {@code Authorization: token ...} header, never URL query parameters.</li>
 *   <li>Never logs the token; error messages redact it defensively.</li>
 *   <li>Checks HTTP status and zip magic bytes before extraction.</li>
 *   <li>Applies connect/request timeouts, size limits and bounded retries on 5xx/network errors.</li>
 * </ul>
 */
public class GiteaArchiveClient {

    public static class DownloadException extends IOException {
        public DownloadException(String message) {
            super(message);
        }

        public DownloadException(String message, Throwable cause) {
            super(message, cause);
        }
    }

    private final String token;
    private final Duration connectTimeout;
    private final Duration requestTimeout;
    private final int maxRetries;
    private final long maxArchiveBytes;
    private final HttpClient httpClient;

    public GiteaArchiveClient(String token, int connectTimeoutSeconds, int requestTimeoutSeconds,
                              int maxRetries, long maxArchiveBytes) {
        this.token = token == null ? "" : token;
        this.connectTimeout = Duration.ofSeconds(Math.max(1, connectTimeoutSeconds));
        this.requestTimeout = Duration.ofSeconds(Math.max(5, requestTimeoutSeconds));
        this.maxRetries = Math.max(0, maxRetries);
        this.maxArchiveBytes = maxArchiveBytes > 0 ? maxArchiveBytes : 1024L * 1024L * 1024L;
        this.httpClient = HttpClient.newBuilder()
                .connectTimeout(this.connectTimeout)
                .followRedirects(HttpClient.Redirect.NORMAL)
                .version(HttpClient.Version.HTTP_1_1)
                .build();
    }

    /**
     * Builds the Gitea archive URL. Owner/repo segments and each branch segment are
     * percent-encoded with RFC 3986 rules; '/' inside branch names is preserved because
     * Gitea archive routes accept it natively and reverse proxies commonly reject %2F.
     */
    public static String buildArchiveUrl(String endpoint, String owner, String repo, String branch) {
        String base = endpoint == null ? "" : endpoint.trim();
        while (base.endsWith("/")) {
            base = base.substring(0, base.length() - 1);
        }
        if (base.endsWith("/api/v1")) {
            base = base.substring(0, base.length() - "/api/v1".length());
            while (base.endsWith("/")) {
                base = base.substring(0, base.length() - 1);
            }
        }
        StringBuilder refEncoded = new StringBuilder();
        String[] segments = branch.split("/", -1);
        for (int i = 0; i < segments.length; i++) {
            if (i > 0) {
                refEncoded.append('/');
            }
            refEncoded.append(encodeSegment(segments[i]));
        }
        return base + "/api/v1/repos/" + encodeSegment(owner) + "/" + encodeSegment(repo)
                + "/archive/" + refEncoded + ".zip";
    }

    public long download(String endpoint, String owner, String repo, String branch,
                         Path targetZip, Consumer<String> log) throws IOException {
        String url = buildArchiveUrl(endpoint, owner, repo, branch);
        URI uri;
        try {
            uri = URI.create(url);
        } catch (IllegalArgumentException e) {
            throw new DownloadException("Gitea 归档 URL 不合法（请检查 Gitea 服务地址配置）", e);
        }
        if (!"http".equalsIgnoreCase(uri.getScheme()) && !"https".equalsIgnoreCase(uri.getScheme())) {
            throw new DownloadException("Gitea 地址仅支持 http/https 协议");
        }

        Path parent = targetZip.toAbsolutePath().getParent();
        if (parent != null) {
            Files.createDirectories(parent);
        }
        Path tmpFile = targetZip.resolveSibling(targetZip.getFileName() + ".part");

        int attempt = 0;
        while (true) {
            attempt++;
            try {
                HttpRequest.Builder builder = HttpRequest.newBuilder(uri)
                        .timeout(requestTimeout)
                        .header("Accept", "application/zip, application/octet-stream")
                        .GET();
                if (!token.isBlank()) {
                    builder.header("Authorization", "token " + token);
                }
                HttpResponse<InputStream> response = httpClient.send(builder.build(), HttpResponse.BodyHandlers.ofInputStream());
                int status = response.statusCode();

                if (status == 200) {
                    try (InputStream in = response.body()) {
                        long written = copyLimited(in, tmpFile, maxArchiveBytes);
                        if (written < 4) {
                            Files.deleteIfExists(tmpFile);
                            throw new DownloadException("Gitea 返回内容为空或过短，不是有效的 zip 归档");
                        }
                        byte[] magic = new byte[4];
                        try (InputStream probe = Files.newInputStream(tmpFile)) {
                            int n = probe.read(magic);
                            if (n < 4 || magic[0] != 'P' || magic[1] != 'K') {
                                Files.deleteIfExists(tmpFile);
                                throw new DownloadException("Gitea 返回了非 zip 内容（可能被反向代理重定向到登录页），请检查 GITEA_SERVER_ENDPOINT");
                            }
                        }
                        Files.move(tmpFile, targetZip, StandardCopyOption.REPLACE_EXISTING);
                        return written;
                    } catch (IOException | RuntimeException e) {
                        Files.deleteIfExists(tmpFile);
                        throw e;
                    }
                }

                String snippet = readSnippet(response.body(), 512);
                if (status == 401 || status == 403) {
                    throw new DownloadException("Gitea 鉴权失败（HTTP " + status + "）：请检查 GITEA_ACCESS_TOKEN 是否有效。"
                            + (snippet.isEmpty() ? "" : " 响应: " + redact(snippet)));
                }
                if (status == 404) {
                    throw new DownloadException("Gitea 归档返回 HTTP 404：" + owner + "/" + repo + "@" + branch
                            + "。可能原因：仓库不存在、分支不存在，或 Token 无效/无该私有仓库读权限（Gitea 对无权限私有库也返回 404）。");
                }
                if (status < 500 || attempt > maxRetries) {
                    throw new DownloadException("Gitea 归档下载失败 HTTP " + status + "（已尝试 " + attempt + " 次）: " + owner + "/"
                            + repo + "@" + branch + (snippet.isEmpty() ? "" : "，响应: " + redact(snippet)));
                }
            } catch (InterruptedIOException e) {
                Files.deleteIfExists(tmpFile);
                Thread.currentThread().interrupt();
                throw e;
            } catch (InterruptedException e) {
                Files.deleteIfExists(tmpFile);
                Thread.currentThread().interrupt();
                InterruptedIOException ie = new InterruptedIOException("Gitea 归档下载被中断（任务超时或线程中断）");
                ie.initCause(e);
                throw ie;
            } catch (DownloadException e) {
                Files.deleteIfExists(tmpFile);
                throw e;
            } catch (IOException e) {
                Files.deleteIfExists(tmpFile);
                if (Thread.currentThread().isInterrupted()) {
                    InterruptedIOException ie = new InterruptedIOException("Gitea 归档下载被中断");
                    ie.initCause(e);
                    throw ie;
                }
                if (attempt > maxRetries) {
                    throw new DownloadException("Gitea 归档下载网络异常（已尝试 " + attempt + " 次）: "
                            + redact(String.valueOf(e.getMessage())), e);
                }
            }

            long backoffMs = Math.min(5000L, 1000L * (1L << Math.min(attempt - 1, 3)));
            log.accept("Gitea 下载暂时失败，" + backoffMs + "ms 后进行第 " + (attempt + 1) + " 次尝试（" + owner + "/" + repo + "@" + branch + "）");
            try {
                Thread.sleep(backoffMs);
            } catch (InterruptedException e) {
                Files.deleteIfExists(tmpFile);
                Thread.currentThread().interrupt();
                throw new InterruptedIOException("Gitea 下载重试等待被中断");
            }
        }
    }

    private static long copyLimited(InputStream in, Path target, long maxBytes) throws IOException {
        long total = 0;
        byte[] buffer = new byte[65536];
        try (var out = Files.newOutputStream(target)) {
            int n;
            while ((n = in.read(buffer)) != -1) {
                total += n;
                if (total > maxBytes) {
                    throw new DownloadException("归档大小超过限制（maxArchiveBytes=" + maxBytes + " 字节），已中止下载");
                }
                out.write(buffer, 0, n);
            }
        }
        return total;
    }

    private static String readSnippet(InputStream in, int maxBytes) {
        if (in == null) {
            return "";
        }
        try (InputStream stream = in; ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buf = new byte[256];
            int n;
            while ((n = stream.read(buf)) != -1) {
                out.write(buf, 0, n);
                if (out.size() >= maxBytes) {
                    break;
                }
            }
            String s = out.toString(StandardCharsets.UTF_8).replaceAll("\\s+", " ").trim();
            return s.length() > maxBytes ? s.substring(0, maxBytes) : s;
        } catch (Exception e) {
            return "";
        }
    }

    public String redact(String message) {
        return redactSecret(message, token);
    }

    public static String redactSecret(String message, String secret) {
        if (message == null) {
            return "";
        }
        String result = message;
        if (secret != null && secret.length() >= 4) {
            result = result.replace(secret, "***");
        }
        return result;
    }

    private static String encodeSegment(String segment) {
        byte[] bytes = segment.getBytes(StandardCharsets.UTF_8);
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            int v = b & 0xFF;
            if ((v >= 'a' && v <= 'z') || (v >= 'A' && v <= 'Z') || (v >= '0' && v <= '9')
                    || v == '-' || v == '.' || v == '_' || v == '~') {
                sb.append((char) v);
            } else {
                sb.append('%');
                char hi = Character.toUpperCase(Character.forDigit((v >> 4) & 0xF, 16));
                char lo = Character.toUpperCase(Character.forDigit(v & 0xF, 16));
                sb.append(hi).append(lo);
            }
        }
        return sb.toString();
    }
}
