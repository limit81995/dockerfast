#!/usr/bin/env bash
set -e

# 允许用 sh setup.sh 调用。
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -o pipefail

if ! docker compose version >/dev/null 2>&1; then
  echo "Infisical 需要 Docker Compose 插件，请先安装并确认 docker compose version 可用。" >&2
  exit 1
fi

# 引用公共初始化函数，并将当前 setup.sh 的位置传给它。
source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}"
#-------------------------------------------

# 校验必填配置，避免误用示例占位符启动导致密文使用不安全密钥或迁移失败。
for var_name in ENCRYPTION_KEY AUTH_SECRET SITE_URL DB_CONNECTION_URI REDIS_URL; do
  value="${!var_name:-}"
  if [[ -z "${value}" || "${value}" == *"replace_with_"* ]]; then
    echo "请先在 app/${APP_NAME}/.env 中正确配置 ${var_name}。" >&2
    exit 1
  fi
done

if [[ "${FIPS_ENABLED:-false}" != "true" ]] && [[ ! "${ENCRYPTION_KEY}" =~ ^[0-9a-fA-F]{32}$ ]]; then
  echo "ENCRYPTION_KEY 必须为 16 字节 hex（32 位十六进制字符），请使用 openssl rand -hex 16 生成。" >&2
  exit 1
fi

DOCKER_COMPOSE_FILE="${SETUP_CURRENT_DIR}/docker-compose.yml"
docker compose -f "${DOCKER_COMPOSE_FILE}" down && docker compose -f "${DOCKER_COMPOSE_FILE}" up -d
