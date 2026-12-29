#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

mkdir -p "${CONTAINERS_APP_DIR}/conf/init.d"

if [[ ! -f "${CONTAINERS_APP_DIR}/conf/init.d/custom.properties" ]]; then
  cp "${SETUP_CURRENT_DIR}/custom.properties" "${CONTAINERS_APP_DIR}/conf/init.d/"
fi

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
