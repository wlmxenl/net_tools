#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VanNav 原生二进制一键管理脚本（安装 / 检测 / 升级 / 备份 / 恢复 / 卸载）
# 适用于 Debian / Ubuntu (x86_64 / arm64)
# ==============================================================================

APP_NAME="van-nav"
APP_USER="van-nav"
INSTALL_DIR="/opt/van-nav"
BIN_PATH="${INSTALL_DIR}/van-nav"
DATA_DIR="${INSTALL_DIR}/data"
VERSION_FILE="${INSTALL_DIR}/.version"
SERVICE_FILE="/etc/systemd/system/${APP_NAME}.service"
BACKUP_DIR="/root/backups/van-nav"
BACKUP_KEEP_COUNT="${BACKUP_KEEP_COUNT:-7}"
CLI_NAME="van-nav-ctl"
CLI_PATH="/usr/local/bin/${CLI_NAME}"
SCRIPT_URL="https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/van-nav/van-nav-ctl.sh"
DEFAULT_ADDR="127.0.0.1"
DEFAULT_PORT="6412"
GITHUB_REPO="mereithhh/van-nav"

TMP_DIR=""
LATEST_TAG=""
DOWNLOAD_URL=""
CHECKSUMS_URL=""
LAST_BACKUP_FILE=""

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
    TMP_DIR="$(mktemp -d /var/tmp/van-nav-mgr.XXXXXX)"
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
  [[ "$EUID" -eq 0 ]] || die "请使用 root 权限运行（例如：sudo bash $0 $*）"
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
  local pkgs=()
  command -v curl >/dev/null 2>&1 || pkgs+=("curl")
  command -v tar >/dev/null 2>&1 || pkgs+=("tar")
  command -v gzip >/dev/null 2>&1 || pkgs+=("gzip")
  if ! command -v sha256sum >/dev/null 2>&1 || ! command -v od >/dev/null 2>&1; then
    pkgs+=("coreutils")
  fi
  [[ -f /etc/ssl/certs/ca-certificates.crt ]] || pkgs+=("ca-certificates")

  if [[ "${#pkgs[@]}" -gt 0 ]]; then
    log_info "安装缺失依赖: ${pkgs[*]}"
    command -v apt-get >/dev/null 2>&1 || die "仅支持 Debian / Ubuntu (apt-get)，请手动安装: ${pkgs[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq "${pkgs[@]}"
  fi
}

ensure_unzip() {
  if ! command -v unzip >/dev/null 2>&1; then
    log_info "安装缺失依赖: unzip"
    command -v apt-get >/dev/null 2>&1 || die "请手动安装 unzip 后重试"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq unzip
  fi
}

is_installed() {
  [[ -x "$BIN_PATH" && -f "$SERVICE_FILE" ]]
}

get_local_version() {
  local ver="" port=""
  if [[ -f "$VERSION_FILE" ]]; then
    ver="$(head -n 1 "$VERSION_FILE" | tr -d '[:space:]' || true)"
  fi
  if [[ -z "$ver" ]] && systemctl is-active --quiet "$APP_NAME" 2>/dev/null; then
    port="$(get_service_env "VAN_NAV_PORT" "$DEFAULT_PORT")"
    ver="$(curl -fsS --connect-timeout 2 --max-time 3 "http://127.0.0.1:${port}/api/version" 2>/dev/null \
      | grep -oE '"version"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | cut -d'"' -f4 || true)"
    if [[ -n "$ver" && "$ver" != v* ]]; then
      ver="v${ver}"
    fi
  fi
  echo "$ver"
}

write_local_version() {
  local ver="$1"
  printf '%s\n' "$ver" > "$VERSION_FILE"
  chown root:root "$VERSION_FILE"
  chmod 0644 "$VERSION_FILE"
}

get_service_env() {
  local key="$1" default_val="$2" val=""
  if [[ -f "$SERVICE_FILE" ]]; then
    val="$(sed -nE "s/^[[:space:]]*Environment=\"?${key}=([^\"]*)\"?[[:space:]]*$/\1/p" "$SERVICE_FILE" | tail -n 1 || true)"
  fi
  echo "${val:-$default_val}"
}

