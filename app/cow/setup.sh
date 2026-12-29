#!/usr/bin/env bash
set -e

# 允许用 sh setup.sh 调用。
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -o pipefail

[[ "${EUID}" -eq 0 ]] || { echo "需要 root 权限，请使用 root 或 sudo bash setup.sh 运行。" >&2; exit 1; }

source "$(dirname "${BASH_SOURCE[0]}")/../common/init.sh"
app_init "${BASH_SOURCE[0]}" "${1:-}"

COW_TARGET_DIR=${COW_TARGET_DIR:-}
COW_SIZE=${COW_SIZE:-20G}
COW_RESERVE_GB=${COW_RESERVE_GB:-5}
[[ "${COW_RESERVE_GB}" =~ ^[0-9]+$ ]] || { echo "COW_RESERVE_GB 必须为非负整数（GB）。" >&2; exit 1; }

# 检查并按需安装 xfsprogs 与 XFS 内核模块。
ensure_xfs() {
  if ! command -v mkfs.xfs >/dev/null 2>&1 || ! command -v xfs_info >/dev/null 2>&1; then
    local ans=""
    read -r -p "未检测到 xfsprogs，是否立即自动安装？[Y/n]: " ans
    [[ -z "${ans}" || "${ans}" =~ ^[Yy]$ ]] || { echo "请先手动安装 xfsprogs。" >&2; exit 1; }
    if command -v apt-get >/dev/null 2>&1; then apt-get update && apt-get install -y xfsprogs
    elif command -v dnf >/dev/null 2>&1; then dnf install -y xfsprogs
    elif command -v yum >/dev/null 2>&1; then yum install -y xfsprogs
    elif command -v apk >/dev/null 2>&1; then apk add --no-cache xfsprogs
    else echo "无法识别包管理器，请手动安装 xfsprogs。" >&2; exit 1; fi
  fi
  grep -qw xfs /proc/filesystems 2>/dev/null || modprobe xfs 2>/dev/null || true
  grep -qw xfs /proc/filesystems 2>/dev/null || { echo "当前内核不支持 XFS。" >&2; exit 1; }
}

parse_size_mb() {
  if [[ "$1" =~ ^([1-9][0-9]*)$ ]]; then echo $((BASH_REMATCH[1] * 1024))
  elif [[ "$1" =~ ^([1-9][0-9]*)([Gg])$ ]]; then echo $((BASH_REMATCH[1] * 1024))
  elif [[ "$1" =~ ^([1-9][0-9]*)([Mm])$ ]]; then echo "${BASH_REMATCH[1]}"
  else return 1; fi
}

fmt_mb() {
  if (( $1 >= 1024 && $1 % 1024 == 0 )); then echo "$(($1 / 1024))G"
  elif (( $1 >= 1024 )); then awk -v m="$1" 'BEGIN { printf "%.1fG", m / 1024 }'
  else echo "${1}M"; fi
}

prompt_val() {
  local var=$1 label=$2 def=$3 val hint="无默认值"
  [[ -n "${def}" ]] && hint="默认：${def}"
  while true; do
    printf '%s [%s]: ' "${label}" "${hint}" >&2
    IFS= read -r val || { printf '\n已取消。\n' >&2; exit 1; }
    val=${val:-${def}}
    [[ -n "${val}" ]] && { printf -v "${var}" '%s' "${val}"; return; }
    echo "此项必填，请重新输入。" >&2
  done
}

