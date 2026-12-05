# gh-runner

通过交互式 `setup.sh` + `docker-compose.yml` 批量管理 GitHub Actions Runner，按需启用 Sysbox runtime 与容器内 DinD 自愈；零宿主机 `/var/run/docker.sock` 挂载，清理时先注销，再删除容器。

## 用法

```bash
cd app/gh-runner
cp .env.example .env       # 必须先创建 .env，其中的配置作为交互默认值
sh setup.sh                # 交互确认配置后，通过 docker compose 启动/更新该分组
sh clear.sh                # 清理 .env 中默认 RUNNER_NAME_PREFIX 对应的 runner
sh clear.sh runner-ci      # 指定前缀清理某一组 runner
```

## 交互配置与多分组管理

每次运行 `setup.sh`，初始化后都会依次提示输入 `RUNNER_COUNT`、`RUNNER_NAME_PREFIX`、`RUNNER_TOKEN`、`ACCESS_TOKEN`、`RUNNER_SCOPE`、`ORG_NAME`、`REPO_URL`、`RUNNER_GROUP`、`LABELS`、`START_DOCKER_SERVICE`、`EPHEMERAL` 和 `RUNNER_IMAGE`。

- 必须先创建 `.env`；缺少文件时初始化会提示并退出，不进入交互。
- 使用 `.env` 中的配置作为默认值，直接回车采用默认值；未配置的项没有默认值。
- 输入 `-` 清空该项；必填项清空或留空时会重新提示，可选项可以为空。
- 令牌输入隐藏，也不会显示已有令牌的内容。两种令牌至少填写一种。
- 输入结束（EOF，例如空输入行按 Ctrl+D）时取消本次创建。
- 本次输入仅用于当前运行，不写回 `.env`。

### 多分组并行（如 `ci` 与 `build`）

`setup.sh` 会根据 `RUNNER_NAME_PREFIX` 自动生成 Compose 项目名 `gh-<小写前缀>`：

- 同一台服务器可以按不同前缀分别执行 `sh setup.sh`，例如 `runner-ci`（6 个 `ci` 标签）和 `runner-build`（6 个 `build` 标签），两组互相隔离。
- 需要给某一组扩容、更新镜像或修改标签时，再次运行 `sh setup.sh` 并输入相同的 `RUNNER_NAME_PREFIX` 即可原地滚动更新，不会影响其他分组。
- 每个副本的 GitHub Runner 名称为 `${RUNNER_NAME_PREFIX}-<容器ID>`（`RANDOM_RUNNER_SUFFIX=false`），重启后沿用相同名称并 `--replace` 覆盖，不产生离线僵尸记录，也能直接用后缀对应 `docker logs <容器ID>`。

首次运行前，复制 `.env.example` 为 `.env` 并修改默认配置，例如：

```dotenv
RUNNER_COUNT=2
RUNNER_NAME_PREFIX=runner-ci
RUNNER_TOKEN=
ACCESS_TOKEN=
ORG_NAME=bwq-tech
RUNNER_SCOPE=org
REPO_URL=
RUNNER_GROUP=default
LABELS=self-hosted,linux,bwq-tech,docker,sysbox,ci
START_DOCKER_SERVICE=true
EPHEMERAL=false
RUNNER_IMAGE=myoung34/github-runner:latest
```

### 令牌说明

- `RUNNER_TOKEN`：从 GitHub 的 New runner 页面获取，有效期约 1 小时。容器自愈重启或启用 `EPHEMERAL=true` 时会重新注册，令牌过期将导致重启失败。
- `ACCESS_TOKEN`：推荐使用 Fine-grained PAT（Resource owner 选择目标组织，Organization permissions 授予 **Self-hosted runners → Read and write**）。镜像用它按需换取短期注册令牌，支持长期自动重启与自愈。
- 同时填写时镜像优先使用 `ACCESS_TOKEN`。`clear.sh` 必须使用有效的 `ACCESS_TOKEN`。

## Sysbox、内置 Docker 与自愈机制

本方案**不启用 `--privileged`，也不挂载宿主机 `/var/run/docker.sock`**，完整隔离宿主机 root 权限。

