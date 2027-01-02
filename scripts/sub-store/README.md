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
| 前端静态文件 | `/opt/sub-store/frontend`（仅启用 `--with-frontend` 时下载与托管） |
| 数据目录 | `/opt/sub-store/data` |
| 环境配置 | `/opt/sub-store/sub-store.env` |
| 版本记录 | `/opt/sub-store/.version` |
| systemd 服务 | `/etc/systemd/system/sub-store.service` |
| 服务监听 | 单端口合并模式（`SUB_STORE_BACKEND_MERGE=true`），默认 `127.0.0.1:3001`（安装时可选 `0.0.0.0` 及自定义端口） |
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
| `install [选项]` | 安装 Sub-Store（单端口合并模式，默认 `127.0.0.1:3001`，默认纯后端不托管前端，API 路径缺省随机生成），成功后自动注册 `/usr/local/bin/sub-store-ctl` |
| `check`、`version` | 检测本地组件版本、运行模式、安全状态与 GitHub 最新版本，不执行升级 |
| `upgrade [--force]` | 升级到最新版（别名 `update`）；升级前自动检查 Node.js 并停服备份，若检测到旧版双端口配置未加固会引导迁移或自动加固，启动失败自动回滚 |
| `backup` | 停服做一致性备份（打包 `data/` 与 `sub-store.env`），完成后自动重启服务并清理过期备份 |
| `restore [FILE\|--latest] [-y\|--yes]` | 从备份归档恢复 `data/` 与 `sub-store.env`；不传文件参数时交互选择 |
| `frontend enable [--cors ORIGINS]` | 启用本地前端托管并写入 `SUB_STORE_CORS_ALLOWED_ORIGINS`（自动合并官方默认域名） |
| `frontend disable` | 关闭本地前端托管并切回纯后端模式（仅单端口合并模式可用） |
| `uninstall [-y\|--yes]` | 自动备份现有数据后彻底卸载（删除服务、`/opt/sub-store`、`/usr/local/bin/sub-store-ctl`、临时文件与 `sub-store` 用户及同名组），保留 `/root/backups/sub-store` 与系统 Node.js |
| `self-update` | 从 GitHub 拉取最新脚本并通过语法校验后同步至 `/usr/local/bin/sub-store-ctl`（别名 `update-script`） |
| `-h`、`--help`、`help` | 显示用法 |

## 常用示例

