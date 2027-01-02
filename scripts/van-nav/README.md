# VanNav 管理脚本 (`van-nav-ctl.sh`)

VanNav 个人导航与书签同步服务单机全生命周期管理脚本（`/opt/van-nav`）。

仓库地址：<https://github.com/wlmxenl/net_tools>

## 使用前提

- 使用 `root` 执行（脚本入口先校验 `EUID`，`--help` 同样需要 `root`）。
- 适用于 Debian / Ubuntu，CPU 架构支持 `amd64` 与 `arm64`，依赖 `systemd`。
- 依赖工具：`curl`、`tar`、`gzip`、`sha256sum`/`od`（`coreutils`）、`ca-certificates`（缺失时脚本自动通过 `apt-get` 安装；上游提供 `.zip` 资产时按需自动安装 `unzip`）。
- 不带子命令且在交互终端下会进入循环数字菜单；非交互环境必须显式传子命令。
- 远程一键执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/van-nav/van-nav-ctl.sh) [子命令] [选项]
```

## 部署路径

| 项目 | 路径 |
| --- | --- |
| 安装目录 | `/opt/van-nav` |
| 二进制 | `/opt/van-nav/van-nav` |
| 数据目录 | `/opt/van-nav/data`（SQLite 数据库 `/opt/van-nav/data/nav.db`） |
| 版本记录 | `/opt/van-nav/.version` |
| systemd 服务 | `/etc/systemd/system/van-nav.service` |
| 监听地址 | 默认 `127.0.0.1:6412`（安装时可选公网 `0.0.0.0` 及自定义端口） |
| 备份目录 | `/root/backups/van-nav`（文件名 `van-nav-backup-<版本>-<时间>.tar.gz`，默认保留最近 7 份） |
| 全局命令 | `/usr/local/bin/van-nav-ctl`（`install` 成功后自动安装，`uninstall` 时自动移除） |
| 运行用户 | `van-nav`（系统用户） |

## 子命令

```text
用法：bash van-nav-ctl.sh <命令> [选项]
```

| 子命令 | 说明 |
| --- | --- |
| （无参数） | 进入循环交互菜单（1 安装 / 2 检测版本 / 3 升级 / 4 备份 / 5 恢复 / 6 实时日志 / 7 卸载 / 8 更新脚本 / 0 退出） |
| `install [--addr ADDR] [--port PORT]` | 安装 VanNav（默认 `127.0.0.1:6412`，可选 `0.0.0.0`；交互模式下直接回车使用默认值），成功后自动注册 `/usr/local/bin/van-nav-ctl` |
| `check`、`version` | 检测本地版本与 GitHub 最新版本，不执行升级 |
| `upgrade [--force]` | 升级到最新版（别名 `update`）；升级前自动停服备份，启动失败自动回滚二进制与数据 |
| `backup` | 停服做一致性备份（仅打包 `data` 目录），完成后自动重启服务并清理过期备份 |
| `restore [FILE\|--latest] [-y\|--yes]` | 从备份归档恢复数据；不传文件参数时交互选择 |
| `uninstall [-y\|--yes]` | 自动备份现有数据后彻底卸载（删除服务、`/opt/van-nav`、`/usr/local/bin/van-nav-ctl`、临时文件与 `van-nav` 用户及同名组），保留 `/root/backups/van-nav` |
| `self-update` | 从 GitHub 拉取最新脚本并通过语法校验后同步至 `/usr/local/bin/van-nav-ctl`（别名 `update-script`） |
| `-h`、`--help`、`help` | 显示用法 |

## 常用示例

```bash
# 交互菜单
bash van-nav-ctl.sh

# 安装（交互输入监听地址与端口，直接回车默认 127.0.0.1:6412）
bash van-nav-ctl.sh install

# 或通过参数直接指定监听地址与端口
bash van-nav-ctl.sh install --addr 0.0.0.0 --port 6412

# 检测版本 / 升级（安装完成后可直接用全局命令 van-nav-ctl）
van-nav-ctl check
van-nav-ctl upgrade
van-nav-ctl upgrade --force   # 已是最新版时跳过询问强制重新覆盖

# 备份与恢复
bash van-nav-ctl.sh backup
bash van-nav-ctl.sh restore --latest -y
bash van-nav-ctl.sh restore /root/backups/van-nav/van-nav-backup-v3.5.2-20250101-030000.tar.gz -y
bash van-nav-ctl.sh restore van-nav-backup-v3.5.2-20250101-030000.tar.gz -y   # 自动按文件名在备份目录查找

# 同步最新管理脚本
van-nav-ctl self-update

# 卸载（非交互）
bash van-nav-ctl.sh uninstall -y
```

## 选项与环境变量

| 名称 | 作用 | 默认值 |
| --- | --- | --- |
| `--addr ADDR` | 安装时指定监听地址（`127.0.0.1` 或 `0.0.0.0`），交互回车使用默认值 | `127.0.0.1` |
| `--port PORT` | 安装时指定监听端口（范围 `1024-65535`），交互回车使用默认值 | `6412` |
| `LISTEN_ADDR` / `VAN_NAV_ADDR` | 同 `--addr`，未传 `--addr` 时生效 | `127.0.0.1` |
| `VAN_NAV_PORT` | 同 `--port`，未传 `--port` 时生效 | `6412` |
| `BACKUP_KEEP_COUNT` | 备份保留份数 | `7` |
| `-y`、`--yes` | 跳过 `restore` / `uninstall` 的交互确认，用于非交互场景 | 关闭 |

## 注意

- 首次安装默认登录账号/密码为 `admin` / `admin`，登录后请及时修改。
- `restore` 需在已安装 VanNav 的基础上执行；非交互环境必须指定备份文件或 `--latest`，并附加 `-y`。
- `uninstall` 会在删除前自动将现有数据备份到 `/root/backups/van-nav`，随后清理其余所有由脚本创建的文件、服务、临时目录及用户/组；非交互环境必须附加 `-y`。