wait_service_ready() {
  local port i
  port="$(get_service_env "VAN_NAV_PORT" "$DEFAULT_PORT")"

  for (( i = 1; i <= 20; i++ )); do
    if systemctl is-failed --quiet "$APP_NAME"; then
      return 1
    fi
    if systemctl is-active --quiet "$APP_NAME" \
      && curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "http://127.0.0.1:${port}/healthz" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}

validate_addr() {
  [[ "$1" == "127.0.0.1" || "$1" == "0.0.0.0" ]]
}

validate_port() {
  local p="$1"
  [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1024 && p <= 65535 ))
}

is_valid_elf_for_arch() {
  local file="$1" arch="$2" magic machine expected_machine
  [[ -f "$file" && -s "$file" ]] || return 1
  magic="$(od -An -N4 -tx1 "$file" 2>/dev/null | tr -d ' \n' || true)"
  [[ "$magic" == "7f454c46" ]] || return 1
  machine="$(od -An -j18 -N2 -tx1 "$file" 2>/dev/null | tr -d ' \n' || true)"
  case "$arch" in
    amd64) expected_machine="3e00" ;;
    arm64) expected_machine="b700" ;;
    *) return 1 ;;
  esac
  [[ "$machine" == "$expected_machine" ]]
}

# ---------------- 版本获取与二进制下载 ----------------

fetch_latest_release() {
  ensure_deps
  local arch arch_regex goreleaser_arch api_json="" urls="" effective_url="" candidate="" tag_nov="" fallback_checksums=""
  arch="$(detect_arch)"
  case "$arch" in
    amd64) arch_regex='(amd64|x86_64)'; goreleaser_arch='x86_64' ;;
    arm64) arch_regex='(arm64|aarch64)'; goreleaser_arch='arm64' ;;
  esac

  LATEST_TAG=""
  DOWNLOAD_URL=""
  CHECKSUMS_URL=""

  log_info "获取 VanNav 最新版本信息 (${arch})..."
  api_json="$(curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"
  if [[ -n "$api_json" ]]; then
    LATEST_TAG="$(printf '%s' "$api_json" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | cut -d'"' -f4 || true)"
    urls="$(printf '%s' "$api_json" | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"https://[^"]+"' | cut -d'"' -f4 || true)"
    DOWNLOAD_URL="$(printf '%s\n' "$urls" \
      | grep -iE "linux[_-]${arch_regex}" \
      | grep -viE '(extension|newtab)|\.(sha256|sha512|md5|sig|asc|txt|deb|rpm|apk)$' \
      | head -n 1 || true)"
    CHECKSUMS_URL="$(printf '%s\n' "$urls" \
      | grep -iE '/(checksums|sha256sums)(\.txt)?$' \
      | head -n 1 || true)"
  fi

  if [[ -z "$LATEST_TAG" || -z "$DOWNLOAD_URL" ]]; then
    effective_url="$(curl -fsSL --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' "https://github.com/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"
    if [[ "$effective_url" =~ /releases/tag/([^/?#]+) ]]; then
      LATEST_TAG="${BASH_REMATCH[1]}"
      tag_nov="${LATEST_TAG#v}"
      for candidate in \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav_${tag_nov}_Linux_${goreleaser_arch}.tar.gz" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav_${LATEST_TAG}_Linux_${goreleaser_arch}.tar.gz" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav_${tag_nov}_linux_${arch}.tar.gz" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav_${LATEST_TAG}_linux_${arch}.tar.gz" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav-linux-${arch}.tar.gz" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/van-nav-linux-${arch}" \
        "https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/nav-linux-${arch}"; do
        if curl -fsIL --connect-timeout 8 --max-time 15 -o /dev/null "$candidate" 2>/dev/null; then
          DOWNLOAD_URL="$candidate"
          break
        fi
      done
    fi
  fi

  if [[ -z "$CHECKSUMS_URL" && -n "$LATEST_TAG" ]]; then
    fallback_checksums="https://github.com/${GITHUB_REPO}/releases/download/${LATEST_TAG}/checksums.txt"
    if curl -fsIL --connect-timeout 8 --max-time 15 -o /dev/null "$fallback_checksums" 2>/dev/null; then
      CHECKSUMS_URL="$fallback_checksums"
    fi
  fi

  [[ -n "$LATEST_TAG" && -n "$DOWNLOAD_URL" ]] \
    || die "无法获取适用于 linux_${arch} 的最新版本信息，请检查网络或上游 Release 资产命名"
}

download_binary() {
  local target_out="$1"
  local arch work_dir asset_name downloaded checksums_file expected_sha actual_sha extracted_bin="" f
  arch="$(detect_arch)"
  work_dir="$(new_work_dir)"
  asset_name="$(basename "$DOWNLOAD_URL")"
  downloaded="${work_dir}/${asset_name}"
  checksums_file="${work_dir}/checksums.txt"

  log_info "下载 ${DOWNLOAD_URL}..."
  curl -fL --retry 2 --connect-timeout 15 --max-time 300 -o "$downloaded" "$DOWNLOAD_URL" \
    || die "下载二进制文件失败"

  if [[ -n "$CHECKSUMS_URL" ]]; then
    curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 -o "$checksums_file" "$CHECKSUMS_URL" \
      || die "下载 checksums 文件失败"
    expected_sha="$(awk -v f="$asset_name" '$2 == f || $2 == "*"f {print tolower($1); exit}' "$checksums_file" || true)"
    [[ -n "$expected_sha" ]] || die "checksums 文件中未找到 ${asset_name}"
    actual_sha="$(sha256sum "$downloaded" | awk '{print tolower($1)}')"
    [[ "$actual_sha" == "$expected_sha" ]] || die "SHA256 校验失败（期望 ${expected_sha}，实际 ${actual_sha}）"
    log_ok "SHA256 校验通过"
  else
    log_warn "上游 Release 未提供 checksums 文件，跳过 SHA256 校验"
  fi

  case "$asset_name" in
    *.tar.gz|*.tgz)
      mkdir -p "${work_dir}/extract"
      tar -xzf "$downloaded" --no-same-owner --no-same-permissions -C "${work_dir}/extract"
      ;;
    *.zip)
      ensure_unzip
      mkdir -p "${work_dir}/extract"
      unzip -q "$downloaded" -d "${work_dir}/extract"
      ;;
    *)
      extracted_bin="$downloaded"
      ;;
  esac

  if [[ -z "$extracted_bin" ]]; then
    extracted_bin="$(find "${work_dir}/extract" -maxdepth 3 -type f \( -name 'van-nav' -o -name 'nav' \) | head -n 1 || true)"
    if [[ -z "$extracted_bin" ]]; then
      while IFS= read -r f; do
        if is_valid_elf_for_arch "$f" "$arch"; then
          extracted_bin="$f"
          break
        fi
      done < <(find "${work_dir}/extract" -maxdepth 3 -type f 2>/dev/null || true)
    fi
  fi

  [[ -n "$extracted_bin" && -f "$extracted_bin" ]] || die "未找到有效的 VanNav 可执行文件"
  is_valid_elf_for_arch "$extracted_bin" "$arch" \
    || die "二进制校验失败：不是适用于 linux/${arch} 的有效 ELF 可执行文件"

  install -m 0755 -o root -g root "$extracted_bin" "$target_out"
  rm -rf "$work_dir"
}

