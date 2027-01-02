# Sub-Store 管理脚本 (`sub-store-ctl.sh`)

Sub-Store 原生 Node.js 单机全生命周期管理脚本（`/opt/sub-store`），无需 Docker。

仓库地址：<https://github.com/wlmxenl/net_tools>

## 使用前提

- 使用 `root` 执行（脚本入口先校验 `EUID`，`--help` 同样需要 `root`）。
- 适用于 Debian / Ubuntu，CPU 架构支持 `amd64` 与 `arm64`，依赖 `systemd`。
- 依赖工具：`curl`、`tar`、`gzip`、`unzip`、`openssl`、`ca-certificates`（缺失时脚本自动通过 `apt-get` 安装）。
- 运行环境：需要 Node.js `>= v22.19.0`；未安装或版本过低时，脚本自动通过 NodeSource 安装 Node.js 24.x LTS。
- 不带子命令且在交互终端下会进入循环数字菜单；非交互环境必须显式传子命令。
- 远程一键执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/sub-store/sub-store-ctl.sh) [子命令] [选项]
```

## 部署路径

| 项目 | 路径 |
| --- | --- |
| 安装目录 | `/opt/sub-store` |
| 后端程序 | `/opt/sub-store/sub-store.bundle.js` |
| 前端静态文件 | `/opt/sub-store/frontend` |
| 数据目录 | `/opt/sub-store/data` |
| 环境配置 | `/opt/sub-store/sub-store.env` |
| 版本记录 | `/opt/sub-store/.version` |
| systemd 服务 | `/etc/systemd/system/sub-store.service` |
| 前端监听 | 默认 `127.0.0.1:3000`（安装时可选公网 `0.0.0.0` 及自定义端口） |
| 后端内部监听 | 固定 `127.0.0.1:3001`（由前端按 API 密钥路径代理，不直接暴露公网） |
| 备份目录 | `/root/backups/sub-store`（文件名 `sub-store-backup-<版本>-<时间>.tar.gz`，默认保留最近 7 份） |
| 全局命令 | `/usr/local/bin/sub-store-ctl`（`install` 成功后自动安装，`uninstall` 时自动移除） |
| 运行用户 | `sub-store`（系统用户） |

## 子命令

```text
用法：bash sub-store-ctl.sh <命令> [选项]
```

| 子命令 | 说明 |
| --- | --- |
| （无参数） | 进入循环交互菜单（1 安装 / 2 检测版本 / 3 升级 / 4 备份 / 5 恢复 / 6 实时日志 / 7 卸载 / 8 更新脚本 / 0 退出） |
| `install [选项]` | 安装 Sub-Store（前端默认 `127.0.0.1:3000`，后端默认 `127.0.0.1:3001`，API 路径缺省随机生成），成功后自动注册 `/usr/local/bin/sub-store-ctl` |
| `check`、`version` | 检测本地前后端版本与 GitHub 最新版本，不执行升级 |
| `upgrade [--force]` | 升级前后端到最新版（别名 `update`）；升级前自动检查 Node.js 并停服备份，启动失败自动回滚 |
| `backup` | 停服做一致性备份（打包 `data/` 与 `sub-store.env`），完成后自动重启服务并清理过期备份 |
| `restore [FILE\|--latest] [-y\|--yes]` | 从备份归档恢复 `data/` 与 `sub-store.env`；不传文件参数时交互选择 |
| `uninstall [-y\|--yes]` | 自动备份现有数据后彻底卸载（删除服务、`/opt/sub-store`、`/usr/local/bin/sub-store-ctl`、临时文件与 `sub-store` 用户及同名组），保留 `/root/backups/sub-store` 与系统 Node.js |
| `self-update` | 从 GitHub 拉取最新脚本并通过语法校验后同步至 `/usr/local/bin/sub-store-ctl`（别名 `update-script`） |
| `-h`、`--help`、`help` | 显示用法 |

## 常用示例

```bash
# 交互菜单
bash sub-store-ctl.sh

