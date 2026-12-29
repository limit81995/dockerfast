# cow

在单盘 ext4 宿主机上，通过交互式 `setup.sh` 为指定目录创建独立的 **XFS（`reflink=1,crc=1`）Loopback 虚拟磁盘挂载点**，使目录内支持秒级、零增量空间的 `cp --reflink=always` 写时复制（CoW）克隆（例如用于 MySQL 从库迁移预演）。

## 用法

```bash
cd app/cow
cp .env.example .env      # 可选：配置交互默认值（也可以不建 .env 直接交互输入）
sudo bash setup.sh        # 加载 .env 默认值并交互确认后自动安装挂载
sudo bash setup.sh env_pg # 加载自定义配置文件 app/cow/env_pg
```

## 脚本能力

- **自动安装依赖**：未检测到 `xfsprogs`（`mkfs.xfs` / `xfs_info`）时提示并自动安装。
- **自动计算最大可用空间**：根据镜像存放目录所在分区的实时剩余空间，扣除 `COW_RESERVE_GB` 安全预留空间后给出最大可分配容量，超限时自动拦截。
- **自动安全防呆**：
  - 禁止对系统根目录/高危目录操作；若目标目录已是 XFS `reflink=1` 挂载点则幂等退出。
  - 若有运行中的 Docker 容器或进程占用目标目录，会直接拦截并提示先停止容器。
- **兼容空目录与已有数据目录**：
  - **空目录**（推荐：先建盘再配服务/主从）：直接格式化并挂载到目标目录。
  - **已有数据目录**（如已配好主从的 `mysql_slave`）：先临时挂载 XFS 并 `cp -a` 完整迁入（保留属主与权限），原目录改名留作 `.ext4.bak.<时间戳>` 备份，确认服务正常后再手动删除备份。
- **持久化与自检**：自动写入 `/etc/fstab` 并通过 `mount -a` 与 `cp --reflink=always` 冒烟校验。

## 配置说明（`.env.example`）

| 变量 | 说明 | 默认值 |
| :--- | :--- | :--- |
| `COW_TARGET_DIR` | 要改造成 XFS CoW 的目标挂载目录 | `/data/dockerfast/containers/mysql_slave` |
| `COW_IMAGE_DIR` | XFS 虚拟磁盘 `.img` 存放目录 | `/data/xfs-images` |
| `COW_IMAGE_NAME` | 镜像文件名（留空时自动取 `<目标目录名>.img`） | 空 |
| `COW_SIZE` | 默认分配空间（如 `20G`、`512M`，纯数字默认 `G`） | `20G` |
| `COW_RESERVE_GB` | 为宿主机分区保留的安全剩余空间（GB） | `5` |
| `COW_CREATE_SNAPSHOTS_DIR` | 是否自动创建 `<目标目录>/snapshots` 子目录 | `true` |

## 常用 CoW 克隆验证示例（如 `mysql_slave`）

```bash
SNAP_DIR="/data/dockerfast/containers/mysql_slave/snapshots/dryrun_$(date +%s)"

# 1. 短暂停从库落盘 → 秒级 CoW 克隆 → 立刻拉起从库
docker stop -t 60 mysql_slave
cp -a --reflink=always /data/dockerfast/containers/mysql_slave/data "${SNAP_DIR}"
docker start mysql_slave

# 2. 隔离启动临时预演库（删除 auto.cnf + 禁止连主库 + 关闭只读）
rm -f "${SNAP_DIR}/auto.cnf"
docker run -d --name mysql_cow_dryrun \
  --network local_network \
  -v "${SNAP_DIR}:/var/lib/mysql" \
  -v /data/dockerfast/containers/mysql_slave/conf:/etc/mysql/conf.d:ro \
  mysql:8.0.30 \
  --skip-replica-start \
  --read-only=0 \
  --super-read-only=0 \
  --server-id=9999

# 3. 演练结束后销毁临时库与快照
docker rm -f mysql_cow_dryrun
rm -rf "${SNAP_DIR}"
```
