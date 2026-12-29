#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

if [[ ! -f "${CONTAINERS_APP_DIR}/postgresql.conf" ]]; then
  cp "${SETUP_CURRENT_DIR}/postgresql.conf" "${CONTAINERS_APP_DIR}/postgresql.conf"
fi

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d

# 容器地址：数据库配置地址 /etc/postgresql/postgresql.conf 数据库地址：/var/lib/postgresql/data
