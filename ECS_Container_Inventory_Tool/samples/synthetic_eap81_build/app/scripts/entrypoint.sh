#!/bin/sh
# 合成サンプル: ECS で起動するときのエントリポイント
set -eu
echo "starting sample-app (env=${APP_ENV:-ecs})"
exec "${JBOSS_HOME}/bin/standalone.sh" -c standalone-ecs.xml -b 0.0.0.0