check_not_busy() {
  local target=$1 busy=() cid cname msrc
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    while IFS= read -r cid; do
      [[ -n "${cid}" ]] || continue
      cname=$(docker inspect --format '{{.Name}}' "${cid}" 2>/dev/null | sed 's#^/##')
      while IFS= read -r msrc; do
        msrc=${msrc%/}
        if [[ "${msrc}" == "${target}" || "${msrc}" == "${target}/"* ]]; then
          busy+=("${cname}"); break
        fi
      done < <(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "${cid}" 2>/dev/null || true)
    done < <(docker ps -q 2>/dev/null || true)
  fi
  if (( ${#busy[@]} > 0 )); then
    echo "以下运行中的容器正在占用 ${target}：${busy[*]}" >&2
    echo "请先停止容器（如：docker stop -t 60 ${busy[*]}）后再重跑。" >&2
    exit 1
  fi
}

main() {
  ensure_xfs

  # 1. 输入目标挂载目录（回车使用 .env 默认值）
  while true; do
    prompt_val COW_TARGET_DIR "目标挂载目录" "${COW_TARGET_DIR}"
    while [[ "${COW_TARGET_DIR}" != "/" && "${COW_TARGET_DIR}" == */ ]]; do COW_TARGET_DIR=${COW_TARGET_DIR%/}; done
    if [[ "${COW_TARGET_DIR}" != /* || "${COW_TARGET_DIR}" =~ [[:space:]] || "${COW_TARGET_DIR}" == *"/.."* ]]; then
      echo "请输入合法绝对路径（不含空格或 ..）。" >&2; COW_TARGET_DIR=""; continue
    fi
    case "${COW_TARGET_DIR}" in
      /|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var|/data|/data/dockerfast|/data/dockerfast/app|/data/dockerfast/containers)
        echo "禁止对系统或根级目录挂载：${COW_TARGET_DIR}" >&2; COW_TARGET_DIR=""; continue ;;
    esac
    if [[ "${COW_TARGET_DIR}" == "${CONTAINERS_APP_DIR}" || "${COW_TARGET_DIR}" == "${CONTAINERS_APP_DIR}/"* || "${CONTAINERS_APP_DIR}" == "${COW_TARGET_DIR}/"* ]]; then
      echo "目标目录不能与镜像目录（${CONTAINERS_APP_DIR}）相同或互相包含。" >&2; COW_TARGET_DIR=""; continue
    fi
    if [[ -L "${COW_TARGET_DIR}" || ( -e "${COW_TARGET_DIR}" && ! -d "${COW_TARGET_DIR}" ) ]]; then
      echo "目标路径不是普通目录：${COW_TARGET_DIR}" >&2; COW_TARGET_DIR=""; continue
    fi
    if mountpoint -q "${COW_TARGET_DIR}" 2>/dev/null; then
      if [[ "$(findmnt -n -o FSTYPE --target "${COW_TARGET_DIR}" 2>/dev/null)" == "xfs" ]] && xfs_info "${COW_TARGET_DIR}" 2>/dev/null | grep -q 'reflink=1'; then
        echo "${COW_TARGET_DIR} 已是支持 CoW（reflink=1）的 XFS 挂载点，无需重复配置。"
        df -Th "${COW_TARGET_DIR}"
        exit 0
      fi
      echo "${COW_TARGET_DIR} 当前已是其他挂载点，请先手动处理。" >&2; exit 1
    fi
    break
  done

  local image_file="${CONTAINERS_APP_DIR}/${COW_IMAGE_NAME:-$(basename "${COW_TARGET_DIR}").img}"
  [[ ! -e "${image_file}" ]] || { echo "镜像文件已存在：${image_file}，为防覆盖已中止。" >&2; exit 1; }
  if awk -v t="${COW_TARGET_DIR}" -v i="${image_file}" '!/^[[:space:]]*#/ && NF>=2 && ($2==t || $1==i){f=1} END{exit !f}' /etc/fstab 2>/dev/null; then
    echo "/etc/fstab 中已存在 ${COW_TARGET_DIR} 或 ${image_file}，请先检查。" >&2; exit 1
  fi
  check_not_busy "${COW_TARGET_DIR}"

  # 2. 计算镜像所在分区可用空间与现有数据体积，交互确认大小
  local total_mb avail_mb max_mb min_mb=300 has_data=false data_mb=0
  total_mb=$(df -BM --output=size "${CONTAINERS_APP_DIR}" | tail -n 1 | tr -dc '0-9')
  avail_mb=$(df -BM --output=avail "${CONTAINERS_APP_DIR}" | tail -n 1 | tr -dc '0-9')
  max_mb=$((avail_mb - COW_RESERVE_GB * 1024))
  (( max_mb >= 300 )) || { echo "扣除预留 ${COW_RESERVE_GB}G 后可用空间不足 300M（当前可用 $(fmt_mb "${avail_mb}")）。" >&2; exit 1; }

  if [[ -d "${COW_TARGET_DIR}" && -n "$(ls -A "${COW_TARGET_DIR}" 2>/dev/null)" ]]; then
    has_data=true
    data_mb=$(du -sm "${COW_TARGET_DIR}" | awk '{print $1}')
    local need_mb=$((data_mb * 13 / 10 + 256))
    (( need_mb > min_mb )) && min_mb=${need_mb}
  fi
  (( min_mb <= max_mb )) || { echo "现有数据约 $(fmt_mb "${data_mb}")，至少需 $(fmt_mb "${min_mb}")，超过最大可用 $(fmt_mb "${max_mb}")。" >&2; exit 1; }

  echo "磁盘空间：总计 $(fmt_mb "${total_mb}") | 可用 $(fmt_mb "${avail_mb}") | 预留 ${COW_RESERVE_GB}G | 最大可分配 $(fmt_mb "${max_mb}")"
  [[ "${has_data}" == true ]] && echo "目录现状：已有数据约 $(fmt_mb "${data_mb}")（将自动迁入 XFS 并保留 .ext4.bak 备份，最小需 $(fmt_mb "${min_mb}")）"

  local size_mb=""
  while true; do
    prompt_val COW_SIZE "分配大小（最大 $(fmt_mb "${max_mb}")，如 20G）" "${COW_SIZE}"
    size_mb=$(parse_size_mb "${COW_SIZE}") || { echo "格式不合法，示例：20G / 512M / 20。" >&2; COW_SIZE=""; continue; }
    (( size_mb >= min_mb )) || { echo "不能小于 $(fmt_mb "${min_mb}")。" >&2; COW_SIZE=""; continue; }
    (( size_mb <= max_mb )) || { echo "不能大于最大可用 $(fmt_mb "${max_mb}")。" >&2; COW_SIZE=""; continue; }
    break
  done

  # 3. 确认并执行
  local backup_dir="" confirm=""
  [[ "${has_data}" == true ]] && backup_dir="${COW_TARGET_DIR}.ext4.bak.$(date +%Y%m%d%H%M%S)"
  printf '\n目标目录：%s\n镜像文件：%s\n分配大小：%s\n旧数据  ：%s\n' \
    "${COW_TARGET_DIR}" "${image_file}" "$(fmt_mb "${size_mb}")" \
    "${backup_dir:+自动迁入 XFS，原目录备份至 ${backup_dir}}${backup_dir:-空目录直接挂载}"
  read -r -p "确认执行？[y/N]: " confirm
  [[ "${confirm}" =~ ^[Yy]$ ]] || { echo "已取消。"; exit 0; }

  local tmp_mnt="" switched=false
  cleanup() {
    local rc=$?; trap - ERR INT TERM
    [[ -n "${tmp_mnt}" ]] && { mountpoint -q "${tmp_mnt}" 2>/dev/null && umount "${tmp_mnt}" || true; rmdir "${tmp_mnt}" 2>/dev/null || true; }
    [[ "${switched}" == false && -f "${image_file}" ]] && rm -f "${image_file}" || true
    exit "${rc}"
  }
  trap cleanup ERR INT TERM

  echo "[1/5] 创建并格式化 $(fmt_mb "${size_mb}") XFS 镜像（reflink=1,crc=1）..."
  fallocate -l "${size_mb}M" "${image_file}" 2>/dev/null || dd if=/dev/zero of="${image_file}" bs=1M count="${size_mb}" status=progress
  mkfs.xfs -m reflink=1,crc=1 "${image_file}" >/dev/null

  if [[ "${has_data}" == true ]]; then
    echo "[2/5] 临时挂载并迁入现有数据..."
    tmp_mnt=$(mktemp -d /mnt/cow-migrate.XXXXXX)
    mount -o loop "${image_file}" "${tmp_mnt}"
    cp -a "${COW_TARGET_DIR}/." "${tmp_mnt}/"
    sync
    umount "${tmp_mnt}" && rmdir "${tmp_mnt}" && tmp_mnt=""

    echo "[3/5] 备份原目录至 ${backup_dir} 并正式挂载..."
    mv "${COW_TARGET_DIR}" "${backup_dir}"
    switched=true
    mkdir -p "${COW_TARGET_DIR}"
    mount -o loop "${image_file}" "${COW_TARGET_DIR}"
  else
    echo "[2/5] 创建并挂载目标目录..."
    mkdir -p "${COW_TARGET_DIR}"
    switched=true
    mount -o loop "${image_file}" "${COW_TARGET_DIR}"
    echo "[3/5] 校验 XFS reflink=1..."
  fi
  xfs_info "${COW_TARGET_DIR}" | grep -q 'reflink=1' || { echo "XFS reflink=1 校验失败。" >&2; exit 1; }

  echo "[4/5] 写入 /etc/fstab 并验证挂载..."
  printf '%s %s xfs loop,defaults 0 0\n' "${image_file}" "${COW_TARGET_DIR}" >> /etc/fstab
  command -v systemctl >/dev/null 2>&1 && systemctl daemon-reload >/dev/null 2>&1 || true
  mount -a

  echo "[5/5] 创建 snapshots 目录并做 reflink 冒烟测试..."
  mkdir -p "${COW_TARGET_DIR}/snapshots"
  local t_src="${COW_TARGET_DIR}/snapshots/.cow_test_src_$$" t_dst="${COW_TARGET_DIR}/snapshots/.cow_test_dst_$$"
  dd if=/dev/urandom of="${t_src}" bs=1M count=4 status=none
  cp --reflink=always "${t_src}" "${t_dst}"
  rm -f "${t_src}" "${t_dst}"
  trap - ERR INT TERM

  echo -e "\nXFS CoW 配置完成！"
  df -Th "${COW_TARGET_DIR}"
  xfs_info "${COW_TARGET_DIR}" | grep reflink || true
  if [[ -n "${backup_dir}" ]]; then
    echo -e "\n提示：请启动容器验证正常后，删除旧备份释放空间：rm -rf ${backup_dir}"
  fi
}

main "$@"
