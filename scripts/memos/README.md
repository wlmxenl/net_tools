# Memos 管理脚本 (`memos-ctl.sh`)

Memos 笔记服务单机全生命周期管理脚本（`/opt/memos`）。

仓库地址：<https://github.com/wlmxenl/net_tools>

## 使用前提

- 使用 `root` 执行（脚本入口先校验 `EUID`，`--help` 同样需要 `root`）。
- 适用于 Debian / Ubuntu，CPU 架构支持 `amd64` 与 `arm64`，依赖 `systemd`。
- 依赖工具：`curl`、`tar`、`gzip`、`sha256sum`、`ca-certificates`（缺失时脚本自动通过 `apt-get` 安装）。
- 不带子命令且在交互终端下会进入循环数字菜单；非交互环境必须显式传子命令。
- 远程一键执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/memos/memos-ctl.sh) [子命令] [选项]
```

## 部署路径

| 项目 | 路径 |
| --- | --- |
| 安装目录 | `/opt/memos` |
| 二进制 | `/opt/memos/memos` |
| 数据目录 | `/opt/memos/data` |
| systemd 服务 | `/etc/systemd/system/memos.service` |
| 监听地址 | 默认 `127.0.0.1:5230`（安装时可选公网 `0.0.0.0` 及自定义端口） |
| 备份目录 | `/root/backups/memos`（文件名 `memos-backup-<版本>-<时间>.tar.gz`，默认保留最近 7 份） |
| 全局命令 | `/usr/local/bin/memos-ctl`（`install` 成功后自动安装，`uninstall` 时自动移除） |
| 运行用户 | `memos`（系统用户） |

## 子命令

```text
用法：bash memos-ctl.sh <命令> [选项]
```

| 子命令 | 说明 |
| --- | --- |
| （无参数） | 进入循环交互菜单（1 安装 / 2 检测版本 / 3 升级 / 4 备份 / 5 恢复 / 6 实时日志 / 7 卸载 / 8 更新脚本 / 0 退出） |
| `install [--domain URL] [--addr ADDR] [--port PORT]` | 安装 Memos（默认 `127.0.0.1:5230`，可选 `0.0.0.0`；交互模式下直接回车使用默认值），成功后自动注册 `/usr/local/bin/memos-ctl` |
| `check`、`version` | 检测本地版本与 GitHub 最新版本，不执行升级 |
| `upgrade [--force]` | 升级到最新版（别名 `update`）；升级前自动停服备份，启动失败自动回滚二进制与数据 |
| `backup` | 停服做一致性备份（仅打包 `data` 目录），完成后自动重启服务并清理过期备份 |
| `restore [FILE\|--latest] [-y\|--yes]` | 从备份归档恢复数据；不传文件参数时交互选择 |
| `uninstall [-y\|--yes]` | 自动备份现有数据后彻底卸载（删除服务、`/opt/memos`、`/usr/local/bin/memos-ctl`、临时文件与 `memos` 用户及同名组），保留 `/root/backups/memos` |
| `self-update` | 从 GitHub 拉取最新脚本并通过语法校验后同步至 `/usr/local/bin/memos-ctl`（别名 `update-script`） |
| `-h`、`--help`、`help` | 显示用法 |

## 常用示例

```bash
# 交互菜单
bash memos-ctl.sh

# 安装（交互输入域名、监听地址与端口，直接回车默认 127.0.0.1:5230）
bash memos-ctl.sh install

# 或通过参数直接指定域名、监听地址与端口
bash memos-ctl.sh install --domain https://memos.example.com --addr 0.0.0.0 --port 5230

# 检测版本 / 升级（安装完成后可直接用全局命令 memos-ctl）
memos-ctl check
memos-ctl upgrade
memos-ctl upgrade --force   # 已是最新版时跳过询问强制重新覆盖

# 备份与恢复
bash memos-ctl.sh backup
bash memos-ctl.sh restore --latest -y
bash memos-ctl.sh restore /root/backups/memos/memos-backup-v0.26.1-20250101-030000.tar.gz -y
bash memos-ctl.sh restore memos-backup-v0.26.1-20250101-030000.tar.gz -y   # 自动按文件名在备份目录查找

# 同步最新管理脚本
memos-ctl self-update

# 卸载（非交互）
bash memos-ctl.sh uninstall -y
```

## 选项与环境变量

| 名称 | 作用 | 默认值 |
| --- | --- | --- |
| `--domain URL` | 安装时写入服务文件的 `MEMOS_INSTANCE_URL`，缺省可交互输入或跳过 | 空 |
| `--addr ADDR` | 安装时指定监听地址（`127.0.0.1` 或 `0.0.0.0`），交互回车使用默认值 | `127.0.0.1` |
| `--port PORT` | 安装时指定监听端口（范围 `1024-65535`），交互回车使用默认值 | `5230` |
| `LISTEN_ADDR` / `MEMOS_ADDR` | 同 `--addr`，未传 `--addr` 时生效 | `127.0.0.1` |
| `MEMOS_DOMAIN` | 同 `--domain`，未传 `--domain` 时生效 | 空 |
| `MEMOS_PORT` | 同 `--port`，未传 `--port` 时生效 | `5230` |
| `BACKUP_KEEP_COUNT` | 备份保留份数 | `7` |
| `-y`、`--yes` | 跳过 `restore` / `uninstall` 的交互确认，用于非交互场景 | 关闭 |

## 注意

- `restore` 需在已安装 Memos 的基础上执行；非交互环境必须指定备份文件或 `--latest`，并附加 `-y`。
- `uninstall` 会在删除前自动将现有数据备份到 `/root/backups/memos`，随后清理其余所有由脚本创建的文件、服务、临时目录及用户/组；非交互环境必须附加 `-y`。
