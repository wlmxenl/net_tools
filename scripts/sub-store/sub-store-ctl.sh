#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Sub-Store 原生 Node.js 一键管理脚本（安装 / 检测 / 升级 / 备份 / 恢复 / 卸载）
# 适用于 Debian / Ubuntu (x86_64 / arm64)
# ==============================================================================

APP_NAME="sub-store"
APP_USER="sub-store"
INSTALL_DIR="/opt/sub-store"
BIN_PATH="${INSTALL_DIR}/sub-store.bundle.js"
FRONTEND_DIR="${INSTALL_DIR}/frontend"
DATA_DIR="${INSTALL_DIR}/data"
ENV_FILE="${INSTALL_DIR}/sub-store.env"
VERSION_FILE="${INSTALL_DIR}/.version"
SERVICE_FILE="/etc/systemd/system/${APP_NAME}.service"
BACKUP_DIR="/root/backups/sub-store"
BACKUP_KEEP_COUNT="${BACKUP_KEEP_COUNT:-7}"
CLI_NAME="sub-store-ctl"
CLI_PATH="/usr/local/bin/${CLI_NAME}"
SCRIPT_URL="https://raw.githubusercontent.com/wlmxenl/net_tools/main/scripts/sub-store/sub-store-ctl.sh"

DEFAULT_ADDR="127.0.0.1"
DEFAULT_PORT="3001"
OFFICIAL_FRONTEND_URL="https://sub.xream.eu.org"
DEFAULT_CORS_ORIGINS="https://sub.xream.eu.org,https://sub-store.vercel.app,http://substore.stash,https://substore.stash"

BACKEND_REPO="sub-store-org/Sub-Store"
FRONTEND_REPO="sub-store-org/Sub-Store-Front-End"
NODESOURCE_SETUP_URL="https://deb.nodesource.com/setup_24.x"

TMP_DIR=""
LATEST_BACKEND_TAG=""
LATEST_FRONTEND_TAG=""
BACKEND_URL=""
FRONTEND_URL=""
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
    TMP_DIR="$(mktemp -d /var/tmp/sub-store-mgr.XXXXXX)"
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
  command -v unzip >/dev/null 2>&1 || pkgs+=("unzip")
  command -v openssl >/dev/null 2>&1 || pkgs+=("openssl")
  [[ -f /etc/ssl/certs/ca-certificates.crt ]] || pkgs+=("ca-certificates")

  if [[ "${#pkgs[@]}" -gt 0 ]]; then
    log_info "安装缺失依赖: ${pkgs[*]}"
    command -v apt-get >/dev/null 2>&1 || die "仅支持 Debian / Ubuntu (apt-get)，请手动安装: ${pkgs[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq "${pkgs[@]}"
  fi
}

ensure_node() {
  local need_install=0 node_ver="" node_major=0 node_minor=0
  if ! command -v node >/dev/null 2>&1; then
    need_install=1
  else
    node_ver="$(node -v 2>/dev/null || true)"
    if [[ "$node_ver" =~ ^v([0-9]+)\.([0-9]+) ]]; then
      node_major="${BASH_REMATCH[1]}"
      node_minor="${BASH_REMATCH[2]}"
    fi
    if ! (( node_major > 22 || (node_major == 22 && node_minor >= 19) )); then
      log_warn "检测到当前 Node.js 版本过低 (${node_ver:-unknown})，需要 >= v22.19.0（推荐 24.x LTS）"
      need_install=1
    fi
  fi

  if (( need_install == 1 )); then
    detect_arch >/dev/null
    log_info "正在通过 NodeSource 安装 Node.js 24.x LTS..."
    command -v apt-get >/dev/null 2>&1 || die "请手动安装 Node.js >= v22.19.0（推荐 24.x LTS）"
    export DEBIAN_FRONTEND=noninteractive
    curl -fsSL "$NODESOURCE_SETUP_URL" | bash -
    apt-get install -y -qq nodejs
    log_ok "Node.js 安装完成: $(node -v)"
  fi
}

is_installed() {
  [[ -f "$BIN_PATH" && -f "$ENV_FILE" && -f "$SERVICE_FILE" ]]
}

get_local_version() {
  local key="${1:-backend}" val=""
  if [[ -f "$VERSION_FILE" ]]; then
    val="$(sed -nE "s/^${key}=(.*)$/\1/p" "$VERSION_FILE" | head -n 1 || true)"
  fi
  if [[ -z "$val" && "$key" == "backend" && -f "$BIN_PATH" ]]; then
    val="$(sed -nE '1s|^//[[:space:]]*SUB_STORE_BACKEND_VERSION:[[:space:]]*([^[:space:]]+).*|\1|p' "$BIN_PATH" || true)"
  fi
  echo "$val"
}

save_local_version() {
  local backend_ver="${1:-unknown}"
  local frontend_ver="${2:-unknown}"
  cat > "$VERSION_FILE" <<EOF
backend=${backend_ver}
frontend=${frontend_ver}
EOF
  chmod 0644 "$VERSION_FILE"
}

