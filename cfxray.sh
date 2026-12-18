#!/usr/bin/env bash
set -Eeuo pipefail

CONFIG_DIR="${CXN_CONFIG_DIR:-/usr/local/etc/xray}"
CONFIG_FILE="${CONFIG_DIR}/config.json"
CERT_DIR="${CONFIG_DIR}/certs"
XRAY_LOG_DIR="${CXN_XRAY_LOG_DIR:-/var/log/xray}"
LOGROTATE_CONF_DIR="${CXN_LOGROTATE_CONF_DIR:-/etc/logrotate.d}"
XRAY_LOGROTATE_FILE="${LOGROTATE_CONF_DIR}/xray"
LOGROTATE_MARKER="# Managed by cfxray.sh"
SYSTEMD_UNIT_DIR="${CXN_SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
LOGROTATE_FALLBACK_SERVICE="cfxray-logrotate.service"
LOGROTATE_FALLBACK_TIMER="cfxray-logrotate.timer"
STATE_DIR="${CXN_STATE_DIR:-/etc/cloudflare-xray-node}"
STATE_FILE="${STATE_DIR}/state.json"
LINKS_FILE="${CXN_LINKS_FILE:-/root/xray-node-links.txt}"
XRAY_INSTALL_URL="https://github.com/XTLS/Xray-install/raw/main/install-release.sh"
XRAY_CORE_LATEST_API="https://api.github.com/repos/XTLS/Xray-core/releases/latest"
XRAY_CORE_RELEASES_URL="https://github.com/XTLS/Xray-core/releases"
XRAY_DAT_DIR="${CXN_XRAY_DAT_DIR:-/usr/local/share/xray}"
XRAY_GEOIP_LATEST_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat"
XRAY_GEOSITE_LATEST_URL="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"
XRAY_SERVICE_NAME="${CXN_XRAY_SERVICE_NAME:-xray}"
WARP_MENU_URL="${CXN_WARP_MENU_URL:-https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh}"
DEFAULT_WS_CLIENT_ADDR="${CXN_DEFAULT_WS_CLIENT_ADDR:-www.wto.org}"

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;34m'
cyan='\033[0;36m'
bold='\033[1m'
dim='\033[2m'
plain='\033[0m'

TMP_ROOT=""
tmp_dir=""
xray_bin=""
uuid=""
ws_domain=""
ws_cert_file=""
ws_key_file=""
ws_client_addr=""
ws_client_port=443
reuse_ws_metadata=0
show_qr_in_links=1
CONFIG_BACKUP_KEEP=5
XRAY_UPDATE_CACHE_FILE="${CXN_XRAY_UPDATE_CACHE_FILE:-${HOME:-/root}/.cache/cfxray/xray-update.json}"
XRAY_UPDATE_CACHE_TTL="${CXN_XRAY_UPDATE_CACHE_TTL:-21600}"
vless_ws_enabled=0
vmess_ws_enabled=0
vless_xhttp_enabled=0
reality_enabled=0

vless_ws_port=8443
vless_ws_public_port=""
vless_ws_path=""
vless_ws_host=""
vless_ws_tag=""

vmess_ws_port=2096
vmess_ws_public_port=""
vmess_ws_path=""
vmess_ws_host=""
vmess_ws_tag=""

vless_xhttp_port=2083
vless_xhttp_public_port=""
vless_xhttp_path=""
vless_xhttp_host=""
vless_xhttp_tag=""

reality_port=443
reality_addr=""
reality_target="apple.com"
reality_target_port=443
reality_private_key=""
reality_public_key=""
reality_short_id=""
reality_fingerprint="chrome"
reality_spider_x="/"
reality_tag=""

xray_update_checked=0
xray_current_version_cache=""
xray_latest_version_cache=""
xray_update_state_cache=""

CLOUDFLARE_WS_TLS_PORTS="443 8443 2053 2083 2087 2096"
UI_LINE="----------------------------------------------------------------------"

# 主菜单编号的唯一来源：菜单显示、case 分支和状态提示都引用这些常量。
MENU_INSTALL=1
MENU_LIST=2
MENU_ADD=3
MENU_MODIFY=4
MENU_DELETE=5
MENU_LINKS=6
MENU_RESTART=7
MENU_UPDATE=8
MENU_WARP=9
MENU_UNINSTALL=10
MENU_DELETE_ALL=11
MENU_EXIT=0

ui_line() {
  printf '%b%s%b\n' "${dim}" "${UI_LINE}" "${plain}"
}

ui_title() {
  local title="$1"
  local subtitle="${2:-}"

  echo
  ui_line
  printf '%b%s%b\n' "${bold}${cyan}" "${title}" "${plain}"
  if [[ -n "${subtitle}" ]]; then
    printf '%b%s%b\n' "${dim}" "${subtitle}" "${plain}"
  fi
  ui_line
}

ui_section() {
  echo
  printf '%b== %s ==%b\n' "${bold}${cyan}" "$*" "${plain}"
}

ui_group() {
  printf '%b-- %s --%b\n' "${cyan}" "$*" "${plain}"
}

ui_kv() {
  local key="$1"
  local value="$2"

  printf '  %b%-16s%b %s\n' "${cyan}" "${key}:" "${plain}" "${value}"
}

ui_option() {
  local number="$1"
  local label="$2"
  local detail="${3:-}"

  if [[ -n "${detail}" ]]; then
    printf '  %b%2s%b) %-22s %b%s%b\n' "${yellow}" "${number}" "${plain}" "${label}" "${dim}" "${detail}" "${plain}"
  else
    printf '  %b%2s%b) %s\n' "${yellow}" "${number}" "${plain}" "${label}"
  fi
}

ui_note() {
  printf '  %b%s%b\n' "${dim}" "$*" "${plain}"
}

ui_clear_screen() {
  if [[ -t 1 ]]; then
    printf '\033[H\033[2J\033[3J'
  fi
}

pause_for_enter() {
  local message="${1:-按 Enter 返回主菜单}"
  local _

  echo
  read -r -p "$(printf '%b%s%b' "${cyan}" "${message}" "${plain}")" _ || true
}

run_menu_action() {
  "$@"
  pause_for_enter
  ui_clear_screen
}

run_menu_action_immediate() {
  "$@"
  ui_clear_screen
}

log() {
  printf '%b[INFO]%b %s\n' "${blue}" "${plain}" "$*" >&2
}

warn() {
  printf '%b[WARN]%b %s\n' "${yellow}" "${plain}" "$*" >&2
}

err() {
  printf '%b[ERR]%b %s\n' "${red}" "${plain}" "$*" >&2
}

die() {
  err "$*"
  exit 1
}

cleanup() {
  if [[ -n "${TMP_ROOT}" && -d "${TMP_ROOT}" ]]; then
    rm -rf "${TMP_ROOT}"
  elif [[ -n "${tmp_dir}" && -d "${tmp_dir}" ]]; then
    rm -rf "${tmp_dir}"
  fi
}
trap cleanup EXIT

# 整个进程只创建一个临时根目录，所有动作复用；EXIT 时统一清理。
init_tmp_dir() {
  if [[ -z "${TMP_ROOT}" ]]; then
    TMP_ROOT="$(mktemp -d)"
  fi
  tmp_dir="${TMP_ROOT}"
}

prompt() {
  local message="$1"
  local default="${2:-}"
  local value
  local prompt_text

  if [[ -n "${default}" ]]; then
    prompt_text="$(printf '%b%s%b %b[%s]%b: ' "${cyan}" "${message}" "${plain}" "${dim}" "${default}" "${plain}")"
    read -r -p "${prompt_text}" value
    printf '%s' "${value:-$default}"
  else
    prompt_text="$(printf '%b%s%b: ' "${cyan}" "${message}" "${plain}")"
    read -r -p "${prompt_text}" value
    printf '%s' "${value}"
  fi
}

confirm() {
  local message="$1"
  local default="${2:-y}"
  local suffix="[Y/n]"
  local value
  local prompt_text

  [[ "${default}" == "n" ]] && suffix="[y/N]"
  prompt_text="$(printf '%b%s%b %b%s%b: ' "${cyan}" "${message}" "${plain}" "${dim}" "${suffix}" "${plain}")"
  read -r -p "${prompt_text}" value
  value="${value:-$default}"
  [[ "${value}" =~ ^[Yy]$ ]]
}

need_root() {
  [[ "${EUID}" -eq 0 ]] || die "请使用 root 用户运行此脚本。"
}

desired_xray_install_user() {
  printf '%s' "${CXN_XRAY_INSTALL_USER:-root}"
}

effective_xray_service_user() {
  local user=""

  if [[ -n "${CXN_EFFECTIVE_XRAY_USER:-}" ]]; then
    printf '%s' "${CXN_EFFECTIVE_XRAY_USER}"
    return
  fi

  if command -v systemctl >/dev/null 2>&1; then
    user="$(systemctl show -p User --value "${XRAY_SERVICE_NAME}" 2>/dev/null | head -n 1 || true)"
  fi

  if [[ -z "${user}" ]]; then
    user="$(desired_xray_install_user)"
  fi

  printf '%s' "${user:-root}"
}

effective_xray_service_group() {
  local user="$1"

  if [[ -n "${CXN_EFFECTIVE_XRAY_GROUP:-}" ]]; then
    printf '%s' "${CXN_EFFECTIVE_XRAY_GROUP}"
    return
  fi

  if id -gn "${user}" >/dev/null 2>&1; then
    id -gn "${user}"
    return
  fi

  printf '%s' "${user:-root}"
}

check_system() {
  local version_major

  [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release，暂不支持当前系统。"
  # shellcheck disable=SC1091
  source /etc/os-release

  case "${ID:-}" in
    debian|ubuntu) ;;
    *)
      die "当前仅支持 Debian/Ubuntu，检测到系统 ID: ${ID:-unknown}"
      ;;
  esac

  version_major="${VERSION_ID:-0}"
  version_major="${version_major%%.*}"
  if [[ "${ID}" == "debian" ]] && (( version_major < 10 )); then
    die "当前仅支持 Debian 10+，检测到版本：${VERSION_ID:-unknown}"
  fi
  if [[ "${ID}" == "ubuntu" ]] && (( version_major < 20 )); then
    die "当前仅支持 Ubuntu 20.04+，检测到版本：${VERSION_ID:-unknown}"
  fi

  command -v systemctl >/dev/null 2>&1 || die "当前脚本需要 systemd/systemctl。"
}

install_dependencies() {
  local command_name
  local missing=0
  local ca_bundle="${CXN_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"

  for command_name in curl wget jq qrencode openssl lsof ss unzip; do
    if ! command -v "${command_name}" >/dev/null 2>&1; then
      missing=1
      break
    fi
  done
  [[ -s "${ca_bundle}" ]] || missing=1

  if (( ! missing )); then
    log "基础依赖已存在，跳过 apt-get。"
    return 0
  fi

  log "安装基础依赖..."
  apt-get update
  apt-get install -y curl wget jq qrencode ca-certificates openssl lsof iproute2 coreutils unzip
}

download_with_fallback() {
  local url="$1"
  local output="$2"

  if curl -fL --connect-timeout 5 --max-time 600 --retry 3 --retry-delay 2 -o "${output}" "${url}" >/dev/null 2>&1; then
    return 0
  fi

  wget -q --tries=3 --timeout=20 -O "${output}" "${url}"
}

xray_release_arch() {
  case "$(uname -m)" in
    i386|i686)
      printf '%s\n' "32"
      ;;
    amd64|x86_64)
      printf '%s\n' "64"
      ;;
    armv5tel)
      printf '%s\n' "arm32-v5"
      ;;
    armv6l)
      printf '%s\n' "arm32-v6"
      ;;
    armv7|armv7l)
      printf '%s\n' "arm32-v7a"
      ;;
    armv8|aarch64|arm64)
      printf '%s\n' "arm64-v8a"
      ;;
    mips)
      printf '%s\n' "mips32"
      ;;
    mipsle)
      printf '%s\n' "mips32le"
      ;;
    mips64)
      printf '%s\n' "mips64"
      ;;
    mips64le)
      printf '%s\n' "mips64le"
      ;;
    ppc64)
      printf '%s\n' "ppc64"
      ;;
    ppc64le)
      printf '%s\n' "ppc64le"
      ;;
    riscv64)
      printf '%s\n' "riscv64"
      ;;
    s390x)
      printf '%s\n' "s390x"
      ;;
    *)
      return 1
      ;;
  esac
}

xray_release_archive_name() {
  local arch

  arch="$(xray_release_arch)" || return 1
  printf '%s\n' "Xray-linux-${arch}.zip"
}

xray_release_download_url() {
  local version="${1:-}"
  local archive_name

  archive_name="$(xray_release_archive_name)" || return 1

  if [[ -n "${version}" ]]; then
    printf '%s/download/%s/%s\n' "${XRAY_CORE_RELEASES_URL}" "${version}" "${archive_name}"
  else
    printf '%s/latest/download/%s\n' "${XRAY_CORE_RELEASES_URL}" "${archive_name}"
  fi
}

xray_latest_version_from_redirect() {
  local download_url
  local location
  local version

  download_url="$(xray_release_download_url "")" || return 1
  location="$(curl -fsSI --connect-timeout 3 --max-time 8 "${download_url}" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="location:" {print $2}' | tail -n 1)"
  [[ -n "${location}" ]] || return 1

  version="$(sed -n 's#.*releases/download/\(v[^/]*\)/.*#\1#p' <<<"${location}" | head -n 1)"
  [[ -n "${version}" ]] || return 1
  printf '%s\n' "${version}"
}

resolve_xray_install_user() {
  local install_user

  install_user="$(desired_xray_install_user)"
  if ! id -u "${install_user}" >/dev/null 2>&1; then
    warn "Xray 安装用户 ${install_user} 不存在，回退使用 root。"
    install_user="root"
  fi

  printf '%s\n' "${install_user}"
}

install_xray_service_files() {
  local install_user="$1"
  local install_uid
  local capability_bounding_set="CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE"
  local ambient_capabilities="AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE"
  local no_new_privileges="NoNewPrivileges=true"

  install_uid="$(id -u "${install_user}" 2>/dev/null || printf '0')"
  if [[ "${install_uid}" == "0" ]]; then
    capability_bounding_set="#${capability_bounding_set}"
    ambient_capabilities="#${ambient_capabilities}"
    no_new_privileges="#${no_new_privileges}"
  fi

  cat >/etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Service
Documentation=https://github.com/xtls
After=network.target nss-lookup.target

[Service]
User=${install_user}
${capability_bounding_set}
${ambient_capabilities}
${no_new_privileges}
ExecStart=/usr/local/bin/xray run -config ${CONFIG_FILE}
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000
RuntimeDirectory=xray
RuntimeDirectoryMode=0755

[Install]
WantedBy=multi-user.target
EOF

  cat >/etc/systemd/system/xray@.service <<EOF
[Unit]
Description=Xray Service
Documentation=https://github.com/xtls
After=network.target nss-lookup.target

[Service]
User=${install_user}
${capability_bounding_set}
${ambient_capabilities}
${no_new_privileges}
ExecStart=/usr/local/bin/xray run -config ${CONFIG_DIR}/%i.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000
RuntimeDirectory=xray-%i
RuntimeDirectoryMode=0755

[Install]
WantedBy=multi-user.target
EOF

  chmod 644 /etc/systemd/system/xray.service /etc/systemd/system/xray@.service
  systemctl daemon-reload
}

logrotate_config_is_managed() {
  [[ -f "${XRAY_LOGROTATE_FILE}" ]] && grep -Fq "${LOGROTATE_MARKER}" "${XRAY_LOGROTATE_FILE}" 2>/dev/null
}

