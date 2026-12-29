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
LETSENCRYPT_DIR="${CONTAINERS_APP_DIR}/letsencrypt"
WEBROOT_DIR="${CONTAINERS_APP_DIR}/webroot"
WWW_DIR="${CONTAINERS_APP_DIR}/www"
mkdir -p "${CONF_DIR}" "${LETSENCRYPT_DIR}" "${WEBROOT_DIR}" "${WWW_DIR}"

# 初始化全局 80 端口 ACME 验证与 HTTPS 跳转配置（已有则保留）
if [[ ! -f "${CONF_DIR}/00-acme-http.conf" ]]; then
  cp "${SETUP_CURRENT_DIR}/00-acme-http.conf" "${CONF_DIR}/00-acme-http.conf"
fi

# 检查是否已有除 00-acme-http.conf 外的自定义站点 *.conf
shopt -s nullglob
site_confs=()
for f in "${CONF_DIR}"/*.conf; do
  if [[ "$(basename "${f}")" != "00-acme-http.conf" ]]; then
    site_confs+=("${f}")
  fi
done
shopt -u nullglob

if [[ ${#site_confs[@]} -eq 0 ]]; then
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
    site_confs=("${CONF_DIR}/${SITE_DOMAIN}.conf")
    echo "[dockerfast] 已生成首个站点配置：${CONF_DIR}/${SITE_DOMAIN}.conf"
  else
    cp "${SETUP_CURRENT_DIR}/site.conf.example" "${CONF_DIR}/site.conf.example"
    echo "[dockerfast] 提示：${CONF_DIR} 下尚无自定义 *.conf 站点配置。"
    echo "[dockerfast] 请复制 ${CONF_DIR}/site.conf.example 为 <你的域名>.conf，修改域名与上游地址后再执行："
    echo "  bash setup.sh${APP_ENV_NAME:+ $([[ "${APP_ENV_NAME}" != ".env" ]] && echo "${APP_ENV_NAME}")}"
  fi
fi

# 从所有站点 *.conf 中提取需要 Let's Encrypt 管理的证书名与对应域名列表
extract_certs() {
  awk '
  BEGIN { in_server = 0; depth = 0; cert = ""; domains = "" }
  {
    line = $0
    sub(/#.*/, "", line)
    if (!in_server && line ~ /(^|[ \t])server[ \t]*\{/) {
      in_server = 1
      depth = 0
      cert = ""
      domains = ""
    }
    if (in_server) {
      tmp = line
      opens = gsub(/\{/, "{", tmp)
      closes = gsub(/\}/, "}", tmp)
      depth += opens - closes

      if (line ~ /(^|[ \t])server_name[ \t]+/) {
        s = line
        sub(/.*server_name[ \t]+/, "", s)
        sub(/;.*/, "", s)
        n = split(s, arr, /[ \t]+/)
        for (i = 1; i <= n; i++) {
          d = arr[i]
          if (d != "" && d != "_" && d != "localhost" && index(d, "*") == 0 && d ~ /^[A-Za-z0-9.-]+$/) {
            domains = (domains == "" ? d : domains " " d)
          }
        }
      }

      if (match(line, /ssl_certificate[ \t]+\/etc\/letsencrypt\/live\/[^\/ \t;]+\/fullchain\.pem/)) {
        m = substr(line, RSTART, RLENGTH)
        sub(/.*\/etc\/letsencrypt\/live\//, "", m)
        sub(/\/fullchain\.pem.*/, "", m)
        cert = m
      }

      if (depth <= 0) {
        if (cert != "") {
          print cert, (domains != "" ? domains : cert)
        }
        in_server = 0
        cert = ""
        domains = ""
      }
    }
  }
  ' "$@"
}

# 生成临时自签名证书（解决首次启动 Nginx 缺少证书文件报错的"鸡生蛋"问题）
create_dummy_cert() {
  local cert_name=$1
  docker compose --env-file "${APP_ENV_FILE}" run --rm --entrypoint /bin/sh _svc_certbot -c \
    "mkdir -p '/etc/letsencrypt/live/${cert_name}' && openssl req -x509 -nodes -newkey rsa:2048 -days 1 -keyout '/etc/letsencrypt/live/${cert_name}/privkey.pem' -out '/etc/letsencrypt/live/${cert_name}/fullchain.pem' -subj '/CN=${cert_name}' >/dev/null 2>&1"
}

# 判断某个 cert_name 是否已拥有 Certbot 正式管理的证书（以 renewal/<cert_name>.conf 为准）
has_managed_cert() {
  local cert_name=$1
  if [[ -f "${LETSENCRYPT_DIR}/renewal/${cert_name}.conf" ]]; then
    return 0
  fi
  if [[ -d "${LETSENCRYPT_DIR}/renewal" && ! -r "${LETSENCRYPT_DIR}/renewal" ]]; then
    docker compose --env-file "${APP_ENV_FILE}" run --rm --entrypoint /bin/sh _svc_certbot -c \
      "test -f '/etc/letsencrypt/renewal/${cert_name}.conf'" >/dev/null 2>&1
    return $?
  fi
  return 1
}