get_env_val() {
  local key="$1" default_val="$2" env_file="${3:-$ENV_FILE}" raw=""
  if [[ -f "$env_file" ]]; then
    raw="$(sed -nE "s/^[[:space:]]*${key}=(.*)$/\1/p" "$env_file" | tail -n 1 || true)"
    if [[ "$raw" =~ ^\"(.*)\"$ ]]; then
      raw="${BASH_REMATCH[1]}"
    elif [[ "$raw" =~ ^\'(.*)\'$ ]]; then
      raw="${BASH_REMATCH[1]}"
    fi
  fi
  echo "${raw:-$default_val}"
}

has_env_flag() {
  local key="$1" env_file="${2:-$ENV_FILE}"
  [[ -n "$(get_env_val "$key" "" "$env_file")" ]]
}

is_merge_mode() {
  has_env_flag "SUB_STORE_BACKEND_MERGE" "${1:-$ENV_FILE}"
}

has_frontend_enabled() {
  has_env_flag "SUB_STORE_FRONTEND_PATH" "${1:-$ENV_FILE}"
}

is_legacy_insecure_env() {
  local env_file="${1:-$ENV_FILE}"
  ! has_env_flag "SUB_STORE_BACKEND_MERGE" "$env_file" \
    && ! has_env_flag "SUB_STORE_BACKEND_PREFIX" "$env_file"
}

parse_bool_flag() {
  local val="${1:-}" name="${2:-选项}"
  case "${val,,}" in
    1|true|yes|y|on) echo "1" ;;
    0|false|no|n|off) echo "0" ;;
    *) die "无效的 ${name} 值: ${val}（支持 1/0 或 true/false）" ;;
  esac
}

http_status() {
  curl -sS --connect-timeout 2 --max-time 2 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true
}

extract_custom_env_lines() {
  local env_file="${1:-$ENV_FILE}"
  [[ -f "$env_file" ]] || return 0
  awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*(SUB_STORE_BACKEND_MERGE|SUB_STORE_BACKEND_PREFIX|SUB_STORE_FRONTEND_HOST|SUB_STORE_FRONTEND_PORT|SUB_STORE_BACKEND_API_HOST|SUB_STORE_BACKEND_API_PORT|SUB_STORE_FRONTEND_BACKEND_PATH|SUB_STORE_FRONTEND_PATH|SUB_STORE_DATA_BASE_PATH|SUB_STORE_CORS_ALLOWED_ORIGINS)=/ { next }
    { print }
  ' "$env_file"
}

set_env_var() {
  local key="$1" val="$2" env_file="${3:-$ENV_FILE}"
  if grep -qE "^[[:space:]]*${key}=" "$env_file"; then
    local tmp_env
    tmp_env="$(mktemp "${env_file}.XXXXXX")"
    awk -v k="$key" -v v="$val" '
      $0 ~ "^[[:space:]]*" k "=" { print k "=" v; next }
      { print }
    ' "$env_file" > "$tmp_env"
    mv "$tmp_env" "$env_file"
  else
    if [[ -s "$env_file" && -n "$(tail -c 1 "$env_file")" ]]; then
      printf '\n' >> "$env_file"
    fi
    printf '%s=%s\n' "$key" "$val" >> "$env_file"
  fi
  chown root:"${APP_USER}" "$env_file"
  chmod 0640 "$env_file"
}

unset_env_var() {
  local key="$1" env_file="${2:-$ENV_FILE}"
  [[ -f "$env_file" ]] || return 0
  if grep -qE "^[[:space:]]*${key}=" "$env_file"; then
    local tmp_env
    tmp_env="$(mktemp "${env_file}.XXXXXX")"
    awk -v k="$key" '
      $0 ~ "^[[:space:]]*" k "=" { print "# " $0; next }
      { print }
    ' "$env_file" > "$tmp_env"
    mv "$tmp_env" "$env_file"
    chown root:"${APP_USER}" "$env_file"
    chmod 0640 "$env_file"
  fi
}

normalize_cors_origins() {
  local raw="${1:-}"
  raw="${raw//，/,}"
  raw="$(printf '%s' "$raw" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  [[ -z "$raw" ]] && return 0
  if [[ "$raw" == "*" ]]; then
    echo "*"
    return 0
  fi

  local normalized_raw item token origin seen="," result=""
  normalized_raw="$(printf '%s' "$raw" | tr '[:space:]' ',')"
  local -a items=()
  IFS=',' read -r -a items <<< "$normalized_raw"
  for item in "${items[@]}"; do
    token="${item#\"}"
    token="${token%\"}"
    token="${token#\'}"
    token="${token%\'}"
    [[ -z "$token" ]] && continue
    if [[ "$token" == "*" ]]; then
      echo "*"
      return 0
    fi
    if [[ "$token" != http://* && "$token" != https://* ]]; then
      token="https://${token}"
    fi
    if [[ "$token" =~ ^(https?://[^/?#]+) ]]; then
      origin="${BASH_REMATCH[1]}"
    else
      die "CORS Origin 格式无效: ${item}"
    fi
    if [[ ! "$origin" =~ ^https?://(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+)(:[0-9]+)?$ ]]; then
      die "CORS Origin 格式无效: ${item}"
    fi
    if [[ "$seen" != *",${origin},"* ]]; then
      seen="${seen}${origin},"
      if [[ -z "$result" ]]; then
        result="$origin"
      else
        result="${result},${origin}"
      fi
    fi
  done
  [[ -n "$result" ]] || die "CORS Origin 不能为空"
  echo "$result"
}

merge_with_default_cors() {
  local raw="${1:-}"
  raw="$(printf '%s' "$raw" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  [[ -z "$raw" ]] && return 0
  if [[ "$raw" == "*" ]]; then
    echo "*"
    return 0
  fi
  normalize_cors_origins "${raw},${DEFAULT_CORS_ORIGINS}"
}

wait_service_ready() {
  local i
  if is_merge_mode; then
    local host port api_path fe_enabled=0 api_probe_url root_code unprefixed_code
    host="$(get_env_val "SUB_STORE_BACKEND_API_HOST" "$DEFAULT_ADDR")"
    port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT")"
    api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "")"
    [[ "$host" == "0.0.0.0" || "$host" == "::" ]] && host="127.0.0.1"
    [[ "$api_path" == "/" ]] && api_path=""
    has_frontend_enabled && fe_enabled=1
    api_probe_url="http://${host}:${port}${api_path}/api/utils/env"

    for (( i = 1; i <= 20; i++ )); do
      if systemctl is-failed --quiet "$APP_NAME"; then
        return 1
      fi
      if systemctl is-active --quiet "$APP_NAME" \
        && curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "$api_probe_url" 2>/dev/null; then
        if (( fe_enabled == 1 )); then
          if ! curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "http://${host}:${port}/" 2>/dev/null; then
            sleep 1
            continue
          fi
          local cors_cfg first_origin origin_code
          cors_cfg="$(get_env_val "SUB_STORE_CORS_ALLOWED_ORIGINS" "")"
          if [[ -n "$cors_cfg" && "$cors_cfg" != "*" ]]; then
            first_origin="${cors_cfg%%,*}"
            origin_code="$(curl -sS --connect-timeout 2 --max-time 2 -H "Origin: ${first_origin}" -o /dev/null -w '%{http_code}' "http://${host}:${port}/" 2>/dev/null || true)"
            if [[ "$origin_code" == "403" ]]; then
              log_err "CORS 校验失败：Origin ${first_origin} 被拒绝 (HTTP 403)，请检查 SUB_STORE_CORS_ALLOWED_ORIGINS"
              return 1
            fi
          fi
        fi

        if [[ -n "$api_path" ]]; then
          unprefixed_code="$(http_status "http://${host}:${port}/api/utils/env")"
          if [[ "$unprefixed_code" == "200" ]]; then
            log_err "安全校验失败：无密钥路径 /api/utils/env 仍可访问 (HTTP 200)"
            return 1
          fi
        fi
        if (( fe_enabled == 0 )); then
          root_code="$(http_status "http://${host}:${port}/")"
          if [[ "$root_code" == "200" ]]; then
            log_err "安全校验失败：纯后端模式下根路径 / 仍返回 HTTP 200"
            return 1
          fi
        fi
        return 0
      fi
      sleep 1
    done
    return 1
  fi

  local fe_host fe_port api_host api_port api_path has_prefix=0 api_probe_url unprefixed_code
  fe_host="$(get_env_val "SUB_STORE_FRONTEND_HOST" "$DEFAULT_ADDR")"
  fe_port="$(get_env_val "SUB_STORE_FRONTEND_PORT" "3000")"
  api_host="$(get_env_val "SUB_STORE_BACKEND_API_HOST" "127.0.0.1")"
  api_port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT")"
  api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "")"
  [[ "$fe_host" == "0.0.0.0" || "$fe_host" == "::" ]] && fe_host="127.0.0.1"
  [[ "$api_host" == "0.0.0.0" || "$api_host" == "::" ]] && api_host="127.0.0.1"
  [[ "$api_path" == "/" ]] && api_path=""
  has_env_flag "SUB_STORE_BACKEND_PREFIX" && has_prefix=1
  if (( has_prefix == 1 )) && [[ -n "$api_path" ]]; then
    api_probe_url="http://${api_host}:${api_port}${api_path}/api/utils/env"
  else
    api_probe_url="http://${api_host}:${api_port}/api/utils/env"
  fi

  for (( i = 1; i <= 20; i++ )); do
    if systemctl is-failed --quiet "$APP_NAME"; then
      return 1
    fi
    if systemctl is-active --quiet "$APP_NAME" \
      && curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "http://${fe_host}:${fe_port}/" 2>/dev/null \
      && curl -fsS --connect-timeout 2 --max-time 2 -o /dev/null "$api_probe_url" 2>/dev/null; then
      if (( has_prefix == 1 )) && [[ -n "$api_path" ]]; then
        unprefixed_code="$(http_status "http://${api_host}:${api_port}/api/utils/env")"
        if [[ "$unprefixed_code" == "200" ]]; then
          log_err "安全校验失败：后端无密钥路径 /api/utils/env 仍可访问 (HTTP 200)"
          return 1
        fi
      fi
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

normalize_api_path() {
  local raw="${1:-}"
  raw="${raw// /}"
  [[ -z "$raw" ]] && return 0
  [[ "$raw" != /* ]] && raw="/${raw}"
  raw="${raw%/}"
  [[ -n "$raw" ]] || die "API 路径不能为空或 /"
  [[ "$raw" != "/share" && "$raw" != /share/* ]] \
    || die "API 路径不能使用保留前缀 /share"
  [[ "$raw" != "/api" && "$raw" != /api/* ]] \
    || die "API 路径不能使用保留前缀 /api"
  [[ "$raw" != "/download" && "$raw" != /download/* ]] \
    || die "API 路径不能使用保留前缀 /download"
  [[ "$raw" =~ ^/[A-Za-z0-9._-]+$ ]] \
    || die "API 路径格式无效: ${raw}（仅允许字母、数字、._-）"
  echo "$raw"
}

# ---------------- 版本获取与文件下载 ----------------

fetch_latest_releases() {
  local need_frontend="${1:-1}"
  ensure_deps
  local api_json="" effective_url=""

  log_info "获取 Sub-Store 后端最新版本信息..."
  LATEST_BACKEND_TAG=""
  BACKEND_URL=""
  api_json="$(curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/${BACKEND_REPO}/releases/latest" 2>/dev/null || true)"
  if [[ -n "$api_json" ]]; then
    LATEST_BACKEND_TAG="$(printf '%s' "$api_json" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | cut -d'"' -f4 || true)"
    BACKEND_URL="$(printf '%s' "$api_json" | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"https://[^"]+/sub-store\.bundle\.js"' | head -n 1 | cut -d'"' -f4 || true)"
  fi
  if [[ -z "$LATEST_BACKEND_TAG" || -z "$BACKEND_URL" ]]; then
    effective_url="$(curl -fsSL --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' "https://github.com/${BACKEND_REPO}/releases/latest" 2>/dev/null || true)"
    if [[ "$effective_url" =~ /releases/tag/([^/?#]+) ]]; then
      LATEST_BACKEND_TAG="${BASH_REMATCH[1]}"
      BACKEND_URL="https://github.com/${BACKEND_REPO}/releases/download/${LATEST_BACKEND_TAG}/sub-store.bundle.js"
    fi
  fi
  [[ -n "$LATEST_BACKEND_TAG" && -n "$BACKEND_URL" ]] || die "无法获取后端最新版本信息，请检查网络"

  LATEST_FRONTEND_TAG=""
  FRONTEND_URL=""
  if (( need_frontend != 1 )); then
    return 0
  fi

  log_info "获取 Sub-Store 前端最新版本信息..."
  api_json="$(curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/${FRONTEND_REPO}/releases/latest" 2>/dev/null || true)"
  if [[ -n "$api_json" ]]; then
    LATEST_FRONTEND_TAG="$(printf '%s' "$api_json" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | cut -d'"' -f4 || true)"
    FRONTEND_URL="$(printf '%s' "$api_json" | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"https://[^"]+/dist\.zip"' | head -n 1 | cut -d'"' -f4 || true)"
  fi
  if [[ -z "$LATEST_FRONTEND_TAG" || -z "$FRONTEND_URL" ]]; then
    effective_url="$(curl -fsSL --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' "https://github.com/${FRONTEND_REPO}/releases/latest" 2>/dev/null || true)"
    if [[ "$effective_url" =~ /releases/tag/([^/?#]+) ]]; then
      LATEST_FRONTEND_TAG="${BASH_REMATCH[1]}"
      FRONTEND_URL="https://github.com/${FRONTEND_REPO}/releases/download/${LATEST_FRONTEND_TAG}/dist.zip"
    fi
  fi
  [[ -n "$LATEST_FRONTEND_TAG" && -n "$FRONTEND_URL" ]] || die "无法获取前端最新版本信息，请检查网络"
}

download_frontend_only() {
  local target_frontend="$1"
  [[ -n "$target_frontend" ]] || die "前端目标目录不能为空"
  local work_dir zip_file extract_dir src_frontend=""
  work_dir="$(new_work_dir)"
  zip_file="${work_dir}/dist.zip"
  extract_dir="${work_dir}/frontend_extract"

  log_info "下载前端: ${FRONTEND_URL}..."
  curl -fL --retry 2 --connect-timeout 15 --max-time 300 -o "$zip_file" "$FRONTEND_URL" \
    || die "下载 frontend dist.zip 失败"
  unzip -tq "$zip_file" >/dev/null 2>&1 || die "dist.zip 文件损坏"

  mkdir -p "$extract_dir"
  unzip -oq "$zip_file" -d "$extract_dir"
  if [[ -f "${extract_dir}/index.html" ]]; then
    src_frontend="$extract_dir"
  elif [[ -f "${extract_dir}/dist/index.html" ]]; then
    src_frontend="${extract_dir}/dist"
  else
    die "解压前端包后未找到 index.html"
  fi

  rm -rf "$target_frontend"
  mkdir -p "$target_frontend"
  cp -a "${src_frontend}/." "${target_frontend}/"
  [[ -f "${target_frontend}/index.html" ]] || die "前端文件复制失败，未找到 index.html"
  chown -R root:root "$target_frontend"
  chmod -R a+rX "$target_frontend"

  rm -rf "$work_dir"
}

download_artifacts() {
  local target_bin="$1"
  local target_frontend="${2:-}"
  local work_dir tmp_bin
  work_dir="$(new_work_dir)"
  tmp_bin="${work_dir}/sub-store.bundle.js"

  log_info "下载后端: ${BACKEND_URL}..."
  curl -fL --retry 2 --connect-timeout 15 --max-time 300 -o "$tmp_bin" "$BACKEND_URL" \
    || die "下载 sub-store.bundle.js 失败"
  [[ -s "$tmp_bin" ]] || die "下载的 sub-store.bundle.js 为空"
  if command -v node >/dev/null 2>&1; then
    node --check "$tmp_bin" >/dev/null 2>&1 || die "下载的 sub-store.bundle.js 语法校验失败"
  fi
  install -m 0644 -o root -g root "$tmp_bin" "$target_bin"
  rm -rf "$work_dir"

  if [[ -n "$target_frontend" ]]; then
    download_frontend_only "$target_frontend"
  fi
}

write_env_file() {
  local addr="${1:-$DEFAULT_ADDR}"
  local port="${2:-$DEFAULT_PORT}"
  local api_path="$3"
  local with_frontend="${4:-1}"
  local cors_origins="${5:-}"
  local extra_lines="${6:-}"

  cat > "$ENV_FILE" <<EOF
# Sub-Store 环境变量配置（backup / restore 会完整保留本文件及自定义项）
# 注意：SUB_STORE_BACKEND_MERGE / SUB_STORE_BACKEND_PREFIX / SUB_STORE_FRONTEND_PATH
# 在 Sub-Store 内按非空字符串判定为启用，如需禁用请注释或删除该行，勿设为 false 或 0。
SUB_STORE_BACKEND_MERGE=true
SUB_STORE_BACKEND_API_HOST=${addr}
SUB_STORE_BACKEND_API_PORT=${port}
SUB_STORE_FRONTEND_BACKEND_PATH=${api_path}
SUB_STORE_DATA_BASE_PATH=${DATA_DIR}
EOF
  if (( with_frontend == 1 )); then
    printf 'SUB_STORE_FRONTEND_PATH=%s\n' "$FRONTEND_DIR" >> "$ENV_FILE"
  else
    printf '# SUB_STORE_FRONTEND_PATH=%s\n' "$FRONTEND_DIR" >> "$ENV_FILE"
  fi
  if [[ -n "$cors_origins" ]]; then
    printf 'SUB_STORE_CORS_ALLOWED_ORIGINS=%s\n' "$cors_origins" >> "$ENV_FILE"
  else
    printf '# SUB_STORE_CORS_ALLOWED_ORIGINS=%s,https://sub-store.vercel.app\n' "$OFFICIAL_FRONTEND_URL" >> "$ENV_FILE"
  fi
  if [[ -n "$extra_lines" ]]; then
    printf '\n# 保留的自定义环境变量\n%s\n' "$extra_lines" >> "$ENV_FILE"
  fi
  chown root:"${APP_USER}" "$ENV_FILE"
  chmod 0640 "$ENV_FILE"
}

write_systemd_unit() {
  local node_bin
  node_bin="$(command -v node)"

  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Sub-Store Subscription Manager
Documentation=https://github.com/sub-store-org/Sub-Store
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
WorkingDirectory=${DATA_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${node_bin} ${BIN_PATH}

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
  chown root:root "$SERVICE_FILE"
  chmod 0644 "$SERVICE_FILE"
  systemctl daemon-reload
}

# ---------------- 1. 安装 ----------------

do_install() {
  local cli_addr="${1:-${LISTEN_ADDR:-${SUB_STORE_ADDR:-}}}"
  local cli_port="${2:-${SUB_STORE_PORT:-}}"
  local cli_api_path="${3:-${SUB_STORE_API_PATH:-}}"
  local cli_with_frontend="${4:-${SUB_STORE_WITH_FRONTEND:-}}"
  local cli_cors="${5:-${SUB_STORE_CORS_ALLOWED_ORIGINS:-}}"

  if is_installed; then
    log_warn "检测到 Sub-Store 已安装在 ${INSTALL_DIR}（后端: $(get_local_version backend)，前端: $(get_local_version frontend)）。"
    log_warn "如需更新请使用 upgrade，如需重装请先执行 uninstall。"
    return 0
  fi

  detect_arch >/dev/null
  ensure_deps
  ensure_node

  local addr="$cli_addr" port="$cli_port" api_path="$cli_api_path" with_frontend="" cors_origins="$cli_cors" addr_opt=""

  if [[ -n "$addr" ]]; then
    validate_addr "$addr" || die "无效监听地址: ${addr}（仅支持 127.0.0.1 或 0.0.0.0）"
  elif [[ -t 0 ]]; then
    while true; do
      read -r -p "请选择监听地址 [1=本地 127.0.0.1 (默认/反代推荐), 2=公网 0.0.0.0]: " addr_opt || true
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
    validate_port "$port" || die "无效监听端口: ${port}（需为 1024-65535）"
  elif [[ -t 0 ]]; then
    while true; do
      read -r -p "请输入监听端口（单端口合并模式）[默认 ${DEFAULT_PORT}]: " port || true
      port="${port:-$DEFAULT_PORT}"
      validate_port "$port" && break
      log_warn "请输入 1024-65535 之间的有效端口号"
    done
  else
    port="$DEFAULT_PORT"
  fi

  if [[ -n "$api_path" ]]; then
    api_path="$(normalize_api_path "$api_path")"
  elif [[ -t 0 ]]; then
    local raw_path=""
    read -r -p "请输入后端 API 密钥路径（直接回车自动生成随机路径）: " raw_path || true
    if [[ -n "${raw_path// /}" ]]; then
      api_path="$(normalize_api_path "$raw_path")"
    else
      api_path="/$(openssl rand -hex 12)"
    fi
  else
    api_path="/$(openssl rand -hex 12)"
  fi

  if [[ -n "$cli_with_frontend" ]]; then
    with_frontend="$(parse_bool_flag "$cli_with_frontend" "SUB_STORE_WITH_FRONTEND")"
  elif [[ -t 0 ]]; then
    local fe_ans=""
    read -r -p "是否托管本地前端面板？[Y/n]（默认 Y=单端口合并托管本地前端；输入 n 则切为纯后端模式，根路径 / 返回 404）: " fe_ans || true
    if [[ "${fe_ans,,}" == "n" || "${fe_ans,,}" == "no" ]]; then
      with_frontend=0
    else
      with_frontend=1
    fi
  else
    with_frontend=1
  fi

  if [[ -n "$cors_origins" ]]; then
    cors_origins="$(normalize_cors_origins "$cors_origins")"
  elif (( with_frontend == 1 )); then
    if [[ -t 0 ]]; then
      local raw_cors=""
      read -r -p "请输入前端访问域名/Origin（如 https://sub.example.com，直接回车跳过）: " raw_cors || true
      if [[ -n "${raw_cors// /}" ]]; then
        cors_origins="$(merge_with_default_cors "$raw_cors")"
      else
        log_warn "未设置 SUB_STORE_CORS_ALLOWED_ORIGINS：合并模式下通过自定义域名反代访问本地前端会因同源 crossorigin 资源被拦截返回 403 CORS origin not allowed。"
      fi
    else
      log_warn "未设置 SUB_STORE_CORS_ALLOWED_ORIGINS：合并模式下通过自定义域名反代访问本地前端会返回 403 CORS origin not allowed，请通过 --cors 或编辑 sub-store.env 添加域名。"
    fi
  fi

  fetch_latest_releases "$with_frontend"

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

  if (( with_frontend == 1 )); then
    download_artifacts "$BIN_PATH" "$FRONTEND_DIR"
    save_local_version "$LATEST_BACKEND_TAG" "$LATEST_FRONTEND_TAG"
  else
    download_artifacts "$BIN_PATH"
    save_local_version "$LATEST_BACKEND_TAG" "disabled"
  fi
  write_env_file "$addr" "$port" "$api_path" "$with_frontend" "$cors_origins"
  write_systemd_unit
  systemctl enable --now "$APP_NAME"

  if wait_service_ready; then
    install_cli_shortcut
    local display_host="$addr"
    [[ "$display_host" == "0.0.0.0" ]] && display_host="<服务器IP或域名>"
    log_ok "Sub-Store 安装并启动成功！"
    echo "  安装目录 : ${INSTALL_DIR}"
    echo "  数据目录 : ${DATA_DIR}"
    echo "  配置文件 : ${ENV_FILE}"
    echo "  备份目录 : ${BACKUP_DIR}"
    [[ -x "$CLI_PATH" ]] && echo "  快捷命令 : ${CLI_NAME} (${CLI_PATH})"
    echo "  后端版本 : ${LATEST_BACKEND_TAG}"
    if (( with_frontend == 1 )); then
      echo "  运行模式 : 单端口合并 · 本地前端托管模式"
      echo "  前端版本 : ${LATEST_FRONTEND_TAG}"
    else
      echo "  运行模式 : 单端口合并 · 纯后端模式（未托管本地前端）"
      echo "  前端版本 : 未启用（disabled）"
    fi
    echo "  Node.js  : $(node -v)"
    echo "  服务监听 : http://${addr}:${port}"
    echo "  API 路径 : ${api_path}"
    if [[ -n "$cors_origins" ]]; then
      echo "  CORS 白名单: ${cors_origins}"
    fi
    if (( with_frontend == 1 )); then
      echo "  首次访问 : http://${display_host}:${port}/?api=http://${display_host}:${port}${api_path}"
      if [[ -n "$cors_origins" && "$cors_origins" != "*" ]]; then
        local first_origin="${cors_origins%%,*}"
        echo "  面板地址 : ${first_origin}/?api=${first_origin}${api_path}"
        echo "  反代提示 : 转发至 http://127.0.0.1:${port}"
      else
        echo "  反代提示 : 转发至 http://127.0.0.1:${port}，面板地址为 https://域名/?api=https://域名${api_path}"
      fi
      echo "  安全说明 : 无密钥路径的 /api/*、/download/* 与无有效令牌的 /share/* 均返回 404；"
      echo "             根路径 / 会展示前端页面，打开带 ?api= 链接后浏览器会记住该地址。"
    else
      echo "  反代提示 : 只需转发至 http://127.0.0.1:${port}，配置 HTTPS 域名即可"
      echo "  管理入口 : ${OFFICIAL_FRONTEND_URL}/?api=https://域名${api_path}"
      echo "             （直连测试: ${OFFICIAL_FRONTEND_URL}/?api=http://${display_host}:${port}${api_path}）"
      echo "  安全说明 : 根路径 /、无密钥路径的 /api/* 与 /download/*、无有效令牌的 /share/* 均返回 404。"
    fi
    log_warn "请妥善保管 API 路径 ${api_path}，切勿泄露给他人。"
  else
    log_err "服务启动或安全校验失败，最近日志："
    journalctl -u "$APP_NAME" -n 30 --no-pager || true
    exit 1
  fi
}

# ---------------- 2. 检测版本 ----------------

do_check() {
  is_installed || die "未检测到已安装的 Sub-Store"
  local local_be local_fe api_path node_ver fe_enabled=0 merge_mode=0
  local_be="$(get_local_version backend)"
  local_fe="$(get_local_version frontend)"
  api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "")"
  node_ver="$(node -v 2>/dev/null || echo '未安装')"
  is_merge_mode && merge_mode=1
  has_frontend_enabled && fe_enabled=1
  fetch_latest_releases "$fe_enabled"

  echo "----------------------------------------"
  echo "后端版本 : ${local_be:-unknown} -> 最新: ${LATEST_BACKEND_TAG}"
  if (( fe_enabled == 1 )); then
    echo "前端版本 : ${local_fe:-unknown} -> 最新: ${LATEST_FRONTEND_TAG}"
  else
    echo "前端版本 : 未启用（纯后端模式）"
  fi
  echo "Node.js  : ${node_ver}"
  echo "运行状态 : $(systemctl is-active "$APP_NAME" 2>/dev/null || echo 'inactive')"
  echo "配置文件 : ${ENV_FILE}"
  if (( merge_mode == 1 )); then
    local addr port
    addr="$(get_env_val "SUB_STORE_BACKEND_API_HOST" "$DEFAULT_ADDR")"
    port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT")"
    echo "运行模式 : 单端口合并（SUB_STORE_BACKEND_MERGE=true）"
    echo "服务监听 : ${addr}:${port}"
  else
    local fe_addr fe_port api_host api_port prefix_state="未启用（高危）"
    fe_addr="$(get_env_val "SUB_STORE_FRONTEND_HOST" "$DEFAULT_ADDR")"
    fe_port="$(get_env_val "SUB_STORE_FRONTEND_PORT" "3000")"
    api_host="$(get_env_val "SUB_STORE_BACKEND_API_HOST" "127.0.0.1")"
    api_port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT")"
    has_env_flag "SUB_STORE_BACKEND_PREFIX" && prefix_state="已启用"
    echo "运行模式 : 旧版双端口（后端路径前缀校验: ${prefix_state}）"
    echo "前端监听 : ${fe_addr}:${fe_port}"
    echo "后端内部 : ${api_host}:${api_port}"
  fi
  echo "API 路径 : ${api_path:-未设置}"
  if has_env_flag "SUB_STORE_CORS_ALLOWED_ORIGINS"; then
    echo "CORS 白名单: $(get_env_val "SUB_STORE_CORS_ALLOWED_ORIGINS" "")"
  fi
  echo "----------------------------------------"
  if is_legacy_insecure_env; then
    log_warn "安全风险：当前未启用 SUB_STORE_BACKEND_MERGE 或 SUB_STORE_BACKEND_PREFIX，后端端口可绕过密钥路径直接访问！"
    if [[ -x "$CLI_PATH" ]]; then
      log_warn "请尽快运行升级以加固/迁移: sudo ${CLI_NAME} upgrade"
    else
      log_warn "请尽快运行升级以加固/迁移: sudo bash $0 upgrade"
    fi
  elif (( merge_mode == 1 && fe_enabled == 1 )) && ! has_env_flag "SUB_STORE_CORS_ALLOWED_ORIGINS"; then
    log_warn "提示：合并模式启用本地前端且未设置 SUB_STORE_CORS_ALLOWED_ORIGINS，自定义域名反代会导致 JS/CSS 返回 403 CORS origin not allowed。"
    log_warn "请运行: sudo ${CLI_NAME} frontend enable --cors https://你的域名"
  elif [[ "$local_be" == "$LATEST_BACKEND_TAG" ]] && { (( fe_enabled == 0 )) || [[ "$local_fe" == "$LATEST_FRONTEND_TAG" ]]; }; then
    log_ok "当前已安装的组件均已是最新版本。"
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
  ls -1t "${BACKUP_DIR}"/sub-store-backup-*-*.tar.gz 2>/dev/null || true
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

  local base_name rel_items=()
  base_name="$(basename "$INSTALL_DIR")"
  [[ -d "$DATA_DIR" ]] && rel_items+=("${base_name}/data")
  [[ -f "$ENV_FILE" ]] && rel_items+=("${base_name}/sub-store.env")

  if [[ "$allow_empty" != "1" ]]; then
    [[ -d "$DATA_DIR" ]] || die "未找到可备份的数据目录: ${DATA_DIR}"
    [[ -f "$ENV_FILE" ]] || die "未找到可备份的环境配置文件: ${ENV_FILE}"
  elif (( ${#rel_items[@]} == 0 )); then
    log_info "未检测到现有数据或配置文件，跳过备份。"
    return 0
  fi

  ensure_deps
  mkdir -p "$BACKUP_DIR"
  chmod 0700 "$BACKUP_DIR"

  local ts ver backup_file was_active=0
  ts="$(date +%Y%m%d-%H%M%S)"
  ver="$(get_local_version backend)"
  ver="${ver//[^A-Za-z0-9._-]/}"
  if [[ -z "$ver" ]]; then
    ver="unknown"
  elif [[ "$ver" != v* ]]; then
    ver="v${ver}"
  fi
  backup_file="${BACKUP_DIR}/sub-store-backup-${ver}-${ts}.tar.gz"

  if systemctl is-active --quiet "$APP_NAME"; then
    was_active=1
    log_info "暂停 Sub-Store 服务以执行一致性备份..."
    systemctl stop "$APP_NAME"
  fi

  if ! tar -czf "$backup_file" -C "$(dirname "$INSTALL_DIR")" "${rel_items[@]}"; then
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
  is_installed || die "未检测到已安装的 Sub-Store"
  create_backup 1
  prune_old_backups
}

# ---------------- 4. 升级 ----------------

harden_legacy_env_on_upgrade() {
  is_legacy_insecure_env || return 0
  log_warn "检测到旧版双端口配置未启用 SUB_STORE_BACKEND_MERGE / SUB_STORE_BACKEND_PREFIX，后端端口存在绕过密钥路径直接访问的风险！"

  local cur_addr cur_fe_port cur_api_path cur_cors extra_lines
  cur_addr="$(get_env_val "SUB_STORE_FRONTEND_HOST" "$DEFAULT_ADDR")"
  validate_addr "$cur_addr" || cur_addr="$DEFAULT_ADDR"
  cur_fe_port="$(get_env_val "SUB_STORE_FRONTEND_PORT" "$DEFAULT_PORT")"
  validate_port "$cur_fe_port" || cur_fe_port="$DEFAULT_PORT"
  cur_api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "")"
  cur_cors="$(get_env_val "SUB_STORE_CORS_ALLOWED_ORIGINS" "")"
  extra_lines="$(extract_custom_env_lines "$ENV_FILE")"

  if [[ -n "$cur_api_path" ]]; then
    cur_api_path="$(normalize_api_path "$cur_api_path")"
  else
    cur_api_path="/$(openssl rand -hex 12)"
    log_warn "原配置缺少 API 密钥路径，已自动生成: ${cur_api_path}"
  fi

  if [[ -t 0 ]]; then
    local mode_choice=""
    echo "请选择安全修复方式："
    echo "  [1] 迁移至单端口合并模式 SUB_STORE_BACKEND_MERGE=true（推荐）"
    echo "  [2] 保留双端口模式，仅启用 SUB_STORE_BACKEND_PREFIX=true 拦截无密钥路径请求"
    read -r -p "请输入选项 [默认 1]: " mode_choice || true
    if [[ "${mode_choice:-1}" == "2" ]]; then
      set_env_var "SUB_STORE_FRONTEND_BACKEND_PATH" "$cur_api_path" "$ENV_FILE"
      set_env_var "SUB_STORE_BACKEND_PREFIX" "true" "$ENV_FILE"
      log_ok "已启用 SUB_STORE_BACKEND_PREFIX=true，后端端口现已拦截无密钥路径请求。"
      UPGRADE_MIGRATION_RESULT="keep_dual"
      return 0
    fi

    local new_port="" keep_fe_ans="" keep_fe=0
    while true; do
      read -r -p "请输入单端口合并模式的监听端口 [默认 ${cur_fe_port}]: " new_port || true
      new_port="${new_port:-$cur_fe_port}"
      validate_port "$new_port" && break
      log_warn "请输入 1024-65535 之间的有效端口号"
    done
    read -r -p "是否保留本地前端托管？[Y/n]（默认 Y=保留本地前端；输入 n 则切为纯后端模式，根路径 / 返回 404）: " keep_fe_ans || true
    if [[ "${keep_fe_ans,,}" == "n" || "${keep_fe_ans,,}" == "no" ]]; then
      keep_fe=0
      UPGRADE_MIGRATION_RESULT="merge_pure_be"
    else
      keep_fe=1
      UPGRADE_MIGRATION_RESULT="merge_with_fe"
      if [[ -z "$cur_cors" ]]; then
        local raw_cors=""
        read -r -p "请输入前端访问域名/Origin（如 https://sub.example.com，直接回车跳过）: " raw_cors || true
        if [[ -n "${raw_cors// /}" ]]; then
          cur_cors="$(merge_with_default_cors "$raw_cors")"
        else
          log_warn "未设置 SUB_STORE_CORS_ALLOWED_ORIGINS：自定义域名反代访问本地前端将因 403 CORS origin not allowed 无法加载页面。"
        fi
      fi
    fi
    write_env_file "$cur_addr" "$new_port" "$cur_api_path" "$keep_fe" "$cur_cors" "$extra_lines"
    log_ok "已迁移至单端口合并模式（监听 ${cur_addr}:${new_port}，API 路径 ${cur_api_path}）。"
    if (( keep_fe == 0 )); then
      log_info "管理入口: ${OFFICIAL_FRONTEND_URL}/?api=https://域名${cur_api_path}"
    elif [[ -n "$cur_cors" && "$cur_cors" != "*" ]]; then
      log_info "管理入口: ${cur_cors%%,*}/?api=${cur_cors%%,*}${cur_api_path}"
    else
      log_info "管理入口: https://域名/?api=https://域名${cur_api_path}"
    fi
    log_warn "请确认反向代理转发目标为 http://127.0.0.1:${new_port}，并在浏览器中清理该域名旧的站点数据。"
    return 0
  fi

  set_env_var "SUB_STORE_FRONTEND_BACKEND_PATH" "$cur_api_path" "$ENV_FILE"
  set_env_var "SUB_STORE_BACKEND_PREFIX" "true" "$ENV_FILE"
  log_warn "非交互模式下已自动启用 SUB_STORE_BACKEND_PREFIX=true 以立即阻断无密钥路径访问，建议后续手动迁移至单端口合并模式。"
  UPGRADE_MIGRATION_RESULT="keep_dual"
}

do_upgrade() {
  local force="${1:-}"
  is_installed || die "未检测到已安装的 Sub-Store，请先安装"

  ensure_deps
  ensure_node

  local local_be local_fe fe_enabled=0 legacy_insecure=0
  local_be="$(get_local_version backend)"
  local_fe="$(get_local_version frontend)"
  has_frontend_enabled && fe_enabled=1
  is_legacy_insecure_env && legacy_insecure=1
  fetch_latest_releases "$fe_enabled"

  log_info "后端版本: ${local_be:-unknown} -> 最新: ${LATEST_BACKEND_TAG}"
  if (( fe_enabled == 1 )); then
    log_info "前端版本: ${local_fe:-unknown} -> 最新: ${LATEST_FRONTEND_TAG}"
  else
    log_info "前端状态: 未启用（纯后端模式）"
  fi

  if (( legacy_insecure == 0 )) \
    && [[ "$local_be" == "$LATEST_BACKEND_TAG" ]] \
    && { (( fe_enabled == 0 )) || [[ "$local_fe" == "$LATEST_FRONTEND_TAG" ]]; } \
    && [[ "$force" != "--force" ]]; then
    if [[ -t 0 ]]; then
      local ans=""
      read -r -p "当前已安装的组件均已是最新版本，是否强制重新下载覆盖？[y/N]: " ans
      [[ "${ans,,}" == "y" ]] || return 0
    else
      log_ok "当前已是最新版本，无需升级。"
      return 0
    fi
  fi

  local tmp_dir new_bin new_frontend rollback_dir
  tmp_dir="$(new_work_dir)"
  new_bin="${tmp_dir}/sub-store.bundle.js.new"
  new_frontend="${tmp_dir}/frontend.new"
  rollback_dir="${tmp_dir}/rollback"

  if (( fe_enabled == 1 )); then
    download_artifacts "$new_bin" "$new_frontend"
  else
    download_artifacts "$new_bin"
  fi

  log_info "升级前自动执行停服备份..."
  create_backup 0 1
  if systemctl is-active --quiet "$APP_NAME"; then
    systemctl stop "$APP_NAME"
  fi

  mkdir -p "$rollback_dir"
  [[ -f "$BIN_PATH" ]] && cp -a "$BIN_PATH" "${rollback_dir}/sub-store.bundle.js"
  [[ -d "$FRONTEND_DIR" ]] && cp -a "$FRONTEND_DIR" "${rollback_dir}/frontend"
  [[ -f "$VERSION_FILE" ]] && cp -a "$VERSION_FILE" "${rollback_dir}/.version"

  local UPGRADE_MIGRATION_RESULT="" target_fe_ver="disabled"
  if (( legacy_insecure == 1 )); then
    harden_legacy_env_on_upgrade
  fi

  if [[ "$UPGRADE_MIGRATION_RESULT" == "merge_with_fe" && ! -d "$new_frontend" ]]; then
    fetch_latest_releases 1
    download_frontend_only "$new_frontend"
  fi

  install -m 0644 -o root -g root "$new_bin" "$BIN_PATH"
  if [[ "$UPGRADE_MIGRATION_RESULT" == "merge_pure_be" ]]; then
    rm -rf "$FRONTEND_DIR"
    target_fe_ver="disabled"
  elif has_frontend_enabled; then
    rm -rf "$FRONTEND_DIR"
    cp -a "$new_frontend" "$FRONTEND_DIR"
    chown -R root:root "$FRONTEND_DIR"
    chmod -R a+rX "$FRONTEND_DIR"
    target_fe_ver="$LATEST_FRONTEND_TAG"
  else
    target_fe_ver="disabled"
  fi
  save_local_version "$LATEST_BACKEND_TAG" "$target_fe_ver"
  write_systemd_unit

  systemctl start "$APP_NAME"

  if wait_service_ready; then
    prune_old_backups
    log_ok "升级成功！后端: $(get_local_version backend)，前端: $(get_local_version frontend)"
  else
    log_err "新版本启动或安全校验失败，正在自动回滚..."
    journalctl -u "$APP_NAME" -n 25 --no-pager || true
    systemctl stop "$APP_NAME" 2>/dev/null || true

    [[ -f "${rollback_dir}/sub-store.bundle.js" ]] && install -m 0644 -o root -g root "${rollback_dir}/sub-store.bundle.js" "$BIN_PATH"
    if [[ -d "${rollback_dir}/frontend" ]]; then
      rm -rf "$FRONTEND_DIR"
      cp -a "${rollback_dir}/frontend" "$FRONTEND_DIR"
      chown -R root:root "$FRONTEND_DIR"
      chmod -R a+rX "$FRONTEND_DIR"
    else
      rm -rf "$FRONTEND_DIR"
    fi
    if [[ -f "${rollback_dir}/.version" ]]; then
      cp -a "${rollback_dir}/.version" "$VERSION_FILE"
    else
      rm -f "$VERSION_FILE"
    fi
    write_systemd_unit
    if [[ -n "$LAST_BACKUP_FILE" && -f "$LAST_BACKUP_FILE" ]]; then
      find "$DATA_DIR" -mindepth 1 -delete
      tar -xzpf "$LAST_BACKUP_FILE" --no-same-owner -C "$(dirname "$INSTALL_DIR")"
      chown -R "${APP_USER}:${APP_USER}" "$DATA_DIR"
      chmod 0750 "$DATA_DIR"
      [[ -f "$ENV_FILE" ]] && { chown root:"${APP_USER}" "$ENV_FILE"; chmod 0640 "$ENV_FILE"; }
    fi
    systemctl start "$APP_NAME" || true
    die "升级失败，已回滚至旧版本与升级前数据。"
  fi
}

# ---------------- 5. 恢复备份 ----------------

do_restore() {
  is_installed || die "未检测到已安装的 Sub-Store，请先执行 install 安装基础程序后再恢复数据"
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

  local tmp_dir restore_dir restored_data restored_env
  tmp_dir="$(new_work_dir)"
  restore_dir="${tmp_dir}/restore"
  mkdir -p "$restore_dir"
  tar -xzpf "$archive" --no-same-owner -C "$restore_dir" || die "解压备份失败"

  restored_data="${restore_dir}/sub-store/data"
  restored_env="${restore_dir}/sub-store/sub-store.env"
  [[ -d "$restored_data" ]] || die "无效的备份包：未找到 sub-store/data 目录"
  [[ -f "$restored_env" ]] || die "无效的备份包：未找到 sub-store/sub-store.env"

  local b_addr="" b_port="" b_api_port="" b_api_path="" b_merge=0 b_fe=0 b_insecure=0 summary=""
  b_api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "" "$restored_env")"
  has_frontend_enabled "$restored_env" && b_fe=1

  if is_merge_mode "$restored_env"; then
    b_merge=1
    b_addr="$(get_env_val "SUB_STORE_BACKEND_API_HOST" "$DEFAULT_ADDR" "$restored_env")"
    b_port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT" "$restored_env")"
    validate_addr "$b_addr" || die "备份配置中的监听地址无效: ${b_addr}"
    validate_port "$b_port" || die "备份配置中的监听端口无效: ${b_port}"
    b_api_path="$(normalize_api_path "$b_api_path")"
    [[ -n "$b_api_path" ]] || die "备份配置中的 API 路径为空或无效"
    summary="单端口合并模式，监听 ${b_addr}:${b_port}，前端 $( (( b_fe == 1 )) && echo '启用' || echo '禁用' )，API 路径 ${b_api_path}"
  else
    b_addr="$(get_env_val "SUB_STORE_FRONTEND_HOST" "$DEFAULT_ADDR" "$restored_env")"
    b_port="$(get_env_val "SUB_STORE_FRONTEND_PORT" "3000" "$restored_env")"
    b_api_port="$(get_env_val "SUB_STORE_BACKEND_API_PORT" "$DEFAULT_PORT" "$restored_env")"
    validate_addr "$b_addr" || die "备份配置中的前端监听地址无效: ${b_addr}"
    validate_port "$b_port" || die "备份配置中的前端端口无效: ${b_port}"
    validate_port "$b_api_port" || die "备份配置中的后端内部端口无效: ${b_api_port}"
    [[ "$b_api_port" != "$b_port" ]] || die "备份配置中的后端端口 (${b_api_port}) 不能与前端端口 (${b_port}) 相同"
    b_api_path="$(normalize_api_path "$b_api_path")"
    [[ -n "$b_api_path" ]] || die "备份配置中的 API 路径为空或无效"
    if is_legacy_insecure_env "$restored_env"; then
      b_insecure=1
      summary="旧版双端口模式，前端 ${b_addr}:${b_port}，后端 127.0.0.1:${b_api_port}，API 路径 ${b_api_path}（恢复时将自动追加 SUB_STORE_BACKEND_PREFIX=true 加固）"
    else
      summary="双端口模式，前端 ${b_addr}:${b_port}，后端 127.0.0.1:${b_api_port}，API 路径 ${b_api_path}"
    fi
  fi

  if (( force_yes == 0 )); then
    [[ -t 0 ]] || die "非交互环境恢复请附加 -y 或 --yes"
    echo "备份包含数据与环境配置（${summary}）"
    local confirm=""
    read -r -p "确认用 ${archive} 覆盖当前 Sub-Store 数据与配置？输入 YES 继续: " confirm
    [[ "$confirm" == "YES" ]] || { log_info "已取消恢复"; return 0; }
  fi

  local need_fe_download=0 staged_fe=""
  if (( b_fe == 1 )) && [[ ! -f "${FRONTEND_DIR}/index.html" ]]; then
    need_fe_download=1
    staged_fe="${tmp_dir}/frontend.restore"
    log_info "备份配置启用了本地前端，但当前未安装前端文件，正在下载最新前端..."
    fetch_latest_releases 1
    download_frontend_only "$staged_fe"
  fi

  log_info "停止 Sub-Store 服务..."
  if systemctl is-active --quiet "$APP_NAME"; then
    systemctl stop "$APP_NAME"
  fi

  mkdir -p "$DATA_DIR"
  find "$DATA_DIR" -mindepth 1 -delete
  cp -a "${restored_data}/." "${DATA_DIR}/"
  chown -R "${APP_USER}:${APP_USER}" "$DATA_DIR"
  chmod 0750 "$DATA_DIR"

  cp -a "$restored_env" "$ENV_FILE"
  chown root:"${APP_USER}" "$ENV_FILE"
  chmod 0640 "$ENV_FILE"

  if (( b_insecure == 1 )); then
    set_env_var "SUB_STORE_BACKEND_PREFIX" "true" "$ENV_FILE"
    log_warn "恢复的旧版备份未启用路径前缀校验，已自动追加 SUB_STORE_BACKEND_PREFIX=true 防止后端裸奔。"
  fi

  if (( need_fe_download == 1 )); then
    rm -rf "$FRONTEND_DIR"
    cp -a "$staged_fe" "$FRONTEND_DIR"
    chown -R root:root "$FRONTEND_DIR"
    chmod -R a+rX "$FRONTEND_DIR"
    save_local_version "$(get_local_version backend)" "$LATEST_FRONTEND_TAG"
  fi

  log_info "已恢复数据与 sub-store.env（${summary}）"

  systemctl start "$APP_NAME"
  if wait_service_ready; then
    log_ok "备份恢复并启动成功！"
  else
    log_err "恢复后服务启动或安全校验失败，最近日志："
    journalctl -u "$APP_NAME" -n 30 --no-pager || true
    exit 1
  fi
}

# ---------------- 6. 本地前端开关 ----------------

do_frontend() {
  local action="${1:-}"
  shift || true
  is_installed || die "未检测到已安装的 Sub-Store"

  case "$action" in
    enable)
      local cors_arg=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --cors)
            [[ $# -ge 2 ]] || die "--cors 需要提供允许的 Origin 列表"
            cors_arg="$2"
            shift 2
            ;;
          --cors=*)
            cors_arg="${1#*=}"
            shift
            ;;
          *)
            die "未知 frontend enable 参数: $1"
            ;;
        esac
      done

      if is_legacy_insecure_env; then
        die "检测到旧版未加固配置，请先运行 upgrade 迁移至单端口合并模式后再管理前端"
      fi

      local cors_val="" existing_cors=""
      existing_cors="$(get_env_val "SUB_STORE_CORS_ALLOWED_ORIGINS" "")"
      if [[ -n "$cors_arg" ]]; then
        cors_val="$(merge_with_default_cors "$cors_arg")"
      elif [[ -n "$existing_cors" ]]; then
        cors_val="$existing_cors"
      elif [[ -t 0 ]]; then
        local raw_cors=""
        read -r -p "请输入前端访问域名/Origin（如 https://sub.example.com，直接回车跳过）: " raw_cors || true
        if [[ -n "${raw_cors// /}" ]]; then
          cors_val="$(merge_with_default_cors "$raw_cors")"
        else
          log_warn "未设置 SUB_STORE_CORS_ALLOWED_ORIGINS：自定义域名反代访问本地前端将因 403 CORS origin not allowed 无法加载页面。"
        fi
      else
        log_warn "未设置 SUB_STORE_CORS_ALLOWED_ORIGINS：合并模式下自定义域名反代需传入 --cors https://你的域名 以免出现 403。"
      fi

      ensure_deps
      fetch_latest_releases 1
      local tmp_dir staged_fe rollback_dir
      tmp_dir="$(new_work_dir)"
      staged_fe="${tmp_dir}/frontend.enable"
      rollback_dir="${tmp_dir}/rollback"
      download_frontend_only "$staged_fe"

      mkdir -p "$rollback_dir"
      cp -a "$ENV_FILE" "${rollback_dir}/sub-store.env"
      [[ -d "$FRONTEND_DIR" ]] && cp -a "$FRONTEND_DIR" "${rollback_dir}/frontend"
      [[ -f "$VERSION_FILE" ]] && cp -a "$VERSION_FILE" "${rollback_dir}/.version"

      if systemctl is-active --quiet "$APP_NAME"; then
        systemctl stop "$APP_NAME"
      fi

      rm -rf "$FRONTEND_DIR"
      cp -a "$staged_fe" "$FRONTEND_DIR"
      chown -R root:root "$FRONTEND_DIR"
      chmod -R a+rX "$FRONTEND_DIR"
      set_env_var "SUB_STORE_FRONTEND_PATH" "$FRONTEND_DIR" "$ENV_FILE"
      if [[ -n "$cors_val" ]]; then
        set_env_var "SUB_STORE_CORS_ALLOWED_ORIGINS" "$cors_val" "$ENV_FILE"
      fi
      save_local_version "$(get_local_version backend)" "$LATEST_FRONTEND_TAG"

      systemctl start "$APP_NAME"
      if wait_service_ready; then
        local api_path first_origin=""
        api_path="$(get_env_val "SUB_STORE_FRONTEND_BACKEND_PATH" "")"
        log_ok "已启用本地前端托管（版本: ${LATEST_FRONTEND_TAG}）！"
        if [[ -n "$cors_val" ]]; then
          echo "  CORS 白名单: ${cors_val}"
          if [[ "$cors_val" != "*" ]]; then
            first_origin="${cors_val%%,*}"
            echo "  访问入口   : ${first_origin}/?api=${first_origin}${api_path}"
          fi
        fi
        if [[ -z "$first_origin" ]]; then
          echo "  访问入口   : https://域名/?api=https://域名${api_path}"
        fi
      else
        log_err "启用本地前端后启动或校验失败，正在回滚..."
        journalctl -u "$APP_NAME" -n 25 --no-pager || true
        systemctl stop "$APP_NAME" 2>/dev/null || true
        cp -a "${rollback_dir}/sub-store.env" "$ENV_FILE"
        chown root:"${APP_USER}" "$ENV_FILE"
        chmod 0640 "$ENV_FILE"
        if [[ -d "${rollback_dir}/frontend" ]]; then
          rm -rf "$FRONTEND_DIR"
          cp -a "${rollback_dir}/frontend" "$FRONTEND_DIR"
          chown -R root:root "$FRONTEND_DIR"
          chmod -R a+rX "$FRONTEND_DIR"
        else
          rm -rf "$FRONTEND_DIR"
        fi
        if [[ -f "${rollback_dir}/.version" ]]; then
          cp -a "${rollback_dir}/.version" "$VERSION_FILE"
        else
          rm -f "$VERSION_FILE"
        fi
        systemctl start "$APP_NAME" || true
        die "启用本地前端失败，已回滚原配置。"
      fi
      ;;
    disable)
      is_merge_mode || die "旧版双端口模式不支持单独关闭前端，请先运行 upgrade 迁移至单端口合并模式"
      local tmp_dir rollback_dir
      tmp_dir="$(new_work_dir)"
      rollback_dir="${tmp_dir}/rollback"
      mkdir -p "$rollback_dir"
      cp -a "$ENV_FILE" "${rollback_dir}/sub-store.env"
      [[ -d "$FRONTEND_DIR" ]] && cp -a "$FRONTEND_DIR" "${rollback_dir}/frontend"
      [[ -f "$VERSION_FILE" ]] && cp -a "$VERSION_FILE" "${rollback_dir}/.version"

      if systemctl is-active --quiet "$APP_NAME"; then
        systemctl stop "$APP_NAME"
      fi

      unset_env_var "SUB_STORE_FRONTEND_PATH" "$ENV_FILE"
      rm -rf "$FRONTEND_DIR"
      save_local_version "$(get_local_version backend)" "disabled"

      systemctl start "$APP_NAME"
      if wait_service_ready; then
        log_ok "已关闭本地前端托管，当前为纯后端模式（根路径 / 返回 404）。"
      else
        log_err "关闭本地前端后启动或校验失败，正在回滚..."
        journalctl -u "$APP_NAME" -n 25 --no-pager || true
        systemctl stop "$APP_NAME" 2>/dev/null || true
        cp -a "${rollback_dir}/sub-store.env" "$ENV_FILE"
        chown root:"${APP_USER}" "$ENV_FILE"
        chmod 0640 "$ENV_FILE"
        if [[ -d "${rollback_dir}/frontend" ]]; then
          rm -rf "$FRONTEND_DIR"
          cp -a "${rollback_dir}/frontend" "$FRONTEND_DIR"
          chown -R root:root "$FRONTEND_DIR"
          chmod -R a+rX "$FRONTEND_DIR"
        fi
        if [[ -f "${rollback_dir}/.version" ]]; then
          cp -a "${rollback_dir}/.version" "$VERSION_FILE"
        else
          rm -f "$VERSION_FILE"
        fi
        systemctl start "$APP_NAME" || true
        die "关闭本地前端失败，已回滚原配置。"
      fi
      ;;
    *)
      die "用法: frontend <enable [--cors ORIGINS] | disable>"
      ;;
  esac
}

# ---------------- 7. 卸载 ----------------

do_uninstall() {
  local force="${1:-}"
  if ! is_installed \
    && [[ ! -d "$INSTALL_DIR" ]] \
    && [[ ! -f "$SERVICE_FILE" ]] \
    && [[ ! -d "${SERVICE_FILE}.d" ]] \
    && [[ ! -f "$CLI_PATH" ]] \
    && ! id -u "$APP_USER" >/dev/null 2>&1 \
    && ! getent group "$APP_USER" >/dev/null 2>&1; then
    log_warn "系统上未检测到 Sub-Store 安装或残留。"
    return 0
  fi

  log_warn "即将彻底卸载并移除以下内容："
  echo "  1. systemd 服务：${SERVICE_FILE}"
  echo "  2. 安装与全部数据目录：${INSTALL_DIR}"
  echo "  3. 系统用户与同名用户组：${APP_USER}"
  echo "  4. 全局快捷命令：${CLI_PATH}"
  echo "  * 卸载前将自动备份现有数据至 ${BACKUP_DIR}，且备份目录保留不删除。"
  echo "  * 系统 Node.js 运行环境将被保留，不予卸载。"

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
  rm -rf /var/tmp/sub-store-mgr.* 2>/dev/null || true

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
    log_warn "Sub-Store 核心文件与服务已移除，但存在上述未清理项，请按提示排查。"
    exit 1
  fi

  log_ok "Sub-Store 卸载完成（备份目录 ${BACKUP_DIR} 已保留）。"
}

# ---------------- 交互菜单与入口 ----------------

show_menu() {
  [[ -t 0 ]] || die "非交互环境请显式传入子命令（运行 --help 查看用法）"
  while true; do
    echo
    echo "=========================================="
    echo "   Sub-Store 原生 Node.js 管理脚本"
    echo "=========================================="
    echo "  1) 一键安装"
    echo "  2) 检测版本与状态"
    echo "  3) 升级到最新版"
    echo "  4) 立即备份数据"
    echo "  5) 从备份恢复"
    echo "  6) 查看实时日志 (Ctrl+C 退出)"
    echo "  7) 卸载 Sub-Store"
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
  install [选项]                安装 Sub-Store（单端口合并模式，默认监听 ${DEFAULT_ADDR}:${DEFAULT_PORT}，默认托管本地前端）
    --addr ADDR                 监听地址（127.0.0.1 或 0.0.0.0，默认 ${DEFAULT_ADDR}）
    --port PORT                 监听端口（1024-65535，默认 ${DEFAULT_PORT}）
    --api-path PATH             后端 API 密钥路径（缺省自动生成随机路径，禁用 /share、/api、/download）
    --with-frontend             启用本地前端静态文件托管（默认）
    --no-frontend               禁用本地前端托管（纯后端模式，根路径 / 返回 404）
    --cors ORIGINS              自定义 SUB_STORE_CORS_ALLOWED_ORIGINS（逗号分隔）
  check | version               检测本地组件版本、运行模式与安全状态
  upgrade [--force]             自动备份并升级（旧版双端口配置会自动提示迁移或加固）
  backup                        停服一致性备份（打包 data 与 sub-store.env，默认保留最近 ${BACKUP_KEEP_COUNT} 份）
  restore [FILE|--latest] [-y]  从备份恢复 data 与 sub-store.env
  frontend enable [--cors URL]  启用本地前端托管并写入 CORS 白名单（自动合并官方前端域名）
  frontend disable              关闭本地前端托管（切回纯后端模式，根路径 / 返回 404）
  uninstall [-y|--yes]          自动备份后彻底卸载（保留 ${BACKUP_DIR}）
  self-update                   同步远程最新管理脚本至 ${CLI_PATH}
EOF
}

main() {
  require_root "$@"
  require_systemd
  case "${1:-}" in
    "") show_menu ;;
    install)
      shift
      local addr_arg="" port_arg="" api_path_arg="" with_frontend_arg="" cors_arg=""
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
          --api-port|--api-port=*)
            die "--api-port 已废弃：现采用单端口合并模式（SUB_STORE_BACKEND_MERGE=true），请仅使用 --port"
            ;;
          --api-path)
            [[ $# -ge 2 ]] || die "--api-path 需要提供路径参数"
            api_path_arg="$2"
            shift 2
            ;;
          --api-path=*)
            api_path_arg="${1#*=}"
            shift
            ;;
          --with-frontend)
            with_frontend_arg="1"
            shift
            ;;
          --no-frontend)
            with_frontend_arg="0"
            shift
            ;;
          --cors)
            [[ $# -ge 2 ]] || die "--cors 需要提供允许的 Origin 列表"
            cors_arg="$2"
            shift 2
            ;;
          --cors=*)
            cors_arg="${1#*=}"
            shift
            ;;
          *)
            die "未知 install 参数: $1"
            ;;
        esac
      done
      do_install "$addr_arg" "$port_arg" "$api_path_arg" "$with_frontend_arg" "$cors_arg"
      ;;
    check|version)   do_check ;;
    upgrade|update)  do_upgrade "${2:-}" ;;
    backup)          do_backup ;;
    restore)         shift; do_restore "$@" ;;
    frontend)        shift; do_frontend "$@" ;;
    uninstall)                 do_uninstall "${2:-}" ;;
    self-update|update-script) do_self_update ;;
    -h|--help|help)            usage ;;
    *)               usage; exit 1 ;;
  esac
}

main "$@"