仅当 `START_DOCKER_SERVICE` 严格等于小写 `true` 时：

1. **Sysbox Runtime**：`setup.sh` 检查宿主机是否已注册 `sysbox-runc`（未安装时提示并退出，请按[官方说明](https://github.com/nestybox/sysbox/blob/master/docs/user-guide/install-package.md)安装），并以 `runtime: sysbox-runc` 启动容器。
2. **`needrestart` 自动防护**：若宿主机存在 `/etc/needrestart/conf.d` 且当前用户可写，`setup.sh` 自动幂等写入 `/etc/needrestart/conf.d/99-gh-runner-sysbox.conf`，禁止 `apt` / `unattended-upgrades` 触发 `needrestart` 误重启 `sysbox` 或 `containerd`（重启 `sysbox-fs` 会导致运行中的 Sysbox 容器 `/proc/sys` FUSE 断连）。
3. **子网池扩容（`mounted/conf/daemon.json`）**：`setup.sh` 自动将 `mounted/conf/` 同步到 `containers/gh-runner/conf/`（`mounted/data/` 同步到 `containers/gh-runner/data/`），再只读挂载 `containers/gh-runner/conf/daemon.json` 到容器 `/etc/docker/daemon.json`，将内置 Docker 地址池扩大至 512 个 `/24` 子网（`172.25.0.0/16` 与 `172.26.0.0/16`），防止任务中断残留耗尽默认约 31 个子网。
4. **容器内启动就绪与 Watchdog 自愈（`mounted/conf/dind-entrypoint.sh`）**：
   - 运行期挂载自 `containers/gh-runner/conf/dind-entrypoint.sh`，即使删除 `app/gh-runner` 源码目录也不影响已有容器运行或重启（只要保留 `containers/gh-runner/`）。
   - 启动前先验证 `/proc/sys/net/ipv4/ip_forward` 可读并等待内置 `dockerd` 完全就绪，再注册上线接单，消除高并发排队时的启动竞态。
   - 后台每 20 秒在容器内自检：
     - 内置 `dockerd` 意外退出时，优先在容器内原地拉起 `service docker start`；连续 3 次失败则优雅注销并退出容器，交由 `restart: always` 配合 `--tmpfs /run:mode=755` 重置重启。
     - 检测到 `sysbox-fs` FUSE 断连（`/proc/sys/net/ipv4/ip_forward` 连续 2 次读取失败）时，立即优雅注销并退出容器，交由 `restart: always` 重新建立挂载，防止 Runner 变僵尸继续吞任务。
   - 空闲时每小时自动清理超过 2 小时的残留网络和超过 6 小时的已退出容器，保留镜像缓存。
5. **Docker Healthcheck**：`docker ps` 可直接看到 `(healthy)` / `(unhealthy)` 状态。
6. **可选 `EPHEMERAL=true`**：默认关闭（无任务间冷启动损耗）；如需每次任务结束后彻底重置运行态，可设为 `true`（仅在搭配 `ACCESS_TOKEN` 时建议开启）。

当 `START_DOCKER_SERVICE` 为 `false` 或空值时，使用宿主机默认 runtime，`dind-entrypoint.sh` 直接透明转交官方 `/entrypoint.sh`，不启动内置 Docker。

## 清理流程

宿主机需要 `curl` 和 `jq`。当前清理脚本支持 GitHub.com 的组织级 runner（`RUNNER_SCOPE=org`），同时兼容新版 Compose 容器与旧版 `docker run` 容器：

```text
按前缀查找容器 → 核对组织和名称 → 停止容器 → GitHub API 注销 → 删除容器 → 清理空闲 Compose 网络
```

- 默认清理 `.env` 中 `RUNNER_NAME_PREFIX` 对应的分组；也可传参指定分组前缀，例如 `sh clear.sh runner-ci`。
- 先关闭自动重启并停止容器（给 30 秒优雅注销时间），再查远端记录兜底注销，最后删除容器。
- 清理会中断正在运行的任务，请在任务结束后执行。
