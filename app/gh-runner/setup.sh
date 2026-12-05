#!/usr/bin/env bash
set -e

# 允许用 sh setup.sh 调用。
if [ -z "${BASH_VERSION}" ]; then
  exec bash "$0" "$@"
fi
set -o pipefail

command -v docker >/dev/null || { echo "缺少 docker，请先安装并配置 Docker。" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "缺少 Docker Compose V2（docker compose），请先安装 docker-compose-plugin。" >&2; exit 1; }

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}"
# 规整为真实绝对路径（消除 app/gh-runner/../../），避免删除 app/gh-runner 后宿主机挂载路径失效。
CONTAINERS_APP_DIR=$(cd "${CONTAINERS_APP_DIR}" && pwd)
export CONTAINERS_APP_DIR

#----------------------------------------------
# .env 仅提供本次交互的默认值，不自动保存输入。
prompt_config() {
  local name=$1 label=$2 rule=${3:-optional} secret=${4:-false}
  local default_value='' value hint
  if [[ -f "${SETUP_CURRENT_DIR}/.env" ]]; then
    default_value=${!name}
  fi

  while true; do
    if [[ -z "$default_value" ]]; then
      hint="无默认值"
    elif [[ "$secret" == true ]]; then
      hint="已配置，回车保留"
    else
      hint="默认：${default_value}"
    fi
    printf '%s (%s) [%s]: ' "$label" "$name" "$hint" >&2
    if [[ "$secret" == true ]]; then
      if ! IFS= read -r -s value; then
        printf '\n未读取到输入，已取消创建 runner。\n' >&2
        exit 1
      fi
      printf '\n' >&2
    elif ! IFS= read -r value; then
      printf '\n未读取到输入，已取消创建 runner。\n' >&2
      exit 1
    fi

    value=${value:-$default_value}
    [[ "$value" != - ]] || value=
    case "$rule" in
      required)
        [[ -n "$value" ]] || { echo "此项必填，请重新输入。" >&2; continue; }
        ;;
      count)
        [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo "请输入大于 0 的整数。" >&2; continue; }
        ;;
      prefix)
        [[ "$value" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || { echo "名称前缀须以字母或数字开头，仅包含字母、数字、下划线、点或短横线。" >&2; continue; }
        ;;
    esac
    printf -v "$name" '%s' "$value"
    export "${name?}"
    break
  done
}

# 幂等配置 Debian/Ubuntu needrestart 排除规则，避免 apt/自动更新误重启 sysbox 与 containerd。
ensure_needrestart_sysbox_guard() {
  local conf_dir="/etc/needrestart/conf.d"
  local conf_file="${conf_dir}/99-gh-runner-sysbox.conf"
  local content
  content=$(cat <<'EOF'
# Managed by dockerfast/app/gh-runner/setup.sh
# Prevent needrestart from restarting sysbox/containerd while Sysbox runners are active.
$nrconf{override_rc}{qr(^sysbox)} = 0;
$nrconf{override_rc}{qr(^containerd)} = 0;
EOF
)

  [[ -d "${conf_dir}" ]] || return 0
  if [[ -f "${conf_file}" ]] && [[ "$(cat "${conf_file}")" == "${content}" ]]; then
    return 0
  fi

  if [[ -w "${conf_dir}" ]]; then
    printf '%s\n' "${content}" > "${conf_file}"
    echo "已自动配置 ${conf_file}，防止 needrestart 误重启 Sysbox。"
  else
    echo "提示：检测到 ${conf_dir}，但当前用户无写权限。建议执行以下命令避免 apt 更新误重启 Sysbox：" >&2
    printf "  sudo tee %s <<'EOF'\n%s\nEOF\n" "${conf_file}" "${content}" >&2
  fi
}

# 同步 mounted/conf 和 mounted/data 到 containers/<app>/ 对应目录，避免容器直接挂载 app/ 源码路径。
sync_mounted_files() {
  local src_conf="${SETUP_CURRENT_DIR}/mounted/conf"
  local src_data="${SETUP_CURRENT_DIR}/mounted/data"

  if [[ -d "${src_conf}" ]]; then
    mkdir -p "${CONTAINERS_APP_DIR}/conf"
    cp -a "${src_conf}/." "${CONTAINERS_APP_DIR}/conf/"
    rm -f "${CONTAINERS_APP_DIR}/conf/.gitkeep"
    find "${CONTAINERS_APP_DIR}/conf" -maxdepth 2 -type f -name '*.sh' -exec chmod +x {} +
  fi

  if [[ -d "${src_data}" ]]; then
    mkdir -p "${CONTAINERS_APP_DIR}/data"
    cp -an "${src_data}/." "${CONTAINERS_APP_DIR}/data/"
    rm -f "${CONTAINERS_APP_DIR}/data/.gitkeep"
  fi
}

echo "请逐项输入配置；回车使用 .env 默认值，输入 - 清空可选项。"
prompt_config RUNNER_COUNT "创建数量" count
prompt_config RUNNER_NAME_PREFIX "名称前缀（同时决定 Compose 分组项目名）" prefix
while true; do
  prompt_config RUNNER_TOKEN "Runner 注册令牌（与 ACCESS_TOKEN 至少填一项）" optional true
  prompt_config ACCESS_TOKEN "个人访问令牌" optional true
  [[ -n "${RUNNER_TOKEN}${ACCESS_TOKEN}" ]] && break
  echo "RUNNER_TOKEN 和 ACCESS_TOKEN 至少填写一项，请重新输入。" >&2
done
prompt_config RUNNER_SCOPE "Runner 作用域（如 org 或 repo）" required
org_rule=optional
repo_rule=optional
[[ "$RUNNER_SCOPE" != org ]] || org_rule=required
[[ "$RUNNER_SCOPE" != repo ]] || repo_rule=required
prompt_config ORG_NAME "组织名称（org 作用域必填）" "$org_rule"
prompt_config REPO_URL "仓库地址（repo 作用域必填）" "$repo_rule"
prompt_config RUNNER_GROUP "Runner 分组"
prompt_config LABELS "Runner 标签（逗号分隔）"
prompt_config START_DOCKER_SERVICE "启动容器内 Docker（仅 true 启用）"
prompt_config EPHEMERAL "阅后即焚模式（仅 true 启用，每任务后重启重置）"
prompt_config RUNNER_IMAGE "Runner 镜像" required

# myoung34 镜像按非空判断 EPHEMERAL，必须将非 true 值规整为空字符串。
if [[ "${EPHEMERAL:-}" == "true" || "${EPHEMERAL:-}" == "1" ]]; then
  EPHEMERAL="true"
else
  EPHEMERAL=""
fi
export EPHEMERAL

# 仅启动容器内 Docker 时检查并使用 Sysbox runtime，并自动配置 needrestart 防护。
if [[ "${START_DOCKER_SERVICE:-}" == "true" ]]; then
  runtimes=$(docker info --format '{{json .Runtimes}}')
  [[ "$runtimes" == *'"sysbox-runc":'* ]] || { echo "未检测到 Sysbox，请先在 Docker 宿主机安装并注册 sysbox-runc。" >&2; exit 1; }
  RUNNER_RUNTIME="sysbox-runc"
  ensure_needrestart_sysbox_guard
  if [[ -z "${ACCESS_TOKEN:-}" ]]; then
    echo "提示：仅配置了 RUNNER_TOKEN（约 1 小时过期），容器自愈重启后将无法重新注册；建议改用 ACCESS_TOKEN。" >&2
  fi
else
  START_DOCKER_SERVICE="false"
  RUNNER_RUNTIME=$(docker info --format '{{.DefaultRuntime}}' 2>/dev/null || echo "runc")
  [[ -n "${RUNNER_RUNTIME}" ]] || RUNNER_RUNTIME="runc"
fi
export START_DOCKER_SERVICE RUNNER_RUNTIME

if [[ -n "${EPHEMERAL}" && -z "${ACCESS_TOKEN:-}" ]]; then
  echo "提示：已启用 EPHEMERAL 模式但未配置 ACCESS_TOKEN，首个任务结束重启后可能因 RUNNER_TOKEN 过期而注册失败。" >&2
fi

sync_mounted_files

# Compose 项目名仅允许小写字母、数字、下划线和短横线。
COMPOSE_PROJECT_NAME="gh-$(printf '%s' "${RUNNER_NAME_PREFIX}" | tr '[:upper:].' '[:lower:]-')"
COMPOSE_FILE="${SETUP_CURRENT_DIR}/docker-compose.yml"

echo "使用 Compose 项目 ${COMPOSE_PROJECT_NAME} 启动 ${RUNNER_COUNT} 个 runner（runtime=${RUNNER_RUNTIME}）..."
docker compose --env-file /dev/null -p "${COMPOSE_PROJECT_NAME}" -f "${COMPOSE_FILE}" up -d --remove-orphans

echo "已部署 Compose 项目 ${COMPOSE_PROJECT_NAME}（前缀：${RUNNER_NAME_PREFIX}，副本数：${RUNNER_COUNT}）"
docker compose --env-file /dev/null -p "${COMPOSE_PROJECT_NAME}" -f "${COMPOSE_FILE}" ps
