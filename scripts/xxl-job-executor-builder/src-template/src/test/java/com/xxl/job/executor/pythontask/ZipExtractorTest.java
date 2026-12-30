package com.xxl.job.executor.pythontask;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.*;

class ZipExtractorTest {

    @TempDir
    Path tempDir;

    @Test
    void extractsNormalZipAndRejectsZipSlip() throws Exception {
        ZipExtractor extractor = new ZipExtractor(10 * 1024 * 1024, 1000);

        Path goodZip = tempDir.resolve("good.zip");
        writeZip(goodZip, new String[][]{{"repo/task/a.txt", "中文内容 ok"}, {"repo/", ""}});
        extractor.extract(goodZip, tempDir.resolve("out-good"));
        assertEquals("中文内容 ok", Files.readString(tempDir.resolve("out-good/repo/task/a.txt"), StandardCharsets.UTF_8));

        Path evilZip = tempDir.resolve("evil.zip");
        writeZip(evilZip, new String[][]{{"repo/ok.txt", "ok"}, {"repo/../../evil.txt", "pwned"}});
        assertThrows(java.io.IOException.class, () -> extractor.extract(evilZip, tempDir.resolve("out-evil")));
        assertFalse(Files.exists(tempDir.resolve("evil.txt")));
        assertFalse(Files.exists(tempDir.resolve("out-evil").resolve("../evil.txt")));
    }

    private static void writeZip(Path path, String[][] entries) throws Exception {
        try (ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(path), StandardCharsets.UTF_8)) {
            for (String[] e : entries) {
                zos.putNextEntry(new ZipEntry(e[0]));
                zos.write(e[1].getBytes(StandardCharsets.UTF_8));
                zos.closeEntry();
            }
        }
    }
}