ensure_logrotate_installed() {
  if command -v logrotate >/dev/null 2>&1; then
    return 0
  fi

  if ! command -v apt-get >/dev/null 2>&1; then
    warn "未找到 logrotate 与 apt-get，跳过日志轮转配置。"
    return 1
  fi

  log "安装 logrotate 以支持 Xray 日志轮转..."
  if ! apt-get update >/dev/null 2>&1 || ! apt-get install -y logrotate >/dev/null 2>&1; then
    warn "logrotate 安装失败，跳过日志轮转配置。"
    return 1
  fi

  if ! command -v logrotate >/dev/null 2>&1; then
    warn "logrotate 安装后仍不可用，跳过日志轮转配置。"
    return 1
  fi
}

write_managed_logrotate_config() {
  local backup_file=""
  local stamp
  local suffix=0
  local tmp_file=""

  mkdir -p "${LOGROTATE_CONF_DIR}" || {
    warn "无法创建 logrotate 配置目录 ${LOGROTATE_CONF_DIR}，跳过日志轮转配置。"
    return 1
  }

  if [[ -f "${XRAY_LOGROTATE_FILE}" ]] && ! logrotate_config_is_managed; then
    stamp="$(date +%Y%m%d%H%M%S)"
    backup_file="${XRAY_LOGROTATE_FILE}.bak.${stamp}"
    while [[ -e "${backup_file}" ]]; do
      suffix=$((suffix + 1))
      backup_file="${XRAY_LOGROTATE_FILE}.bak.${stamp}.${suffix}"
    done
    if ! cp -a "${XRAY_LOGROTATE_FILE}" "${backup_file}"; then
      warn "备份原有 logrotate 配置失败，跳过覆盖 ${XRAY_LOGROTATE_FILE}。"
      return 1
    fi
    log "已备份原有 logrotate 配置到 ${backup_file}。"
  fi

  tmp_file="$(mktemp "${LOGROTATE_CONF_DIR}/.xray-logrotate.XXXXXX")" || {
    warn "无法创建临时 logrotate 配置，跳过日志轮转配置。"
    return 1
  }

  cat >"${tmp_file}" <<EOF
${LOGROTATE_MARKER}
${XRAY_LOG_DIR}/*.log {
    daily
    missingok
    rotate 7
    compress
    delaycompress
    notifempty
    copytruncate
}
EOF

  chmod 0644 "${tmp_file}" 2>/dev/null || true
  if [[ "${EUID}" -eq 0 ]]; then
    chown root:root "${tmp_file}" 2>/dev/null || true
  fi

  if ! mv -f "${tmp_file}" "${XRAY_LOGROTATE_FILE}"; then
    rm -f "${tmp_file}" 2>/dev/null || true
    warn "写入 logrotate 配置 ${XRAY_LOGROTATE_FILE} 失败。"
    return 1
  fi
}

system_timer_unit_exists() {
  local unit_name="$1"
  local units=""

  command -v systemctl >/dev/null 2>&1 || return 1
  units="$(systemctl list-unit-files 2>/dev/null || true)"
  grep -Eq "^${unit_name}[[:space:]]" <<<"${units}"
}

ensure_logrotate_timer() {
  local service_unit="${SYSTEMD_UNIT_DIR}/${LOGROTATE_FALLBACK_SERVICE}"
  local timer_unit="${SYSTEMD_UNIT_DIR}/${LOGROTATE_FALLBACK_TIMER}"

  if ! command -v systemctl >/dev/null 2>&1; then
    warn "未找到 systemctl，跳过日志轮转定时任务配置。"
    return 0
  fi

  if system_timer_unit_exists "logrotate.timer"; then
    if systemctl enable --now logrotate.timer >/dev/null 2>&1; then
      log "已启用系统 logrotate.timer 执行日志轮转。"
    else
      warn "启用系统 logrotate.timer 失败，请手动执行：systemctl enable --now logrotate.timer"
    fi
    return 0
  fi

  mkdir -p "${SYSTEMD_UNIT_DIR}" || {
    warn "无法创建 systemd 单元目录 ${SYSTEMD_UNIT_DIR}，跳过日志轮转定时任务配置。"
    return 1
  }

  cat >"${service_unit}" <<EOF
[Unit]
Description=Rotate Xray logs

[Service]
Type=oneshot
ExecStart=/usr/sbin/logrotate ${XRAY_LOGROTATE_FILE}
EOF

  cat >"${timer_unit}" <<EOF
[Unit]
Description=Rotate Xray logs daily

[Timer]
OnCalendar=*-*-* 00:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

  chmod 0644 "${service_unit}" "${timer_unit}" 2>/dev/null || true
  if [[ "${EUID}" -eq 0 ]]; then
    chown root:root "${service_unit}" "${timer_unit}" 2>/dev/null || true
  fi

  systemctl daemon-reload >/dev/null 2>&1 || true
  if systemctl enable --now "${LOGROTATE_FALLBACK_TIMER}" >/dev/null 2>&1; then
    log "已创建并启用 ${LOGROTATE_FALLBACK_TIMER} 定时执行日志轮转。"
  else
    warn "启用 ${LOGROTATE_FALLBACK_TIMER} 失败，请手动执行：systemctl enable --now ${LOGROTATE_FALLBACK_TIMER}"
  fi
}

ensure_logrotate_config() {
  ensure_logrotate_installed || return 1
  write_managed_logrotate_config || return 1
  ensure_logrotate_timer || true
  return 0
}

cleanup_managed_logrotate() {
  local service_unit="${SYSTEMD_UNIT_DIR}/${LOGROTATE_FALLBACK_SERVICE}"
  local timer_unit="${SYSTEMD_UNIT_DIR}/${LOGROTATE_FALLBACK_TIMER}"

  if logrotate_config_is_managed; then
    if rm -f "${XRAY_LOGROTATE_FILE}"; then
      log "已删除受管 logrotate 配置 ${XRAY_LOGROTATE_FILE}。"
    else
      warn "删除受管 logrotate 配置失败：${XRAY_LOGROTATE_FILE}"
    fi
  fi

  if [[ -f "${service_unit}" || -f "${timer_unit}" ]]; then
    if command -v systemctl >/dev/null 2>&1; then
      systemctl stop "${LOGROTATE_FALLBACK_TIMER}" >/dev/null 2>&1 || true
      systemctl disable "${LOGROTATE_FALLBACK_TIMER}" >/dev/null 2>&1 || true
    fi
    rm -f "${service_unit}" "${timer_unit}" || warn "删除日志轮转 systemd 单元失败。"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    log "已移除日志轮转定时任务 ${LOGROTATE_FALLBACK_TIMER}。"
  fi
}

install_xray_geodata_direct() {
  local work_dir
  local geoip_tmp
  local geosite_tmp

  work_dir="$(mktemp -d)"
  geoip_tmp="${work_dir}/geoip.dat"
  geosite_tmp="${work_dir}/geosite.dat"

  if ! download_with_fallback "${XRAY_GEOIP_LATEST_URL}" "${geoip_tmp}"; then
    rm -rf "${work_dir}"
    return 1
  fi

  if ! download_with_fallback "${XRAY_GEOSITE_LATEST_URL}" "${geosite_tmp}"; then
    rm -rf "${work_dir}"
    return 1
  fi

  install -d "${XRAY_DAT_DIR}"
  install -m 644 "${geoip_tmp}" "${XRAY_DAT_DIR}/geoip.dat"
  install -m 644 "${geosite_tmp}" "${XRAY_DAT_DIR}/geosite.dat"
  rm -rf "${work_dir}"
}

install_xray_direct() {
  local install_user="$1"
  local version=""
  local download_url
  local archive_name
  local work_dir
  local archive_path
  local extract_dir
  local service_group
  local access_log
  local error_log

  archive_name="$(xray_release_archive_name)" || die "当前架构 $(uname -m) 暂不支持自动安装 Xray。"
  work_dir="$(mktemp -d)"
  archive_path="${work_dir}/${archive_name}"
  extract_dir="${work_dir}/extract"
  mkdir -p "${extract_dir}"

  version="$(xray_latest_version 2>/dev/null || true)"
  download_url="$(xray_release_download_url "${version}")" || {
    rm -rf "${work_dir}"
    die "无法生成 Xray 下载地址。"
  }

  if ! download_with_fallback "${download_url}" "${archive_path}"; then
    if [[ -n "${version}" ]]; then
      warn "按版本 ${version} 下载 Xray 失败，尝试 latest/download 直链。"
      download_url="$(xray_release_download_url "")" || true
      if [[ -z "${download_url}" ]] || ! download_with_fallback "${download_url}" "${archive_path}"; then
        rm -rf "${work_dir}"
        die "通过 release 直链下载 Xray 失败，请检查服务器到 github.com 的连通性。"
      fi
    else
      rm -rf "${work_dir}"
      die "通过 release 直链下载 Xray 失败，请检查服务器到 github.com 的连通性。"
    fi
  fi

  unzip -qo "${archive_path}" -d "${extract_dir}" || {
    rm -rf "${work_dir}"
    die "解压 Xray 安装包失败：${archive_name}"
  }

  [[ -x "${extract_dir}/xray" ]] || {
    rm -rf "${work_dir}"
    die "安装包中未找到 xray 可执行文件。"
  }

  install -d "${CONFIG_DIR}" "${CERT_DIR}" "${XRAY_DAT_DIR}" "${XRAY_LOG_DIR}"
  install -m 755 "${extract_dir}/xray" /usr/local/bin/xray

  if ! install_xray_geodata_direct; then
    if [[ -f "${extract_dir}/geoip.dat" && -f "${extract_dir}/geosite.dat" ]]; then
      warn "独立下载 geodata 失败，回退使用 Xray 压缩包内置 geodata。"
      install -m 644 "${extract_dir}/geoip.dat" "${XRAY_DAT_DIR}/geoip.dat"
      install -m 644 "${extract_dir}/geosite.dat" "${XRAY_DAT_DIR}/geosite.dat"
    else
      rm -rf "${work_dir}"
      die "无法安装 geodata，且压缩包内未包含 geoip.dat/geosite.dat。"
    fi
  fi

  [[ -f "${CONFIG_FILE}" ]] || printf '{}\n' >"${CONFIG_FILE}"
  access_log="${XRAY_LOG_DIR}/access.log"
  error_log="${XRAY_LOG_DIR}/error.log"
  touch "${access_log}" "${error_log}"

  install_xray_service_files "${install_user}"

  service_group="$(effective_xray_service_group "${install_user}")"
  apply_runtime_ownership "${CONFIG_DIR}" 750 "${install_user}" "${service_group}"
  apply_runtime_ownership "${CONFIG_FILE}" 640 "${install_user}" "${service_group}"
  apply_runtime_ownership "${CERT_DIR}" 750 "${install_user}" "${service_group}"
  apply_runtime_ownership "${XRAY_LOG_DIR}" 750 "${install_user}" "${service_group}"
  apply_runtime_ownership "${access_log}" 640 "${install_user}" "${service_group}"
  apply_runtime_ownership "${error_log}" 640 "${install_user}" "${service_group}"
  apply_runtime_ownership "${XRAY_DAT_DIR}" 755 "${install_user}" "${service_group}"
  apply_runtime_ownership "${XRAY_DAT_DIR}/geoip.dat" 644 "${install_user}" "${service_group}"
  apply_runtime_ownership "${XRAY_DAT_DIR}/geosite.dat" 644 "${install_user}" "${service_group}"

  rm -rf "${work_dir}"
}

install_xray_via_official_script() {
  local install_user="$1"
  local script_body=""

  script_body="$(curl -fsSL --connect-timeout 5 --max-time 30 "${XRAY_INSTALL_URL}" 2>/dev/null || true)"
  [[ -n "${script_body}" ]] || return 1

  bash -c "${script_body}" @ install -u "${install_user}" || return 1
  if ! bash -c "${script_body}" @ install-geodata; then
    warn "官方 geodata 安装失败，尝试直链更新 geodata。"
    install_xray_geodata_direct || return 1
  fi
}

install_xray() {
  local install_user

  log "安装或更新 Xray 最新稳定版..."
  install_user="$(resolve_xray_install_user)"

  if ! install_xray_via_official_script "${install_user}"; then
    warn "官方安装链路不可用，改为直链安装 Xray Core。"
    install_xray_direct "${install_user}"
  fi

  resolve_xray_bin

  mkdir -p "${CONFIG_DIR}" "${CERT_DIR}"
  xray_update_checked=0
  rm -f "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true
  ensure_logrotate_config || warn "日志轮转配置未完成，请检查上方提示。"
}

find_xray_bin() {
  if command -v xray >/dev/null 2>&1; then
    command -v xray
  elif [[ -x /usr/local/bin/xray ]]; then
    printf '%s\n' "/usr/local/bin/xray"
  else
    return 1
  fi
}

resolve_xray_bin() {
  if ! xray_bin="$(find_xray_bin)"; then
    die "未找到 xray 可执行文件，请先运行 install 或确认 Xray 已安装。"
  fi
}

xray_current_version() {
  local bin
  local raw
  local version

  bin="$(find_xray_bin)" || return 1
  raw="$("${bin}" version 2>/dev/null | head -n 1 || true)"
  if [[ -z "${raw}" ]]; then
    raw="$("${bin}" --version 2>/dev/null | head -n 1 || true)"
  fi
  version="$(awk '{print $2}' <<<"${raw}")"
  [[ -n "${version}" ]] || return 1
  [[ "${version}" == v* ]] || version="v${version}"
  printf '%s\n' "${version}"
}

xray_latest_version() {
  local response
  local version

  command -v curl >/dev/null 2>&1 || return 1
  response="$(curl -fsSL --connect-timeout 3 --max-time 8 "${XRAY_CORE_LATEST_API}" 2>/dev/null || true)"
  [[ -n "${response}" ]] || return 1

  if command -v jq >/dev/null 2>&1; then
    version="$(jq -r '.tag_name // empty' <<<"${response}" 2>/dev/null || true)"
  else
    version="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<<"${response}" | head -n 1)"
  fi

  if [[ -n "${version}" && "${version}" != "null" ]]; then
    printf '%s\n' "${version}"
    return 0
  fi

  xray_latest_version_from_redirect
}

normalize_xray_version() {
  local version="$1"
  version="${version#v}"
  printf '%s\n' "${version}"
}

refresh_xray_update_check() {
  local current
  local latest

  current="$(xray_current_version 2>/dev/null || true)"
  latest="$(xray_latest_version 2>/dev/null || true)"

  xray_update_checked=1
  xray_current_version_cache="${current}"
  xray_latest_version_cache="${latest}"

  if [[ -z "${current}" ]]; then
    xray_update_state_cache="not-installed"
  elif [[ -z "${latest}" ]]; then
    xray_update_state_cache="unknown"
  elif [[ "$(normalize_xray_version "${current}")" == "$(normalize_xray_version "${latest}")" ]]; then
    xray_update_state_cache="latest"
  else
    xray_update_state_cache="available"
  fi
  save_xray_update_cache
}

load_xray_update_cache() {
  local now
  local checked
  local ttl="${XRAY_UPDATE_CACHE_TTL}"

  command -v jq >/dev/null 2>&1 || return 1
  [[ "${ttl}" =~ ^[0-9]+$ ]] || return 1
  [[ -r "${XRAY_UPDATE_CACHE_FILE}" ]] || return 1

  checked="$(jq -r '.checked_at // 0' "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true)"
  [[ "${checked}" =~ ^[0-9]+$ ]] || return 1
  now="$(date +%s)"
  (( now - checked >= 0 )) || return 1
  (( now - checked < ttl )) || return 1

  xray_current_version_cache="$(jq -r '.current // ""' "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true)"
  xray_latest_version_cache="$(jq -r '.latest // ""' "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true)"
  xray_update_state_cache="$(jq -r '.state // "unknown"' "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true)"
  case "${xray_update_state_cache}" in
    available|latest|not-installed|unknown) ;;
    *) xray_update_state_cache="unknown" ;;
  esac
  xray_update_checked=1
  return 0
}

save_xray_update_cache() {
  local cache_dir
  local now
  local cache_tmp

  command -v jq >/dev/null 2>&1 || return 0
  cache_dir="$(dirname "${XRAY_UPDATE_CACHE_FILE}")"
  mkdir -p "${cache_dir}" 2>/dev/null || return 0
  now="$(date +%s)"
  cache_tmp="$(mktemp "${cache_dir}/.xray-update.XXXXXX" 2>/dev/null)" || return 0
  if jq -n \
    --argjson checked_at "${now}" \
    --arg current "${xray_current_version_cache}" \
    --arg latest "${xray_latest_version_cache}" \
    --arg state "${xray_update_state_cache}" \
    '{checked_at: $checked_at, current: $current, latest: $latest, state: $state}' \
    >"${cache_tmp}" 2>/dev/null; then
    chmod 600 "${cache_tmp}" 2>/dev/null || true
    mv "${cache_tmp}" "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || rm -f "${cache_tmp}"
  else
    rm -f "${cache_tmp}"
  fi
  return 0
}

ensure_xray_update_check() {
  if (( ! xray_update_checked )); then
    if ! load_xray_update_cache; then
      refresh_xray_update_check
    fi
  fi
}

xray_update_status_text() {
  ensure_xray_update_check

  case "${xray_update_state_cache}" in
    available)
      printf '%b%s -> %s，可选择 %s 更新%b' "${yellow}" "${xray_current_version_cache}" "${xray_latest_version_cache}" "${MENU_UPDATE}" "${plain}"
      ;;
    latest)
      printf '%b%s 已是最新%b' "${green}" "${xray_current_version_cache}" "${plain}"
      ;;
    not-installed)
      if state_exists && (( $(node_count) > 0 )); then
        printf '%b未安装，可选择 %s 安装 Xray Core%b' "${dim}" "${MENU_UPDATE}" "${plain}"
      else
        printf '%b未安装，可选择 %s 安装%b' "${dim}" "${MENU_INSTALL}" "${plain}"
      fi
      ;;
    *)
      if [[ -n "${xray_current_version_cache}" ]]; then
        printf '%b%s，暂时无法检查最新版本%b' "${yellow}" "${xray_current_version_cache}" "${plain}"
      else
        printf '%b暂时无法检查最新版本%b' "${dim}" "${plain}"
      fi
      ;;
  esac
}

update_xray_core() {
  need_root
  check_system

  ui_title "更新 Xray Core" "只更新 Xray 核心和 geodata，不重新初始化节点。"
  refresh_xray_update_check
  ui_kv "当前版本" "${xray_current_version_cache:-未安装}"
  ui_kv "最新版本" "${xray_latest_version_cache:-未知}"

  if [[ "${xray_update_state_cache}" == "latest" ]]; then
    confirm "当前版本与最新版相同，是否重新安装 Xray Core" "n" || die "已取消。"
  elif [[ "${xray_update_state_cache}" == "available" ]]; then
    confirm "检测到新版 ${xray_latest_version_cache}，是否更新 Xray Core" "y" || die "已取消。"
  elif [[ "${xray_update_state_cache}" == "not-installed" ]]; then
    confirm "未检测到 Xray，是否安装最新稳定版 Xray Core" "y" || die "已取消。"
  else
    confirm "无法确认最新版本，是否仍然继续更新 Xray Core" "n" || die "已取消。"
  fi

  install_xray

  if [[ -s "${CONFIG_FILE}" ]]; then
    test_xray_config "${CONFIG_FILE}"
    restart_xray
  else
    warn "未找到现有配置文件 ${CONFIG_FILE}，已跳过配置测试和服务重启。"
  fi

  refresh_xray_update_check
  ui_title "Xray Core 更新完成"
  ui_kv "当前版本" "${xray_current_version_cache:-未知}"
  ui_kv "最新版本" "${xray_latest_version_cache:-未知}"
}

validate_port_number() {
  local port="$1"
  [[ "${port}" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

require_json_number() {
  local label="$1"
  local value="$2"

  [[ "${value}" =~ ^[0-9]+$ ]] || die "${label} 必须是数字，当前值不合法。"
}

require_json_object() {
  local label="$1"
  local value="$2"

  [[ -n "${value}" ]] || die "${label} 为空，无法写入状态文件。"
  jq -e 'type == "object"' <<<"${value}" >/dev/null 2>&1 \
    || die "${label} 不是有效 JSON 对象，无法写入状态文件。"
}

port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -lntH 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\\])${port}$"
  elif command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1
  else
    return 1
  fi
}

ask_port() {
  local label="$1"
  local default="$2"
  local allowed_port="${3:-}"
  local value
  local prompt_label="${label}"

  [[ "${prompt_label}" == *"端口"* ]] || prompt_label="${prompt_label}端口"

  while true; do
    value="$(prompt "${prompt_label}" "${default}")"
    if ! validate_port_number "${value}"; then
      warn "端口必须是 1-65535 的数字。"
      continue
    fi

    if [[ "${value}" != "${allowed_port}" ]] && port_in_use "${value}"; then
      warn "端口 ${value} 当前已被监听。"
      if ! confirm "仍然继续使用这个端口吗" "n"; then
        continue
      fi
    fi

    printf '%s' "${value}"
    return
  done
}

generate_random_port() {
  local port
  local attempts=0

  while (( attempts < 64 )); do
    port=$((1000 + (((RANDOM << 15) | RANDOM) % 64536)))
    if ! port_in_use "${port}"; then
      printf '%s' "${port}"
      return
    fi
    attempts=$((attempts + 1))
  done

  die "无法生成可用的随机端口，请稍后重试。"
}

ask_port_with_random_default() {
  local label="$1"
  local value
  local prompt_label="${label}"
  local default_port

  [[ "${prompt_label}" == *"端口"* ]] || prompt_label="${prompt_label}端口"

  while true; do
    default_port="$(generate_random_port)"
    value="$(prompt "${prompt_label}" "${default_port}")"

    if ! validate_port_number "${value}"; then
      warn "端口必须是 1-65535 的数字。"
      continue
    fi

    if port_in_use "${value}"; then
      warn "端口 ${value} 当前已被监听。"
      if ! confirm "仍然继续使用这个端口吗" "n"; then
        continue
      fi
    fi

    printf '%s' "${value}"
    return
  done
}

is_cloudflare_ws_tls_port() {
  local port="$1"
  local candidate
  for candidate in ${CLOUDFLARE_WS_TLS_PORTS}; do
    [[ "${candidate}" == "${port}" ]] && return 0
  done
  return 1
}

ask_ws_client_port() {
  local default_port="${1:-443}"
  local value

  while true; do
    value="$(prompt "客户端访问节点时使用的端口，填写 Cloudflare HTTPS 端口 443/8443/2053/2083/2087/2096" "${default_port}")"
    if ! validate_port_number "${value}"; then
      warn "客户端连接端口必须是 1-65535 的数字。"
      continue
    fi

    if ! is_cloudflare_ws_tls_port "${value}"; then
      warn "端口 ${value} 不是常见的 Cloudflare HTTPS 代理端口。"
      if ! confirm "继续使用客户端连接端口 ${value} 吗" "n"; then
        continue
      fi
    fi

    printf '%s' "${value}"
    return
  done
}

validate_domain_like() {
  local value="$1"
  [[ "${value}" =~ ^[A-Za-z0-9._-]+$ ]] && [[ "${value}" == *.* ]]
}

ask_domain() {
  local label="$1"
  local default="${2:-}"
  local value

  while true; do
    value="$(prompt "${label}" "${default}")"
    if validate_domain_like "${value}"; then
      printf '%s' "${value}"
      return
    fi
    warn "请输入不带 http://、路径和端口的域名，例如 example.com。"
  done
}

normalize_ws_path() {
  local value="$1"
  [[ -z "${value}" ]] && value="/"
  [[ "${value}" != /* ]] && value="/${value}"
  printf '%s' "${value}"
}

validate_ws_path() {
  local value="$1"
  [[ "${value}" == /* ]] && [[ "${value}" != "/" ]] && [[ ! "${value}" =~ [[:space:]] ]]
}

ask_ws_path() {
  local label="$1"
  local default="$2"
  local value

  while true; do
    value="$(normalize_ws_path "$(prompt "${label} Path，回车使用随机路径" "${default}")")"
    if validate_ws_path "${value}"; then
      printf '%s' "${value}"
      return
    fi
    warn "Path 必须以 / 开头，不能只填 /，也不能包含空白字符。"
  done
}

generate_random_ws_path() {
  local protocol="${1:-ws}"
  local value=""
  local attempts=0

  while :; do
    if command -v openssl >/dev/null 2>&1; then
      value="$(openssl rand -hex 8 2>/dev/null || true)"
    fi
    if [[ -z "${value}" ]]; then
      value="$(date +%s%N | hash_sha256 | head -c 16)"
    fi

    # v2ray-agent 的前置分流路径会追加 ws/vws 后缀；随机路径避开这些后缀，方便后续迁移或扩展。
    if [[ ! "${value}" =~ (ws|vws)$ ]]; then
      printf '/%s' "${value}"
      return
    fi

    attempts=$((attempts + 1))
    (( attempts < 8 )) || {
      printf '/%s%s' "${value}" "${protocol:0:1}"
      return
    }
  done
}

validate_uuid() {
  local value="$1"
  [[ "${value}" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

generate_uuid() {
  local value=""
  if [[ -n "${xray_bin}" ]]; then
    value="$("${xray_bin}" uuid 2>/dev/null | head -n 1 || true)"
  fi
  if ! validate_uuid "${value}" && [[ -r /proc/sys/kernel/random/uuid ]]; then
    value="$(cat /proc/sys/kernel/random/uuid)"
  fi
  validate_uuid "${value}" || die "无法生成 UUID。"
  printf '%s' "${value}"
}

ask_uuid() {
  local default="$1"
  local value

  while true; do
    value="$(prompt "请输入 UUID，回车使用自动生成值" "${default}")"
    if validate_uuid "${value}"; then
      printf '%s' "${value}"
      return
    fi
    warn "UUID 格式不正确。"
  done
}

abs_path() {
  local value="$1"
  if [[ "${value}" == /* ]]; then
    printf '%s' "${value}"
  else
    printf '%s/%s' "$(pwd)" "${value}"
  fi
}

validate_cert_pair() {
  local cert_file="$1"
  local key_file="$2"
  local cert_pub
  local key_pub

  [[ -s "${cert_file}" ]] || die "证书文件不存在或为空：${cert_file}"
  [[ -s "${key_file}" ]] || die "私钥文件不存在或为空：${key_file}"

  cert_pub="$(openssl x509 -in "${cert_file}" -noout -pubkey 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | openssl sha256 2>/dev/null | awk '{print $2}')"
  key_pub="$(openssl pkey -in "${key_file}" -pubout -outform DER 2>/dev/null | openssl sha256 2>/dev/null | awk '{print $2}')"

  [[ -n "${cert_pub}" ]] || die "无法解析证书文件：${cert_file}"
  [[ -n "${key_pub}" ]] || die "无法解析私钥文件：${key_file}"
  [[ "${cert_pub}" == "${key_pub}" ]] || die "证书和私钥不匹配。"
}

read_pem_block() {
  local label="$1"
  local output_file="$2"
  local pem_kind="$3"
  local line
  local content=""
  local normalized

  echo
  printf '%b%s%b\n' "${yellow}" "请粘贴 ${label} PEM 内容；脚本会在检测到 END 边界行后自动结束。支持标准多行 PEM，也支持单行内容。" "${plain}" >&2
  while IFS= read -r line; do
    content+="${line}"$'\n'
    if [[ "${pem_kind}" == "PRIVATE KEY" && "${line}" == *"-----END "*"PRIVATE KEY-----"* ]]; then
      break
    fi
    if [[ "${line}" == *"-----END ${pem_kind}-----"* ]]; then
      break
    fi
    [[ "${line}" == "END" ]] && break
  done

  if [[ "${pem_kind}" == "PRIVATE KEY" ]]; then
    normalized="$(normalize_private_key "${content}")" || die "${label} 内容看起来不是有效 PEM 私钥。"
  else
    normalized="$(normalize_pem "${content}" "${pem_kind}")" || die "${label} 内容看起来不是有效 PEM。"
  fi

  umask 077
  printf '%s' "${normalized}" >"${output_file}"
}

normalize_pem() {
  local raw="$1"
  local pem_kind="$2"
  local content

  content="${raw//$'\r'/}"
  content="${content//\\r/}"
  content="${content//\\n/$'\n'}"
  content="$(printf '%s' "${content}" | sed \
    -e "s/-----BEGIN ${pem_kind}-----/\\
-----BEGIN ${pem_kind}-----\\
/g" \
    -e "s/-----END ${pem_kind}-----/\\
-----END ${pem_kind}-----\\
/g")"

  awk -v kind="${pem_kind}" '
    BEGIN {
      begin = "-----BEGIN " kind "-----"
      end = "-----END " kind "-----"
      in_block = 0
      count = 0
    }
    {
      line = $0
      gsub(/\r/, "", line)
      if (line == begin) {
        print begin
        in_block = 1
        next
      }
      if (line == end && in_block == 1) {
        print end
        count++
        in_block = 0
        next
      }
      if (in_block == 1) {
        gsub(/[[:space:]]/, "", line)
        if (length(line) > 0) {
          while (length(line) > 64) {
            print substr(line, 1, 64)
            line = substr(line, 65)
          }
          print line
        }
      }
    }
    END {
      if (count == 0 || in_block == 1) {
        exit 1
      }
    }
  ' <<<"${content}"
}

normalize_private_key() {
  local raw="$1"
  local kind

  if grep -q -- "-----BEGIN PRIVATE KEY-----" <<<"${raw}"; then
    kind="PRIVATE KEY"
  elif grep -q -- "-----BEGIN RSA PRIVATE KEY-----" <<<"${raw}"; then
    kind="RSA PRIVATE KEY"
  elif grep -q -- "-----BEGIN EC PRIVATE KEY-----" <<<"${raw}"; then
    kind="EC PRIVATE KEY"
  else
    return 1
  fi

  normalize_pem "${raw}" "${kind}"
}

safe_file_name() {
  local value="$1"
  printf '%s' "${value}" | tr -c 'A-Za-z0-9._-' '_'
}

managed_cert_basename() {
  local source_cert="${1:-}"
  local base=""

  if [[ -n "${ws_domain}" ]]; then
    base="$(safe_file_name "${ws_domain}")"
  elif [[ -n "${source_cert}" ]]; then
    base="$(safe_file_name "$(basename "${source_cert%.*}")")"
  else
    base="ws"
  fi

  printf '%s' "${base:-ws}"
}

managed_cert_path() {
  local extension="$1"
  local source_cert="${2:-}"
  printf '%s/%s.%s' "${CERT_DIR}" "$(managed_cert_basename "${source_cert}")" "${extension}"
}

is_managed_cert_path() {
  local path="$1"
  [[ "${path}" == "${CERT_DIR}/"* ]]
}

ensure_managed_ws_cert_pair() {
  local source_cert="$1"
  local source_key="$2"
  local target_cert
  local target_key

  target_cert="$(managed_cert_path "crt" "${source_cert}")"
  target_key="$(managed_cert_path "key" "${source_cert}")"

  mkdir -p "${CERT_DIR}"

  if [[ "${source_cert}" != "${target_cert}" ]]; then
    install -m 600 "${source_cert}" "${target_cert}"
  else
    chmod 600 "${target_cert}" 2>/dev/null || true
  fi

  if [[ "${source_key}" != "${target_key}" ]]; then
    install -m 600 "${source_key}" "${target_key}"
  else
    chmod 600 "${target_key}" 2>/dev/null || true
  fi

  ws_cert_file="${target_cert}"
  ws_key_file="${target_key}"
}

apply_runtime_ownership() {
  local path="$1"
  local mode="$2"
  local user="$3"
  local group="$4"

  chmod "${mode}" "${path}" 2>/dev/null || true
  if id -u "${user}" >/dev/null 2>&1; then
    chown "${user}:${group}" "${path}" 2>/dev/null || true
  fi
}

prepare_runtime_environment() {
  local service_user
  local service_group
  local access_log
  local error_log

  service_user="$(effective_xray_service_user)"
  service_group="$(effective_xray_service_group "${service_user}")"
  access_log="${XRAY_LOG_DIR}/access.log"
  error_log="${XRAY_LOG_DIR}/error.log"

  mkdir -p "${CONFIG_DIR}" "${CERT_DIR}" "${XRAY_LOG_DIR}"
  touch "${access_log}" "${error_log}"

  apply_runtime_ownership "${XRAY_LOG_DIR}" 750 "${service_user}" "${service_group}"
  apply_runtime_ownership "${access_log}" 640 "${service_user}" "${service_group}"
  apply_runtime_ownership "${error_log}" 640 "${service_user}" "${service_group}"

  if [[ -n "${ws_cert_file}" && -n "${ws_key_file}" ]]; then
    if is_managed_cert_path "${ws_cert_file}"; then
      apply_runtime_ownership "${ws_cert_file}" 600 "${service_user}" "${service_group}"
    fi
    if is_managed_cert_path "${ws_key_file}"; then
      apply_runtime_ownership "${ws_key_file}" 600 "${service_user}" "${service_group}"
    fi
  fi
}

server_display_hostname() {
  local value=""

  if [[ -n "${CXN_NODE_HOSTNAME:-}" ]]; then
    printf '%s' "${CXN_NODE_HOSTNAME}"
    return
  fi

  if command -v hostnamectl >/dev/null 2>&1; then
    value="$(hostnamectl --static 2>/dev/null | head -n 1 || true)"
  fi

  if [[ -z "${value}" ]] && command -v hostname >/dev/null 2>&1; then
    value="$(hostname -s 2>/dev/null | head -n 1 || true)"
  fi

  if [[ -z "${value}" ]] && command -v hostname >/dev/null 2>&1; then
    value="$(hostname 2>/dev/null | head -n 1 || true)"
  fi

  value="${value%% *}"
  printf '%s' "${value:-server}"
}

configure_certificate() {
  local mode
  local safe_domain
  local cert_path
  local key_path

  mkdir -p "${CERT_DIR}"
  ui_section "证书配置"
  ui_note "CDN TLS 节点需要证书和私钥；脚本会统一保存到 ${CERT_DIR}。"
  ui_option "1" "粘贴 PEM 内容" "适合 Cloudflare Origin Certificate"
  ui_option "2" "填写文件路径" "使用服务器上已有证书文件"

  while true; do
    mode="$(prompt "请选择证书输入方式" "1")"
    case "${mode}" in
      1)
        safe_domain="$(safe_file_name "${ws_domain}")"
        cert_path="${CERT_DIR}/${safe_domain}.crt"
        key_path="${CERT_DIR}/${safe_domain}.key"
        read_pem_block "证书 certificate" "${cert_path}" "CERTIFICATE"
        read_pem_block "私钥 private key" "${key_path}" "PRIVATE KEY"
        chmod 600 "${cert_path}" "${key_path}"
        validate_cert_pair "${cert_path}" "${key_path}"
        ws_cert_file="${cert_path}"
        ws_key_file="${key_path}"
        return
        ;;
      2)
        cert_path="$(abs_path "$(prompt "请输入证书文件路径 certificateFile")")"
        key_path="$(abs_path "$(prompt "请输入私钥文件路径 keyFile")")"
        validate_cert_pair "${cert_path}" "${key_path}"
        ensure_managed_ws_cert_pair "${cert_path}" "${key_path}"
        return
        ;;
      *)
        warn "请输入 1 或 2。"
        ;;
    esac
  done
}

select_protocols() {
  local selected
  local item
  local prompt_text
  local valid

  while true; do
    ui_section "选择节点类型"
    ui_note "多个选项可用逗号或空格分隔，例如 1,3。"
    ui_option "1" "VLESS XHTTP TLS" "经 Cloudflare CDN 回源，Loon 已支持"
    ui_option "2" "VLESS WS TLS" "经 Cloudflare CDN 回源"
    ui_option "3" "VMess WS TLS" "经 Cloudflare CDN 回源"
    ui_option "4" "VLESS Reality Vision" "直连 TCP，不走 CDN"
    prompt_text="$(printf '%b%s%b: ' "${cyan}" "选择 [1,2,3,4，回车默认1,4]" "${plain}")"
    read -r -p "${prompt_text}" selected
    selected="${selected:-1,4}"

    selected="${selected//,/ }"
    vless_ws_enabled=0
    vmess_ws_enabled=0
    vless_xhttp_enabled=0
    reality_enabled=0
    valid=1

    for item in ${selected}; do
      case "${item}" in
        1) vless_xhttp_enabled=1 ;;
        2) vless_ws_enabled=1 ;;
        3) vmess_ws_enabled=1 ;;
        4) reality_enabled=1 ;;
        *) warn "未知选项：${item}"; valid=0; break ;;
      esac
    done

    if (( ! valid )); then
      ui_note "请重新选择，多个选项用逗号或空格分隔。"
      continue
    fi
    if (( ! vless_ws_enabled && ! vmess_ws_enabled && ! vless_xhttp_enabled && ! reality_enabled )); then
      warn "至少需要选择一个节点。"
      continue
    fi
    return 0
  done
}

detect_public_ip() {
  local value=""
  value="$(curl -4s --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | awk -F= '/^ip=/{print $2; exit}' || true)"
  if [[ -z "${value}" ]]; then
    value="$(curl -6s --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | awk -F= '/^ip=/{print $2; exit}' || true)"
  fi
  printf '%s' "${value}"
}

parse_reality_target() {
  local value="$1"
  if [[ "${value}" == *:* && "${value}" != *::* ]]; then
    reality_target="${value%%:*}"
    reality_target_port="${value##*:}"
  else
    reality_target="${value}"
    reality_target_port=443
  fi

  validate_domain_like "${reality_target}" || die "Reality 目标域名格式不正确：${reality_target}"
  validate_port_number "${reality_target_port}" || die "Reality 目标端口不正确：${reality_target_port}"
}

parse_x25519_output() {
  local output="$1"
  reality_private_key="$(awk 'tolower($0) ~ /private/ {print $NF; exit}' <<<"${output}")"
  reality_public_key="$(awk 'tolower($0) ~ /(public|password)/ {print $NF; exit}' <<<"${output}")"

  [[ -n "${reality_private_key}" ]] || die "无法从 xray x25519 输出中解析私钥。"
  [[ -n "${reality_public_key}" ]] || die "无法从 xray x25519 输出中解析公钥。"
}

hash_md5() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum | awk '{print $1}'
  else
    md5 -q
  fi
}

hash_sha1() {
  if command -v sha1sum >/dev/null 2>&1; then
    sha1sum | awk '{print $1}'
  else
    shasum -a 1 | awk '{print $1}'
  fi
}

hash_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

generate_reality_keys() {
  local output
  local key_seed

  key_seed="$(printf '%s' "${uuid}" | hash_md5 | head -c 32 | base64_one_line | tr '+/' '-_' | tr -d '=')"
  output="$("${xray_bin}" x25519 -i "${key_seed}" 2>/dev/null)"
  parse_x25519_output "${output}"
}

generate_short_id() {
  printf '%s' "${uuid}" | hash_sha1 | head -c 16
}

validate_short_id() {
  local value="$1"
  [[ "${value}" =~ ^[0-9a-fA-F]*$ ]] && (( ${#value} <= 16 )) && (( ${#value} % 2 == 0 ))
}

ask_short_id() {
  local default="$1"
  local value

  while true; do
    value="$(prompt "Reality ShortId，回车使用自动生成值" "${default}")"
    if validate_short_id "${value}"; then
      printf '%s' "${value}"
      return
    fi
    warn "ShortId 只能是偶数长度十六进制字符串，最长 16 个字符；也可以留空。"
  done
}

collect_ws_settings() {
  local default_path
  local cert_label

  if (( vless_ws_enabled || vmess_ws_enabled || vless_xhttp_enabled )); then
    ui_section "CDN TLS 节点"
    ui_note "用于 Cloudflare CDN 回源。domain/Host/SNI 通常填写已接入 Cloudflare 的域名。"
    ui_note "客户端公开端口会写入分享链接；源站监听端口用于 Xray inbound。"
    if (( reuse_ws_metadata )); then
      ui_note "沿用当前域名 ${ws_domain}、客户端地址 ${ws_client_addr}、客户端端口 ${ws_client_port} 和证书。"
    else
      ws_domain="$(ask_domain "请输入已接入 Cloudflare 的域名" "${ws_domain}")"
      ws_client_addr="$(prompt "客户端连接地址，可填优选域名/IP" "${DEFAULT_WS_CLIENT_ADDR}")"
      ws_client_port="$(ask_ws_client_port "${ws_client_port:-443}")"
    fi

    if (( vless_ws_enabled )); then
      ui_group "VLESS WS TLS"
      vless_ws_port="$(ask_port_with_random_default "连接到服务器的端口，也就是重写到的端口")"
      vless_ws_public_port="${ws_client_port}"
      default_path="${vless_ws_path:-$(generate_random_ws_path vless)}"
      vless_ws_path="$(ask_ws_path "VLESS" "${default_path}")"
      vless_ws_host="$(ask_domain "VLESS WS Host/SNI" "${ws_domain}")"
      vless_ws_tag="vless-ws-tls-${vless_ws_port}"
    fi

    if (( vless_xhttp_enabled )); then
      ui_group "VLESS XHTTP TLS"
      vless_xhttp_port="$(ask_port_with_random_default "连接到服务器的端口，也就是重写到的端口")"
      vless_xhttp_public_port="${ws_client_port}"
      default_path="${vless_xhttp_path:-$(generate_random_ws_path xhttp)}"
      vless_xhttp_path="$(ask_ws_path "VLESS XHTTP" "${default_path}")"
      vless_xhttp_host="$(ask_domain "VLESS XHTTP Host/SNI" "${ws_domain}")"
      vless_xhttp_tag="vless-xhttp-tls-${vless_xhttp_port}"
    fi

    if (( vmess_ws_enabled )); then
      ui_group "VMess WS TLS"
      vmess_ws_port="$(ask_port_with_random_default "连接到服务器的端口，也就是重写到的端口")"
      vmess_ws_public_port="${ws_client_port}"
      default_path="${vmess_ws_path:-$(generate_random_ws_path vmess)}"
      vmess_ws_path="$(ask_ws_path "VMess" "${default_path}")"
      vmess_ws_host="$(ask_domain "VMess WS Host/SNI" "${ws_domain}")"
      vmess_ws_tag="vmess-ws-tls-${vmess_ws_port}"
    fi

    if (( reuse_ws_metadata )); then
      validate_cert_pair "${ws_cert_file}" "${ws_key_file}"
    elif [[ -n "${ws_cert_file}" && -n "${ws_key_file}" && -s "${ws_cert_file}" && -s "${ws_key_file}" ]]; then
      cert_label="${ws_cert_file} / ${ws_key_file}"
      if confirm "检测到已有证书配置，继续使用 ${cert_label} 吗" "y"; then
        validate_cert_pair "${ws_cert_file}" "${ws_key_file}"
      else
        configure_certificate
      fi
    else
      configure_certificate
    fi
  fi
}

collect_reality_settings() {
  local detected_ip
  local target_input
  local default_short_id

  if (( reality_enabled )); then
    ui_section "Reality Vision"
    ui_note "Reality 是直连 TCP 节点，不适合套 Cloudflare CDN。"
    ui_note "客户端地址通常填写 VPS 公网 IP；目标域名用于 Reality serverNames/dest。"
    detected_ip="$(detect_public_ip)"
    reality_addr="$(prompt "Reality 客户端连接地址/IP" "${detected_ip}")"
    [[ -n "${reality_addr}" ]] || die "Reality 客户端连接地址不能为空。"

    reality_port="$(ask_port "Reality" "443")"
    target_input="$(prompt "Reality 目标域名，可带端口" "apple.com")"
    parse_reality_target "${target_input}"

    generate_reality_keys
    default_short_id="$(generate_short_id)"
    reality_short_id="$(ask_short_id "${default_short_id}")"
    reality_tag="vless-reality-vision-${reality_port}"
  fi
}

require_jq() {
  command -v jq >/dev/null 2>&1 || die "缺少 jq，请先安装 jq。"
}

blank_state_json() {
  jq -n '{
    version: 1,
    uuid: "",
    ws: {
      domain: "",
      client_addr: "",
      client_port: 443,
      certificate_file: "",
      key_file: ""
    },
    warp: {
      enabled: false,
      socks_host: "127.0.0.1",
      socks_port: 40000,
      preset_groups: [],
      custom_domains: []
    },
    nodes: []
  }'
}

ensure_state() {
  require_jq
  mkdir -p "${STATE_DIR}"
  if [[ ! -s "${STATE_FILE}" ]]; then
    blank_state_json >"${STATE_FILE}"
    chmod 600 "${STATE_FILE}" 2>/dev/null || true
  fi
  jq -e '.version == 1 and (.nodes | type == "array")' "${STATE_FILE}" >/dev/null \
    || die "状态文件格式不正确：${STATE_FILE}"
}

state_exists() {
  [[ -s "${STATE_FILE}" ]] && jq -e '.version == 1 and (.nodes | type == "array")' "${STATE_FILE}" >/dev/null 2>&1
}

reset_state_file() {
  local tmp_state
  require_jq
  require_json_number "客户端连接端口" "${ws_client_port}"
  mkdir -p "${STATE_DIR}"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq -n \
    --arg uuid "${uuid}" \
    --arg domain "${ws_domain}" \
    --arg client_addr "${ws_client_addr}" \
    --argjson client_port "${ws_client_port}" \
    --arg cert "${ws_cert_file}" \
    --arg key "${ws_key_file}" \
    '{
      version: 1,
      uuid: $uuid,
      ws: {
        domain: $domain,
        client_addr: $client_addr,
        client_port: $client_port,
        certificate_file: $cert,
        key_file: $key
      },
      warp: {
        enabled: false,
        socks_host: "127.0.0.1",
        socks_port: 40000,
        preset_groups: [],
        custom_domains: []
      },
      nodes: []
    }' >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

load_state_globals() {
  state_exists || return 0
  uuid="$(jq -r '.uuid // ""' "${STATE_FILE}")"
  ws_domain="$(jq -r '.ws.domain // ""' "${STATE_FILE}")"
  ws_client_addr="$(jq -r '.ws.client_addr // ""' "${STATE_FILE}")"
  ws_client_port="$(jq -r '(.ws.client_port // ([.nodes[]? | select(.type == "vless-ws-tls" or .type == "vmess-ws-tls" or .type == "vless-xhttp-tls") | (.public_port // .port)] | first) // 443)' "${STATE_FILE}")"
  ws_cert_file="$(jq -r '.ws.certificate_file // ""' "${STATE_FILE}")"
  ws_key_file="$(jq -r '.ws.key_file // ""' "${STATE_FILE}")"
}

warp_is_enabled() {
  state_exists && jq -e '.warp.enabled == true' "${STATE_FILE}" >/dev/null 2>&1
}


update_warp_state() {
  local enabled="$1"
  local host="$2"
  local port="$3"
  local groups_json="$4"
  local domains_json="$5"
  local tmp_state

  ensure_state
  require_json_number "WARP SOCKS5 端口" "${port}"
  jq -e --argjson groups "${groups_json}" --argjson domains "${domains_json}" \
    -n '($groups | type == "array") and ($domains | type == "array")' >/dev/null \
    || die "WARP 预设分组和自定义域名必须是 JSON 数组。"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq --argjson enabled "${enabled}" --arg host "${host}" --argjson port "${port}" \
    --argjson groups "${groups_json}" --argjson domains "${domains_json}" '
      .warp = {
        enabled: $enabled,
        socks_host: $host,
        socks_port: $port,
        preset_groups: $groups,
        custom_domains: $domains
      }' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

validate_warp_domain() {
  [[ "$1" =~ ^([[:alnum:]][[:alnum:].-]*[[:alnum:]])$ ]] && [[ "$1" == *.* ]]
}

warp_socks_reachable() {
  local host="$1"
  local port="$2"
  local attempts=3

  command -v curl >/dev/null 2>&1 || return 1
  while (( attempts > 0 )); do
    if curl --fail --silent --max-time 12 \
      --proxy "socks5h://${host}:${port}" \
      https://www.cloudflare.com/cdn-cgi/trace >/dev/null 2>&1; then
      return 0
    fi
    attempts=$((attempts - 1))
    (( attempts > 0 )) && sleep 1
  done
  return 1
}

warp_socks_quick_check() {
  local host="$1"
  local port="$2"

  command -v curl >/dev/null 2>&1 || return 1
  curl --fail --silent --connect-timeout 2 --max-time 3 \
    --proxy "socks5h://${host}:${port}" \
    https://www.cloudflare.com/cdn-cgi/trace >/dev/null 2>&1
}

wireproxy_is_installed() {
  command -v wireproxy >/dev/null 2>&1 || [[ -s /etc/wireguard/proxy.conf ]]
}

wireproxy_is_running() {
  systemctl --quiet is-active wireproxy 2>/dev/null \
    || systemctl --quiet is-active wireproxy.service 2>/dev/null \
    || ss -lntp 2>/dev/null | grep -q 'wireproxy'
}

wireproxy_listening_port() {
  local line
  local port

  while IFS= read -r line; do
    if [[ "${line}" =~ :([0-9]{1,5})[[:space:]].*wireproxy ]]; then
      port="${BASH_REMATCH[1]}"
      validate_port_number "${port}" && {
        printf '%s' "${port}"
        return 0
      }
    fi
  done < <(ss -lntp 2>/dev/null)

  return 1
}

warp_detect_socks_port() {
  local port

  if port="$(wireproxy_listening_port)" && warp_socks_reachable "127.0.0.1" "${port}"; then
    printf '%s' "${port}"
    return 0
  fi

  for port in 40000 40001 1080; do
    if warp_socks_reachable "127.0.0.1" "${port}"; then
      printf '%s' "${port}"
      return 0
    fi
  done
  return 1
}

run_warp_menu_command() {
  local warp_script="$1"
  local command="$2"
  local status

  set +o pipefail
  case "${command}" in
    w)
      if command -v timeout >/dev/null 2>&1; then
        printf '1\n1\n' | timeout 300 bash "${warp_script}" "${command}"
      else
        printf '1\n1\n' | bash "${warp_script}" "${command}"
      fi
      ;;
    *)
      if command -v timeout >/dev/null 2>&1; then
        yes '' | timeout 300 bash "${warp_script}" "${command}"
      else
        yes '' | bash "${warp_script}" "${command}"
      fi
      ;;
  esac
  status=$?
  set -o pipefail
  return "${status}"
}

wait_for_warp_socks() {
  local attempts=15
  local port

  while (( attempts > 0 )); do
    if port="$(warp_detect_socks_port)"; then
      printf '%s' "${port}"
      return 0
    fi
    sleep 1
    attempts=$((attempts - 1))
  done
  return 1
}

restart_wireproxy_service() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl restart wireproxy 2>/dev/null || systemctl restart wireproxy.service 2>/dev/null || return 1
    return 0
  fi
  return 1
}

ensure_warp_socks_ready() {
  local port

  if port="$(wait_for_warp_socks)"; then
    printf '%s' "${port}"
    return 0
  fi

  if ! wireproxy_is_installed; then
    return 1
  fi

  if wireproxy_is_running; then
    ui_note "WireProxy 正在运行，但 SOCKS5 暂时不可用，正在重启并重试。" >&2
  else
    ui_note "检测到 WireProxy 未运行，正在尝试恢复 SOCKS5。" >&2
  fi

  restart_wireproxy_service || return 1
  if port="$(wait_for_warp_socks)"; then
    printf '%s' "${port}"
    return 0
  fi
  return 1
}

show_warp_status() {
  local enabled="false"
  local host="127.0.0.1"
  local port="40000"
  local groups=""
  local domains=""
  local socks_status
  local enabled_text

  ensure_state
  enabled="$(jq -r '.warp.enabled // false' "${STATE_FILE}")"
  host="$(jq -r '.warp.socks_host // "127.0.0.1"' "${STATE_FILE}")"
  port="$(jq -r '.warp.socks_port // 40000' "${STATE_FILE}")"
  groups="$(jq -r '(.warp.preset_groups // []) | if length == 0 then "无" else join("、") end' "${STATE_FILE}")"
  domains="$(jq -r '(.warp.custom_domains // []) | if length == 0 then "无" else join("、") end' "${STATE_FILE}")"

  if warp_socks_quick_check "${host}" "${port}"; then
    socks_status="$(printf '%b可用%b' "${green}" "${plain}")"
  else
    socks_status="$(printf '%b不可用%b' "${red}" "${plain}")"
  fi
  if [[ "${enabled}" == "true" ]]; then
    enabled_text="$(printf '%b已启用%b' "${green}" "${plain}")"
  else
    enabled_text="$(printf '%b未启用%b' "${dim}" "${plain}")"
  fi

  ui_title "WARP 出站与分流" "仅命中所选域名的流量经本地 WARP SOCKS5 转发。"
  ui_kv "Xray 分流" "${enabled_text}"
  ui_kv "SOCKS5 地址" "${host}:${port}"
  ui_kv "SOCKS5 连通性" "${socks_status}"
  ui_kv "预设站点组" "${groups}"
  ui_kv "自定义域名" "${domains}"
}

install_warp_socks() {
  local warp_script
  local port
  local enabled
  local groups_json
  local domains_json
  local configured=0

  need_root
  command -v curl >/dev/null 2>&1 || die "安装 WARP 需要 curl。"
  init_tmp_dir
  warp_script="${tmp_dir}/warp-menu.sh"

  ui_section "安装/修复 Cloudflare WARP SOCKS5"
  ui_note "仅安装 WireProxy 本地 SOCKS5，不创建或切换全局 WARP 网络接口。"
  ui_note "来源：${WARP_MENU_URL}"
  curl -fsSL "${WARP_MENU_URL}" -o "${warp_script}" || die "无法下载 WARP 安装脚本。"

  if wireproxy_is_running; then
    ui_note "检测到 WireProxy SOCKS5 已在运行，直接复用。"
  elif wireproxy_is_installed; then
    ui_note "检测到已安装但未运行的 WireProxy，正在启动。"
    run_warp_menu_command "${warp_script}" y || true
    wireproxy_is_running || die "WireProxy SOCKS5 启动失败。请查看 systemctl status wireproxy --no-pager。"
  else
    ui_note "正在安装并启动 WireProxy SOCKS5 服务，供 Xray 的 WARP 出站使用。"
    run_warp_menu_command "${warp_script}" w || true
    wireproxy_is_installed || die "WireProxy SOCKS5 安装失败。请查看 systemctl status wireproxy --no-pager。"
  fi

  ensure_state
  enabled="$(jq -r '.warp.enabled // false' "${STATE_FILE}")"
  groups_json="$(jq -c '.warp.preset_groups // []' "${STATE_FILE}")"
  domains_json="$(jq -c '.warp.custom_domains // []' "${STATE_FILE}")"

  # 已有分流配置时原样保留；只有从未配置过时才使用默认的 OpenAI 规则。
  if [[ "${enabled}" != "true" && "${groups_json}" == "[]" && "${domains_json}" == "[]" ]]; then
    enabled="true"
    groups_json='["openai"]'
    domains_json='[]'
  else
    configured=1
  fi

  if port="$(ensure_warp_socks_ready)"; then
    update_warp_state "${enabled}" "127.0.0.1" "${port}" "${groups_json}" "${domains_json}"
    rebuild_config_from_state
    restart_xray
    if ! ensure_warp_socks_ready >/dev/null; then
      die "Xray 已写入 WARP 分流，但 WireProxy SOCKS5 在重启后不可用。请查看 systemctl status wireproxy --no-pager。"
    fi
    if (( configured )); then
      log "WARP SOCKS5 已验证：127.0.0.1:${port}；已保留现有分流配置。"
    else
      log "WARP SOCKS5 已验证：127.0.0.1:${port}；已默认启用 OpenAI 分流。"
    fi
  else
    die "WireProxy 未在 15 秒内提供可用 SOCKS5。请查看 systemctl status wireproxy --no-pager 后重试。"
  fi
}

uninstall_warp() {
  local warp_script
  local groups_json
  local domains_json

  need_root
  ensure_state
  confirm "确认卸载 WARP 网络接口和 WireProxy SOCKS5 吗？这会中断所有正在经 WARP 出站的流量" "n" || return 0
  init_tmp_dir
  warp_script="${tmp_dir}/warp-menu.sh"
  curl -fsSL "${WARP_MENU_URL}" -o "${warp_script}" || die "无法下载 WARP 安装脚本。"

  groups_json="$(jq -c '.warp.preset_groups // []' "${STATE_FILE}")"
  domains_json="$(jq -c '.warp.custom_domains // []' "${STATE_FILE}")"
  update_warp_state false "127.0.0.1" 40000 "${groups_json}" "${domains_json}"
  rebuild_config_from_state
  restart_xray
  run_warp_menu_command "${warp_script}" u || die "Xray 已停止使用 WARP，但 WARP 卸载脚本失败（退出码：$?）。可手动执行 warp u 完成清理。"
  log "WARP 网络接口与 WireProxy SOCKS5 已卸载，Xray 分流已关闭。"
}

update_state_ws_metadata() {
  local tmp_state
  ensure_state
  require_json_number "客户端连接端口" "${ws_client_port}"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq \
    --arg uuid "${uuid}" \
    --arg domain "${ws_domain}" \
    --arg client_addr "${ws_client_addr}" \
    --argjson client_port "${ws_client_port}" \
    --arg cert "${ws_cert_file}" \
    --arg key "${ws_key_file}" \
    '.uuid = $uuid
     | .ws.domain = $domain
     | .ws.client_addr = $client_addr
     | .ws.client_port = $client_port
     | .ws.certificate_file = $cert
     | .ws.key_file = $key' \
    "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

sync_ws_public_port_in_state() {
  local tmp_state

  ensure_state
  require_json_number "客户端连接端口" "${ws_client_port}"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq --argjson client_port "${ws_client_port}" '
    .ws.client_port = $client_port
    | .nodes |= map(
        if .type == "vless-ws-tls" or .type == "vmess-ws-tls" or .type == "vless-xhttp-tls" then
          .public_port = $client_port
        else
          .
        end
      )' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

update_state_uuid() {
  local tmp_state
  ensure_state
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq --arg uuid "${uuid}" '.uuid = $uuid' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

make_unique_tag() {
  local base="$1"
  local exclude_index="${2:-}"
  local candidate="$base"
  local suffix=2

  ensure_state
  while jq -e --arg tag "${candidate}" --arg exclude "${exclude_index}" '
      .nodes | to_entries[]
      | select((.key | tostring) != $exclude)
      | select(.value.tag == $tag)' "${STATE_FILE}" >/dev/null; do
    candidate="${base}-${suffix}"
    suffix=$((suffix + 1))
  done
  printf '%s' "${candidate}"
}

append_node_json_to_state() {
  local node_json="$1"
  local tmp_state

  ensure_state
  require_json_object "节点配置" "${node_json}"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq --argjson node "${node_json}" '.nodes += [$node]' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

vless_ws_node_json() {
  require_json_number "VLESS WS 监听端口" "${vless_ws_port}"
  require_json_number "VLESS WS 客户端公开端口" "${vless_ws_public_port:-$vless_ws_port}"
  jq -n \
    --arg tag "${vless_ws_tag}" \
    --arg uuid "${uuid}" \
    --argjson port "${vless_ws_port}" \
    --argjson public_port "${vless_ws_public_port:-$vless_ws_port}" \
    --arg path "${vless_ws_path}" \
    --arg host "${vless_ws_host}" \
    '{
      tag: $tag,
      type: "vless-ws-tls",
      port: $port,
      public_port: $public_port,
      path: $path,
      host: $host,
      uuid: $uuid
    }'
}

vmess_ws_node_json() {
  require_json_number "VMess WS 监听端口" "${vmess_ws_port}"
  require_json_number "VMess WS 客户端公开端口" "${vmess_ws_public_port:-$vmess_ws_port}"
  jq -n \
    --arg tag "${vmess_ws_tag}" \
    --arg uuid "${uuid}" \
    --argjson port "${vmess_ws_port}" \
    --argjson public_port "${vmess_ws_public_port:-$vmess_ws_port}" \
    --arg path "${vmess_ws_path}" \
    --arg host "${vmess_ws_host}" \
    '{
      tag: $tag,
      type: "vmess-ws-tls",
      port: $port,
      public_port: $public_port,
      path: $path,
      host: $host,
      uuid: $uuid
    }'
}

vless_xhttp_node_json() {
  require_json_number "VLESS XHTTP 监听端口" "${vless_xhttp_port}"
  require_json_number "VLESS XHTTP 客户端公开端口" "${vless_xhttp_public_port:-$vless_xhttp_port}"
  jq -n \
    --arg tag "${vless_xhttp_tag}" \
    --arg uuid "${uuid}" \
    --argjson port "${vless_xhttp_port}" \
    --argjson public_port "${vless_xhttp_public_port:-$vless_xhttp_port}" \
    --arg path "${vless_xhttp_path}" \
    --arg host "${vless_xhttp_host}" \
    '{
      tag: $tag,
      type: "vless-xhttp-tls",
      port: $port,
      public_port: $public_port,
      path: $path,
      host: $host,
      uuid: $uuid
    }'
}

reality_node_json() {
  require_json_number "Reality 监听端口" "${reality_port}"
  require_json_number "Reality 目标端口" "${reality_target_port}"
  jq -n \
    --arg tag "${reality_tag}" \
    --arg uuid "${uuid}" \
    --argjson port "${reality_port}" \
    --arg addr "${reality_addr}" \
    --arg target "${reality_target}" \
    --argjson target_port "${reality_target_port}" \
    --arg private_key "${reality_private_key}" \
    --arg public_key "${reality_public_key}" \
    --arg short_id "${reality_short_id}" \
    --arg fingerprint "${reality_fingerprint}" \
    --arg spider_x "${reality_spider_x}" \
    '{
      tag: $tag,
      type: "vless-reality-vision",
      port: $port,
      addr: $addr,
      target: $target,
      target_port: $target_port,
      uuid: $uuid,
      private_key: $private_key,
      public_key: $public_key,
      short_id: $short_id,
      fingerprint: $fingerprint,
      spider_x: $spider_x
    }'
}

append_selected_nodes_to_state() {
  local node_json

  if (( vless_ws_enabled )); then
    vless_ws_tag="$(make_unique_tag "vless-ws-tls-${vless_ws_port}")"
    node_json="$(vless_ws_node_json)"
    append_node_json_to_state "${node_json}"
  fi

  if (( vmess_ws_enabled )); then
    vmess_ws_tag="$(make_unique_tag "vmess-ws-tls-${vmess_ws_port}")"
    node_json="$(vmess_ws_node_json)"
    append_node_json_to_state "${node_json}"
  fi

  if (( vless_xhttp_enabled )); then
    vless_xhttp_tag="$(make_unique_tag "vless-xhttp-tls-${vless_xhttp_port}")"
    node_json="$(vless_xhttp_node_json)"
    append_node_json_to_state "${node_json}"
  fi

  if (( reality_enabled )); then
    reality_tag="$(make_unique_tag "vless-reality-vision-${reality_port}")"
    node_json="$(reality_node_json)"
    append_node_json_to_state "${node_json}"
  fi
}

validate_state_for_rebuild() {
  ensure_state
  load_state_globals
  if jq -e '.nodes[]? | select(.type == "vless-ws-tls" or .type == "vmess-ws-tls" or .type == "vless-xhttp-tls")' "${STATE_FILE}" >/dev/null; then
    validate_cert_pair "${ws_cert_file}" "${ws_key_file}"
    if ! is_managed_cert_path "${ws_cert_file}" || ! is_managed_cert_path "${ws_key_file}"; then
      ensure_managed_ws_cert_pair "${ws_cert_file}" "${ws_key_file}"
      update_state_ws_metadata
    fi
  fi
  prepare_runtime_environment
}

rebuild_config_from_state() {
  local config_tmp
  local backup_file
  local -a backups
  local excess
  local i

  ensure_state
  [[ -n "${tmp_dir}" ]] || init_tmp_dir
  mkdir -p "${CONFIG_DIR}"
  config_tmp="${tmp_dir}/config.json"

  build_config_from_state_to_file "${config_tmp}"
  test_xray_config "${config_tmp}"

  if [[ -f "${CONFIG_FILE}" ]]; then
    backup_file="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp -a "${CONFIG_FILE}" "${backup_file}"
    # 只保留最近若干份配置备份，避免长期运行后无限增长。
    mapfile -t backups < <(find "$(dirname "${CONFIG_FILE}")" -maxdepth 1 -type f \
      -name "$(basename "${CONFIG_FILE}").bak.*" -print | sort)
    excess=$(( ${#backups[@]} - CONFIG_BACKUP_KEEP ))
    if (( excess > 0 )); then
      for (( i=0; i<excess; i++ )); do
        rm -f -- "${backups[$i]}"
      done
    fi
  fi
  install -m 0644 "${config_tmp}" "${CONFIG_FILE}"
  ensure_logrotate_config || warn "日志轮转配置未完成，请检查上方提示。"
}

build_config_from_state_to_file() {
  local output_file="$1"

  ensure_state
  validate_state_for_rebuild
  jq --arg xray_log_dir "${XRAY_LOG_DIR}" '
    . as $state
    | def sniffing:
        {
          enabled: true,
          destOverride: ["http", "tls", "quic"]
        };
      def vless_ws($node):
        {
          listen: "0.0.0.0",
          port: $node.port,
          protocol: "vless",
          tag: $node.tag,
          settings: {
            clients: [{ id: $node.uuid, email: $node.tag }],
            decryption: "none"
          },
          streamSettings: {
            network: "ws",
            security: "tls",
            tlsSettings: {
              rejectUnknownSni: false,
              minVersion: "1.2",
              alpn: ["http/1.1"],
              certificates: [{
                certificateFile: $state.ws.certificate_file,
                keyFile: $state.ws.key_file,
                ocspStapling: 3600
              }]
            },
            wsSettings: {
              path: $node.path,
              headers: { Host: $node.host }
            }
          },
          sniffing: sniffing
        };
      def vmess_ws($node):
        {
          listen: "0.0.0.0",
          port: $node.port,
          protocol: "vmess",
          tag: $node.tag,
          settings: {
            clients: [{ id: $node.uuid, alterId: 0, email: $node.tag }]
          },
          streamSettings: {
            network: "ws",
            security: "tls",
            tlsSettings: {
              rejectUnknownSni: false,
              minVersion: "1.2",
              alpn: ["http/1.1"],
              certificates: [{
                certificateFile: $state.ws.certificate_file,
                keyFile: $state.ws.key_file,
                ocspStapling: 3600
              }]
            },
            wsSettings: {
              path: $node.path,
              headers: { Host: $node.host }
            }
          },
          sniffing: sniffing
        };
      def vless_xhttp($node):
        {
          listen: "0.0.0.0",
          port: $node.port,
          protocol: "vless",
          tag: $node.tag,
          settings: {
            clients: [{ id: $node.uuid, email: $node.tag }],
            decryption: "none"
          },
          streamSettings: {
            network: "xhttp",
            security: "tls",
            tlsSettings: {
              rejectUnknownSni: false,
              minVersion: "1.2",
              alpn: ["h2", "http/1.1"],
              certificates: [{
                certificateFile: $state.ws.certificate_file,
                keyFile: $state.ws.key_file,
                ocspStapling: 3600
              }]
            },
            xhttpSettings: {
              path: $node.path
            }
          },
          sniffing: sniffing
        };
      def reality($node):
        {
          listen: "0.0.0.0",
          port: $node.port,
          protocol: "vless",
          tag: $node.tag,
          settings: {
            clients: [{ id: $node.uuid, flow: "xtls-rprx-vision", email: $node.tag }],
            decryption: "none"
          },
          streamSettings: {
            network: "tcp",
            security: "reality",
            realitySettings: {
              show: false,
              dest: ($node.target + ":" + ($node.target_port | tostring)),
              xver: 0,
              serverNames: [$node.target],
              privateKey: $node.private_key,
              shortIds: [$node.short_id]
            }
          },
          sniffing: sniffing
        };
      def warp_domains:
        {
          openai: ["geosite:openai"],
          netflix: ["geosite:netflix"],
          google: ["geosite:google"],
          youtube: ["geosite:youtube"],
          telegram: ["geosite:telegram"],
          disney: ["geosite:disney"]
        };
      def selected_warp_domains:
        [($state.warp.preset_groups // [])[] as $group | warp_domains[$group][]?]
        + [($state.warp.custom_domains // [])[] | "domain:" + .]
        | unique;
      {
        log: {
          access: ($xray_log_dir + "/access.log"),
          error: ($xray_log_dir + "/error.log"),
          loglevel: "warning"
        },
        inbounds: [
          $state.nodes[]
          | if .type == "vless-ws-tls" then vless_ws(.)
            elif .type == "vmess-ws-tls" then vmess_ws(.)
            elif .type == "vless-xhttp-tls" then vless_xhttp(.)
            elif .type == "vless-reality-vision" then reality(.)
            else empty
            end
        ],
        outbounds: (
          [
            { protocol: "freedom", tag: "direct" },
            { protocol: "blackhole", tag: "block" }
          ]
          + (if $state.warp.enabled == true then [
              {
                protocol: "socks",
                tag: "warp",
                settings: {
                  servers: [{
                    address: ($state.warp.socks_host // "127.0.0.1"),
                    port: ($state.warp.socks_port // 40000)
                  }]
                }
              }
            ] else [] end)
        ),
        dns: {
          servers: [
            "1.1.1.1",
            "8.8.8.8",
            "2606:4700:4700::1111",
            "2001:4860:4860::8888",
            "localhost"
          ]
        },
        routing: {
          domainStrategy: "IPIfNonMatch",
          rules: (
            (if $state.warp.enabled == true and (selected_warp_domains | length > 0) then [
              {
                type: "field",
                domain: selected_warp_domains,
                outboundTag: "warp"
              }
            ] else [] end)
            + [
              {
                type: "field",
                ip: ["geoip:private"],
                outboundTag: "block"
              }
            ]
          )
        }
      }' "${STATE_FILE}" >"${output_file}"
}

node_count() {
  state_exists || {
    printf '0'
    return
  }
  jq -r '.nodes | length' "${STATE_FILE}"
}

test_xray_config() {
  local config_file="$1"
  local output=""
  local fallback_output=""

  if [[ "${CXN_SKIP_XRAY_TEST:-0}" == "1" ]]; then
    jq empty "${config_file}"
    return
  fi

  [[ -n "${xray_bin}" ]] || resolve_xray_bin

  if output="$("${xray_bin}" run -test -c "${config_file}" 2>&1)"; then
    [[ -n "${output}" ]] && echo "${output}"
    return 0
  fi

  if fallback_output="$("${xray_bin}" run -test -config "${config_file}" 2>&1)"; then
    [[ -n "${fallback_output}" ]] && echo "${fallback_output}"
    return 0
  fi

  err "Xray 配置验证失败。"
  [[ -n "${output}" ]] && err "${output}"
  [[ -n "${fallback_output}" ]] && err "${fallback_output}"
  return 1
}

urlencode() {
  jq -nr --arg value "$1" '$value | @uri'
}

base64_one_line() {
  base64 | tr -d '\n'
}

format_address_for_url() {
  local value="$1"
  if [[ "${value}" == *:* && "${value}" != \[*\] ]]; then
    printf '[%s]' "${value}"
  else
    printf '%s' "${value}"
  fi
}

node_display_name_from_json() {
  local node_json="$1"
  local type
  local host_value

  type="$(jq -r '.type' <<<"${node_json}")"
  host_value="$(server_display_hostname)"
  case "${type}" in
    vless-ws-tls)
      printf 'vl_%s' "${host_value}"
      ;;
    vmess-ws-tls)
      printf 'vm_%s' "${host_value}"
      ;;
    vless-xhttp-tls)
      printf 'xhttp_%s' "${host_value}"
      ;;
    vless-reality-vision)
      printf 'real_%s' "${host_value}"
      ;;
    *)
      jq -r '.tag // .type // "node"' <<<"${node_json}"
      ;;
  esac
}

state_ws_client_addr() {
  jq -r '(.ws.client_addr // "") as $addr | if $addr == "" then (.ws.domain // "") else $addr end' "${STATE_FILE}"
}

write_links_from_state() {
  local node_json
  local type
  local tag
  local display_name
  local node_uuid
  local addr
  local port
  local host
  local path
  local path_encoded
  local tag_encoded
  local link
  local vmess_json
  local target
  local public_key
  local short_id
  local fingerprint
  local spider_x
  local spider_encoded
  local links_dir

  ensure_state
  links_dir="$(dirname "${LINKS_FILE}")"
  if [[ ! -d "${links_dir}" ]]; then
    mkdir -p "${links_dir}" 2>/dev/null || die "无法创建链接目录 ${links_dir}；请使用 root 运行，或通过 CXN_LINKS_FILE 指定可写路径。"
  fi
  if [[ ! -w "${links_dir}" ]] || { [[ -e "${LINKS_FILE}" ]] && [[ ! -w "${LINKS_FILE}" ]]; }; then
    die "无法写入链接文件 ${LINKS_FILE}；请使用 root 运行，或通过 CXN_LINKS_FILE 指定可写路径。"
  fi
  : >"${LINKS_FILE}"
  chmod 600 "${LINKS_FILE}" 2>/dev/null || true

  while IFS= read -r node_json; do
    type="$(jq -r '.type' <<<"${node_json}")"
    tag="$(jq -r '.tag' <<<"${node_json}")"
    display_name="$(node_display_name_from_json "${node_json}")"
    node_uuid="$(jq -r '.uuid' <<<"${node_json}")"

    case "${type}" in
      vless-ws-tls)
        addr="$(format_address_for_url "$(state_ws_client_addr)")"
        port="$(jq -r '.public_port // .port' <<<"${node_json}")"
        host="$(jq -r '.host' <<<"${node_json}")"
        path="$(jq -r '.path' <<<"${node_json}")"
        path_encoded="$(urlencode "${path}")"
        tag_encoded="$(urlencode "${display_name}")"
        link="vless://${node_uuid}@${addr}:${port}?encryption=none&type=ws&security=tls&sni=${host}&host=${host}&path=${path_encoded}#${tag_encoded}"
        {
          echo "---------- ${display_name} ----------"
          echo "${link}"
          append_qr "${link}"
          echo
        } >>"${LINKS_FILE}"
        ;;
      vmess-ws-tls)
        addr="$(state_ws_client_addr)"
        port="$(jq -r '.public_port // .port' <<<"${node_json}")"
        host="$(jq -r '.host' <<<"${node_json}")"
        path="$(jq -r '.path' <<<"${node_json}")"
        vmess_json="$(jq -nc \
          --arg add "${addr}" \
          --arg port "${port}" \
          --arg id "${node_uuid}" \
          --arg host "${host}" \
          --arg path "${path}" \
          --arg ps "${display_name}" \
          '{v:"2",ps:$ps,add:$add,port:$port,id:$id,aid:"0",scy:"auto",net:"ws",type:"none",host:$host,path:$path,tls:"tls",sni:$host}')"
        link="vmess://$(printf '%s' "${vmess_json}" | base64_one_line)"
        {
          echo "---------- ${display_name} ----------"
          echo "${link}"
          append_qr "${link}"
          echo
        } >>"${LINKS_FILE}"
        ;;
      vless-xhttp-tls)
        addr="$(format_address_for_url "$(state_ws_client_addr)")"
        port="$(jq -r '.public_port // .port' <<<"${node_json}")"
        host="$(jq -r '.host' <<<"${node_json}")"
        path="$(jq -r '.path' <<<"${node_json}")"
        path_encoded="$(urlencode "${path}")"
        tag_encoded="$(urlencode "${display_name}")"
        link="vless://${node_uuid}@${addr}:${port}?encryption=none&type=xhttp&security=tls&sni=${host}&host=${host}&path=${path_encoded}&alpn=h2,http/1.1#${tag_encoded}"
        {
          echo "---------- ${display_name} ----------"
          echo "${link}"
          append_qr "${link}"
          echo
        } >>"${LINKS_FILE}"
        ;;
      vless-reality-vision)
        addr="$(format_address_for_url "$(jq -r '.addr' <<<"${node_json}")")"
        port="$(jq -r '.port' <<<"${node_json}")"
        target="$(jq -r '.target' <<<"${node_json}")"
        public_key="$(jq -r '.public_key' <<<"${node_json}")"
        short_id="$(jq -r '.short_id' <<<"${node_json}")"
        fingerprint="$(jq -r '.fingerprint' <<<"${node_json}")"
        spider_x="$(jq -r '.spider_x' <<<"${node_json}")"
        spider_encoded="$(urlencode "${spider_x}")"
        tag_encoded="$(urlencode "${display_name}")"
        link="vless://${node_uuid}@${addr}:${port}?flow=xtls-rprx-vision&encryption=none&type=tcp&security=reality&sni=${target}&fp=${fingerprint}&pbk=${public_key}&sid=${short_id}&spx=${spider_encoded}#${tag_encoded}"
        {
          echo "---------- ${display_name} ----------"
          echo "${link}"
          append_qr "${link}"
          echo
        } >>"${LINKS_FILE}"
        ;;
    esac
  done < <(jq -c '.nodes[]?' "${STATE_FILE}")
}

append_qr() {
  local link="$1"

  if (( show_qr_in_links )) && command -v qrencode >/dev/null 2>&1; then
    echo
    qrencode -t UTF8 "${link}"
  fi
}

restart_xray() {
  log "重启 Xray 服务..."
  systemctl daemon-reload
  systemctl enable "${XRAY_SERVICE_NAME}" >/dev/null 2>&1 || true
  if ! systemctl restart "${XRAY_SERVICE_NAME}"; then
    warn "Xray 服务重启失败，输出最近的 systemd 诊断信息："
    systemctl --no-pager --full -l status "${XRAY_SERVICE_NAME}" 2>&1 || true
    if command -v journalctl >/dev/null 2>&1; then
      echo
      journalctl -u "${XRAY_SERVICE_NAME}" -n 50 --no-pager 2>&1 || true
    fi
    return 1
  fi

  if ! systemctl --quiet is-active "${XRAY_SERVICE_NAME}"; then
    warn "Xray 服务未进入 active 状态，输出最近的 systemd 诊断信息："
    systemctl --no-pager --full -l status "${XRAY_SERVICE_NAME}" 2>&1 || true
    if command -v journalctl >/dev/null 2>&1; then
      echo
      journalctl -u "${XRAY_SERVICE_NAME}" -n 50 --no-pager 2>&1 || true
    fi
    return 1
  fi
}

xray_service_status_text() {
  if command -v systemctl >/dev/null 2>&1 && systemctl --quiet is-active "${XRAY_SERVICE_NAME}" 2>/dev/null; then
    printf '%bactive%b' "${green}" "${plain}"
  elif command -v xray >/dev/null 2>&1 || [[ -x /usr/local/bin/xray ]]; then
    printf '%binstalled%b' "${yellow}" "${plain}"
  else
    printf '%bnot installed%b' "${dim}" "${plain}"
  fi
}

state_status_text() {
  if state_exists; then
    printf '%b已就绪%b' "${green}" "${plain}"
  else
    printf '%b未初始化%b' "${dim}" "${plain}"
  fi
}

links_status_text() {
  if [[ -s "${LINKS_FILE}" ]]; then
    printf '%b已生成%b' "${green}" "${plain}"
  else
    printf '%b为空%b' "${dim}" "${plain}"
  fi
}

menu_node_count() {
  if state_exists; then
    node_count
  else
    printf '0'
  fi
}

node_type_label() {
  case "$1" in
    vless-ws-tls)
      printf 'VLESS WS TLS'
      ;;
    vmess-ws-tls)
      printf 'VMess WS TLS'
      ;;
    vless-xhttp-tls)
      printf 'VLESS XHTTP TLS'
      ;;
    vless-reality-vision)
      printf 'Reality Vision'
      ;;
    *)
      printf '%s' "$1"
      ;;
  esac
}

print_state_summary() {
  local action="${1:-操作完成}"
  local count

  count="$(node_count)"
  ui_title "${action}" "Cloudflare Xray Node 状态摘要"
  ui_kv "状态文件" "${STATE_FILE}"
  ui_kv "Xray 配置" "${CONFIG_FILE}"
  ui_kv "节点链接" "${LINKS_FILE}"
  ui_kv "节点数量" "${count}"

  if (( count > 0 )); then
    ui_section "Cloudflare 提醒"
    ui_note "WS/XHTTP TLS 节点用于 Cloudflare 代理；Reality 节点是直连 TCP，不走 CDN。"
    ui_note "Cloudflare HTTPS 标准端口：443、2053、2083、2087、2096、8443。"
    ui_note "listen 是源站实际监听端口；public 是分享链接里的客户端公开端口。"
    ui_note "当 public 与 listen 不一致时，请确认 Origin Rule 或前置代理已完成回源映射。"
    list_nodes
    if [[ -s "${LINKS_FILE}" ]]; then
      ui_section "节点链接"
      cat "${LINKS_FILE}"
    fi
  fi
}

reset_selection_flags() {
  vless_ws_enabled=0
  vmess_ws_enabled=0
  vless_xhttp_enabled=0
  reality_enabled=0
  reuse_ws_metadata=0
  ws_client_port=443
  vless_ws_port=8443
  vless_ws_public_port=""
  vless_ws_path=""
  vless_ws_host=""
  vless_ws_tag=""
  vmess_ws_port=2096
  vmess_ws_public_port=""
  vmess_ws_path=""
  vmess_ws_host=""
  vmess_ws_tag=""
  vless_xhttp_port=2083
  vless_xhttp_public_port=""
  vless_xhttp_path=""
  vless_xhttp_host=""
  vless_xhttp_tag=""
  reality_port=443
  reality_addr=""
  reality_target="apple.com"
  reality_target_port=443
  reality_private_key=""
  reality_public_key=""
  reality_short_id=""
  reality_fingerprint="chrome"
  reality_spider_x="/"
  reality_tag=""
}

list_nodes() {
  local index=0
  local node_json
  local node_name
  local type
  local type_label
  local port
  local public_port
  local host
  local path
  local addr
  local target
  local target_port
  local short_id
  local detail

  if ! state_exists; then
    warn "尚未发现状态文件：${STATE_FILE}"
    return 0
  fi

  if (( $(node_count) == 0 )); then
    warn "当前没有已管理节点。"
    return 0
  fi

  ui_section "节点列表"
  printf '  %b%-4s %-18s %-16s %s%b\n' "${bold}" "ID" "名称" "类型" "详情" "${plain}"
  printf '  %b%s%b\n' "${dim}" "${UI_LINE}" "${plain}"

  while IFS= read -r node_json; do
    index=$((index + 1))
    node_name="$(node_display_name_from_json "${node_json}")"
    type="$(jq -r '.type' <<<"${node_json}")"
    type_label="$(node_type_label "${type}")"

    case "${type}" in
      vless-ws-tls|vmess-ws-tls|vless-xhttp-tls)
        port="$(jq -r '.port' <<<"${node_json}")"
        public_port="$(jq -r '.public_port // .port' <<<"${node_json}")"
        host="$(jq -r '.host' <<<"${node_json}")"
        path="$(jq -r '.path' <<<"${node_json}")"
        detail="监听:${port} 公开:${public_port} 主机:${host} 路径:${path}"
        printf '  %b%-4s%b %-18s %-16s %s\n' "${yellow}" "${index}" "${plain}" "${node_name}" "${type_label}" "${detail}"
        ;;
      vless-reality-vision)
        addr="$(jq -r '.addr' <<<"${node_json}")"
        port="$(jq -r '.port' <<<"${node_json}")"
        target="$(jq -r '.target' <<<"${node_json}")"
        target_port="$(jq -r '.target_port' <<<"${node_json}")"
        short_id="$(jq -r '.short_id' <<<"${node_json}")"
        detail="地址:${addr}:${port} 目标:${target}:${target_port} 短ID:${short_id}"
        printf '  %b%-4s%b %-18s %-16s %s\n' "${yellow}" "${index}" "${plain}" "${node_name}" "${type_label}" "${detail}"
        ;;
      *)
        printf '  %b%-4s%b %-18s %-16s %s\n' "${yellow}" "${index}" "${plain}" "${node_name}" "${type_label}" ""
        ;;
    esac
  done < <(jq -c '.nodes[]?' "${STATE_FILE}")
}

select_node_index() {
  local value
  local count
  local index
  local server_name

  ensure_state
  count="$(node_count)"
  (( count > 0 )) || die "当前没有可操作节点。"
  server_name="$(server_display_hostname)"
  list_nodes >&2

  while true; do
    value="$(prompt "请输入节点编号、名字或 tag")"
    if [[ "${value}" =~ ^[0-9]+$ ]]; then
      index=$((value - 1))
      if (( index >= 0 && index < count )); then
        printf '%s' "${index}"
        return
      fi
    else
      index="$(jq -r --arg value "${value}" --arg server_name "${server_name}" '
        def display_name($node):
          if $node.type == "vless-ws-tls" then
            "vl_" + $server_name
          elif $node.type == "vmess-ws-tls" then
            "vm_" + $server_name
          elif $node.type == "vless-xhttp-tls" then
            "xhttp_" + $server_name
          elif $node.type == "vless-reality-vision" then
            "real_" + $server_name
          else
            ($node.tag // $node.type // "node")
          end;
        .nodes
        | to_entries[]
        | select(.value.tag == $value or display_name(.value) == $value)
        | .key' "${STATE_FILE}" | head -n 1)"
      if [[ -n "${index}" ]]; then
        printf '%s' "${index}"
        return
      fi
    fi
    warn "未找到对应节点。"
  done
}

prompt_existing_or_new_ws_metadata() {
  if [[ -n "${ws_domain}" && -n "${ws_cert_file}" && -n "${ws_key_file}" ]]; then
    if confirm "继续使用当前 CDN TLS 域名和证书配置吗" "y"; then
      validate_cert_pair "${ws_cert_file}" "${ws_key_file}"
      reuse_ws_metadata=1
      return
    fi
  fi

  ws_domain=""
  ws_client_addr=""
  ws_client_port=443
  ws_cert_file=""
  ws_key_file=""
}

ensure_uuid_for_state() {
  load_state_globals
  if validate_uuid "${uuid}"; then
    return
  fi
  uuid="$(ask_uuid "$(generate_uuid)")"
  update_state_uuid
}

confirm_reinitialize_existing_nodes() {
  local count

  state_exists || return 0
  count="$(node_count)"
  (( count > 0 )) || return 0

  ui_section "检测到已有节点"
  ui_note "当前已有 ${count} 个本脚本管理的节点。选择继续后会重新初始化状态并重建节点配置。"
  list_nodes
  confirm "是否继续安装/重新初始化（回车默认继续）" "y" || die "已取消。"
}

configure_warp_domains() {
  local groups_json
  local domains_json
  local selection
  local domain
  local port

  ensure_state
  groups_json="$(jq -c '.warp.preset_groups // []' "${STATE_FILE}")"
  domains_json="$(jq -c '.warp.custom_domains // []' "${STATE_FILE}")"
  ui_section "WARP 分流站点"
  ui_note "1 OpenAI  2 Netflix  3 Google  4 YouTube  5 Telegram  6 Disney+"
  ui_note "当前预设：$(jq -r 'if length == 0 then "无" else join("、") end' <<<"${groups_json}")"
  selection="$(prompt "输入要启用的预设编号（如 1,2；留空保留当前）")"
  if [[ -n "${selection}" ]]; then
    groups_json="$(jq -cn --arg value "${selection}" '
      ($value | split(",") | map(gsub("^\\s+|\\s+$"; ""))) as $items
      | [ $items[] | {"1":"openai","2":"netflix","3":"google","4":"youtube","5":"telegram","6":"disney"}[.] // empty ] | unique')"
  fi

  while confirm "添加一个自定义域名吗" "n"; do
    domain="$(prompt "域名，例如 example.com")"
    validate_warp_domain "${domain}" || { warn "域名格式不正确。"; continue; }
    domains_json="$(jq -cn --argjson existing "${domains_json}" --arg domain "${domain}" '$existing + [$domain] | unique')"
  done

  update_warp_state "$(jq -r '.warp.enabled // false' "${STATE_FILE}")" \
    "$(jq -r '.warp.socks_host // "127.0.0.1"' "${STATE_FILE}")" \
    "$(jq -r '.warp.socks_port // 40000' "${STATE_FILE}")" \
    "${groups_json}" "${domains_json}"
  rebuild_config_from_state
  restart_xray
  if port="$(ensure_warp_socks_ready)"; then
    update_warp_state "$(jq -r '.warp.enabled // false' "${STATE_FILE}")" \
      "127.0.0.1" \
      "${port}" \
      "${groups_json}" \
      "${domains_json}"
    log "分流站点已更新；WARP SOCKS5 可用：127.0.0.1:${port}"
  else
    warn "分流站点已写入 Xray，但 WARP SOCKS5 当前不可用。请选择“安装/修复 WARP”或检查 systemctl status wireproxy --no-pager。"
  fi
}

cmd_warp() {
  local choice
  local enabled
  local host
  local port
  local groups_json
  local domains_json

  ensure_state
  while true; do
    show_warp_status
    echo
    ui_option "1" "安装/修复 WARP" "安装后自动探测并验证 SOCKS5"
    ui_option "2" "启用分流" "保留现有规则并写入 Xray"
    ui_option "3" "停用分流" "不卸载 WARP，仅移除 Xray 路由"
    ui_option "4" "管理分流站点"
    ui_option "5" "测试 WARP SOCKS5"
    ui_option "6" "卸载 WARP" "先撤销 Xray 分流，再卸载 WARP 与 WireProxy"
    ui_option "0" "返回主菜单"
    choice="$(prompt "请选择")"
    case "${choice}" in
      1) install_warp_socks ;;
      2)
        host="$(jq -r '.warp.socks_host // "127.0.0.1"' "${STATE_FILE}")"
        port="$(jq -r '.warp.socks_port // 40000' "${STATE_FILE}")"
        if ! warp_socks_reachable "${host}" "${port}"; then
          warn "WARP SOCKS5 不可用，请先选择“安装/修复 WARP”。"
        else
          groups_json="$(jq -c '.warp.preset_groups // []' "${STATE_FILE}")"
          domains_json="$(jq -c '.warp.custom_domains // []' "${STATE_FILE}")"
          if [[ "${groups_json}" == "[]" && "${domains_json}" == "[]" ]]; then
            warn "当前没有配置任何分流站点，启用后不会命中任何域名。"
            if ! confirm "仍要启用 WARP 分流吗" "n"; then
              continue
            fi
          fi
          update_warp_state true "${host}" "${port}" "${groups_json}" "${domains_json}"
          rebuild_config_from_state
          restart_xray
        fi
        ;;
      3)
        groups_json="$(jq -c '.warp.preset_groups // []' "${STATE_FILE}")"
        domains_json="$(jq -c '.warp.custom_domains // []' "${STATE_FILE}")"
        update_warp_state false "$(jq -r '.warp.socks_host // "127.0.0.1"' "${STATE_FILE}")" "$(jq -r '.warp.socks_port // 40000' "${STATE_FILE}")" "${groups_json}" "${domains_json}"
        rebuild_config_from_state
        restart_xray
        ;;
      4) configure_warp_domains ;;
      5)
        if port="$(ensure_warp_socks_ready)"; then
          log "WARP SOCKS5 可用：127.0.0.1:${port}"
        else
          warn "WARP SOCKS5 不可用。请选择“安装/修复 WARP”或检查 systemctl status wireproxy --no-pager。"
        fi
        ;;
      6) uninstall_warp ;;
      0) return ;;
      *) warn "未知选项：${choice}" ;;
    esac
  done
}

cmd_install() {
  need_root
  check_system

  ui_title "安装/重新初始化" "安装或更新 Xray，并重新初始化本脚本管理的节点。"
  confirm_reinitialize_existing_nodes
  init_tmp_dir
  install_dependencies
  install_xray

  reset_selection_flags
  select_protocols
  uuid="$(ask_uuid "$(generate_uuid)")"
  collect_ws_settings
  collect_reality_settings

  reset_state_file
  append_selected_nodes_to_state
  rebuild_config_from_state
  restart_xray
  write_links_from_state
  print_state_summary "安装完成"
  if confirm "是否现在安装 Cloudflare WARP 出站并默认让 OpenAI 流量走 WARP" "n"; then
    install_warp_socks
    print_state_summary "WARP 分流已启用"
  else
    ui_note "已跳过 WARP 安装；以后可在主菜单的“WARP 出站与分流”中配置。"
  fi
}

cmd_add() {
  need_root
  check_system
  resolve_xray_bin
  init_tmp_dir
  ensure_state
  load_state_globals
  ensure_uuid_for_state

  ui_title "新增节点" "在现有状态上追加节点，并重建 Xray 配置。"
  reset_selection_flags
  load_state_globals
  select_protocols
  if (( vless_ws_enabled || vmess_ws_enabled || vless_xhttp_enabled )); then
    prompt_existing_or_new_ws_metadata
  fi
  collect_ws_settings
  collect_reality_settings
  update_state_ws_metadata
  append_selected_nodes_to_state
  rebuild_config_from_state
  restart_xray
  write_links_from_state
  print_state_summary "新增节点完成"
}

cmd_list() {
  list_nodes
}

modify_ws_node() {
  local index="$1"
  local type="$2"
  local current_port
  local current_public_port
  local current_path
  local current_host
  local new_port
  local new_public_port
  local new_path
  local new_host
  local new_tag
  local tmp_state
  local label

  load_state_globals
  require_json_number "节点索引" "${index}"
  current_port="$(jq -r --argjson index "${index}" '.nodes[$index].port' "${STATE_FILE}")"
  current_public_port="$(jq -r --argjson index "${index}" '.nodes[$index].public_port // .nodes[$index].port' "${STATE_FILE}")"
  current_path="$(jq -r --argjson index "${index}" '.nodes[$index].path' "${STATE_FILE}")"
  current_host="$(jq -r --argjson index "${index}" '.nodes[$index].host' "${STATE_FILE}")"
  case "${type}" in
    vless-ws-tls) label="VLESS WS" ;;
    vmess-ws-tls) label="VMess WS" ;;
    vless-xhttp-tls) label="VLESS XHTTP" ;;
    *) label="${type}" ;;
  esac

  ui_section "修改 ${label} TLS"
  new_port="$(ask_port "连接到服务器的端口，也就是重写到的端口" "${current_port}" "${current_port}")"
  new_public_port="${current_public_port}"
  new_path="$(ask_ws_path "${label}" "${current_path}")"
  new_host="$(ask_domain "${label} Host/SNI" "${current_host}")"

  if confirm "是否同时更新 CDN TLS 全局域名、客户端地址、客户端端口或证书" "n"; then
    ws_domain="$(ask_domain "请输入已接入 Cloudflare 的域名" "${ws_domain}")"
    ws_client_addr="$(prompt "客户端连接地址，可填优选域名/IP" "${DEFAULT_WS_CLIENT_ADDR}")"
    ws_client_port="$(ask_ws_client_port "${ws_client_port:-443}")"
    configure_certificate
    update_state_ws_metadata
    sync_ws_public_port_in_state
    new_public_port="${ws_client_port}"
  fi

  require_json_number "节点索引" "${index}"
  require_json_number "${label} 监听端口" "${new_port}"
  require_json_number "${label} 客户端公开端口" "${new_public_port}"
  new_tag="$(make_unique_tag "${type}-${new_port}" "${index}")"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq \
    --argjson index "${index}" \
    --argjson port "${new_port}" \
    --argjson public_port "${new_public_port}" \
    --arg tag "${new_tag}" \
    --arg path "${new_path}" \
    --arg host "${new_host}" \
    '.nodes[$index].port = $port
     | .nodes[$index].public_port = $public_port
     | .nodes[$index].path = $path
     | .nodes[$index].host = $host
     | .nodes[$index].tag = $tag' \
    "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

modify_reality_node() {
  local index="$1"
  local current_addr
  local current_port
  local current_target
  local current_target_port
  local current_short_id
  local target_input
  local new_addr
  local new_port
  local new_short_id
  local new_tag
  local tmp_state

  require_json_number "节点索引" "${index}"
  current_addr="$(jq -r --argjson index "${index}" '.nodes[$index].addr' "${STATE_FILE}")"
  current_port="$(jq -r --argjson index "${index}" '.nodes[$index].port' "${STATE_FILE}")"
  current_target="$(jq -r --argjson index "${index}" '.nodes[$index].target' "${STATE_FILE}")"
  current_target_port="$(jq -r --argjson index "${index}" '.nodes[$index].target_port' "${STATE_FILE}")"
  current_short_id="$(jq -r --argjson index "${index}" '.nodes[$index].short_id' "${STATE_FILE}")"

  ui_section "修改 Reality Vision"
  new_addr="$(prompt "Reality 客户端连接地址/IP" "${current_addr}")"
  [[ -n "${new_addr}" ]] || die "Reality 客户端连接地址不能为空。"
  new_port="$(ask_port "Reality" "${current_port}" "${current_port}")"
  target_input="$(prompt "Reality 目标域名，可带端口" "${current_target}:${current_target_port}")"
  parse_reality_target "${target_input}"
  new_short_id="$(ask_short_id "${current_short_id}")"

  require_json_number "节点索引" "${index}"
  require_json_number "Reality 监听端口" "${new_port}"
  require_json_number "Reality 目标端口" "${reality_target_port}"
  new_tag="$(make_unique_tag "vless-reality-vision-${new_port}" "${index}")"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq \
    --argjson index "${index}" \
    --argjson port "${new_port}" \
    --arg addr "${new_addr}" \
    --arg target "${reality_target}" \
    --argjson target_port "${reality_target_port}" \
    --arg short_id "${new_short_id}" \
    --arg tag "${new_tag}" \
    '.nodes[$index].port = $port
     | .nodes[$index].addr = $addr
     | .nodes[$index].target = $target
     | .nodes[$index].target_port = $target_port
     | .nodes[$index].short_id = $short_id
     | .nodes[$index].tag = $tag' \
    "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"
}

cmd_modify() {
  local index
  local type

  need_root
  check_system
  resolve_xray_bin
  init_tmp_dir
  ensure_state
  ui_title "修改节点" "选择一个已有节点后更新端口、Path、Host/SNI 或 Reality 参数。"
  index="$(select_node_index)"
  require_json_number "节点索引" "${index}"
  type="$(jq -r --argjson index "${index}" '.nodes[$index].type' "${STATE_FILE}")"

  case "${type}" in
    vless-ws-tls|vmess-ws-tls|vless-xhttp-tls)
      modify_ws_node "${index}" "${type}"
      ;;
    vless-reality-vision)
      modify_reality_node "${index}"
      ;;
    *)
      die "暂不支持修改未知节点类型：${type}"
      ;;
  esac

  rebuild_config_from_state
  restart_xray
  write_links_from_state
  print_state_summary "修改节点完成"
}

cmd_delete() {
  local index
  local node_json
  local node_name
  local tmp_state

  need_root
  check_system
  resolve_xray_bin
  init_tmp_dir
  ensure_state
  ui_title "删除节点" "选择一个已管理节点并重建 Xray 配置，不卸载 Xray。"
  index="$(select_node_index)"
  require_json_number "节点索引" "${index}"
  node_json="$(jq -c --argjson index "${index}" '.nodes[$index]' "${STATE_FILE}")"
  node_name="$(node_display_name_from_json "${node_json}")"

  confirm "确认删除节点 ${node_name}（不卸载 Xray）吗" "n" || die "已取消。"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq --argjson index "${index}" 'del(.nodes[$index])' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"

  rebuild_config_from_state
  restart_xray
  write_links_from_state
  print_state_summary "删除节点完成"
}

cmd_delete_all() {
  local tmp_state

  need_root
  check_system
  resolve_xray_bin
  init_tmp_dir
  ensure_state
  ui_title "清空节点" "此操作只清空本脚本管理的节点并重建空配置，不卸载 Xray。"
  list_nodes

  confirm "确认清空所有已管理节点（不卸载 Xray）并重建空配置吗" "n" || die "已取消。"
  tmp_state="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  jq '.nodes = []' "${STATE_FILE}" >"${tmp_state}"
  chmod 600 "${tmp_state}" 2>/dev/null || true
  mv "${tmp_state}" "${STATE_FILE}"

  rebuild_config_from_state
  restart_xray
  write_links_from_state
  print_state_summary "已删除所有节点"
}

cmd_links() {
  show_qr_in_links=0
  ensure_state
  if confirm "是否显示二维码" "n"; then
    show_qr_in_links=1
  fi
  write_links_from_state
  ui_title "节点链接" "链接文件：${LINKS_FILE}"
  cat "${LINKS_FILE}"
}

cmd_restart() {
  need_root
  restart_xray
  log "Xray 服务已重启。"
}

cmd_update_xray() {
  update_xray_core
}

cmd_uninstall() {
  local remove_script
  local cert_backup=""
  local delete_certs=0
  local logrotate_custom_backup=""

  need_root
  ui_title "卸载 Xray" "将调用官方脚本移除 Xray，并清理状态、链接和配置；证书目录可单独保留。"
  confirm "确认卸载 Xray，并移除状态文件、链接文件和 Xray 配置（证书目录单独确认）吗" "n" || die "已取消。"

  if [[ -d "${CERT_DIR}" ]]; then
    if confirm "是否一并删除证书目录 ${CERT_DIR}" "y"; then
      delete_certs=1
    else
      init_tmp_dir
      cert_backup="${tmp_dir}/cert-backup"
      mkdir -p "${cert_backup}"
      cp -a "${CERT_DIR}" "${cert_backup}/certs"
    fi
  else
    delete_certs=1
  fi

  if [[ -f "${XRAY_LOGROTATE_FILE}" ]] && ! logrotate_config_is_managed; then
    init_tmp_dir
    logrotate_custom_backup="${tmp_dir}/logrotate-xray-custom"
    if ! cp -a "${XRAY_LOGROTATE_FILE}" "${logrotate_custom_backup}"; then
      warn "备份自定义 logrotate 配置失败，卸载后可能无法保留 ${XRAY_LOGROTATE_FILE}。"
      logrotate_custom_backup=""
    fi
  fi

  if find_xray_bin >/dev/null 2>&1; then
    command -v curl >/dev/null 2>&1 || die "卸载 Xray 需要 curl；已保留状态、配置和证书。"
    init_tmp_dir
    remove_script="${tmp_dir}/xray-install-release.sh"
    if ! curl -fsSL --connect-timeout 5 --max-time 30 "${XRAY_INSTALL_URL}" -o "${remove_script}"; then
      if [[ -n "${cert_backup}" ]]; then
        mkdir -p "${CERT_DIR}"
        cp -a "${cert_backup}/certs/." "${CERT_DIR}/"
      fi
      die "无法下载 Xray 官方卸载脚本；已保留状态、配置和证书。请检查网络后重试。"
    fi
    if ! bash "${remove_script}" remove; then
      if [[ -n "${cert_backup}" ]]; then
        mkdir -p "${CERT_DIR}"
        cp -a "${cert_backup}/certs/." "${CERT_DIR}/"
      fi
      die "Xray 官方卸载脚本执行失败；已保留状态、配置和证书。请检查上方输出后重试。"
    fi
  fi

  cleanup_managed_logrotate
  if [[ -n "${logrotate_custom_backup}" && -f "${logrotate_custom_backup}" && ! -f "${XRAY_LOGROTATE_FILE}" ]]; then
    mkdir -p "$(dirname "${XRAY_LOGROTATE_FILE}")"
    if cp -a "${logrotate_custom_backup}" "${XRAY_LOGROTATE_FILE}"; then
      log "已保留原有自定义 logrotate 配置 ${XRAY_LOGROTATE_FILE}。"
    else
      warn "恢复自定义 logrotate 配置失败，备份位于 ${logrotate_custom_backup}。"
    fi
  fi

  rm -f "${STATE_FILE}" "${LINKS_FILE}"
  rm -f "${XRAY_UPDATE_CACHE_FILE}" 2>/dev/null || true
  if (( delete_certs )); then
    rm -rf "${CONFIG_DIR}"
  else
    if [[ -n "${cert_backup}" && -d "${cert_backup}/certs" ]]; then
      mkdir -p "${CERT_DIR}"
      cp -a "${cert_backup}/certs/." "${CERT_DIR}/"
    fi
    if [[ -d "${CONFIG_DIR}" ]]; then
      find "${CONFIG_DIR}" -mindepth 1 -maxdepth 1 ! -name "$(basename "${CERT_DIR}")" -exec rm -rf -- {} + 2>/dev/null || true
    fi
  fi

  if (( delete_certs )); then
    warn "已移除状态文件、链接文件和配置目录 ${CONFIG_DIR}。"
  else
    warn "已移除状态文件和链接文件；配置已清理，证书保留在 ${CERT_DIR}。"
  fi
}

print_usage() {
  cat <<'EOF'
Cloudflare Xray Node 管理脚本

用法：
  cfxray.sh [command]

命令：
  menu        打开交互菜单，默认命令
  install     安装/更新 Xray，并重新初始化已管理节点
  update-xray 独立检查并更新 Xray Core，不重新初始化节点
  list        查看已安装节点
  add         新增 VLESS WS TLS、VMess WS TLS、VLESS XHTTP TLS 或 Reality 节点
  modify      修改已有节点配置
  delete      删除一个已管理节点（不卸载 Xray）并重建配置
  delete-all  清空所有已管理节点（不卸载 Xray）并重建空配置
  warp        管理 Cloudflare WARP SOCKS5 出站及域名分流
  links       重新生成并显示节点链接
  restart     重启 Xray 服务
  uninstall   卸载 Xray，并移除本脚本状态和链接文件
  help        显示帮助
EOF
}

show_menu() {
  local choice
  local count

  ui_clear_screen
  while true; do
    count="$(menu_node_count)"
    ui_title "Cloudflare Xray Node" "VLESS/VMess WS TLS + VLESS XHTTP TLS + Reality Vision 管理脚本"
    ui_kv "Xray 服务" "$(xray_service_status_text)"
    ui_kv "Xray 版本" "$(xray_update_status_text)"
    ui_kv "状态文件" "$(state_status_text)  ${STATE_FILE}"
    ui_kv "节点数量" "${count}"
    ui_kv "WARP 分流" "$(warp_is_enabled && printf '%b启用%b' "${green}" "${plain}" || printf '%b未启用%b' "${dim}" "${plain}")"
    ui_kv "链接文件" "$(links_status_text)  ${LINKS_FILE}"

    echo
    ui_group "节点管理"
    ui_option "${MENU_INSTALL}" "安装/重新初始化"
    ui_option "${MENU_LIST}" "查看节点"
    ui_option "${MENU_ADD}" "新增节点"
    ui_option "${MENU_MODIFY}" "修改节点"
    ui_option "${MENU_DELETE}" "删除节点"

    echo
    ui_group "服务管理"
    ui_option "${MENU_LINKS}" "显示节点链接"
    ui_option "${MENU_RESTART}" "重启 Xray"
    ui_option "${MENU_UPDATE}" "更新 Xray"
    ui_option "${MENU_WARP}" "WARP 出站与分流" "安装、状态与站点规则"

    echo
    ui_group "危险操作"
    ui_option "${MENU_UNINSTALL}" "卸载"
    ui_option "${MENU_DELETE_ALL}" "清空所有节点"
    ui_option "${MENU_EXIT}" "退出"
    choice="$(prompt "请选择")"
    case "${choice}" in
      "${MENU_INSTALL}") run_menu_action cmd_install ;;
      "${MENU_LIST}") run_menu_action cmd_list ;;
      "${MENU_ADD}") run_menu_action cmd_add ;;
      "${MENU_MODIFY}") run_menu_action cmd_modify ;;
      "${MENU_DELETE}") run_menu_action cmd_delete ;;
      "${MENU_LINKS}") run_menu_action cmd_links ;;
      "${MENU_RESTART}") run_menu_action cmd_restart ;;
      "${MENU_UPDATE}") run_menu_action cmd_update_xray ;;
      "${MENU_WARP}") run_menu_action_immediate cmd_warp ;;
      "${MENU_UNINSTALL}") run_menu_action cmd_uninstall ;;
      "${MENU_DELETE_ALL}") run_menu_action cmd_delete_all ;;
      "${MENU_EXIT}") return ;;
      *)
        warn "未知选项：${choice}"
        pause_for_enter
        ui_clear_screen
        ;;
    esac
  done
}

dispatch_command() {
  local command="${1:-menu}"

  case "${command}" in
    menu) show_menu ;;
    install) cmd_install ;;
    update-xray) cmd_update_xray ;;
    list) cmd_list ;;
    add) cmd_add ;;
    modify) cmd_modify ;;
    delete) cmd_delete ;;
    delete-all) cmd_delete_all ;;
    warp) cmd_warp ;;
    links) cmd_links ;;
    restart) cmd_restart ;;
    uninstall) cmd_uninstall ;;
    help|-h|--help) print_usage ;;
    *)
      print_usage
      die "未知命令：${command}"
      ;;
  esac
}

if [[ "${CXN_TEST_MODE:-0}" != "1" ]]; then
  dispatch_command "$@"
fi
