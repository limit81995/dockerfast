#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

mkdir -p "${CONTAINERS_APP_DIR}/conf" "${CONTAINERS_APP_DIR}/data"

# 仅在实例尚无 my.cnf 时复制默认模板，避免重跑脚本覆盖自定义配置（如从库配置）。
if [[ ! -f "${CONTAINERS_APP_DIR}/conf/my.cnf" ]]; then
  cp "${SETUP_CURRENT_DIR}/my.cnf" "${CONTAINERS_APP_DIR}/conf/my.cnf"
fi

# 初始化时默认全网可连（已有则保留）。
if [[ ! -f "${CONTAINERS_APP_DIR}/init.sql" ]]; then
  echo "UPDATE mysql.user AS u  LEFT JOIN mysql.user AS r  ON r.user = 'root' AND r.host = '%' SET u.host = '%' WHERE u.user = 'root' AND u.host = 'localhost' AND r.user IS NULL; FLUSH PRIVILEGES;" > "${CONTAINERS_APP_DIR}/init.sql"
fi

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d

# 容器地址：数据库配置地址 /etc/mysql/conf.d/my.cnf 数据库地址：/var/lib/mysql