write_systemd_unit() {
  local addr="${1:-$DEFAULT_ADDR}"
  local port="${2:-$DEFAULT_PORT}"
  local help_out="" exec_cmd="${BIN_PATH}" host_supported=0

  help_out="$(timeout 3 "$BIN_PATH" -h 2>&1 || true)"
  if grep -qE '(^|[[:space:]])--?port([[:space:]=]|$)' <<< "$help_out"; then
    exec_cmd="${exec_cmd} -port ${port}"
  fi
  if grep -qE '(^|[[:space:]])--?host([[:space:]=]|$)' <<< "$help_out"; then
    exec_cmd="${exec_cmd} -host ${addr}"
    host_supported=1
  elif grep -qE '(^|[[:space:]])--?addr([[:space:]=]|$)' <<< "$help_out"; then
    exec_cmd="${exec_cmd} -addr ${addr}"
    host_supported=1
  fi
  if grep -qE '(^|[[:space:]])--?db([[:space:]=]|$)' <<< "$help_out"; then
    exec_cmd="${exec_cmd} -db ${DATA_DIR}/nav.db"
  fi

  if (( host_supported == 0 )) && [[ "$addr" == "127.0.0.1" ]]; then
    log_warn "当前 VanNav 二进制未提供 -host/-addr 绑定参数，服务将默认监听 :${port}（如走反代请在防火墙封禁外部访问端口 ${port}）"
  fi

  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=VanNav Personal Navigation Service
Documentation=https://github.com/mereithhh/van-nav
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
WorkingDirectory=${INSTALL_DIR}
ExecStart=${exec_cmd}
Environment="GIN_MODE=release"
Environment="PORT=${port}"
Environment="VAN_NAV_ADDR=${addr}"
Environment="VAN_NAV_PORT=${port}"

Restart=on-failure
RestartSec=5s

NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=${DATA_DIR}

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$SERVICE_FILE"
  systemctl daemon-reload
}

