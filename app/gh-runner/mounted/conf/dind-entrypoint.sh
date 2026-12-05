#!/usr/bin/dumb-init /bin/bash
# shellcheck shell=bash
set -euo pipefail

if [[ $# -eq 0 ]]; then
  set -- ./bin/Runner.Listener run --startuptype service
fi

# 未启用容器内 Docker 时，直接沿用镜像原生入口脚本。
if [[ "${START_DOCKER_SERVICE:-false}" != "true" ]]; then
  exec /bin/bash /entrypoint.sh "$@"
fi

log() {
  printf '[dind-entrypoint] %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"
}

check_sysbox_procfs() {
  timeout 5 cat /proc/sys/net/ipv4/ip_forward >/dev/null 2>&1
}

check_docker() {
  timeout 10 docker info >/dev/null 2>&1
}

start_and_wait_docker() {
  if ! pgrep -x dockerd >/dev/null 2>&1; then
    rm -f /var/run/docker.pid /var/run/docker-ssd.pid
  fi
  service docker start || true

  for _ in $(seq 1 30); do
    if check_docker; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# 1. 启动前预检 sysbox-fs 挂载，避免异常状态下注册上线接单。
if ! check_sysbox_procfs; then
  log "ERROR: /proc/sys/net/ipv4/ip_forward 不可读（sysbox-fs 可能未就绪或已断连），退出等待容器重启。"
  sleep 5
  exit 1
fi

# 2. 启动容器内 Docker 并等待完全就绪，消除启动竞态。
log "正在启动容器内 Docker 服务并等待就绪..."
if ! start_and_wait_docker; then
  log "ERROR: 容器内 Docker 服务在 30 秒内未就绪，退出等待容器重启。"
  tail -n 30 /var/log/docker.log 2>/dev/null || true
  sleep 5
  exit 1
fi
log "容器内 Docker 服务已就绪。"

# 启动时清理上次异常退出遗留的孤立网络，保留镜像缓存。
docker network prune -f >/dev/null 2>&1 || true

# 3. 后台 Watchdog：监测 sysbox-fs 断连、内置 dockerd 崩溃，并在空闲时清理残留资源。
MAIN_PID=$$
(
  unset ACCESS_TOKEN RUNNER_TOKEN APP_ID APP_PRIVATE_KEY

  sleep_pid=""
  trap '[[ -n "${sleep_pid}" ]] && kill "${sleep_pid}" 2>/dev/null || true; exit 0' TERM INT

  check_interval=20
  prune_interval=3600
  elapsed_since_prune=0
  procfs_fail=0
  docker_fail=0

  trigger_container_restart() {
    local reason=$1
    local wait_worker=0
    local wait_exit=0

    log "WARN: ${reason}，准备触发容器优雅退出以自动重启恢复..."
    while pgrep -x Runner.Worker >/dev/null 2>&1 && [[ ${wait_worker} -lt 60 ]]; do
      sleep 2
      wait_worker=$((wait_worker + 2))
    done

    # 忽略自身发出的 SIGTERM，确保能执行到超时强杀兜底。
    trap '' TERM INT
    kill -TERM 1 2>/dev/null || kill -TERM "${MAIN_PID}" 2>/dev/null || true

    while kill -0 "${MAIN_PID}" 2>/dev/null && [[ ${wait_exit} -lt 25 ]]; do
      sleep 1
      wait_exit=$((wait_exit + 1))
    done

    if kill -0 "${MAIN_PID}" 2>/dev/null; then
      log "WARN: 主进程 25 秒内未退出，强制结束以触发重启。"
      kill -KILL "${MAIN_PID}" 2>/dev/null || true
    fi
    exit 0
  }

  while kill -0 "${MAIN_PID}" 2>/dev/null; do
    sleep "${check_interval}" &
    sleep_pid=$!
    wait "${sleep_pid}" || exit 0
    sleep_pid=""
    elapsed_since_prune=$((elapsed_since_prune + check_interval))

    # 检测 A：sysbox-fs FUSE 断连（容器内重拉 dockerd 无效，需重启容器重建挂载）。
    if ! check_sysbox_procfs; then
      procfs_fail=$((procfs_fail + 1))
      log "WARN: /proc/sys/net/ipv4/ip_forward 探测失败（第 ${procfs_fail}/2 次）"
      if [[ ${procfs_fail} -ge 2 ]]; then
        trigger_container_restart "检测到 sysbox-fs 挂载失效"
      fi
      continue
    fi
    procfs_fail=0

    # 检测 B：内置 dockerd 异常（先原地拉起，连续失败再重启容器）。
    if ! check_docker; then
      docker_fail=$((docker_fail + 1))
      log "WARN: 容器内 Docker 探测失败（第 ${docker_fail}/3 次），尝试原地拉起..."
      if start_and_wait_docker; then
        log "INFO: 容器内 Docker 已原地恢复。"
        docker_fail=0
        continue
      fi
      if [[ ${docker_fail} -ge 3 ]]; then
        trigger_container_restart "容器内 Docker 连续 3 次拉起失败"
      fi
      continue
    fi
    docker_fail=0

    # 定期在空闲时清理残留网络和已退出容器，保留镜像缓存。
    if [[ ${elapsed_since_prune} -ge ${prune_interval} ]]; then
      if ! pgrep -x Runner.Worker >/dev/null 2>&1; then
        timeout 30 docker network prune -f --filter "until=2h" >/dev/null 2>&1 || true
        timeout 30 docker container prune -f --filter "until=6h" >/dev/null 2>&1 || true
        elapsed_since_prune=0
      fi
    fi
  done
) &

# 已由本脚本启动并守护 Docker，仅向子进程传递 START_DOCKER_SERVICE=false 避免重复启动；
# 容器元数据（docker inspect .Config.Env）中仍保留 START_DOCKER_SERVICE=true。
exec env START_DOCKER_SERVICE=false /bin/bash /entrypoint.sh "$@"
