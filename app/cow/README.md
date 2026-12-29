# cow

复用 [common/init.sh](../common/init.sh)，通过交互式 `setup.sh` 在单盘 ext4 宿主机上为指定目录配置独立的 **XFS（`reflink=1,crc=1`）Loopback 虚拟磁盘挂载点**，使目标目录内原生支持秒级、零增量空间的 `cp --reflink=always` 写时复制（CoW）。

## 目录布局

虚拟磁盘镜像（`.img`）默认统一存放在 `containers/${APP_NAME}/`（与目标挂载目录平级隔离，互不包含）：

```text
containers/
├── cow/                   # 镜像存放目录（由 APP_NAME 决定，默认 cow）
│   └── mysql_slave.img    # 虚拟磁盘镜像本体
└── mysql_slave/           # 目标挂载目录（XFS reflink=1）
    ├── conf/
    ├── data/
    └── snapshots/         # 同分区 CoW 快照目录
```

## 用法

```bash
cd app/cow
cp .env.example .env      # 创建默认配置（作为交互默认值）
sudo bash setup.sh        # 交互确认目标目录与大小（回车沿用 .env 默认值）
sudo bash setup.sh env_pg # 使用自定义配置（文件内需显式配置 APP_NAME）
```

## 特性

- **复用 `init.sh`**：遵循与其他模板一致的 `.env` / 多 env 与 `APP_NAME` 规范。
- **自动安装依赖**：缺失 `xfsprogs` 时提示并自动安装。
- **自动算可用空间**：按 `containers/${APP_NAME}` 所在分区实时计算总空间、剩余空间及扣除预留后的最大可分配空间。
- **兼容空目录与已有数据**：
  - 空目录（先建盘再配主从）：直接格式化挂载。
  - 已有数据（如已配好主从的 `mysql_slave`）：先 `docker stop -t 60 mysql_slave`，脚本自动临时挂载 `cp -a` 迁入并保留 `.ext4.bak.*` 备份，启动验证正常后删除备份即可。
- **持久化与冒烟校验**：自动写入 `/etc/fstab`、`mount -a` 并做一次 `cp --reflink=always` 验证。

## 常用 CoW 克隆示例（`mysql_slave`）

```bash
SNAP_DIR="/data/dockerfast/containers/mysql_slave/snapshots/dryrun_$(date +%s)"

docker stop -t 60 mysql_slave
cp -a --reflink=always /data/dockerfast/containers/mysql_slave/data "${SNAP_DIR}"
docker start mysql_slave

rm -f "${SNAP_DIR}/auto.cnf"
docker run -d --name mysql_cow_dryrun \
  --network local_network \
  -v "${SNAP_DIR}:/var/lib/mysql" \
  -v /data/dockerfast/containers/mysql_slave/conf:/etc/mysql/conf.d:ro \
  mysql:8.0.30 \
  --skip-replica-start --read-only=0 --super-read-only=0 --server-id=9999

# 预演结束后清理
docker rm -f mysql_cow_dryrun && rm -rf "${SNAP_DIR}"
```
