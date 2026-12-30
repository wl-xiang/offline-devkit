package com.xxl.job.executor;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;

/**
 * Adapted XXL-JOB Executor application.
 *
 * <p>Provides the legacy {@code pythonTask} job handler on top of official
 * {@code xxl-job-core}. Kept free of database / DataSource dependencies so the
 * executor can run standalone in offline networks.
 */
@SpringBootApplication
public class XxlJobExecutorApplication {

    public static void main(String[] args) {
        SpringApplication.run(XxlJobExecutorApplication.class, args);
    }
}
