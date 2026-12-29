#!/usr/bin/env bash
set -e

# 允许用 sh setup.sh 调用。
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -o pipefail

SETUP_CURRENT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
APP_ENV_NAME=${1:-.env}
APP_ENV_FILE="${SETUP_CURRENT_DIR}/${APP_ENV_NAME}"

if [[ "${APP_ENV_NAME}" == *"/"* || "${APP_ENV_NAME}" == ".." || "${APP_ENV_NAME}" == "." ]]; then
  echo "配置文件名不合法：${APP_ENV_NAME}（只允许 app/cow/ 下的文件名，例如 .env 或 env_slave）。" >&2
  exit 1
fi

load_env_file() {
  local env_file=$1
  local tmp_env rc=0
  tmp_env=$(mktemp)
  tr -d '\r' < "${env_file}" > "${tmp_env}"
  set -a
  # shellcheck disable=SC1090
  source "${tmp_env}" || rc=$?
  set +a
  rm -f "${tmp_env}"
  if [[ "${rc}" -ne 0 ]]; then
    exit "${rc}"
  fi
}

if [[ -f "${APP_ENV_FILE}" ]]; then
  load_env_file "${APP_ENV_FILE}"
  echo "[cow] 已加载默认配置：app/cow/${APP_ENV_NAME}"
elif [[ "${APP_ENV_NAME}" == ".env" ]]; then
  echo "[cow] 未找到 app/cow/.env，将使用内置默认值进入交互配置（可先 cp .env.example .env）。"
else
  echo "缺少指定配置文件：app/cow/${APP_ENV_NAME}" >&2
  exit 1
fi

COW_TARGET_DIR=${COW_TARGET_DIR:-}
COW_IMAGE_DIR=${COW_IMAGE_DIR:-/data/xfs-images}
COW_IMAGE_NAME=${COW_IMAGE_NAME:-}
COW_SIZE=${COW_SIZE:-20G}
COW_RESERVE_GB=${COW_RESERVE_GB:-5}
COW_CREATE_SNAPSHOTS_DIR=${COW_CREATE_SNAPSHOTS_DIR:-true}

if [[ ! "${COW_RESERVE_GB}" =~ ^[0-9]+$ ]]; then
  echo "COW_RESERVE_GB=${COW_RESERVE_GB} 不合法，必须为非负整数（单位 GB）。" >&2
  exit 1
fi

# 检查 root 权限（可通过 COW_DRY_CHECK_ONLY=1 跳过执行阶段，仅用于本地测试）。
ensure_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "挂载 XFS 镜像与写入 /etc/fstab 需要 root 权限，请使用 root 或 sudo bash setup.sh 运行。" >&2
    exit 1
  fi
}

ensure_xfs_support() {
  if ! command -v mkfs.xfs >/dev/null 2>&1 || ! command -v xfs_info >/dev/null 2>&1; then
    echo "未检测到 xfsprogs（mkfs.xfs / xfs_info）。"
    local install_ans=""
    read -r -p "是否立即自动安装 xfsprogs？[Y/n]: " install_ans
    if [[ -n "${install_ans}" && ! "${install_ans}" =~ ^[Yy]$ ]]; then
      echo "已取消：请先手动安装 xfsprogs 后再运行本脚本。" >&2
      exit 1
    fi
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update && apt-get install -y xfsprogs
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y xfsprogs
    elif command -v yum >/dev/null 2>&1; then
      yum install -y xfsprogs
    elif command -v apk >/dev/null 2>&1; then
      apk add --no-cache xfsprogs
    else
      echo "未能识别包管理器，请手动安装 xfsprogs 后重试。" >&2
      exit 1
    fi
  fi

  if ! grep -qw xfs /proc/filesystems 2>/dev/null; then
    if command -v modprobe >/dev/null 2>&1; then
      modprobe xfs 2>/dev/null || true
    fi
    if ! grep -qw xfs /proc/filesystems 2>/dev/null; then
      echo "当前系统内核不支持 XFS 文件系统，无法配置 XFS CoW。" >&2
      exit 1
    fi
  fi
}

normalize_path() {
  local p=$1
  while [[ "${p}" != "/" && "${p}" == */ ]]; do
    p=${p%/}
  done
  printf '%s' "${p}"
}

