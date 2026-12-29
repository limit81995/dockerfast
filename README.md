# dockerfast
docker容器快速生成脚本

# 声明
在使用docker的时候有时候需要换电脑，但是dockerfile有时候没有特别称心如意的，于是就自己写一个方便自己修改的。

## 注意：
如果提示source：not found!
### ubuntu解决：
请按以下步骤更改Shell的解释器：
执行ls -l /bin/sh命令，若得到结果/bin/sh -> dash，则说明Shell的解释器为dash。
执行dpkg-reconfigure dash命令，然后选择no。
重要 此步骤需要root权限。
再次执行ls -l /bin/sh命令，若得到结果/bin/sh -> bash，则说明成功更改Shell的解释器为bash。


## 使用说明

### 默认单实例启动
```bash
cd app/<模板名>
cp .env.example .env
bash setup.sh
```
不传参数时默认加载当前目录下的 `.env`，若未设置 `APP_NAME`，容器名、Compose 项目名、`local_network` DNS 别名与数据目录 `containers/<APP_NAME>` 默认均取模板目录名。

### 同模板多实例启动（例如多开 `mysql_slave`）
在当前模板目录新增一份自定义配置文件（例如 `app/mysql/env_slave`），**文件内必须显式设置 `APP_NAME`**：
```env
APP_NAME=mysql_slave
APP_PORT=3307
MYSQL_ROOT_PASSWORD=你的密码
```
启动时把配置文件名作为参数传给 `setup.sh`：
```bash
cd app/mysql
bash setup.sh env_slave
```
脚本会自动使用 `APP_NAME` 作为容器名、Compose 项目名、`local_network` DNS 名称以及挂载目录 `containers/mysql_slave`。所有模板的 `services:` 内部服务名统一使用 `_svc` / `_svc_xxx`，避免多实例在 `local_network` 中出现服务名 DNS 冲突。
