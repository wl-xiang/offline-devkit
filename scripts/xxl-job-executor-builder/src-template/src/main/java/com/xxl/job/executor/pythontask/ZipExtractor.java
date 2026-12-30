package com.xxl.job.executor.pythontask;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Comparator;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Safe ZIP extractor with Zip-Slip protection and decompression limits.
 */
public class ZipExtractor {

    private final long maxUncompressedBytes;
    private final int maxEntries;

    public ZipExtractor(long maxUncompressedBytes, int maxEntries) {
        this.maxUncompressedBytes = maxUncompressedBytes > 0 ? maxUncompressedBytes : 4L * 1024 * 1024 * 1024;
        this.maxEntries = maxEntries > 0 ? maxEntries : 100000;
    }

    public void extract(Path zipFile, Path targetDir) throws IOException {
        Files.createDirectories(targetDir);
        Path root = targetDir.toRealPath();
        long totalBytes = 0;
        int count = 0;

        try (ZipFile zip = new ZipFile(zipFile.toFile(), StandardCharsets.UTF_8)) {
            var entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                count++;
                if (count > maxEntries) {
                    throw new IOException("zip 条目数量超过限制（maxEntries=" + maxEntries + "）");
                }
                String rawName = entry.getName();
                if (rawName == null || rawName.isEmpty() || rawName.indexOf('\0') >= 0) {
                    continue;
                }
                String normalizedName = rawName.replace('\\', '/');
                if (normalizedName.startsWith("/") || normalizedName.matches("^[A-Za-z]:.*")) {
                    throw new IOException("zip 包含非法绝对路径条目: " + rawName);
                }
                if (normalizedName.startsWith("__MACOSX/") || normalizedName.equals("__MACOSX")) {
                    continue;
                }

                Path resolved = root.resolve(normalizedName).normalize();
                if (!resolved.startsWith(root)) {
                    throw new IOException("zip 包含路径穿越（Zip Slip）条目，已拒绝解压: " + rawName);
                }

                if (entry.isDirectory() || normalizedName.endsWith("/")) {
                    Files.createDirectories(resolved);
                    continue;
                }

                Files.createDirectories(resolved.getParent());
                long entryBytes = 0;
                byte[] buffer = new byte[65536];
                try (InputStream in = zip.getInputStream(entry);
                     OutputStream out = Files.newOutputStream(resolved, StandardOpenOption.CREATE,
                             StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
                    int n;
                    while ((n = in.read(buffer)) != -1) {
                        entryBytes += n;
                        totalBytes += n;
                        if (totalBytes > maxUncompressedBytes) {
                            throw new IOException("zip 解压后总大小超过限制（" + (maxUncompressedBytes / (1024 * 1024)) + " MB），已中止");
                        }
                        out.write(buffer, 0, n);
                    }
                } catch (IOException e) {
                    Files.deleteIfExists(resolved);
                    throw e;
                }
                // Preserve runnability for scripts even though JDK ZipFile does not expose POSIX mode.
                resolved.toFile().setExecutable(true, false);
                resolved.toFile().setReadable(true, false);
            }
        }
    }

    public static void deleteRecursively(Path directory) throws IOException {
        if (directory == null || !Files.exists(directory)) {
            return;
        }
        try (var stream = Files.walk(directory)) {
            for (Path p : stream.sorted(Comparator.reverseOrder()).toList()) {
                Files.deleteIfExists(p);
            }
        }
    }
}
