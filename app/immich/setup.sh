#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Immich 需要 Docker Compose 插件，请先安装并确认 docker compose version 可用。" >&2
  exit 1
fi

# 引用公共初始化函数，并将当前 setup.sh 的位置与可选配置文件名传给它。
source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"
#-------------------------------------------

export IMMICH_MACHINE_LEARNING_URL="${IMMICH_MACHINE_LEARNING_URL:-http://${APP_NAME}-machine-learning:3003}"

mkdir -p "${CONTAINERS_APP_DIR}/data" "${CONTAINERS_APP_DIR}/model-cache"

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
