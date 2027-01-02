#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Vaultwarden 原生二进制一键管理脚本（安装 / 升级 / 备份 / 恢复 / 卸载）
# 适用于 Debian / Ubuntu (x86_64 / arm64)，无需 Docker
# ==============================================================================

BASE_DIR="/opt/vaultwarden"
BIN_DIR="${BASE_DIR}/bin"
BIN_PATH="${BIN_DIR}/vaultwarden"
WEB_VAULT_DIR="${BASE_DIR}/web-vault"
DATA_DIR="${BASE_DIR}/data"
BACKUP_DIR="/root/backups/vaultwarden"
ENV_FILE="${BASE_DIR}/vaultwarden.env"

SERVICE_NAME="vaultwarden"
SERVICE_USER="vaultwarden"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
DEFAULT_ADDR="127.0.0.1"
DEFAULT_PORT="8000"
CLI_NAME="vaultwarden-ctl"
CLI_PATH="/usr/local/bin/${CLI_NAME}"
SCRIPT_URL="https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/vaultwarden/vaultwarden-ctl.sh"

GITHUB_REPO="dani-garcia/vaultwarden"
DOCKER_IMAGE="vaultwarden/server"
# https://github.com/dani-garcia/vaultwarden/wiki/Pre-built-binaries
EXTRACTOR_URL="https://raw.githubusercontent.com/jjlin/docker-image-extract/main/docker-image-extract"

TMP_DIR=""

# ---------------- 日志与清理 ----------------

log_info() { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
log_ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
log_err()  { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; }

die() {
  log_err "$*"
  exit 1
}

cleanup_tmp() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
  TMP_DIR=""
}

trap cleanup_tmp EXIT

new_work_dir() {
  if [[ -z "${TMP_DIR:-}" || ! -d "$TMP_DIR" ]]; then
    TMP_DIR="$(mktemp -d /var/tmp/vw-mgr.XXXXXX)"
    chmod 0700 "$TMP_DIR"
  fi
  mktemp -d "${TMP_DIR}/work.XXXXXX"
}

install_cli_shortcut() {
  local src="${BASH_SOURCE[0]:-}" tmp_cli=""
  mkdir -p "$(dirname "$CLI_PATH")"

  if [[ -n "$src" && -f "$src" && -s "$src" ]]; then
    if [[ "$src" -ef "$CLI_PATH" ]]; then
      chmod 0755 "$CLI_PATH"
      return 0
    fi
    install -m 0755 -o root -g root "$src" "$CLI_PATH"
    return 0
  fi

  tmp_cli="$(new_work_dir)/${CLI_NAME}"
  if curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 -o "$tmp_cli" "${SCRIPT_URL}?t=$(date +%s)" 2>/dev/null \
    && [[ -s "$tmp_cli" ]] \
    && bash -n "$tmp_cli" >/dev/null 2>&1; then
    install -m 0755 -o root -g root "$tmp_cli" "$CLI_PATH"
  else
    log_warn "未能自动写入全局命令 ${CLI_PATH}（不影响服务运行），可手动将脚本复制至该路径"
  fi
}

do_self_update() {
  local from_menu="${1:-0}" tmp_cli=""
  ensure_deps
  mkdir -p "$(dirname "$CLI_PATH")"
  tmp_cli="$(new_work_dir)/${CLI_NAME}"

  log_info "正在从远程仓库拉取最新管理脚本..."
  curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 -o "$tmp_cli" "${SCRIPT_URL}?t=$(date +%s)" \
    || die "下载最新管理脚本失败，请检查网络连接"
  [[ -s "$tmp_cli" ]] || die "下载的脚本文件为空"
  head -n 1 "$tmp_cli" | grep -q '^#!/usr/bin/env bash' \
    || die "下载的脚本格式异常（缺少 bash shebang）"
  bash -n "$tmp_cli" >/dev/null 2>&1 \
    || die "下载的脚本语法校验失败"

  if [[ -f "$CLI_PATH" ]] && cmp -s "$tmp_cli" "$CLI_PATH"; then
    chmod 0755 "$CLI_PATH"
    log_ok "全局管理脚本已是最新版本: ${CLI_PATH}"
    return 0
  fi

  install -m 0755 -o root -g root "$tmp_cli" "$CLI_PATH"
  log_ok "全局管理脚本已同步至最新版本: ${CLI_PATH}"

  if [[ "$from_menu" == "1" ]]; then
    cleanup_tmp
    log_info "正在重新加载新版菜单..."
    exec "$CLI_PATH"
  fi
  exit 0
}

