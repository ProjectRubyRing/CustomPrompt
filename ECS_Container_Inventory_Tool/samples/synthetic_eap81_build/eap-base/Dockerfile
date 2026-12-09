# 合成サンプル: UBI 9.8 minimal に Red Hat build of OpenJDK 21 と JBoss EAP 8.1.9 を導入するベースイメージ
ARG UBI_VERSION=9.8
FROM registry.access.redhat.com/ubi9/ubi-minimal:${UBI_VERSION}

ARG EAP_VERSION=8.1.0
LABEL org.opencontainers.image.title="eap81-jdk21-base"

RUN microdnf install -y --nodocs java-21-openjdk-headless unzip shadow-utils \
 && microdnf clean all

COPY installer/jboss-eap-${EAP_VERSION}.zip /tmp/
RUN unzip -q /tmp/jboss-eap-${EAP_VERSION}.zip -d /opt \
 && mv /opt/jboss-eap-8.1 /opt/eap \
 && rm -f /tmp/jboss-eap-*.zip \
 && microdnf remove -y unzip

ENV JAVA_HOME=/usr/lib/jvm/jre-21 \
    JBOSS_HOME=/opt/eap
RUN groupadd -r jboss -g 185 && useradd -u 185 -r -g jboss -d /opt/eap jboss \
 && chown -R jboss:jboss /opt/eap
USER jboss
WORKDIR /opt/eap
