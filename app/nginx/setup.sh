#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

if [[ -z "${CERTBOT_EMAIL:-}" || "${CERTBOT_EMAIL}" == "your@email.com" ]]; then
  echo "请先在 ${APP_ENV_FILE} 中配置有效的 CERTBOT_EMAIL。" >&2
  exit 1
fi

if [[ -n "${SITE_DOMAIN:-}" && -z "${SITE_UPSTREAM:-}" ]] || [[ -z "${SITE_DOMAIN:-}" && -n "${SITE_UPSTREAM:-}" ]]; then
  echo "SITE_DOMAIN 与 SITE_UPSTREAM 需同时配置，或同时留空。" >&2
  exit 1
fi

CONF_DIR="${CONTAINERS_APP_DIR}/conf.d"
mkdir -p "${CONF_DIR}" "${CONTAINERS_APP_DIR}/letsencrypt" "${CONTAINERS_APP_DIR}/www"

# 仅在实例尚无 *.conf 站点配置时初始化，避免重跑脚本覆盖自定义配置。
shopt -s nullglob
existing_confs=("${CONF_DIR}"/*.conf)
shopt -u nullglob

if [[ ${#existing_confs[@]} -eq 0 ]]; then
  if [[ -n "${SITE_DOMAIN:-}" ]]; then
    if [[ "${SITE_DOMAIN}" == "example.com" || "${SITE_DOMAIN}" == "app.example.com" ]]; then
      echo "请先将 SITE_DOMAIN 修改为真实的公网域名，不要使用示例域名 ${SITE_DOMAIN}。" >&2
      exit 1
    fi
    if [[ ! "${SITE_DOMAIN}" =~ ^[A-Za-z0-9.-]+$ ]]; then
      echo "SITE_DOMAIN=${SITE_DOMAIN} 格式不合法，请填写单个域名（例如 api.yourdomain.com）。" >&2
      exit 1
    fi
    shopt -u patsub_replacement 2>/dev/null || true
    content=$(<"${SETUP_CURRENT_DIR}/site.conf.example")
    content=${content//\$\{SITE_DOMAIN\}/${SITE_DOMAIN}}
    content=${content//\$\{SITE_UPSTREAM\}/${SITE_UPSTREAM}}
    printf '%s\n' "${content}" > "${CONF_DIR}/${SITE_DOMAIN}.conf"
    echo "[dockerfast] 已生成首个站点配置：${CONF_DIR}/${SITE_DOMAIN}.conf"
  else
    cp "${SETUP_CURRENT_DIR}/site.conf.example" "${CONF_DIR}/site.conf.example"
    echo "[dockerfast] 提示：${CONF_DIR} 下尚无 *.conf 站点配置。"
    echo "[dockerfast] 请复制 ${CONF_DIR}/site.conf.example 为 <你的域名>.conf，替换域名与上游地址后执行："
    echo "  docker kill --signal=HUP ${APP_NAME}"
  fi
fi

docker compose --env-file "${APP_ENV_FILE}" down --remove-orphans && docker compose --env-file "${APP_ENV_FILE}" up -d
