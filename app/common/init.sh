#!/usr/bin/env bash

# 初始化应用通用变量和目录。
# 用法：app_init "${BASH_SOURCE[0]}" "${1:-}"
# - 不传第 2 参数：加载当前模板目录下的 .env，未显式配置 APP_NAME 时默认取模板目录名（兼容旧配置）。
# - 传入第 2 参数（如 bash setup.sh env_sa）：加载当前模板目录下的指定配置文件，并强制要求文件内显式配置 APP_NAME。
app_init() {
  echo "初始化脚本.."
  local setup_file=${1:?app_init 需要传入 setup.sh 的路径}
  local env_name=${2:-.env}
  local app_dir template_name env_file resolved_app_name

  if [[ "${env_name}" == *"/"* || "${env_name}" == ".." || "${env_name}" == "." ]]; then
    echo "配置文件名不合法：${env_name}（只允许当前模板目录下的文件名，例如 .env 或 env_sa）。" >&2
    exit 1
  fi

  app_dir=$(cd "$(dirname "${setup_file}")" && pwd)
  template_name=${app_dir##*/}
  env_file="${app_dir}/${env_name}"

  if [[ ! -f "${env_file}" ]]; then
    if [[ "${env_name}" == ".env" ]]; then
      echo "缺少 app/${template_name}/.env，请先复制 .env.example 并修改配置。" >&2
    else
      echo "缺少配置文件 app/${template_name}/${env_name}，请先创建并配置 APP_NAME 等环境变量。" >&2
    fi
    exit 1
  fi

  # 避免继承外部 Shell 中的 APP_NAME，确保实例名完全来自本次选中的配置文件。
  # 去除可能存在的 Windows CRLF 回车符，避免变量末尾混入 \r 导致校验或拼装失败。
  local tmp_env rc=0
  tmp_env=$(mktemp)
  tr -d '\r' < "${env_file}" > "${tmp_env}"
  unset APP_NAME
  set -a
  # shellcheck disable=SC1090
  source "${tmp_env}" || rc=$?
  set +a
  rm -f "${tmp_env}"
  if [[ "${rc}" -ne 0 ]]; then
    exit "${rc}"
  fi

  if [[ "${env_name}" == ".env" ]]; then
    resolved_app_name=${APP_NAME:-${template_name}}
  else
    if [[ -z "${APP_NAME:-}" ]]; then
      echo "使用自定义配置文件 app/${template_name}/${env_name} 时，必须在文件内显式配置 APP_NAME。" >&2
      exit 1
    fi
    resolved_app_name=${APP_NAME}
  fi

  if [[ ! "${resolved_app_name}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "APP_NAME=${resolved_app_name} 不合法，仅支持小写字母、数字、下划线和短横线，且须以小写字母或数字开头。" >&2
    exit 1
  fi

  local containers_root
  containers_root=$(cd "${app_dir}/../.." && pwd)/containers

  export SETUP_CURRENT_DIR="${app_dir}"
  export APP_TEMPLATE="${template_name}"
  export APP_ENV_NAME="${env_name}"
  export APP_ENV_FILE="${env_file}"
  export APP_NAME="${resolved_app_name}"
  export CONTAINERS_APP_DIR="${containers_root}/${resolved_app_name}"
  export COMPOSE_PROJECT_NAME="${resolved_app_name}"

  mkdir -p "${CONTAINERS_APP_DIR}"
  echo "[dockerfast] template=${APP_TEMPLATE} env=${APP_ENV_NAME} app=${APP_NAME} dir=${CONTAINERS_APP_DIR}"
}

# 使用当前实例的 Compose 项目名和选定配置文件执行 docker compose。
app_compose() {
  local compose_file=""
  if [[ -f "${SETUP_CURRENT_DIR}/docker-compose.yml" ]]; then
    compose_file="${SETUP_CURRENT_DIR}/docker-compose.yml"
  elif [[ -f "${SETUP_CURRENT_DIR}/docker-compose.yaml" ]]; then
    compose_file="${SETUP_CURRENT_DIR}/docker-compose.yaml"
  else
    echo "缺少 ${SETUP_CURRENT_DIR}/docker-compose.yml 或 docker-compose.yaml" >&2
    exit 1
  fi
  docker compose -p "${COMPOSE_PROJECT_NAME}" --env-file "${APP_ENV_FILE}" -f "${compose_file}" "$@"
}

# 创建本地共用网络
docker network create --driver bridge local_network >/dev/null 2>&1 || true
