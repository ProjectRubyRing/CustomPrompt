# syntax=docker/dockerfile:1
# テスト用の合成フィクスチャ: Red Hat 提供の EAP 8.1 ランタイムイメージをベースにする (compose なし)
ARG EAP_IMAGE=registry.redhat.io/jboss-eap-8/eap81-openjdk21-runtime-rhel9:1.2
FROM ${EAP_IMAGE}
USER root
RUN microdnf install -y --nodocs \
      tzdata \
 && microdnf clean all
COPY --chown=185:0 app/demo.war /opt/server/standalone/deployments/demo.war
COPY <<'CLI' /tmp/tune.cli
embed-server --server-config=standalone.xml
/subsystem=undertow/server=default-server/http-listener=default:write-attribute(name=max-post-size,value=1048576)
stop-embedded-server
CLI
RUN /opt/server/bin/jboss-cli.sh --file=/tmp/tune.cli && rm -f /tmp/tune.cli
EXPOSE 8080 8787
USER 185
