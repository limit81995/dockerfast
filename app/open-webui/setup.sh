#!/usr/bin/env bash
set -e

if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

# 引用公共初始化函数，并将当前 setup.sh 的位置与可选配置文件名传给它。
source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"
#-------------------------------------------

app_compose down --remove-orphans && app_compose up -d
