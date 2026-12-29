# nginx-certbot（纯官方镜像方案）

沿用公共 [common/init.sh](../common/init.sh)，完全基于 **官方 `nginx:alpine`** + **官方 `certbot/certbot:latest`** 两个镜像实现高性能反向代理与全自动 HTTPS（自动申请证书、HTTP 自动跳转 HTTPS、后台定时自动续签并平滑重载 Nginx）。

> 相比第三方一体化镜像，本方案**100% 使用官方镜像**，国内 DaoCloud 等白名单镜像加速源可直接拉取，且日常流量全部由原生 Nginx 处理，零性能损耗。

## 工作原理

1. **首次自动申请（无“鸡生蛋”问题）**：执行 `bash setup.sh` 时，脚本自动扫描 `conf.d/*.conf` 中尚未签发正式证书的域名，先用临时自签名证书引导 Nginx 拉起 80 端口，再调用官方 `certbot` 通过 HTTP-01（`webroot`）申请正式 Let's Encrypt 证书并平滑重载生效。
2. **后台全自动续签**：
   - `${APP_NAME}_certbot` 容器常驻后台，默认每 **12 小时** 执行一次 `certbot renew`（到期前 30 天内自动免费续签，未到期直接跳过）。
   - `${APP_NAME}`（Nginx）容器每 **6 小时** 自动校验配置并平滑 `nginx -s reload`（零断连，无需挂载高危的 `docker.sock`）。

## 目录布局

运行后数据统一持久化在 `containers/<APP_NAME>/` 下（默认 `containers/nginx-certbot/`）：

```text
containers/nginx-certbot/
├── conf.d/
│   ├── 00-acme-http.conf   # 全局 TLS 基线 + 80 端口 ACME 验证与自动跳 HTTPS
│   └── <域名>.conf         # 各站点 443 反代配置
├── letsencrypt/            # 证书持久化目录（切勿随意删除，防触发限流）
├── webroot/                # HTTP-01 验证临时目录
└── www/                    # 可选静态站点根目录（挂载到 /usr/share/nginx/html）
```

## 快速启动

### 方式一：单站点一键部署（推荐）

```bash
cd app/nginx-certbot
cp .env.example .env
```

编辑 `.env`，填写邮箱及首个站点的域名与反代目标：

```env
CERTBOT_EMAIL=you@yourdomain.com
SITE_DOMAIN=app.yourdomain.com
SITE_UPSTREAM=http://open-webui:8080
```

> 反代目标支持直接写同在 `local_network` 中的容器名（如 `http://open-webui:8080`），也支持通过 `http://host.docker.internal:<端口>` 反代宿主机服务。

确认域名 DNS 已解析到本机公网 IP 且防火墙/安全组放行 **80 / 443** 后，执行：

```bash
bash setup.sh
```

脚本会自动完成证书申请、Nginx 重载并拉起后台续签守护，完成后直接访问 `https://app.yourdomain.com` 即可。

### 方式二：新增第 2、第 3 个站点

在 `containers/nginx-certbot/conf.d/` 下新建 `<新域名>.conf`（参考 [site.conf.example](site.conf.example)），然后直接再执行一次：

```bash
bash setup.sh
```

脚本会自动跳过已签发正式证书的旧域名，只为新增域名申请正式证书并平滑重载 Nginx，不影响已有站点。

## 常用维护命令

```bash
# 查看 Nginx 日志 / 自动续签守护日志
docker logs -f nginx-certbot
docker logs -f nginx-certbot_certbot

# 仅修改了 Nginx 转发规则（未新增域名）时快速校验并热重载
docker exec nginx-certbot nginx -t && docker exec nginx-certbot nginx -s reload

# 手动模拟测试续签流程（不消耗正式限额）
docker exec nginx-certbot_certbot certbot renew --webroot -w /var/www/certbot --dry-run

# 查看当前已签发的全部证书与剩余有效期
docker exec nginx-certbot_certbot certbot certificates
```

## 注意事项

- **首次排错防限流**：如果不确定 DNS 或防火墙是否就绪，可先在 `.env` 中设置 `STAGING=1` 跑通测试证书；验证无误后改为 `STAGING=0`，删除 `containers/nginx-certbot/letsencrypt` 内测试文件再重跑 `bash setup.sh` 获取正式证书。
- **如果申请失败**：脚本会自动回填临时证书保证 Nginx 不会崩溃，修好 DNS 或 80 端口后重新运行 `bash setup.sh` 即可自动补签。
- **给已有证书追加新子域名**（例如从 `a.com` 扩展为 `a.com` + `www.a.com`）：在 `<域名>.conf` 修改 `server_name` 后，可执行：
  ```bash
  docker exec nginx-certbot_certbot certbot certonly --webroot -w /var/www/certbot --cert-name a.com -d a.com -d www.a.com --expand
  docker exec nginx-certbot nginx -s reload
  ```
