# Infisical

沿用公共 `app_init`，以独立单容器方式部署 Infisical，连接已有 PostgreSQL 和 Redis。默认固定版本为 `v0.167.22`。

## 配置与启动

```bash
cd app/infisical
cp .env.example .env
```

生成两个必填主密钥并填入 `.env`（务必单独异地备份）：

```bash
openssl rand -hex 16     # 填入 ENCRYPTION_KEY
openssl rand -base64 32  # 填入 AUTH_SECRET
```

编辑 `.env`，填写 `SITE_URL` 以及已有 PostgreSQL、Redis 的连接串，再运行：

```bash
bash setup.sh
```

启动后可查看日志确认自动迁移完成：

```bash
docker logs -f infisical
```

访问 `http://服务器地址:8080`（端口由 `APP_PORT` 控制，或通过反代访问 `SITE_URL`）。首次注册的账号默认成为全站管理员；注册完成后建议在 **Server Admin Console** 中关闭公开注册（Disable Signups）。

## 外部服务要求

- 默认通过 `postgresql`、`redis` 容器名连接仓库中的已有服务，要求它们已启动并加入 `local_network`（容器间使用内部端口 `5432`、`6379`）；如果连接远程服务，请填写实际地址与端口（注意 `localhost` 在容器内指 Infisical 自身）。
- **PostgreSQL**（推荐 14+，官方重点测试 16）：需提前创建独立的 `infisical` 空库，连接账号需要具备建表和迁移权限。Infisical 启动时会自动执行表结构迁移。
- **Redis**（推荐 6.2+ / 7.x）：Infisical 使用 Redis 存储后台任务队列（含 Secret Sync）和分布式锁，要求 `maxmemory-policy` 为 `noeviction` 并建议开启持久化。`REDIS_URL` 默认使用数据库索引 `3`（避开默认 `0`、`immich` 的 `1` 和 `chatwoot` 的 `2`），请按实际占用调整；若 Redis 无密码，可写为 `redis://redis:6379/3`。
- 若连接串中包含 `?`、`&`、`$` 等特殊字符，请在 `.env` 中使用单引号包裹，避免被 shell 或 Compose 展开。

## 备份与升级

- Infisical 应用容器本身无状态，所有密钥与配置均存储在 PostgreSQL 中。
- **务必做好两项备份**：单独离线保存 `ENCRYPTION_KEY`（丢失后无法解密库内密文）+ 定期对 `infisical` PostgreSQL 数据库执行 `pg_dump`。
- 升级版本前先备份数据库，再修改 `.env` 中的 `INFISICAL_VERSION` 并重新执行 `bash setup.sh` 即可完成容器重建与自动迁移。

## 官方文档

- [独立单容器部署](https://infisical.com/docs/self-hosting/deployment-options/standalone-infisical)
- [环境变量参考](https://infisical.com/docs/self-hosting/configuration/envars)
- [GitHub Connection 与 Secret Syncs](https://infisical.com/docs/integrations/app-connections/github)
- [Docker Hub 镜像版本](https://hub.docker.com/r/infisical/infisical/tags)
