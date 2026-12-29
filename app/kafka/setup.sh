#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

sudo chown -R 1000:1000 "${CONTAINERS_APP_DIR}"
sudo chmod -R 777 "${CONTAINERS_APP_DIR}"

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