# ---------------- 1. 安装 ----------------

do_install() {
  local cli_addr="${1:-${LISTEN_ADDR:-${VAN_NAV_ADDR:-}}}"
  local cli_port="${2:-${VAN_NAV_PORT:-}}"
  if is_installed; then
    log_warn "检测到 VanNav 已安装在 ${INSTALL_DIR}（当前版本: $(get_local_version)）。"
    log_warn "如需更新请使用 upgrade，如需重装请先执行 uninstall。"
    return 0
  fi

  local addr="$cli_addr" port="$cli_port" addr_opt=""

  if [[ -n "$addr" ]]; then
    validate_addr "$addr" || die "无效监听地址: ${addr}（仅支持 127.0.0.1 或 0.0.0.0）"
  elif [[ -t 0 ]]; then
    while true; do
      read -r -p "请选择监听地址 [1=本地 127.0.0.1 (默认), 2=公网 0.0.0.0]: " addr_opt || true
      case "${addr_opt:-1}" in
        1|127.0.0.1) addr="127.0.0.1"; break ;;
        2|0.0.0.0)   addr="0.0.0.0"; break ;;
        *) log_warn "请输入 1 (127.0.0.1) 或 2 (0.0.0.0)" ;;
      esac
    done
  else
    addr="$DEFAULT_ADDR"
  fi

  if [[ -n "$port" ]]; then
    validate_port "$port" || die "无效端口号: ${port}（需为 1024-65535）"
  elif [[ -t 0 ]]; then
    while true; do
      read -r -p "请输入监听端口 [默认 ${DEFAULT_PORT}]: " port || true
      port="${port:-$DEFAULT_PORT}"
      if validate_port "$port"; then
        break
      fi
      log_warn "请输入 1024-65535 之间的有效端口号"
    done
  else
    port="$DEFAULT_PORT"
  fi

  fetch_latest_release

  if ! getent group "$APP_USER" >/dev/null 2>&1; then
    groupadd --system "$APP_USER"
  fi
  if ! id -u "$APP_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --gid "$APP_USER" --shell /usr/sbin/nologin "$APP_USER"
    log_info "已创建系统用户与同名组: ${APP_USER}"
  fi

  mkdir -p "$DATA_DIR"
  chown root:root "$INSTALL_DIR"
  chmod 0755 "$INSTALL_DIR"
  chown -R "${APP_USER}:${APP_USER}" "$DATA_DIR"
  chmod 0750 "$DATA_DIR"

  download_binary "$BIN_PATH"
  write_local_version "$LATEST_TAG"
  write_systemd_unit "$addr" "$port"
  systemctl enable --now "$APP_NAME"

  if wait_service_ready; then
    install_cli_shortcut
    log_ok "VanNav ${LATEST_TAG} 安装并启动成功！"
    echo "  安装目录 : ${INSTALL_DIR}"
    echo "  数据目录 : ${DATA_DIR}"
    echo "  备份目录 : ${BACKUP_DIR}"
    echo "  监听地址 : http://${addr}:${port}"
    [[ -x "$CLI_PATH" ]] && echo "  快捷命令 : ${CLI_NAME} (${CLI_PATH})"
    log_info "首次登录默认账号/密码通常为 admin / admin，请登录后及时修改。"
  else
    log_err "服务启动失败，最近日志："
    journalctl -u "$APP_NAME" -n 30 --no-pager || true
    exit 1
  fi
}

# ---------------- 2. 检测版本 ----------------