# 安装（交互输入监听地址、端口与 API 路径）
bash sub-store-ctl.sh install

# 通过参数直接安装
bash sub-store-ctl.sh install --addr 127.0.0.1 --port 3000 --api-port 3001 --api-path /mySecretPath

# 检测版本 / 升级（安装完成后可直接用全局命令 sub-store-ctl）
sub-store-ctl check
sub-store-ctl upgrade
sub-store-ctl upgrade --force   # 已是最新版时跳过询问强制重新覆盖

# 备份与恢复
bash sub-store-ctl.sh backup
bash sub-store-ctl.sh restore --latest -y
bash sub-store-ctl.sh restore /root/backups/sub-store/sub-store-backup-v2.46.2-20250101-030000.tar.gz -y
bash sub-store-ctl.sh restore sub-store-backup-v2.46.2-20250101-030000.tar.gz -y   # 自动按文件名在备份目录查找

# 同步最新管理脚本
sub-store-ctl self-update

# 卸载（非交互）
bash sub-store-ctl.sh uninstall -y
```

## 选项与环境变量

| 名称 | 作用 | 默认值 |
| --- | --- | --- |
| `--addr ADDR` | 安装时指定前端监听地址（`127.0.0.1` 或 `0.0.0.0`） | `127.0.0.1` |
| `--port PORT` | 安装时指定前端监听端口（范围 `1024-65535`） | `3000` |
| `--api-port PORT` | 安装时指定后端内部监听端口（固定绑定 `127.0.0.1`，不能与 `--port` 相同） | `3001` |
| `--api-path PATH` | 安装时指定后端 API 密钥路径（仅允许 `/[A-Za-z0-9._-]+`，禁用 `/share`） | 随机生成 |
| `LISTEN_ADDR` / `SUB_STORE_ADDR` | 同 `--addr`，未传 `--addr` 时生效 | `127.0.0.1` |
| `SUB_STORE_PORT` | 同 `--port`，未传 `--port` 时生效 | `3000` |
| `SUB_STORE_API_PORT` | 同 `--api-port`，未传 `--api-port` 时生效 | `3001` |
| `SUB_STORE_API_PATH` | 同 `--api-path`，未传 `--api-path` 时生效 | 随机生成 |
| `BACKUP_KEEP_COUNT` | 备份保留份数 | `7` |
| `-y`、`--yes` | 跳过 `restore` / `uninstall` 的交互确认，用于非交互场景 | 关闭 |

## 注意

- 后端 API 固定监听 `127.0.0.1:<api-port>`，前端服务会将 `<api-path>/api/*`、`<api-path>/download/*` 与带令牌的 `/share/:type/:name` 代理到后端。使用 Nginx / Caddy 反向代理时，只需转发至前端端口（默认 `http://127.0.0.1:3000`）。
- 首次访问面板请使用安装完成时输出的带 `?api=` 参数链接（如 `https://域名/?api=https://域名/<API路径>`），以便前端自动保存后端地址。
- `backup` 只打包 `/opt/sub-store/data` 与 `/opt/sub-store/sub-store.env`（包含监听地址、端口、API 密钥路径及自定义环境变量）。`sub-store.service` 仅作为静态启动模板，不包含业务配置，因此不纳入备份。
- `upgrade` 只替换前后端程序并刷新 `sub-store.service`（确保 `node` 路径最新），不会覆盖 `/opt/sub-store/sub-store.env`。
- `restore` 需在已安装 Sub-Store 的基础上执行，恢复时一并还原 `data/` 与 `sub-store.env`；非交互环境必须指定备份文件或 `--latest`，并附加 `-y`。
- `uninstall` 会在删除前自动将现有 `data/` 与 `sub-store.env` 备份到 `/root/backups/sub-store`，随后清理其余所有由脚本创建的文件、服务、临时目录及用户/组；系统 Node.js 运行环境保留不卸载；非交互环境必须附加 `-y`。
