package com.xxl.job.executor.config;

import com.xxl.job.core.executor.impl.XxlJobSpringExecutor;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/**
 * Official XXL-JOB Spring executor configuration.
 *
 * <p>Property keys follow upstream xxl-job 3.5.x ({@code xxl.job.executor.accessToken},
 * etc.) and {@code application.properties} maps environment variables and legacy
 * placeholders onto them.
 */
@Configuration
public class XxlJobConfig {

    private static final Logger logger = LoggerFactory.getLogger(XxlJobConfig.class);

    @Value("${xxl.job.admin.addresses}")
    private String adminAddresses;

    @Value("${xxl.job.admin.timeout:3}")
    private int timeout;

    @Value("${xxl.job.executor.enabled:true}")
    private Boolean enabled;

    @Value("${xxl.job.executor.appname}")
    private String appname;

    @Value("${xxl.job.executor.accessToken}")
    private String accessToken;

    @Value("${xxl.job.executor.ip:}")
    private String ip;

    @Value("${xxl.job.executor.port:9999}")
    private int port;

    @Value("${xxl.job.executor.address:}")
    private String address;

    @Value("${xxl.job.executor.logpath:/data/applogs/xxl-job/jobhandler}")
    private String logPath;

    @Value("${xxl.job.executor.logretentiondays:30}")
    private int logRetentionDays;

    @Value("${xxl.job.executor.excludedpackage:}")
    private String excludedPackage;

    @Value("${xxl.job.executor.glueenabled:true}")
    private Boolean glueEnabled;

    @Bean
    public XxlJobSpringExecutor xxlJobExecutor() {
        logger.info(">>>>>>>>>>> xxl-job executor config init, appname={}", appname);
        XxlJobSpringExecutor executor = new XxlJobSpringExecutor();
        executor.setAdminAddresses(adminAddresses);
        executor.setTimeout(timeout);
        executor.setEnabled(enabled);
        executor.setAppname(appname);
        executor.setAccessToken(accessToken);
        executor.setIp(ip);
        executor.setPort(port);
        executor.setAddress(address);
        executor.setLogPath(logPath);
        executor.setLogRetentionDays(logRetentionDays);
        executor.setExcludedPackage(excludedPackage);
        executor.setGlueEnabled(glueEnabled);
        return executor;
    }
}