do_check() {
  is_installed || die "未检测到已安装的 VanNav"
  local local_ver addr port
  local_ver="$(get_local_version)"
  addr="$(get_service_env "VAN_NAV_ADDR" "$DEFAULT_ADDR")"
  port="$(get_service_env "VAN_NAV_PORT" "$DEFAULT_PORT")"
  fetch_latest_release

  echo "----------------------------------------"
  echo "当前版本 : ${local_ver:-unknown}"
  echo "最新版本 : ${LATEST_TAG}"
  echo "运行状态 : $(systemctl is-active "$APP_NAME" 2>/dev/null || echo 'inactive')"
  echo "监听地址 : ${addr}:${port}"
  echo "----------------------------------------"
  if [[ "$local_ver" == "$LATEST_TAG" ]]; then
    log_ok "当前已是最新版本。"
  else
    if [[ -x "$CLI_PATH" ]]; then
      log_warn "可运行升级命令: sudo ${CLI_NAME} upgrade"
    else
      log_warn "可运行升级命令: sudo bash $0 upgrade"
    fi
  fi
}

# ---------------- 3. 备份 ----------------

list_backup_files() {
  [[ -d "$BACKUP_DIR" ]] || return 0
  ls -1t "${BACKUP_DIR}"/van-nav-backup-*-*.tar.gz 2>/dev/null || true
}

