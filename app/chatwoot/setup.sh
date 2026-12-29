#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

export POSTGRES_CONTAINER_NAME="${POSTGRES_CONTAINER_NAME:-${APP_NAME}_postgres}"
export REDIS_CONTAINER_NAME="${REDIS_CONTAINER_NAME:-${APP_NAME}_redis}"
export POSTGRES_HOST="${POSTGRES_HOST:-${POSTGRES_CONTAINER_NAME}}"
export REDIS_HOST="${REDIS_HOST:-${REDIS_CONTAINER_NAME}}"

# 根据模板生成配置文件
envsubst < "${SETUP_CURRENT_DIR}/.env.chatwoot" > "${CONTAINERS_APP_DIR}/.env"

# 启动容器
docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d

read -r -p "是否初始化/更新 Chatwoot 数据库？[y/N]: " confirm_db
if [[ "${confirm_db}" =~ ^[Yy]$ ]]; then
  docker compose --env-file "${APP_ENV_FILE}" run --rm _svc_rails bundle exec rails db:chatwoot_prepare
fi