```bash
# 交互菜单
bash sub-store-ctl.sh

# 安装（交互输入监听地址、端口、API 路径与是否托管本地前端）
bash sub-store-ctl.sh install

# 通过参数直接安装（默认纯后端模式，根路径 / 返回 404）
bash sub-store-ctl.sh install --addr 127.0.0.1 --port 3001 --api-path /mySecretPath

# 启用本地前端托管安装（单端口合并模式，需放行反代域名 CORS）
bash sub-store-ctl.sh install --addr 127.0.0.1 --port 3001 --api-path /mySecretPath --with-frontend --cors https://sub.example.com

# 已安装后开关本地前端
sub-store-ctl frontend enable --cors https://sub.example.com
sub-store-ctl frontend disable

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
| `--addr ADDR` | 安装时指定监听地址（`127.0.0.1` 或 `0.0.0.0`） | `127.0.0.1` |
| `--port PORT` | 安装时指定监听端口（单端口合并模式，范围 `1024-65535`） | `3001` |
| `--api-path PATH` | 安装时指定后端 API 密钥路径（仅允许 `/[A-Za-z0-9._-]+`，禁用 `/share`、`/api`、`/download`） | 随机生成 |
| `--with-frontend` | 启用本地前端静态文件托管（单端口合并模式） | 关闭 |
| `--no-frontend` | 显式禁用本地前端托管（纯后端模式，根路径 `/` 返回 `404`） | 默认 |
| `--cors ORIGINS` | 自定义 `SUB_STORE_CORS_ALLOWED_ORIGINS`（逗号分隔） | Sub-Store 默认值 |
| `LISTEN_ADDR` / `SUB_STORE_ADDR` | 同 `--addr`，未传 `--addr` 时生效 | `127.0.0.1` |
| `SUB_STORE_PORT` | 同 `--port`，未传 `--port` 时生效 | `3001` |
| `SUB_STORE_API_PATH` | 同 `--api-path`，未传 `--api-path` 时生效 | 随机生成 |
| `SUB_STORE_WITH_FRONTEND` | 是否启用本地前端（`1/0` 或 `true/false`），未传 `--with-frontend`/`--no-frontend` 时生效 | `0` |
| `SUB_STORE_CORS_ALLOWED_ORIGINS` | 同 `--cors`，未传 `--cors` 时生效 | Sub-Store 默认值 |
| `BACKUP_KEEP_COUNT` | 备份保留份数 | `7` |
| `-y`、`--yes` | 跳过 `restore` / `uninstall` 的交互确认，用于非交互场景 | 关闭 |

> `--api-port` 与 `SUB_STORE_API_PORT` 已废弃。脚本现统一采用单端口合并模式（`SUB_STORE_BACKEND_MERGE=true`），避免出现未受密钥路径保护的独立后端端口。

## 安全与反向代理

- **为什么默认使用单端口合并 + 纯后端模式**：启用 `SUB_STORE_BACKEND_MERGE=true` 且不设置 `SUB_STORE_FRONTEND_PATH` 时，根路径 `/`、未带密钥路径的 `/api/*` 与 `/download/*`、以及无有效令牌的 `/share/*` **全部返回 `404`**，从服务端杜绝直接访问域名即打开面板或读取数据的风险。
- **官方在线前端管理入口**：安装完成后，使用官方前端连接你的反代域名（默认 CORS 白名单已放行 `https://sub.xream.eu.org`）：
  `https://sub.xream.eu.org/?api=https://域名/<API路径>`
- **启用本地前端托管时的 CORS 必填要求与注意事项**：
  - 在单端口合并模式（`SUB_STORE_BACKEND_MERGE=true`）下，Vite 构建的 `<script type="module" crossorigin>` 与 `<link rel="stylesheet" crossorigin>` 即使同源也会发送 `Origin` 请求头，且后端 `POST/PUT/DELETE` 接口也会校验 `Origin`。
  - Sub-Store 默认 `SUB_STORE_CORS_ALLOWED_ORIGINS` **只包含官方域名**（`https://sub-store.vercel.app`、`http://substore.stash`、`https://substore.stash`、`https://sub.xream.eu.org`）。若通过自定义域名反代访问本地前端而未把该域名加入 `SUB_STORE_CORS_ALLOWED_ORIGINS`，会出现**直接访问 `/<API路径>` 能看到 JSON，但访问 `/?api=...` 前端空白或打不开**（静态 JS/CSS 返回 `403 CORS origin not allowed`）。
  - 使用 `--with-frontend --cors https://你的域名` 或 `sub-store-ctl frontend enable --cors https://你的域名` 可自动放行（后者会自动保留官方默认域名）。
  - 根路径 `/` 会返回前端页面，打开带 `?api=` 链接后浏览器会将后端地址缓存在 `localStorage.hostAPI`；无密钥路径的 `/api/*`、`/download/*` 与无令牌的 `/share/*` 仍返回 `404`。
- **环境变量真值坑位**：Sub-Store 对 `SUB_STORE_BACKEND_MERGE`、`SUB_STORE_BACKEND_PREFIX`、`SUB_STORE_FRONTEND_PATH` 按 JavaScript 非空字符串判断启用，如需禁用必须注释或删除对应行，**切勿写成 `false` 或 `0`**。

Nginx 反向代理示例：

```nginx
location / {
    proxy_pass http://127.0.0.1:3001;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

Caddy 反向代理示例：

```caddyfile
sub.example.com {
    reverse_proxy 127.0.0.1:3001
}
```

## 注意

- `backup` 只打包 `/opt/sub-store/data` 与 `/opt/sub-store/sub-store.env`（包含监听地址、端口、API 密钥路径及自定义环境变量）。`sub-store.service` 仅作为静态启动模板，不包含业务配置，因此不纳入备份。
- `upgrade` 只替换程序文件并刷新 `sub-store.service`（确保 `node` 路径最新），默认不覆盖自定义的 `sub-store.env`。但若检测到旧版双端口配置未启用 `SUB_STORE_BACKEND_MERGE` 或 `SUB_STORE_BACKEND_PREFIX`，交互模式下会引导迁移到单端口合并模式（推荐）或仅启用 `SUB_STORE_BACKEND_PREFIX=true`；非交互模式下会自动追加 `SUB_STORE_BACKEND_PREFIX=true` 立即阻断无密钥路径访问。
- `restore` 需在已安装 Sub-Store 的基础上执行，恢复时一并还原 `data/` 与 `sub-store.env`（兼容旧版双端口备份；恢复未加固的旧备份时会自动追加 `SUB_STORE_BACKEND_PREFIX=true`，若备份启用了本地前端且当前缺失前端文件则自动拉取）。非交互环境必须指定备份文件或 `--latest`，并附加 `-y`。
- `uninstall` 会在删除前自动将现有 `data/` 与 `sub-store.env` 备份到 `/root/backups/sub-store`，随后清理其余所有由脚本创建的文件、服务、临时目录及用户/组；系统 Node.js 运行环境保留不卸载；非交互环境必须附加 `-y`。
