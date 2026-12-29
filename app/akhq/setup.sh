#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

# 根据模板生成配置文件
envsubst < "${SETUP_CURRENT_DIR}/application_temp.yaml" > "${CONTAINERS_APP_DIR}/application.yaml"

app_compose down --remove-orphans && app_compose up -d
