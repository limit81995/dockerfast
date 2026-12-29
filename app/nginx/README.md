# nginx (nginx-certbot)

沿用公共 [common/init.sh](../common/init.sh)，基于 `jonasal/nginx-certbot` 单容器镜像部署 Nginx 反向代理与全自动 HTTPS（Let's Encrypt 自动申请、HTTP 自动跳转 HTTPS、后台定时自动续签并平滑重载）。

## 目录布局

运行后数据统一持久化在 `containers/<APP_NAME>/` 下（默认 `containers/nginx/`）：

```text
containers/nginx/
├── conf.d/         # 站点配置目录（挂载到容器 /etc/nginx/user_conf.d，按域名放多个 *.conf）
├── letsencrypt/    # 证书与 DH 参数持久化目录（切勿随意删除，避免触发 Let's Encrypt 限流）
└── www/            # 可选静态站点根目录（挂载到容器 /usr/share/nginx/html）
```

## 快速启动

### 方式一：单站点一键启动（推荐）

```bash
cd app/nginx
cp .env.example .env
```

编辑 `.env`，填写邮箱以及首个站点的域名和反代目标：

```env
CERTBOT_EMAIL=you@yourdomain.com
SITE_DOMAIN=app.yourdomain.com
SITE_UPSTREAM=http://open-webui:8080
```

> 反代目标支持直接填同在 `local_network` 中的容器名（如 `http://open-webui:8080`、`http://infisical:8080`），也支持通过 `http://host.docker.internal:<端口>` 反代宿主机服务。

确认域名 DNS 已解析到本机且防火墙放行 **80 / 443** 端口后，执行：

```bash
bash setup.sh
docker logs -f nginx
```

首次启动会自动生成 DH 参数并申请证书，看到申请成功并 reload 后即可通过 `https://app.yourdomain.com` 访问。

### 方式二：多站点管理

启动后如需新增域名，只需在 `containers/nginx/conf.d/` 下新建一个 `<新域名>.conf`（可参考 [site.conf.example](site.conf.example)），无需重启容器，发送 `HUP` 信号即可自动为新域名申请证书并热重载：

```bash
docker exec nginx nginx -t
docker kill --signal=HUP nginx
```

## 常用维护命令

```bash
# 查看证书申请与 Nginx 日志
docker logs -f nginx

# 修改或新增站点配置后，触发自动检查/申请新证书并热重载
docker kill --signal=HUP nginx

# 校验 Nginx 语法
docker exec nginx nginx -t

# 手动强制续签证书（日常无需执行，容器默认每 8 天自动检查续签）
docker exec nginx /scripts/run_certbot.sh force
```

## 注意事项

- **首次调试防限流**：Let's Encrypt 正式环境短时间内重复失败会触发限流。若不确定配置是否正确，可先在 `.env` 中设置 `STAGING=1` 跑通流程；验证通过后改为 `STAGING=0`，清空 `containers/nginx/letsencrypt` 再重新执行 `bash setup.sh` 获取正式证书。
- **不要覆盖 80 端口配置**：镜像已内置 80 端口 ACME 验证与自动跳转 HTTPS，因此站点配置统一挂载在 `/etc/nginx/user_conf.d`（对应宿主机 `containers/<APP_NAME>/conf.d`），文件内只需编写 `443 ssl` 的 `server` 块。
- **多实例**：遵循仓库通用规范，可新建 `app/nginx/env_xxx` 并显式设置 `APP_NAME`（及不冲突的端口），运行 `bash setup.sh env_xxx`。