validate_abs_path() {
  local p=$1
  [[ "${p}" == /* ]] || return 1
  [[ ! "${p}" =~ [[:space:]] ]] || return 1
  [[ "${p}" != *"/../"* && "${p}" != *"/.." && "${p}" != *"/./"* && "${p}" != *"/." ]] || return 1
  return 0
}

is_dangerous_target_dir() {
  local p=$1
  case "${p}" in
    /|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var|/data|/data/dockerfast|/data/dockerfast/app|/data/dockerfast/containers)
      return 0
      ;;
  esac
  return 1
}

nearest_existing_dir() {
  local p=$1
  while [[ ! -d "${p}" && "${p}" != "/" ]]; do
    p=$(dirname "${p}")
  done
  printf '%s' "${p}"
}

# 解析容量字符串为 MiB（支持 20G / 20g / 20 / 512M / 512m）。
parse_size_to_mb() {
  local raw=$1 num unit
  if [[ "${raw}" =~ ^([1-9][0-9]*)$ ]]; then
    echo $((BASH_REMATCH[1] * 1024))
    return 0
  elif [[ "${raw}" =~ ^([1-9][0-9]*)([GgMm])$ ]]; then
    num=${BASH_REMATCH[1]}
    unit=${BASH_REMATCH[2]}
    case "${unit}" in
      G|g) echo $((num * 1024)) ;;
      M|m) echo "${num}" ;;
    esac
    return 0
  fi
  return 1
}

format_mb_human() {
  local mb=$1
  if (( mb >= 1024 && mb % 1024 == 0 )); then
    echo "$((mb / 1024))G"
  elif (( mb >= 1024 )); then
    awk -v m="${mb}" 'BEGIN { printf "%.1fG", m / 1024 }'
  else
    echo "${mb}M"
  fi
}

# 交互读取配置（直接回车沿用 .env 默认值）。
prompt_value() {
  local var_name=$1 label=$2 default_value=$3 required=${4:-true}
  local hint value
  while true; do
    if [[ -n "${default_value}" ]]; then
      hint="默认：${default_value}"
    else
      hint="无默认值"
    fi
    printf '%s (%s) [%s]: ' "${label}" "${var_name}" "${hint}" >&2
    if ! IFS= read -r value; then
      printf '\n未读取到输入，已取消配置。\n' >&2
      exit 1
    fi
    value=${value:-${default_value}}
    if [[ "${required}" == true && -z "${value}" ]]; then
      echo "此项必填，请重新输入。" >&2
      continue
    fi
    printf -v "${var_name}" '%s' "${value}"
    break
  done
}

# 检查目标目录是否正被运行中的 Docker 容器或宿主机进程占用。
check_target_not_busy() {
  local target=$1
  local busy_containers=() cid cname msrc

  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    while IFS= read -r cid; do
      [[ -n "${cid}" ]] || continue
      cname=$(docker inspect --format '{{.Name}}' "${cid}" 2>/dev/null | sed 's#^/##')
      while IFS= read -r msrc; do
        [[ -n "${msrc}" ]] || continue
        msrc=$(normalize_path "${msrc}")
        if [[ "${msrc}" == "${target}" || "${msrc}" == "${target}/"* ]]; then
          busy_containers+=("${cname}")
          break
        fi
      done < <(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "${cid}" 2>/dev/null || true)
    done < <(docker ps -q 2>/dev/null || true)
  fi

  if (( ${#busy_containers[@]} > 0 )); then
    echo "检测到以下运行中的容器正在使用 ${target}：${busy_containers[*]}" >&2
    echo "请先优雅停止容器（例如：docker stop -t 60 ${busy_containers[*]}），再重新执行本脚本。" >&2
    exit 1
  fi

  if [[ -d "${target}" ]] && command -v lsof >/dev/null 2>&1; then
    local open_procs
    open_procs=$(lsof +D "${target}" 2>/dev/null | head -n 10 || true)
    if [[ -n "${open_procs}" ]]; then
      echo "检测到仍有进程占用 ${target}，请先停止相关进程后再执行：" >&2
      printf '%s\n' "${open_procs}" >&2
      exit 1
    fi
  fi
}

main() {
  ensure_root
  ensure_xfs_support

  echo "请逐项确认 XFS CoW 配置；直接回车使用 .env 默认值。"

  # 1. 目标挂载目录
  while true; do
    prompt_value COW_TARGET_DIR "目标挂载目录" "${COW_TARGET_DIR}" true
    COW_TARGET_DIR=$(normalize_path "${COW_TARGET_DIR}")
    if ! validate_abs_path "${COW_TARGET_DIR}"; then
      echo "请输入合法的绝对路径，且不要包含空格或 ..（例如 /data/dockerfast/containers/mysql_slave）。" >&2
      COW_TARGET_DIR=""
      continue
    fi
    if is_dangerous_target_dir "${COW_TARGET_DIR}"; then
      echo "出于安全考虑，禁止对系统或根级目录执行挂载：${COW_TARGET_DIR}" >&2
      COW_TARGET_DIR=""
      continue
    fi
    if [[ -L "${COW_TARGET_DIR}" ]]; then
      echo "目标路径是软链接，不支持直接覆盖挂载：${COW_TARGET_DIR}" >&2
      COW_TARGET_DIR=""
      continue
    fi
    if [[ -e "${COW_TARGET_DIR}" && ! -d "${COW_TARGET_DIR}" ]]; then
      echo "目标路径已存在但不是目录：${COW_TARGET_DIR}" >&2
      COW_TARGET_DIR=""
      continue
    fi
    if mountpoint -q "${COW_TARGET_DIR}" 2>/dev/null; then
      local cur_fstype
      cur_fstype=$(findmnt -n -o FSTYPE --target "${COW_TARGET_DIR}" 2>/dev/null || true)
      if [[ "${cur_fstype}" == "xfs" ]] && xfs_info "${COW_TARGET_DIR}" 2>/dev/null | grep -q 'reflink=1'; then
        echo "${COW_TARGET_DIR} 已经是支持 CoW（reflink=1）的 XFS 挂载点，无需重复初始化。"
        df -Th "${COW_TARGET_DIR}"
        exit 0
      fi
      echo "${COW_TARGET_DIR} 当前已是挂载点（fstype=${cur_fstype:-unknown}），请先手动处理避免叠挂。" >&2
      exit 1
    fi
    break
  done

  # 2. 虚拟磁盘镜像存放目录
  while true; do
    prompt_value COW_IMAGE_DIR "虚拟磁盘镜像存放目录" "${COW_IMAGE_DIR}" true
    COW_IMAGE_DIR=$(normalize_path "${COW_IMAGE_DIR}")
    if ! validate_abs_path "${COW_IMAGE_DIR}"; then
      echo "请输入合法的绝对路径，且不要包含空格或 ..（例如 /data/xfs-images）。" >&2
      COW_IMAGE_DIR="/data/xfs-images"
      continue
    fi
    if [[ "${COW_IMAGE_DIR}" == "${COW_TARGET_DIR}" || "${COW_IMAGE_DIR}" == "${COW_TARGET_DIR}/"* || "${COW_TARGET_DIR}" == "${COW_IMAGE_DIR}/"* ]]; then
      echo "镜像存放目录与目标挂载目录不能相同或互相包含。" >&2
      COW_IMAGE_DIR="/data/xfs-images"
      continue
    fi
    break
  done

  # 3. 镜像文件名
  local default_img_name image_file
  default_img_name=${COW_IMAGE_NAME:-"$(basename "${COW_TARGET_DIR}").img"}
  while true; do
    prompt_value COW_IMAGE_NAME "虚拟磁盘镜像文件名" "${default_img_name}" true
    if [[ "${COW_IMAGE_NAME}" == *"/"* || "${COW_IMAGE_NAME}" =~ [[:space:]] || "${COW_IMAGE_NAME}" == "." || "${COW_IMAGE_NAME}" == ".." ]]; then
      echo "镜像文件名不能包含路径分隔符或空格。" >&2
      COW_IMAGE_NAME=""
      continue
    fi
    image_file="${COW_IMAGE_DIR}/${COW_IMAGE_NAME}"
    if [[ -e "${image_file}" ]]; then
      echo "镜像文件已存在：${image_file}（为防覆盖已有数据，请更换文件名或先手动清理）。" >&2
      COW_IMAGE_NAME=""
      default_img_name=""
      continue
    fi
    break
  done

  # 检查 /etc/fstab 冲突与目录占用
  if awk -v tgt="${COW_TARGET_DIR}" -v img="${image_file}" '!/^[[:space:]]*#/ && NF >= 2 && ($2 == tgt || $1 == img) { found=1 } END { exit !found }' /etc/fstab 2>/dev/null; then
    echo "/etc/fstab 中已存在 ${COW_TARGET_DIR} 或 ${image_file} 的配置，请先检查 /etc/fstab 避免重复条目。" >&2
    exit 1
  fi
  check_target_not_busy "${COW_TARGET_DIR}"

  # 4. 实时计算宿主机最大可用空间与现有数据体积
  local probe_dir total_mb avail_mb reserve_mb max_alloc_mb
  probe_dir=$(nearest_existing_dir "${COW_IMAGE_DIR}")
  total_mb=$(df -BM --output=size "${probe_dir}" | tail -n 1 | tr -dc '0-9')
  avail_mb=$(df -BM --output=avail "${probe_dir}" | tail -n 1 | tr -dc '0-9')
  reserve_mb=$((COW_RESERVE_GB * 1024))
  max_alloc_mb=$((avail_mb - reserve_mb))

  if (( max_alloc_mb < 300 )); then
    echo "宿主机分区（${probe_dir}）当前可用 $(format_mb_human "${avail_mb}")，扣除预留安全空间 ${COW_RESERVE_GB}G 后不足 300M，无法创建 XFS 镜像。" >&2
    exit 1
  fi

  local has_existing_data=false existing_mb=0 min_alloc_mb=300
  if [[ -d "${COW_TARGET_DIR}" ]] && [[ -n "$(ls -A "${COW_TARGET_DIR}" 2>/dev/null)" ]]; then
    has_existing_data=true
    existing_mb=$(du -sm "${COW_TARGET_DIR}" | awk '{print $1}')
    # 留出至少 30% + 256M 给 XFS 元数据及 CoW 差分写入。
    local needed_mb=$((existing_mb * 13 / 10 + 256))
    if (( needed_mb > min_alloc_mb )); then
      min_alloc_mb=${needed_mb}
    fi
  fi

  if (( min_alloc_mb > max_alloc_mb )); then
    echo "目标目录现有数据约 $(format_mb_human "${existing_mb}")，至少需要 $(format_mb_human "${min_alloc_mb}")，超过当前最大可分配空间 $(format_mb_human "${max_alloc_mb}")。" >&2
    exit 1
  fi

  echo ""
  echo "磁盘空间检测（镜像所在分区 ${probe_dir}）："
  echo "  分区总容量：$(format_mb_human "${total_mb}") | 当前可用：$(format_mb_human "${avail_mb}") | 安全预留：${COW_RESERVE_GB}G | 最大可分配：$(format_mb_human "${max_alloc_mb}")"
  if [[ "${has_existing_data}" == true ]]; then
    echo "  目标目录现状：非空（约 $(format_mb_human "${existing_mb}")），将自动迁移至 XFS 并保留 .ext4.bak 备份，最小需分配：$(format_mb_human "${min_alloc_mb}")"
  else
    echo "  目标目录现状：空目录/新建目录，将直接创建并挂载 XFS"
  fi
  echo ""

  # 5. 输入分配大小
  local size_mb=""
  while true; do
    prompt_value COW_SIZE "分配空间大小（如 20G，最大可用 $(format_mb_human "${max_alloc_mb}")）" "${COW_SIZE}" true
    if ! size_mb=$(parse_size_to_mb "${COW_SIZE}"); then
      echo "大小格式不合法：${COW_SIZE}（示例：20G、512M 或纯数字 20 表示 20G）。" >&2
      COW_SIZE=""
      continue
    fi
    if (( size_mb < min_alloc_mb )); then
      echo "分配大小 $(format_mb_human "${size_mb}") 小于最小要求 $(format_mb_human "${min_alloc_mb}")，请调大。" >&2
      COW_SIZE=""
      continue
    fi
    if (( size_mb > max_alloc_mb )); then
      echo "分配大小 $(format_mb_human "${size_mb}") 超过最大可分配空间 $(format_mb_human "${max_alloc_mb}")（已为宿主机预留 ${COW_RESERVE_GB}G），请调小。" >&2
      COW_SIZE=""
      continue
    fi
    break
  done

  # 6. 执行前最终确认
  local backup_dir=""
  if [[ "${has_existing_data}" == true ]]; then
    backup_dir="${COW_TARGET_DIR}.ext4.bak.$(date +%Y%m%d%H%M%S)"
  fi

  echo ""
  echo "================ 执行确认 ================"
  echo "  目标挂载目录：${COW_TARGET_DIR}"
  echo "  XFS 镜像路径：${image_file}"
  echo "  分配空间大小：$(format_mb_human "${size_mb}")（${size_mb}M）"
  echo "  文件系统参数：xfs (-m reflink=1,crc=1)"
  echo "  写入 fstab  ：是（开机自动挂载）"
  echo "  创建快照目录：${COW_CREATE_SNAPSHOTS_DIR}（${COW_TARGET_DIR}/snapshots）"
  if [[ "${has_existing_data}" == true ]]; then
    echo "  旧数据处理  ：临时挂载 XFS 后 cp -a 完整迁入，原目录改名备份至 ${backup_dir}"
  else
    echo "  旧数据处理  ：目录为空，直接挂载"
  fi
  echo "=========================================="
  local confirm=""
  read -r -p "确认开始执行？[y/N]: " confirm
  if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
    echo "已取消操作，未做任何修改。"
    exit 0
  fi

  # 失败或中断时自动清理临时状态（仅在尚未切换正式目录前清理新镜像，绝不触碰原数据）。
  local tmp_mnt="" created_img=false switched_target=false
  cleanup_on_err() {
    local code=$?
    trap - ERR INT TERM
    if [[ -n "${tmp_mnt}" ]]; then
      mountpoint -q "${tmp_mnt}" 2>/dev/null && umount "${tmp_mnt}" || true
      rmdir "${tmp_mnt}" 2>/dev/null || true
    fi
    if [[ "${switched_target}" == false && "${created_img}" == true && -f "${image_file}" ]]; then
      rm -f "${image_file}" || true
    fi
    exit "${code}"
  }
  trap cleanup_on_err ERR INT TERM

  echo "[1/6] 创建 $(format_mb_human "${size_mb}") 虚拟磁盘镜像：${image_file}"
  mkdir -p "${COW_IMAGE_DIR}"
  created_img=true
  if ! fallocate -l "${size_mb}M" "${image_file}" 2>/dev/null; then
    dd if=/dev/zero of="${image_file}" bs=1M count="${size_mb}" status=progress
  fi

  echo "[2/6] 格式化为支持 CoW 的 XFS（reflink=1,crc=1）..."
  mkfs.xfs -m reflink=1,crc=1 "${image_file}" >/dev/null

  if [[ "${has_existing_data}" == true ]]; then
    echo "[3/6] 临时挂载 XFS 并完整迁入原目录数据（保留权限与属主）..."
    tmp_mnt=$(mktemp -d /mnt/cow-migrate.XXXXXX)
    mount -o loop "${image_file}" "${tmp_mnt}"
    xfs_info "${tmp_mnt}" | grep -q 'reflink=1' || { echo "XFS reflink=1 校验失败。" >&2; exit 1; }
    cp -a "${COW_TARGET_DIR}/." "${tmp_mnt}/"
    sync
    umount "${tmp_mnt}"
    rmdir "${tmp_mnt}"
    tmp_mnt=""

    echo "[4/6] 备份原目录至 ${backup_dir} 并正式挂载 XFS..."
    mv "${COW_TARGET_DIR}" "${backup_dir}"
    switched_target=true
    mkdir -p "${COW_TARGET_DIR}"
    mount -o loop "${image_file}" "${COW_TARGET_DIR}"
  else
    echo "[3/6] 创建目标目录并直接挂载 XFS..."
    mkdir -p "${COW_TARGET_DIR}"
    switched_target=true
    mount -o loop "${image_file}" "${COW_TARGET_DIR}"
    echo "[4/6] 校验 XFS reflink=1 属性..."
    xfs_info "${COW_TARGET_DIR}" | grep -q 'reflink=1' || { echo "XFS reflink=1 校验失败。" >&2; exit 1; }
  fi

  echo "[5/6] 写入 /etc/fstab 持久化开机挂载..."
  printf '%s %s xfs loop,defaults 0 0\n' "${image_file}" "${COW_TARGET_DIR}" >> /etc/fstab
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  mount -a

  if [[ "${COW_CREATE_SNAPSHOTS_DIR}" == "true" ]]; then
    mkdir -p "${COW_TARGET_DIR}/snapshots"
  fi

  echo "[6/6] 执行 cp --reflink=always 冒烟验证..."
  local test_dir="${COW_TARGET_DIR}"
  [[ -d "${COW_TARGET_DIR}/snapshots" ]] && test_dir="${COW_TARGET_DIR}/snapshots"
  local test_src="${test_dir}/.cow_reflink_test_src_$$"
  local test_dst="${test_dir}/.cow_reflink_test_dst_$$"
  dd if=/dev/urandom of="${test_src}" bs=1M count=4 status=none
  cp --reflink=always "${test_src}" "${test_dst}"
  rm -f "${test_src}" "${test_dst}"

  trap - ERR INT TERM

  echo ""
  echo "XFS CoW 分区配置完成！"
  df -Th "${COW_TARGET_DIR}"
  xfs_info "${COW_TARGET_DIR}" | grep reflink || true
  if [[ -n "${backup_dir}" ]]; then
    echo ""
    echo "下一步提醒："
    echo "  1. 重新启动先前停止的容器（例如：docker start mysql_slave）并验证服务与主从正常。"
    echo "  2. 确认一切无误后，删除旧 ext4 备份以释放空间：rm -rf ${backup_dir}"
  fi
}

main "$@"
