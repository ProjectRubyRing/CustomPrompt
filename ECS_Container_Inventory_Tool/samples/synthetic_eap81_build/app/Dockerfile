# 合成サンプル: アプリ用イメージ (ECS のタスクで動くコンテナ)
FROM registry.access.redhat.com/ubi9/openjdk-21:1.21 AS builder
WORKDIR /build
COPY pom.xml .
COPY src ./src
RUN mvn -B -q package -DskipTests

FROM local/eap81-jdk21-base:8.1.9 AS runtime
USER root
RUN microdnf install -y --nodocs jq procps-ng vim-minimal unzip \
 && microdnf clean all

# AWS CLI v2
RUN curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-2.17.20.zip" -o /tmp/awscliv2.zip \
 && unzip -q /tmp/awscliv2.zip -d /tmp \
 && /tmp/aws/install \
 && rm -rf /tmp/aws /tmp/awscliv2.zip

# ADOT Java エージェント (X-Ray / OpenTelemetry)
ADD https://github.com/aws-observability/aws-otel-java-instrumentation/releases/download/v1.32.6/aws-opentelemetry-agent.jar /opt/otel/aws-opentelemetry-agent.jar

# PostgreSQL JDBC ドライバ (モジュール) とデータソース
COPY modules/ ${JBOSS_HOME}/modules/
COPY config/datasource.cli /tmp/cli/
RUN ${JBOSS_HOME}/bin/jboss-cli.sh --file=/tmp/cli/datasource.cli
COPY config/standalone-ecs.xml ${JBOSS_HOME}/standalone/configuration/

# 社内 CA
COPY certs/corp-root-ca.crt /etc/pki/ca-trust/source/anchors/
RUN update-ca-trust

# アプリ
COPY --from=builder /build/target/app.war ${JBOSS_HOME}/standalone/deployments/ROOT.war
COPY extra/legacy-batch.war ${JBOSS_HOME}/standalone/deployments/

COPY scripts/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY scripts/debug-tools.sh /opt/tools/
RUN chmod 755 /usr/local/bin/entrypoint.sh \
 && chown -R jboss:jboss ${JBOSS_HOME}/standalone

ENV JAVA_OPTS_APPEND="-javaagent:/opt/otel/aws-opentelemetry-agent.jar -Dotel.service.name=sample-app" \
    DB_PASSWORD=changeit \
    APP_LOG_DIR=/opt/eap/standalone/log

EXPOSE 8080 9990
HEALTHCHECK --interval=30s --timeout=5s CMD curl -fsS http://localhost:8080/health || exit 1
USER jboss
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
