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
import java.util.concurrent.atomic.AtomicInteger;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.*;

class GiteaArchiveClientTest {

    @TempDir
    Path tempDir;

    private HttpServer server;
    private String baseUrl;

    @BeforeEach
    void startServer() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.start();
        baseUrl = "http://127.0.0.1:" + server.getAddress().getPort();
    }

    @AfterEach
    void stopServer() {
        server.stop(0);
    }

    @Test
    void buildsArchiveUrlWithSubpathAndSlashBranch() {
        assertEquals("http://git.example.com/gitea/api/v1/repos/my-org/my-repo/archive/feature/a%20b.zip",
                GiteaArchiveClient.buildArchiveUrl("http://git.example.com/gitea/", "my-org", "my-repo", "feature/a b"));
        assertEquals("http://git.example.com/api/v1/repos/o/r/archive/main.zip",
                GiteaArchiveClient.buildArchiveUrl("http://git.example.com/api/v1", "o", "r", "main"));
    }

    @Test
    void downloadsWithAuthorizationHeaderAndNeverPutsTokenInQuery() throws Exception {
        byte[] zipBytes = makeZip("demo/hello.txt", "hello");
        List<String> seenAuth = new ArrayList<>();
        List<String> seenQuery = new ArrayList<>();
        server.createContext("/sub/api/v1/repos/owner/demo/archive/feature/slash.zip", exchange -> {
            seenAuth.add(exchange.getRequestHeaders().getFirst("Authorization"));
            seenQuery.add(exchange.getRequestURI().getRawQuery());
            exchange.sendResponseHeaders(200, zipBytes.length);
            exchange.getResponseBody().write(zipBytes);
            exchange.close();
        });

        GiteaArchiveClient client = new GiteaArchiveClient("super-secret-token-xyz", 5, 10, 0, 10 * 1024 * 1024);
        Path out = tempDir.resolve("archive.zip");
        long size = client.download(baseUrl + "/sub", "owner", "demo", "feature/slash", out, msg -> { });
        assertEquals(zipBytes.length, size);
        assertTrue(Files.exists(out));
        assertEquals(List.of("token super-secret-token-xyz"), seenAuth);
        assertEquals(1, seenQuery.size());
        assertNull(seenQuery.get(0), "Token 不得出现在 URL query 中");
    }

    @Test
    void privateRepo404ProducesActionableMessageWithoutToken() throws Exception {
        server.createContext("/api/v1/repos/owner/missing/archive/main.zip", exchange -> {
            byte[] body = "{\"message\":\"not found\"}".getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(404, body.length);
            exchange.getResponseBody().write(body);
            exchange.close();
        });
        String secret = "my-private-token-9999";
        GiteaArchiveClient client = new GiteaArchiveClient(secret, 5, 10, 2, 1024 * 1024);
        GiteaArchiveClient.DownloadException ex = assertThrows(GiteaArchiveClient.DownloadException.class,
                () -> client.download(baseUrl, "owner", "missing", "main", tempDir.resolve("x.zip"), m -> { }));
        assertTrue(ex.getMessage().contains("404"));
        assertTrue(ex.getMessage().contains("Token"));
        assertFalse(ex.getMessage().contains(secret));
        assertFalse(Files.exists(tempDir.resolve("x.zip")));
    }

    @Test
    void retries5xxButRejectsNonZip200() throws Exception {
        byte[] zipBytes = makeZip("r/a.txt", "ok");
        AtomicInteger hits = new AtomicInteger();
        server.createContext("/api/v1/repos/o/r/archive/main.zip", exchange -> {
            int n = hits.incrementAndGet();
            if (n < 3) {
                exchange.sendResponseHeaders(502, -1);
                exchange.close();
                return;
            }
            exchange.sendResponseHeaders(200, zipBytes.length);
            exchange.getResponseBody().write(zipBytes);
            exchange.close();
        });
        server.createContext("/api/v1/repos/o/r/archive/login.zip", exchange -> {
            byte[] html = "<html>login</html>".getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(200, html.length);
            exchange.getResponseBody().write(html);
            exchange.close();
        });

        GiteaArchiveClient client = new GiteaArchiveClient("", 5, 10, 2, 1024 * 1024);
        List<String> retryLogs = new ArrayList<>();
        assertEquals(zipBytes.length, client.download(baseUrl, "o", "r", "main", tempDir.resolve("ok.zip"), retryLogs::add));
        assertEquals(3, hits.get());
        assertEquals(2, retryLogs.size());

        assertThrows(GiteaArchiveClient.DownloadException.class,
                () -> client.download(baseUrl, "o", "r", "login", tempDir.resolve("bad.zip"), m -> { }));
    }

    static byte[] makeZip(String entryName, String content) throws IOException {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        try (ZipOutputStream zos = new ZipOutputStream(bos, StandardCharsets.UTF_8)) {
            zos.putNextEntry(new ZipEntry(entryName));
            zos.write(content.getBytes(StandardCharsets.UTF_8));
            zos.closeEntry();
        }
        return bos.toByteArray();
    }
}
