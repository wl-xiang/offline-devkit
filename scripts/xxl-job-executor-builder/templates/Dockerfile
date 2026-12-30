# syntax=docker/dockerfile:1
# Standalone Dockerfile shipped inside the offline bundle.
# Build context must be the bundle root (contains ./src/, ./maven-settings.xml,
# ./docker-entrypoint.sh, ./install-pip-packages.py and ./pip-packages.txt).

ARG MAVEN_IMAGE=maven:3.9-eclipse-temurin-17
ARG BASE_IMAGE=eclipse-temurin:17-jre

FROM ${MAVEN_IMAGE} AS build
WORKDIR /build
COPY maven-settings.xml /tmp/maven-settings.xml
COPY src/ /build/src/

RUN --mount=type=cache,target=/root/.m2 \
    set -eux; \
    mvn -B -ntp -s /tmp/maven-settings.xml -Dmaven.repo.local=/root/.m2/repository \
        -f /build/src/upstream/pom.xml -pl xxl-job-core -am clean install -P '!release' -Dmaven.test.skip=true -Dmaven.compiler.parameters=true; \
    mvn -B -ntp -s /tmp/maven-settings.xml -Dmaven.repo.local=/root/.m2/repository \
        -f /build/src/pom.xml clean package -DskipTests; \
    test -f /build/src/target/xxl-job-executor-python.jar

FROM ${BASE_IMAGE}

ARG TARGETARCH
ARG APT_PACKAGES=""
ARG PIP_INDEX_URL=""

LABEL org.opencontainers.image.title="XXL Job Executor (Gitea pythonTask adapted)" \
      org.opencontainers.image.description="XXL-JOB Executor on official xxl-job-core, compatible with legacy pythonTask (Gitea archive pull + unzip + run)" \
      org.opencontainers.image.source="https://github.com/xuxueli/xxl-job"

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Shanghai \
    PYTHONUNBUFFERED=1 \
    PYTHONIOENCODING=utf-8 \
    PATH="/opt/venv/bin:${PATH}"

COPY pip-packages.txt /tmp/pip-packages.txt
COPY install-pip-packages.py /tmp/install-pip-packages.py
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

RUN set -eux; \
    rm -f /etc/apt/apt.conf.d/docker-clean; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash ca-certificates curl git procps tini tzdata unzip zip \
        python3 python3-pip python3-venv ${APT_PACKAGES}; \
    ln -sf /usr/bin/python3 /usr/bin/python; \
    ln -snf /usr/share/zoneinfo/${TZ} /etc/localtime; \
    echo "${TZ}" > /etc/timezone; \
    rm -rf /var/lib/apt/lists/*; \
    python3 -m venv /opt/venv; \
    /opt/venv/bin/python -m pip install --no-cache-dir --upgrade pip; \
    PIP_INDEX_URL="${PIP_INDEX_URL}" /opt/venv/bin/python /tmp/install-pip-packages.py /tmp/pip-packages.txt; \
    rm -f /tmp/pip-packages.txt /tmp/install-pip-packages.py; \
    chmod +x /usr/local/bin/docker-entrypoint.sh; \
    mkdir -p /app /data/applogs /workspace/python-task; \
    python --version; python3 --version; sh --version 2>/dev/null | head -n 1 || true

COPY --from=build /build/src/target/xxl-job-executor-python.jar /app/xxl-job-executor-python.jar

WORKDIR /app
EXPOSE 9999 8081

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/docker-entrypoint.sh"]
