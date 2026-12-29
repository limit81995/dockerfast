#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

# 引用公共初始化函数，并将当前 setup.sh 的位置与可选配置文件名传给它。
source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"
#-------------------------------------------

if ! command -v envsubst >/dev/null 2>&1; then
  echo "缺少 envsubst，请先安装 gettext 或 gettext-base。" >&2
  exit 1
fi

# 每次启动前根据选定配置文件替换模板中的环境变量，生成配置。
mkdir -p "${CONTAINERS_APP_DIR}/conf"
envsubst < "${SETUP_CURRENT_DIR}/redis.conf" > "${CONTAINERS_APP_DIR}/conf/redis.conf"

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