# ---------------- 基础检查 ----------------

require_root() {
  [[ "$EUID" -eq 0 ]] || die "请使用 root 权限运行此脚本（例如：sudo bash $0）"
}

require_systemd() {
  [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1 \
    || die "当前系统未启用 systemd"
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) die "不支持的 CPU 架构: $(uname -m)（仅支持 amd64 / arm64）" ;;
  esac
}

ensure_deps() {
  local pkgs=() cmd
  for cmd in curl tar gzip sqlite3; do
    command -v "$cmd" >/dev/null 2>&1 || pkgs+=("$cmd")
  done
  [[ -f /etc/ssl/certs/ca-certificates.crt ]] || pkgs+=("ca-certificates")

  if [[ "${#pkgs[@]}" -gt 0 ]]; then
    log_info "安装缺失依赖: ${pkgs[*]}"
    command -v apt-get >/dev/null 2>&1 || die "仅支持 Debian / Ubuntu (apt-get)，请手动安装: ${pkgs[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq "${pkgs[@]}"
  fi
}

is_installed() {
  [[ -x "$BIN_PATH" && -f "$SERVICE_FILE" ]]
}

get_local_version() {
  if [[ -x "$BIN_PATH" ]]; then
    "$BIN_PATH" --version 2>/dev/null | awk '
      !found && tolower($1) == "vaultwarden" && NF >= 2 { ver = $2; found = 1 }
      NR == 1 && !found { ver = $2 }
      END { sub(/^v/, "", ver); if (ver != "") print ver }
    ' || true
  fi
}

get_configured_port() {
  local p=""
  if [[ -f "$ENV_FILE" ]]; then
    p="$(grep -E '^ROCKET_PORT=' "$ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)"
  fi
  echo "${p:-$DEFAULT_PORT}"
}

wait_service_ready() {
  local port i
  port="$(get_configured_port)"
  for (( i = 1; i <= 15; i++ )); do
    if systemctl is-failed --quiet "$SERVICE_NAME"; then
      return 1
    fi
    if systemctl is-active --quiet "$SERVICE_NAME" \
      && curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "http://127.0.0.1:${port}/alive" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}