declare -A cert_domains_map=()
pending_certs=()

if [[ ${#site_confs[@]} -gt 0 ]]; then
  while read -r cert_name domain_list; do
    [[ -z "${cert_name}" ]] && continue
    if [[ -z "${cert_domains_map[${cert_name}]+x}" ]]; then
      cert_domains_map["${cert_name}"]="${domain_list}"
    else
      cert_domains_map["${cert_name}"]+=" ${domain_list}"
    fi
  done < <(extract_certs "${site_confs[@]}")

  for cert_name in "${!cert_domains_map[@]}"; do
    if ! has_managed_cert "${cert_name}"; then
      pending_certs+=("${cert_name}")
    fi
  done
fi

# 第 1 步：如有待签发域名，先停掉后台续签守护（避免争抢 certbot 锁），并预先生成临时自签名证书
if [[ ${#pending_certs[@]} -gt 0 ]]; then
  docker compose --env-file "${APP_ENV_FILE}" stop _svc_certbot >/dev/null 2>&1 || true
fi

for cert_name in "${pending_certs[@]}"; do
  echo "[dockerfast] 为 ${cert_name} 创建临时自签名证书以引导 Nginx 启动..."
  create_dummy_cert "${cert_name}"
done

# 第 2 步：先启动 Nginx（放行 80 端口 HTTP-01 验证）
docker compose --env-file "${APP_ENV_FILE}" up -d --remove-orphans _svc

# 等待 Nginx 就绪（最多 10 秒）
for _ in $(seq 1 10); do
  if docker exec "${APP_NAME}" nginx -t >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# 第 3 步：逐个申请 Let's Encrypt 正式证书
staging_args=()
if [[ "${STAGING:-0}" == "1" ]]; then
  staging_args=(--staging)
  if [[ ${#pending_certs[@]} -gt 0 ]]; then
    echo "[dockerfast] 当前 STAGING=1，将使用 Let's Encrypt 测试环境签发证书。"
  fi
fi

failed_certs=()
issued_count=0

for cert_name in "${pending_certs[@]}"; do
  # 去重域名列表并确保 cert_name 本身包含其中
  domain_args=()
  declare -A seen_domains=()
  for d in ${cert_domains_map[${cert_name}]}; do
    if [[ -z "${seen_domains[${d}]+x}" ]]; then
      seen_domains["${d}"]=1
      domain_args+=(-d "${d}")
    fi
  done
  unset seen_domains

  echo "[dockerfast] 正在为 ${cert_name} (${domain_args[*]}) 申请 Let's Encrypt 证书..."

  # 删除磁盘上的临时假证书（运行中的 Nginx 已将证书加载至内存，不会中断）
  docker compose --env-file "${APP_ENV_FILE}" run --rm --entrypoint /bin/sh _svc_certbot -c \
    "rm -rf '/etc/letsencrypt/live/${cert_name}' '/etc/letsencrypt/archive/${cert_name}' '/etc/letsencrypt/renewal/${cert_name}.conf'"

  if docker compose --env-file "${APP_ENV_FILE}" run --rm --entrypoint certbot _svc_certbot \
    certonly --webroot -w /var/www/certbot \
    --cert-name "${cert_name}" \
    "${domain_args[@]}" \
    --email "${CERTBOT_EMAIL}" \
    --agree-tos --no-eff-email --non-interactive \
    "${staging_args[@]}"; then
    echo "[dockerfast] 证书签发成功：${cert_name}"
    issued_count=$((issued_count + 1))
  else
    echo "[dockerfast] 警告：${cert_name} 证书申请失败，已自动回填临时证书以保持 Nginx 可启动。" >&2
    echo "[dockerfast] 请检查：1) 域名 DNS 是否解析到本机公网 IP；2) 防火墙/安全组是否放行 80 端口。" >&2
    create_dummy_cert "${cert_name}"
    failed_certs+=("${cert_name}")
  fi
done

# 第 4 步：如新签发了证书（或更新了 conf），校验配置并平滑重载 Nginx
if [[ ${issued_count} -gt 0 || ${#pending_certs[@]} -eq 0 ]]; then
  docker exec "${APP_NAME}" nginx -t
  docker exec "${APP_NAME}" nginx -s reload
fi

# 第 5 步：启动完整服务栈（包含后台每 12h 自动续签的 _svc_certbot 守护容器）
docker compose --env-file "${APP_ENV_FILE}" up -d --remove-orphans

if [[ ${#failed_certs[@]} -gt 0 ]]; then
  echo "[dockerfast] 以下域名证书申请失败：${failed_certs[*]}。修复 DNS / 80 端口后重新运行 bash setup.sh 即可自动补签。" >&2
  exit 1
fi

echo "[dockerfast] 部署完成！Nginx（${APP_NAME}）与自动续签守护（${APP_NAME}_certbot）均已启动。"