prune_old_backups() {
  [[ "$BACKUP_KEEP_COUNT" =~ ^[0-9]+$ ]] && (( BACKUP_KEEP_COUNT > 0 )) || return 0
  local files=() f i
  while IFS= read -r f; do
    [[ -n "$f" ]] && files+=("$f")
  done < <(list_backup_files)

  if (( ${#files[@]} > BACKUP_KEEP_COUNT )); then
    for (( i = BACKUP_KEEP_COUNT; i < ${#files[@]}; i++ )); do
      rm -f "${files[$i]}"
    done
    log_info "已清理过期备份（保留最近 ${BACKUP_KEEP_COUNT} 份）"
  fi
}

create_backup() {
  local restart_after="${1:-1}"
  local allow_empty="${2:-0}"
  LAST_BACKUP_FILE=""

  if [[ ! -d "$DATA_DIR" ]] || [[ -z "$(ls -A "$DATA_DIR" 2>/dev/null || true)" ]]; then
    if [[ "$allow_empty" == "1" ]]; then
      log_info "未检测到现有数据文件，跳过备份。"
      return 0
    fi
    die "未找到可备份的数据目录: ${DATA_DIR}"
  fi

  ensure_deps
  mkdir -p "$BACKUP_DIR"
  chmod 0700 "$BACKUP_DIR"

  local ts ver backup_file was_active=0
  ts="$(date +%Y%m%d-%H%M%S)"
  ver="$(get_local_version)"
  ver="${ver//[^A-Za-z0-9._-]/}"
  if [[ -z "$ver" ]]; then
    ver="unknown"
  elif [[ "$ver" != v* ]]; then
    ver="v${ver}"
  fi
  backup_file="${BACKUP_DIR}/van-nav-backup-${ver}-${ts}.tar.gz"

  if systemctl is-active --quiet "$APP_NAME"; then
    was_active=1
    log_info "暂停 VanNav 服务以执行一致性备份..."
    systemctl stop "$APP_NAME"
  fi

  if ! tar -czf "$backup_file" -C "$(dirname "$INSTALL_DIR")" "$(basename "$INSTALL_DIR")/data"; then
    rm -f "$backup_file"
    (( was_active == 1 )) && { systemctl start "$APP_NAME" || true; }
    die "打包备份失败，请检查磁盘空间"
  fi
  chmod 0600 "$backup_file"

  if ! tar -tzf "$backup_file" >/dev/null 2>&1; then
    rm -f "$backup_file"
    (( was_active == 1 )) && { systemctl start "$APP_NAME" || true; }
    die "备份压缩包完整性校验失败"
  fi

  LAST_BACKUP_FILE="$backup_file"
  log_ok "备份完成: ${backup_file} ($(du -h "$backup_file" | awk '{print $1}'))"

  if (( restart_after == 1 && was_active == 1 )); then
    systemctl start "$APP_NAME"
    wait_service_ready || die "备份后重启服务异常，请检查: journalctl -u ${APP_NAME} -n 30 --no-pager"
  fi
}

do_backup() {
  is_installed || die "未检测到已安装的 VanNav"
  create_backup 1
  prune_old_backups
}

# ---------------- 4. 升级 ----------------

do_upgrade() {
  local force="${1:-}"
  is_installed || die "未检测到已安装的 VanNav，请先安装"

  local local_ver
  local_ver="$(get_local_version)"
  fetch_latest_release

  log_info "当前版本: ${local_ver:-unknown}"
  log_info "最新版本: ${LATEST_TAG}"

  if [[ "$local_ver" == "$LATEST_TAG" && "$force" != "--force" ]]; then
    if [[ -t 0 ]]; then
      local ans=""
      read -r -p "当前已是最新版本，是否强制重新下载覆盖？[y/N]: " ans
      [[ "${ans,,}" == "y" ]] || return 0
    else
      log_ok "当前已是最新版本，无需升级。"
      return 0
    fi
  fi

  local tmp_dir new_bin old_bin
  tmp_dir="$(new_work_dir)"
  new_bin="${tmp_dir}/van-nav.new"
  old_bin="${tmp_dir}/van-nav.old"

  download_binary "$new_bin"

  log_info "升级前自动执行停服备份..."
  create_backup 0 1
  if systemctl is-active --quiet "$APP_NAME"; then
    systemctl stop "$APP_NAME"
  fi

  cp -a "$BIN_PATH" "$old_bin"
  install -m 0755 -o root -g root "$new_bin" "$BIN_PATH"
  write_local_version "$LATEST_TAG"
  systemctl start "$APP_NAME"

  if wait_service_ready; then
    prune_old_backups
    rm -rf "$tmp_dir"
    log_ok "升级成功！当前运行版本: $(get_local_version)"
  else
    log_err "新版本启动失败，正在自动回滚..."
    journalctl -u "$APP_NAME" -n 25 --no-pager || true
    systemctl stop "$APP_NAME" 2>/dev/null || true
    install -m 0755 -o root -g root "$old_bin" "$BIN_PATH"
    if [[ -n "$local_ver" ]]; then
      write_local_version "$local_ver"
    else
      rm -f "$VERSION_FILE"
    fi
    if [[ -n "$LAST_BACKUP_FILE" && -f "$LAST_BACKUP_FILE" ]]; then
      find "$DATA_DIR" -mindepth 1 -delete
      tar -xzf "$LAST_BACKUP_FILE" --no-same-owner --no-same-permissions -C "$(dirname "$INSTALL_DIR")"
      chown -R "${APP_USER}:${APP_USER}" "$DATA_DIR"
      chmod 0750 "$DATA_DIR"
    fi
    rm -rf "$tmp_dir"
    systemctl start "$APP_NAME" || true
    die "升级失败，已回滚至旧版本与升级前数据。"
  fi
}

# ---------------- 5. 恢复备份 ----------------

do_restore() {
  is_installed || die "未检测到已安装的 VanNav，请先执行 install 安装基础程序后再恢复数据"
  ensure_deps

  local archive="" force_yes=0 arg
  for arg in "$@"; do
    case "$arg" in
      -y|--yes) force_yes=1 ;;
      --latest)
        archive="$(list_backup_files | head -n 1 || true)"
        [[ -n "$archive" ]] || die "在 ${BACKUP_DIR} 下未找到任何备份文件"
        ;;
      "") ;;
      -*) die "未知 restore 参数: ${arg}" ;;
      *)
        [[ -z "$archive" ]] || die "restore 仅接受一个备份文件参数"
        archive="$arg"
        ;;
    esac
  done

  if [[ -z "$archive" ]]; then
    [[ -t 0 ]] || die "非交互环境恢复请指定备份文件（或 --latest）并附加 -y"
    local backups=() f idx=1 choice
    while IFS= read -r f; do
      [[ -n "$f" ]] && backups+=("$f")
    done < <(list_backup_files)

    if (( ${#backups[@]} > 0 )); then
      echo "在 ${BACKUP_DIR} 中找到以下备份："
      for f in "${backups[@]}"; do
        printf '  [%d] %s (%s)\n' "$idx" "$(basename "$f")" "$(du -h "$f" | awk '{print $1}')"
        idx=$((idx + 1))
      done
      echo "  [0] 手动输入其他路径的 .tar.gz 备份文件"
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
  fi

  if [[ ! -f "$archive" && "$archive" != */* && -f "${BACKUP_DIR}/${archive}" ]]; then
    archive="${BACKUP_DIR}/${archive}"
  fi
  [[ -f "$archive" ]] || die "备份文件不存在: ${archive}"

  local entries
  entries="$(tar -tzf "$archive" 2>/dev/null)" || die "备份文件损坏或不是有效 tar.gz: ${archive}"
  if grep -qE '(^/|(^|/)\.\.(/|$))' <<< "$entries"; then
    die "备份归档包含不安全路径，已拒绝恢复"
  fi

  local tmp_dir restore_dir restored_data
  tmp_dir="$(new_work_dir)"
  restore_dir="${tmp_dir}/restore"
  mkdir -p "$restore_dir"
  tar -xzf "$archive" --no-same-owner --no-same-permissions -C "$restore_dir" || die "解压备份失败"

  restored_data="${restore_dir}/van-nav/data"
  [[ -d "$restored_data" ]] || die "无效的备份包：未找到 van-nav/data 目录"

  if (( force_yes == 0 )); then
    [[ -t 0 ]] || die "非交互环境恢复请附加 -y 或 --yes"
    local confirm=""
    read -r -p "确认用 ${archive} 覆盖当前 VanNav 数据？输入 YES 继续: " confirm
    [[ "$confirm" == "YES" ]] || { rm -rf "$tmp_dir"; log_info "已取消恢复"; return 0; }
  fi

  log_info "停止 VanNav 服务..."
  if systemctl is-active --quiet "$APP_NAME"; then
    systemctl stop "$APP_NAME"
  fi

  mkdir -p "$DATA_DIR"
  find "$DATA_DIR" -mindepth 1 -delete
  cp -a "${restored_data}/." "${DATA_DIR}/"
  rm -rf "$tmp_dir"
  chown -R "${APP_USER}:${APP_USER}" "$DATA_DIR"
  chmod 0750 "$DATA_DIR"

  systemctl start "$APP_NAME"
  if wait_service_ready; then
    log_ok "备份恢复并启动成功！"
  else
    log_err "恢复后服务启动失败，最近日志："
    journalctl -u "$APP_NAME" -n 30 --no-pager || true
    exit 1
  fi
}

# ---------------- 6. 卸载 ----------------

do_uninstall() {
  local force="${1:-}"
  if ! is_installed \
    && [[ ! -d "$INSTALL_DIR" ]] \
    && [[ ! -f "$SERVICE_FILE" ]] \
    && [[ ! -d "${SERVICE_FILE}.d" ]] \
    && [[ ! -f "$CLI_PATH" ]] \
    && ! id -u "$APP_USER" >/dev/null 2>&1 \
    && ! getent group "$APP_USER" >/dev/null 2>&1; then
    log_warn "系统上未检测到 VanNav 安装或残留。"
    return 0
  fi

  log_warn "即将彻底卸载并移除以下内容："
  echo "  1. systemd 服务：${SERVICE_FILE}"
  echo "  2. 安装与全部数据目录：${INSTALL_DIR}"
  echo "  3. 系统用户与同名用户组：${APP_USER}"
  echo "  4. 全局快捷命令：${CLI_PATH}"
  echo "  * 卸载前将自动备份现有数据至 ${BACKUP_DIR}，且备份目录保留不删除。"

  if [[ "$force" != "-y" && "$force" != "--yes" ]]; then
    [[ -t 0 ]] || die "非交互环境卸载请附加 -y 或 --yes"
    local confirm=""
    read -r -p "确认彻底卸载请输入 YES: " confirm
    [[ "$confirm" == "YES" ]] || { log_info "已取消卸载"; return 0; }
  fi

  log_info "执行卸载前自动备份..."
  create_backup 0 1

  systemctl disable --now "$APP_NAME" 2>/dev/null || true
  if [[ -f "$SERVICE_FILE" || -d "${SERVICE_FILE}.d" ]]; then
    rm -rf "$SERVICE_FILE" "${SERVICE_FILE}.d"
  fi
  systemctl daemon-reload
  systemctl reset-failed "$APP_NAME" 2>/dev/null || true

  if [[ -d "$INSTALL_DIR" ]]; then
    rm -rf "$INSTALL_DIR"
    log_info "已彻底删除目录: ${INSTALL_DIR}"
  fi

  cleanup_tmp
  rm -rf /var/tmp/van-nav-mgr.* 2>/dev/null || true

  if [[ -f "$CLI_PATH" ]]; then
    rm -f "$CLI_PATH"
    log_info "已删除全局快捷命令: ${CLI_PATH}"
  fi

  local has_warn=0
  if id -u "$APP_USER" >/dev/null 2>&1; then
    if userdel "$APP_USER" 2>/dev/null || ! id -u "$APP_USER" >/dev/null 2>&1; then
      log_info "已删除系统用户: ${APP_USER}"
    else
      log_warn "删除系统用户 ${APP_USER} 失败（可能仍有残留进程占用，请运行 ps -u ${APP_USER} 排查）"
      has_warn=1
    fi
  fi

  if getent group "$APP_USER" >/dev/null 2>&1; then
    if groupdel "$APP_USER" 2>/dev/null || ! getent group "$APP_USER" >/dev/null 2>&1; then
      log_info "已删除同名用户组: ${APP_USER}"
    else
      log_warn "删除用户组 ${APP_USER} 失败（请手动检查 /etc/passwd 与 /etc/group）"
      has_warn=1
    fi
  fi

  if (( has_warn == 1 )); then
    log_warn "VanNav 核心文件与服务已移除，但存在上述未清理项，请按提示排查。"
    exit 1
  fi

  log_ok "VanNav 卸载完成（备份目录 ${BACKUP_DIR} 已保留）。"
}

# ---------------- 交互菜单与入口 ----------------

show_menu() {
  [[ -t 0 ]] || die "非交互环境请显式传入子命令（运行 --help 查看用法）"
  while true; do
    echo
    echo "=========================================="
    echo "   VanNav 原生二进制管理脚本"
    echo "=========================================="
    echo "  1) 一键安装"
    echo "  2) 检测版本与状态"
    echo "  3) 升级到最新版"
    echo "  4) 立即备份数据"
    echo "  5) 从备份恢复"
    echo "  6) 查看实时日志 (Ctrl+C 退出)"
    echo "  7) 卸载 VanNav"
    echo "  8) 更新管理脚本 (${CLI_NAME})"
    echo "  0) 退出"
    echo "=========================================="
    local opt=""
    read -r -p "请选择操作 [0-8]: " opt || break
    case "$opt" in
      1) do_install ;;
      2) do_check ;;
      3) do_upgrade ;;
      4) do_backup ;;
      5) do_restore ;;
      6) journalctl -u "$APP_NAME" -f --no-pager || true ;;
      7) do_uninstall ;;
      8) do_self_update 1 ;;
      0) exit 0 ;;
      *) log_warn "无效选项: ${opt}" ;;
    esac
  done
}

usage() {
  cat <<EOF
用法: sudo bash $0 [命令] [选项]

命令:
  install [--addr ADDR] [--port PORT]  安装 VanNav（默认监听 ${DEFAULT_ADDR}:${DEFAULT_PORT}，可选 0.0.0.0）
  check | version                      检测本地版本与最新版本
  upgrade [--force]                    自动备份并升级 VanNav（失败自动回滚）
  backup                               停服一致性备份（默认保留最近 ${BACKUP_KEEP_COUNT} 份）
  restore [FILE|--latest] [-y]         从备份恢复数据
  uninstall [-y|--yes]                 自动备份后彻底卸载（保留 ${BACKUP_DIR}）
  self-update                          同步远程最新管理脚本至 ${CLI_PATH}
EOF
}

main() {
  require_root "$@"
  require_systemd
  case "${1:-}" in
    "") show_menu ;;
    install)
      shift
      local addr_arg="" port_arg=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --addr)
            [[ $# -ge 2 ]] || die "--addr 需要提供地址参数 (127.0.0.1 或 0.0.0.0)"
            addr_arg="$2"
            shift 2
            ;;
          --addr=*)
            addr_arg="${1#*=}"
            shift
            ;;
          --port)
            [[ $# -ge 2 ]] || die "--port 需要提供端口参数"
            port_arg="$2"
            shift 2
            ;;
          --port=*)
            port_arg="${1#*=}"
            shift
            ;;
          *)
            die "未知 install 参数: $1"
            ;;
        esac
      done
      do_install "$addr_arg" "$port_arg"
      ;;
    check|version)   do_check ;;
    upgrade|update)  do_upgrade "${2:-}" ;;
    backup)          do_backup ;;
    restore)         shift; do_restore "$@" ;;
    uninstall)                 do_uninstall "${2:-}" ;;
    self-update|update-script) do_self_update ;;
    -h|--help|help)            usage ;;
    *)               usage; exit 1 ;;
  esac
}

main "$@"
