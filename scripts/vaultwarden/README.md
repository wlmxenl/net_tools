# Vaultwarden 管理脚本 (`vaultwarden-ctl.sh`)

Vaultwarden 原生二进制单机全生命周期管理脚本，按[官方 Wiki](https://github.com/dani-garcia/vaultwarden/wiki/Pre-built-binaries) 使用 `docker-image-extract` 免 Docker 从 Docker Hub 官方 Alpine 镜像提取 `vaultwarden` 二进制与 `web-vault` 前端。

仓库地址：<https://github.com/wlmxenl/net_tools>

## 使用前提

- 使用 `root` 执行（脚本入口先校验 `EUID`）。
- 适用于 Debian / Ubuntu，CPU 架构支持 `amd64` 与 `arm64`，依赖 `systemd`。
- 依赖工具：`curl`、`tar`、`gzip`、`sqlite3`、`ca-certificates`（缺失时脚本自动通过 `apt-get` 安装）。
- 不带子命令进入循环交互菜单；未知参数会打印用法并以退出码 `1` 结束。
- 远程一键执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/vaultwarden/vaultwarden-ctl.sh) [子命令]
```

## 部署路径

| 项目 | 路径 |
| --- | --- |
| 安装目录 | `/opt/vaultwarden` |
| 二进制 | `/opt/vaultwarden/bin/vaultwarden` |
| 前端 | `/opt/vaultwarden/web-vault` |
| 数据目录 | `/opt/vaultwarden/data` |
| 环境配置 | `/opt/vaultwarden/vaultwarden.env` |
| 监听地址 | 默认 `127.0.0.1:8000`（安装时可选公网 `0.0.0.0` 及自定义端口，也可设环境变量 `LISTEN_ADDR`） |
| 备份目录 | `/root/backups/vaultwarden`（文件名 `vw-backup-<版本>-<时间>.tar.gz`） |
| systemd 服务 | `/etc/systemd/system/vaultwarden.service` |
| 全局命令 | `/usr/local/bin/vaultwarden-ctl`（`install` 成功后自动安装，`uninstall` 时自动移除） |
| 运行用户 | `vaultwarden`（系统用户） |

## 子命令

```text
用法：bash vaultwarden-ctl.sh [install|upgrade|backup|restore|status|uninstall|self-update]
```

| 子命令 | 说明 |
| --- | --- |
| （无参数） | 进入循环交互菜单（1 安装 / 2 升级 / 3 备份 / 4 恢复 / 5 状态 / 6 实时日志 / 7 卸载 / 8 更新脚本 / 0 退出） |
| `install` | 安装最新版；交互输入访问域名、监听地址（默认 `127.0.0.1`，可选 `0.0.0.0`）与监听端口（默认 `8000`），成功后自动注册 `/usr/local/bin/vaultwarden-ctl` |
| `upgrade` | 升级到最新版；已是最新时会询问是否强制重新拉取覆盖，升级前自动备份 |
| `backup` | 暂停服务执行冷备份，通过 `sqlite3 .backup` 导出数据库并打包 `config.json`、`attachments`、`sends`、`rsa_key*` 与 `vaultwarden.env`，完成后自动重启服务 |
| `restore` | 交互选择本地备份或输入路径，校验 `db.sqlite3` 完整性后恢复 |
| `status` | 查看运行状态、版本、内存占用、域名、监听端口、数据大小与备份数量 |
| `uninstall` | 交互确认（输入 `UNINSTALL`）后自动执行卸载前备份，再彻底删除服务、`/opt/vaultwarden`、`/usr/local/bin/vaultwarden-ctl`、临时目录及 `vaultwarden` 用户与同名组，保留 `/root/backups/vaultwarden` |
| `self-update` | 从 GitHub 拉取最新脚本并通过语法校验后同步至 `/usr/local/bin/vaultwarden-ctl`（别名 `update-script`） |

## 常用示例

```bash
# 交互菜单
bash vaultwarden-ctl.sh

# 安装（交互输入域名与端口）
bash vaultwarden-ctl.sh install

# 升级 / 备份 / 查看状态（安装完成后可直接用全局命令 vaultwarden-ctl）
vaultwarden-ctl upgrade
vaultwarden-ctl backup
vaultwarden-ctl status

# 同步最新管理脚本
vaultwarden-ctl self-update

# 恢复 / 卸载（交互操作）
bash vaultwarden-ctl.sh restore
bash vaultwarden-ctl.sh uninstall
```

## 注意

- 除交互菜单外，`install`、`upgrade`、`restore`、`uninstall` 均包含交互确认/输入，不适合直接用于无交互的自动化流水线。
- 首次安装后 `vaultwarden.env` 中 `SIGNUPS_ALLOWED=true`，注册完个人账号后应改为 `false` 并重启服务。
- 卸载前会自动将现有数据库与 `vaultwarden.env` 备份至 `/root/backups/vaultwarden`（备份失败则中止卸载），随后移除服务、程序数据、临时文件与运行用户/组；Caddy / Nginx 反代配置需手动清理。