get_latest_version() {
  local tag="" effective_url=""
  tag="$(curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null \
    | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | cut -d'"' -f4 || true)"

  if [[ -z "$tag" ]]; then
    effective_url="$(curl -fsSL --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' "https://github.com/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"
    if [[ "$effective_url" =~ /releases/tag/([^/?#]+) ]]; then
      tag="${BASH_REMATCH[1]}"
    fi
  fi

  [[ -n "$tag" ]] || die "无法从 GitHub 获取最新版本，请检查网络连接"
  echo "${tag#v}"
}

# ---------------- 核心：按官方 Wiki 使用 docker-image-extract 免 Docker 提取 ----------------

fetch_release() {
  local version="$1"
  local out_dir="$2"
  local arch platform image extractor bin_ver

  arch="$(detect_arch)"
  platform="linux/${arch}"
  image="${DOCKER_IMAGE}:${version}-alpine"
  extractor="${out_dir}/docker-image-extract"

  log_info "按官方 Wiki 使用 docker-image-extract 拉取 Vaultwarden v${version} (${platform})..."
  curl -fSL --retry 3 \
    -o "$extractor" \
    "$EXTRACTOR_URL" \
    || die "下载 docker-image-extract 失败"
  chmod 0755 "$extractor"

  log_info "正在从 Docker Hub 提取 ${image}（Alpine 静态构建）..."
  "$extractor" -p "$platform" -o "${out_dir}/extract" "$image" \
    || die "使用 docker-image-extract 提取 ${image} 失败"

  [[ -f "${out_dir}/extract/vaultwarden" ]] || die "未在镜像中找到 vaultwarden 二进制文件"
  [[ -f "${out_dir}/extract/web-vault/index.html" ]] || die "未在镜像中找到 web-vault 前端文件"

  chmod 0755 "${out_dir}/extract/vaultwarden"
  bin_ver="$("${out_dir}/extract/vaultwarden" --version 2>&1)" \
    || die "二进制校验失败（无法在当前系统运行）: ${bin_ver}"
  log_ok "二进制校验通过: ${bin_ver%%$'\n'*}"
}

write_systemd_unit() {
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Vaultwarden Server (Bitwarden Compatible)
Documentation=https://github.com/dani-garcia/vaultwarden
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${BASE_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${BIN_PATH}
Restart=on-failure
RestartSec=5s
LimitNOFILE=65535
TasksMax=256

NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${DATA_DIR}
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictRealtime=true

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$SERVICE_FILE"
  systemctl daemon-reload
}

# ---------------- 1. 一键安装 ----------------

do_install() {
  if is_installed; then
    log_warn "检测到 Vaultwarden 已安装在 ${BASE_DIR}（当前版本: $(get_local_version)）。"
    log_warn "如需更新请使用「升级」功能，避免覆盖现有数据。"
    return 0
  fi

  ensure_deps

  local domain addr="${LISTEN_ADDR:-}" addr_opt="" port
  while true; do
    read -r -p "请输入访问域名（例如 https://bw.example.com）: " domain
    domain="${domain// /}"
    domain="${domain%/}"
    if [[ -z "$domain" ]]; then
      log_warn "域名不能为空"
      continue
    fi
    if [[ "$domain" != https://* && "$domain" != http://* ]]; then
      domain="https://${domain}"
    fi
    break
  done

  if [[ -n "$addr" ]]; then
    [[ "$addr" == "127.0.0.1" || "$addr" == "0.0.0.0" ]] \
      || die "无效监听地址: ${addr}（仅支持 127.0.0.1 或 0.0.0.0）"
  else
    while true; do
      read -r -p "请选择监听地址 [1=本地 127.0.0.1 (默认), 2=公网 0.0.0.0]: " addr_opt
      case "${addr_opt:-1}" in
        1|127.0.0.1) addr="127.0.0.1"; break ;;
        2|0.0.0.0)   addr="0.0.0.0"; break ;;
        *) log_warn "请输入 1 (127.0.0.1) 或 2 (0.0.0.0)" ;;
      esac
    done
  fi

  while true; do
    read -r -p "请输入监听端口 [默认 ${DEFAULT_PORT}]: " port
    port="${port:-$DEFAULT_PORT}"
    if [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1024 && port <= 65535 )); then
      break
    fi
    log_warn "请输入 1024-65535 之间的有效端口号"
  done

  local latest_ver tmp_dir
  latest_ver="$(get_latest_version)"
  log_info "最新版本: v${latest_ver}"

  tmp_dir="$(new_work_dir)"
  fetch_release "$latest_ver" "$tmp_dir"

  if ! getent group "$SERVICE_USER" >/dev/null 2>&1; then
    groupadd --system "$SERVICE_USER"
  fi
  if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --gid "$SERVICE_USER" --shell /usr/sbin/nologin "$SERVICE_USER"
    log_info "已创建系统用户与同名组: ${SERVICE_USER}"
  fi

  mkdir -p "$BIN_DIR" "$DATA_DIR"
  chown root:"$SERVICE_USER" "$BASE_DIR" "$BIN_DIR"
  chmod 0750 "$BASE_DIR"
  chmod 0755 "$BIN_DIR"
  chown "$SERVICE_USER":"$SERVICE_USER" "$DATA_DIR"
  chmod 0700 "$DATA_DIR"

  cp -f "${tmp_dir}/extract/vaultwarden" "$BIN_PATH"
  chown root:root "$BIN_PATH"
  chmod 0755 "$BIN_PATH"

  rm -rf "$WEB_VAULT_DIR"
  cp -a "${tmp_dir}/extract/web-vault" "$WEB_VAULT_DIR"
  chown -R root:"$SERVICE_USER" "$WEB_VAULT_DIR"
  chmod -R u=rwX,g=rX,o= "$WEB_VAULT_DIR"

  cat > "$ENV_FILE" <<EOF
# Vaultwarden 环境变量配置
DOMAIN=${domain}
ROCKET_ADDRESS=${addr}
ROCKET_PORT=${port}
DATA_FOLDER=${DATA_DIR}
WEB_VAULT_FOLDER=${WEB_VAULT_DIR}
WEB_VAULT_ENABLED=true

# 首次注册完个人账号后，强烈建议改为 false 并重启服务（systemctl restart vaultwarden）
SIGNUPS_ALLOWED=true
INVITATIONS_ALLOWED=false

# 如需开启 /admin 管理后台，请运行：
#   ${BIN_PATH} hash
# 然后取消下行注释并填入生成的 Argon2id 哈希（保留单引号）：
# ADMIN_TOKEN='\$argon2id\$...'
EOF
  chown root:"$SERVICE_USER" "$ENV_FILE"
  chmod 0640 "$ENV_FILE"

  write_systemd_unit
  systemctl enable --now "$SERVICE_NAME"

  if wait_service_ready; then
    install_cli_shortcut
    local host_only="${domain#https://}"
    host_only="${host_only#http://}"
    echo
    log_ok "Vaultwarden v${latest_ver} 安装并启动成功！"
    echo "------------------------------------------------------------"
    echo "部署目录 : ${BASE_DIR}"
    echo "配置文件 : ${ENV_FILE}"
    echo "监听地址 : ${addr}:${port}"
    [[ -x "$CLI_PATH" ]] && echo "快捷命令 : ${CLI_NAME} (${CLI_PATH})"
    echo
    echo "Caddy 反代配置示例（直接追加到 /etc/caddy/Caddyfile）："
    echo "  ${host_only} {"
    echo "      encode zstd gzip"
    echo "      reverse_proxy 127.0.0.1:${port}"
    echo "  }"
    echo
    echo "安全提示：完成个人账号注册后，请将 ${ENV_FILE} 中的"
    echo "          SIGNUPS_ALLOWED=true 改为 false，并执行："
    echo "          systemctl restart ${SERVICE_NAME}"
    echo "------------------------------------------------------------"
  else
    log_err "服务启动失败，最近日志："
    journalctl -u "$SERVICE_NAME" -n 25 --no-pager || true
    exit 1
  fi
}

# ---------------- 2. 备份（供手动 / 升级前 / 卸载前复用） ----------------

create_backup() {
  local tag="${1:-manual}"
  local allow_no_db="${2:-0}"
  local restart_after="${3:-1}"

  if [[ ! -f "${DATA_DIR}/db.sqlite3" ]]; then
    if [[ "$allow_no_db" == "1" ]]; then
      if [[ ! -f "$ENV_FILE" ]] && { [[ ! -d "$DATA_DIR" ]] || [[ -z "$(ls -A "$DATA_DIR" 2>/dev/null || true)" ]]; }; then
        log_info "未检测到现有数据或配置文件，跳过备份。"
        return 0
      fi
    else
      die "未找到数据库文件: ${DATA_DIR}/db.sqlite3"
    fi
  fi

  ensure_deps
  mkdir -p "$BACKUP_DIR"
  chmod 0700 "$BACKUP_DIR"

  local ts local_ver ver backup_file tmp_dir stage_dir was_active=0
  ts="$(date +%Y%m%d-%H%M%S)"
  local_ver="$(get_local_version)"
  local_ver="${local_ver//[^A-Za-z0-9._-]/}"
  ver="${local_ver:+v${local_ver}}"
  ver="${ver:-unknown}"
  backup_file="${BACKUP_DIR}/vw-backup-${ver}-${ts}.tar.gz"
  tmp_dir="$(new_work_dir)"
  stage_dir="${tmp_dir}/stage"
  mkdir -p "${stage_dir}/data"

  if systemctl is-active --quiet "$SERVICE_NAME"; then
    was_active=1
    log_info "暂停 Vaultwarden 服务以执行一致性备份..."
    systemctl stop "$SERVICE_NAME"
  fi

  local backup_err=""
  if [[ -f "${DATA_DIR}/db.sqlite3" ]]; then
    sqlite3 "${DATA_DIR}/db.sqlite3" ".timeout 10000" ".backup '${stage_dir}/data/db.sqlite3'" \
      || backup_err="SQLite 数据库备份失败"
  fi

  # 备份关键密钥、配置和附件（跳过 icon_cache 和 tmp）
  if [[ -z "$backup_err" ]]; then
    local item
    for item in config.json attachments sends; do
      if [[ -e "${DATA_DIR}/${item}" ]]; then
        if ! cp -a "${DATA_DIR}/${item}" "${stage_dir}/data/"; then
          backup_err="复制数据项 ${item} 失败"
          break
        fi
      fi
    done
  fi

  if [[ -z "$backup_err" && -d "$DATA_DIR" ]]; then
    local key_files=()
    shopt -s nullglob
    key_files=("${DATA_DIR}"/rsa_key*)
    shopt -u nullglob
    if (( ${#key_files[@]} > 0 )); then
      cp -a "${key_files[@]}" "${stage_dir}/data/" || backup_err="复制 RSA 密钥文件失败"
    fi
  fi

  if [[ -z "$backup_err" && -f "$ENV_FILE" ]]; then
    cp -a "$ENV_FILE" "${stage_dir}/vaultwarden.env" || backup_err="复制环境配置文件失败"
  fi

  if [[ -z "$backup_err" ]]; then
    cat > "${stage_dir}/metadata.txt" <<EOF || backup_err="写入备份元数据失败"
backup_time=${ts}
backup_tag=${tag}
vaultwarden_version=${local_ver}
hostname=$(hostname -f 2>/dev/null || hostname)
EOF
  fi

  if [[ -z "$backup_err" ]]; then
    tar -czf "$backup_file" -C "$stage_dir" . || backup_err="打包备份文件失败"
  fi

  if [[ -z "$backup_err" ]]; then
    chmod 0600 "$backup_file"
    tar -tzf "$backup_file" >/dev/null || backup_err="备份压缩包完整性校验失败"
  fi

  rm -rf "$tmp_dir"

  if [[ -n "$backup_err" ]]; then
    rm -f "$backup_file"
    (( was_active == 1 )) && { systemctl start "$SERVICE_NAME" || true; }
    die "$backup_err"
  fi

  local size
  size="$(du -h "$backup_file" | awk '{print $1}')"
  log_ok "备份完成: ${backup_file} (${size})"

  if (( restart_after == 1 && was_active == 1 )); then
    systemctl start "$SERVICE_NAME"
    wait_service_ready || die "备份后重启服务异常，请检查: journalctl -u ${SERVICE_NAME} -n 30 --no-pager"
  fi
}

do_backup() {
  is_installed || die "未检测到已安装的 Vaultwarden"
  create_backup "manual"
  log_warn "备份内含密钥与环境配置，请务必通过 scp/rclone 同步到异地妥善保管。"
}

# ---------------- 3. 升级 ----------------

do_upgrade() {
  is_installed || die "未检测到已安装的 Vaultwarden，请先安装"
  ensure_deps

  local local_ver latest_ver ans
  local_ver="$(get_local_version)"
  latest_ver="$(get_latest_version)"

  log_info "当前版本: v${local_ver:-unknown}"
  log_info "最新版本: v${latest_ver}"

  if [[ "$local_ver" == "$latest_ver" ]]; then
    read -r -p "当前已是最新版本，是否仍要强制重新拉取覆盖？[y/N]: " ans
    [[ "${ans,,}" == "y" ]] || return 0
  fi

  local tmp_dir
  tmp_dir="$(new_work_dir)"
  fetch_release "$latest_ver" "$tmp_dir"

  if [[ -f "${DATA_DIR}/db.sqlite3" ]]; then
    log_info "升级前自动执行停服备份..."
    create_backup "pre-upgrade" 0 0
  fi

  log_info "切换新版本..."
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    systemctl stop "$SERVICE_NAME"
  fi

  mkdir -p "${tmp_dir}/rollback"
  [[ -f "$BIN_PATH" ]] && cp -a "$BIN_PATH" "${tmp_dir}/rollback/vaultwarden"
  [[ -d "$WEB_VAULT_DIR" ]] && cp -a "$WEB_VAULT_DIR" "${tmp_dir}/rollback/web-vault"

  cp -f "${tmp_dir}/extract/vaultwarden" "$BIN_PATH"
  chown root:root "$BIN_PATH"
  chmod 0755 "$BIN_PATH"

  rm -rf "$WEB_VAULT_DIR"
  cp -a "${tmp_dir}/extract/web-vault" "$WEB_VAULT_DIR"
  chown -R root:"$SERVICE_USER" "$WEB_VAULT_DIR"
  chmod -R u=rwX,g=rX,o= "$WEB_VAULT_DIR"

  systemctl start "$SERVICE_NAME"

  if wait_service_ready; then
    log_ok "升级成功！当前运行版本: v$(get_local_version)"
  else
    log_err "新版本启动失败，正在自动回滚二进制和 Web Vault..."
    journalctl -u "$SERVICE_NAME" -n 20 --no-pager || true
    systemctl stop "$SERVICE_NAME" 2>/dev/null || true

    [[ -f "${tmp_dir}/rollback/vaultwarden" ]] && cp -a "${tmp_dir}/rollback/vaultwarden" "$BIN_PATH"
    if [[ -d "${tmp_dir}/rollback/web-vault" ]]; then
      rm -rf "$WEB_VAULT_DIR"
      cp -a "${tmp_dir}/rollback/web-vault" "$WEB_VAULT_DIR"
    fi
    systemctl start "$SERVICE_NAME" || true
    die "升级已回滚。如数据库已发生迁移，请使用刚才升级前的备份执行恢复。"
  fi
}

# ---------------- 4. 恢复备份 ----------------

do_restore() {
  is_installed || die "未检测到已安装的 Vaultwarden，请先安装基础程序后再恢复数据"
  ensure_deps

  local backups=()
  if [[ -d "$BACKUP_DIR" ]]; then
    while IFS= read -r f; do
      backups+=("$f")
    done < <(ls -1t "${BACKUP_DIR}"/vw-backup-*-*.tar.gz 2>/dev/null || true)
  fi

  local archive=""
  if [[ "${#backups[@]}" -gt 0 ]]; then
    echo "在 ${BACKUP_DIR} 中找到以下备份："
    local idx=1
    local b sz
    for b in "${backups[@]}"; do
      sz="$(du -h "$b" | awk '{print $1}')"
      printf '  [%d] %s (%s)\n' "$idx" "$(basename "$b")" "$sz"
      idx=$((idx + 1))
    done
    echo "  [0] 手动输入其他路径的 .tar.gz 备份文件"
    echo

    local choice
    read -r -p "请选择编号 [1-${#backups[@]}, 或 0]: " choice
    if [[ "$choice" == "0" ]]; then
      read -r -p "请输入备份文件完整路径: " archive
    elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#backups[@]} )); then
      archive="${backups[$((choice - 1))]}"
    else
      die "无效选择"
    fi
  else
    log_warn "${BACKUP_DIR} 中暂无本地备份。"
    read -r -p "请输入备份文件完整路径（.tar.gz）: " archive
  fi

  [[ -f "$archive" ]] || die "备份文件不存在: ${archive}"

  local tmp_dir restore_dir
  tmp_dir="$(new_work_dir)"
  restore_dir="${tmp_dir}/restore"
  mkdir -p "$restore_dir"

  log_info "正在解压并校验备份完整性..."
  tar -xzf "$archive" -C "$restore_dir" || die "解压备份文件失败"
  [[ -f "${restore_dir}/data/db.sqlite3" ]] || die "无效的备份包：缺少 data/db.sqlite3"

  local integrity
  integrity="$(sqlite3 "${restore_dir}/data/db.sqlite3" "PRAGMA integrity_check;" 2>&1 || true)"
  [[ "$integrity" == "ok" ]] || die "备份数据库完整性检查失败: ${integrity}"
  log_ok "备份数据库完整性校验通过 (PRAGMA integrity_check = ok)"

  if [[ -f "${restore_dir}/metadata.txt" ]]; then
    echo "--- 备份元信息 ---"
    cat "${restore_dir}/metadata.txt"
    echo "------------------"
  fi

  local confirm restore_env="n"
  read -r -p "确认用此备份覆盖当前 Vaultwarden 数据？输入 yes 继续: " confirm
  [[ "$confirm" == "yes" ]] || { log_info "已取消恢复"; return 0; }

  if [[ -f "${restore_dir}/vaultwarden.env" ]]; then
    read -r -p "是否同时恢复备份中的 vaultwarden.env 配置文件？[Y/n]: " restore_env
    restore_env="${restore_env:-y}"
  fi

  log_info "停止 Vaultwarden 服务..."
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    systemctl stop "$SERVICE_NAME"
  fi

  # 必须彻底清空旧 data 目录（特别是残留的 db.sqlite3-wal / db.sqlite3-shm）
  mkdir -p "$DATA_DIR"
  find "$DATA_DIR" -mindepth 1 -delete
  cp -a "${restore_dir}/data/." "${DATA_DIR}/"
  chown -R "$SERVICE_USER":"$SERVICE_USER" "$DATA_DIR"
  chmod 0700 "$DATA_DIR"

  if [[ "${restore_env,,}" == "y" && -f "${restore_dir}/vaultwarden.env" ]]; then
    cp -f "${restore_dir}/vaultwarden.env" "$ENV_FILE"
    chown root:"$SERVICE_USER" "$ENV_FILE"
    chmod 0640 "$ENV_FILE"
    log_info "已恢复 vaultwarden.env"
  fi

  log_info "重新启动 Vaultwarden 服务..."
  systemctl start "$SERVICE_NAME"

  if wait_service_ready; then
    log_ok "备份恢复成功，服务运行正常！"
  else
    log_err "恢复后服务启动失败，最近日志："
    journalctl -u "$SERVICE_NAME" -n 25 --no-pager || true
    exit 1
  fi
}

# ---------------- 5. 卸载 ----------------

do_uninstall() {
  if ! is_installed \
    && [[ ! -d "$BASE_DIR" ]] \
    && [[ ! -f "$SERVICE_FILE" ]] \
    && [[ ! -d "${SERVICE_FILE}.d" ]] \
    && [[ ! -f "$CLI_PATH" ]] \
    && ! id -u "$SERVICE_USER" >/dev/null 2>&1 \
    && ! getent group "$SERVICE_USER" >/dev/null 2>&1; then
    log_warn "系统上未检测到 Vaultwarden 安装或残留。"
    return 0
  fi

  local confirm
  log_warn "此操作将彻底停止并移除以下内容："
  echo "  1. systemd 服务：${SERVICE_FILE}"
  echo "  2. 安装与全部数据目录：${BASE_DIR}"
  echo "  3. 系统用户与同名用户组：${SERVICE_USER}"
  echo "  4. 全局快捷命令：${CLI_PATH}"
  echo "  * 卸载前将自动备份现有数据至 ${BACKUP_DIR}，且备份目录保留不删除。"
  read -r -p "确认卸载请输入 UNINSTALL: " confirm
  [[ "$confirm" == "UNINSTALL" ]] || { log_info "已取消卸载"; return 0; }

  log_info "停止服务并执行卸载前自动备份..."
  systemctl stop "$SERVICE_NAME" 2>/dev/null || true
  create_backup "pre-uninstall" 1 0

  systemctl disable --now "$SERVICE_NAME" 2>/dev/null || true
  if [[ -f "$SERVICE_FILE" || -d "${SERVICE_FILE}.d" ]]; then
    rm -rf "$SERVICE_FILE" "${SERVICE_FILE}.d"
  fi
  systemctl daemon-reload
  systemctl reset-failed "$SERVICE_NAME" 2>/dev/null || true

  if [[ -d "$BASE_DIR" ]]; then
    rm -rf "$BASE_DIR"
    log_info "已彻底删除目录: ${BASE_DIR}"
  fi

  cleanup_tmp
  rm -rf /var/tmp/vw-mgr.* 2>/dev/null || true

  if [[ -f "$CLI_PATH" ]]; then
    rm -f "$CLI_PATH"
    log_info "已删除全局快捷命令: ${CLI_PATH}"
  fi

  local has_warn=0
  if id -u "$SERVICE_USER" >/dev/null 2>&1; then
    if userdel "$SERVICE_USER" 2>/dev/null || ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
      log_info "已删除系统用户: ${SERVICE_USER}"
    else
      log_warn "删除系统用户 ${SERVICE_USER} 失败（可能仍有残留进程占用，请运行 ps -u ${SERVICE_USER} 排查）"
      has_warn=1
    fi
  fi

  if getent group "$SERVICE_USER" >/dev/null 2>&1; then
    if groupdel "$SERVICE_USER" 2>/dev/null || ! getent group "$SERVICE_USER" >/dev/null 2>&1; then
      log_info "已删除同名用户组: ${SERVICE_USER}"
    else
      log_warn "删除用户组 ${SERVICE_USER} 失败（请手动检查 /etc/passwd 与 /etc/group）"
      has_warn=1
    fi
  fi

  if (( has_warn == 1 )); then
    log_warn "Vaultwarden 核心文件与服务已移除，但存在上述未清理项，请按提示排查。"
    exit 1
  fi

  log_ok "Vaultwarden 卸载完成（备份目录 ${BACKUP_DIR} 已保留）。请记得手动清理 Caddy / Nginx 中的反代配置。"
}

# ---------------- 6. 查看状态 ----------------

do_status() {
  if ! is_installed; then
    log_warn "Vaultwarden 尚未安装。"
    return 0
  fi

  local state ver mem_bytes mem_mb domain addr port data_size backup_cnt
  state="$(systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)"
  ver="$(get_local_version)"
  mem_bytes="$(systemctl show -p MemoryCurrent --value "$SERVICE_NAME" 2>/dev/null || echo "")"
  if [[ "$mem_bytes" =~ ^[0-9]+$ ]]; then
    mem_mb="$(( mem_bytes / 1024 / 1024 )) MB"
  else
    mem_mb="N/A"
  fi
  domain="$(grep -E '^DOMAIN=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- || echo "N/A")"
  addr="$(grep -E '^ROCKET_ADDRESS=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- || echo "$DEFAULT_ADDR")"
  port="$(grep -E '^ROCKET_PORT=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- || echo "N/A")"
  data_size="$(du -sh "$DATA_DIR" 2>/dev/null | awk '{print $1}' || echo "0")"
  local backups_arr=()
  shopt -s nullglob
  backups_arr=("${BACKUP_DIR}"/vw-backup-*-*.tar.gz)
  shopt -u nullglob
  backup_cnt="${#backups_arr[@]}"

  echo "=========================================="
  echo "  Vaultwarden 运行状态"
  echo "=========================================="
  echo "运行状态 : ${state}"
  echo "当前版本 : v${ver:-unknown}"
  echo "内存占用 : ${mem_mb}"
  echo "访问域名 : ${domain}"
  echo "监听地址 : ${addr}:${port}"
  echo "数据大小 : ${data_size}"
  echo "本地备份 : ${backup_cnt} 份 (${BACKUP_DIR})"
  echo "=========================================="
}

# ---------------- 交互菜单与入口 ----------------

show_menu() {
  while true; do
    echo
    echo "=========================================="
    echo "   Vaultwarden 原生二进制管理脚本"
    echo "=========================================="
    echo "  1) 一键安装"
    echo "  2) 升级到最新版"
    echo "  3) 立即备份数据"
    echo "  4) 从备份恢复"
    echo "  5) 查看状态"
    echo "  6) 查看实时日志 (Ctrl+C 退出)"
    echo "  7) 卸载 Vaultwarden"
    echo "  8) 更新管理脚本 (${CLI_NAME})"
    echo "  0) 退出"
    echo "=========================================="
    local opt
    read -r -p "请选择操作 [0-8]: " opt || break
    case "$opt" in
      1) do_install ;;
      2) do_upgrade ;;
      3) do_backup ;;
      4) do_restore ;;
      5) do_status ;;
      6) journalctl -u "$SERVICE_NAME" -f --no-pager || true ;;
      7) do_uninstall ;;
      8) do_self_update 1 ;;
      0) exit 0 ;;
      *) log_warn "无效选项: ${opt}" ;;
    esac
  done
}

main() {
  require_root
  require_systemd
  case "${1:-}" in
    "")        show_menu ;;
    install)   do_install ;;
    upgrade)   do_upgrade ;;
    backup)    do_backup ;;
    restore)   do_restore ;;
    status)    do_status ;;
    uninstall)                 do_uninstall ;;
    self-update|update-script) do_self_update ;;
    *)
      echo "用法: $0 [install|upgrade|backup|restore|status|uninstall|self-update]"
      exit 1
      ;;
  esac
}

main "$@"