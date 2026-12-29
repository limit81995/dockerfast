#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

NODE_IP=$(curl -4s https://api.ipify.org)
if [ -z "${NODE_IP}" ]; then
  echo "Error: NODE_IP is empty." >&2
  exit 1
fi
export NODE_IP

# 根据模板生成配置文件
envsubst < "${SETUP_CURRENT_DIR}/config_temp.yaml" > "${CONTAINERS_APP_DIR}/config.yaml"

cat "${SETUP_CURRENT_DIR}/server.crt" > "${CONTAINERS_APP_DIR}/server.crt"
cat "${SETUP_CURRENT_DIR}/server.key" > "${CONTAINERS_APP_DIR}/server.key"

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
