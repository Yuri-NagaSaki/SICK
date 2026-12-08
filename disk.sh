#!/usr/bin/env bash
#
# DISK — Disk I/O Speed Kit
# Auto-detects system and data disks (plus unmounted raw disks), runs fio/dd
# benchmarks bypassing page cache, grades disk performance in absolute and
# per-media terms (NVMe / SATA SSD / SAS / HDD / Cloud VirtIO), and recommends
# suitable workloads. Zero footprint when done.
#
# Usage:
#   curl -sL https://ba.sh/disck | bash
#   curl -sL https://ba.sh/disck | bash -s -- -cn
#   curl -sL https://ba.sh/disck | bash -s -- -q
#   curl -sL https://ba.sh/disck | bash -s -- --full
#   curl -sL https://ba.sh/disck | bash -s -- --path /data
#   curl -sL https://ba.sh/disck | bash -s -- -l
#   curl -sL https://ba.sh/disck | bash -s -- --json > disk.json
#
# Only optional dependency: fio (falls back to dd when --no-install or --engine dd).
# Pure bash + awk (gawk and mawk compatible) + coreutils.
#
set -uo pipefail

VERSION="1.0.0"

# ---------- defaults & runtime state ----------
PROFILE="standard"       # quick | standard | full
ENGINE_REQ="auto"        # auto | fio | dd
ENGINE_USED=""           # fio | dd
ENGINE_VER=""
FIO_BIN=""
DD_BIN="dd"
LANG_MODE="en"           # en | zh
JSON_MODE=false
LIST_ONLY=false
AUTO_YES=false
NO_INSTALL=false
CLEANUP_MODE="ask"       # ask | yes | no
NO_CLEAR=false
NO_COLOR_FLAG=false
SYS_ONLY=false
DATA_ONLY=false
ALL_DISKS=false
SIZE_OVERRIDE_MB=0
TIME_OVERRIDE_SEC=0
CUSTOM_PATHS=()

INSTALLED_PKG=""
INSTALL_PM=""
INSTALL_SUDO=()
STATUS_FILE=""
TICKER_PID=""
ACTIVE_CHILD_PID=""
TEST_DIRS=()
RUN_START=0
TOTAL_WRITTEN_BYTES=0
HOST_NAME=""
HOST_OS=""
HOST_KERNEL=""
HOST_VIRT=""
HOST_RAM_MB=0

# Discovered testable mounted targets (parallel arrays)
T_ROLE=()         # sys | data | custom
T_MOUNT=()        # mountpoint or custom path
T_WORKDIR=()      # writable base dir on same filesystem
T_SRC=()          # /dev/sda3, /dev/md0, etc.
T_BACKING=()      # comma-separated backing disks: nvme0n1,nvme1n1
T_FSTYPE=()       # ext4, xfs, zfs, overlay, ...
T_SIZE_B=()       # filesystem size in bytes
T_AVAIL_B=()      # filesystem avail in bytes
T_MEDIA=()        # nvme | sata_ssd | sas_ssd | ssd | hdd | cloud_virt | raid_nvme | raid_ssd | raid_hdd | raid | emmc_usb | container | network | ram | unknown
T_MEDIA_LABEL=()  # human label e.g. "NVMe (PCIe 4.0 x4)"
T_MODEL=()        # drive model
T_LINK=()         # PCIe or SATA link info
T_RAID=()         # raid level or ""
T_WRITABLE=()     # 1 | 0
T_NOTE=()         # extra note (e.g. no write permission)

# Skipped / informational disks (parallel arrays)
S_ROLE=()         # raw | shared | net
S_DEV=()          # /dev/sdb
S_MOUNT=()        # - or /mnt/nfs
S_FSTYPE=()       # e.g. "sdb1: ext4" or "unformatted" or "nfs4"
S_SIZE_B=()       # bytes
S_MEDIA_LABEL=()
S_MODEL=()
S_HINT=()         # optional mount hint e.g. /dev/sdb1

# Selected target indices (into T_*)
SELECTED_IDX=()

# Completed results (parallel arrays, one per tested target)
R_TIDX=()
R_ENGINE=()
R_DIRECT=()
R_TEST_MB=()
R_SEQ8_R=(); R_SEQ8_W=(); R_SEQ8_RLAT=(); R_SEQ8_WLAT=()
R_SEQ1_R=(); R_SEQ1_W=()
R_R4Q1_RI=(); R_R4Q1_RM=(); R_R4Q1_RL=(); R_R4Q1_RP99=()
R_R4Q1_WI=(); R_R4Q1_WM=(); R_R4Q1_WL=(); R_R4Q1_WP99=()
R_R4Q32_RI=(); R_R4Q32_RM=(); R_R4Q32_RL=(); R_R4Q32_RP99=()
R_R4Q32_WI=(); R_R4Q32_WM=(); R_R4Q32_WP99=()
R_MIX_RI=(); R_MIX_RM=(); R_MIX_WI=(); R_MIX_WM=(); R_MIX_TOT=(); R_MIX_P99=()
R_SYNC_IOPS=(); R_SYNC_MB=(); R_SYNC_AVG=(); R_SYNC_P99=()
R_R64_RM=(); R_R64_WM=(); R_R64_RI=(); R_R64_WI=()
R_SUS_START=(); R_SUS_TAIL=(); R_SUS_MIN=(); R_SUS_DROP=(); R_SUS_CV=()
R_GRADE=(); R_EST=(); R_CLASS_VERDICT=(); R_INFERRED=()
R_WARNINGS=()
R_SUIT_DB=(); R_SUIT_OS=(); R_SUIT_WEB=(); R_SUIT_MEDIA=(); R_SUIT_COLD=()
R_WRITTEN_B=(); R_ELAPSED=()

# ---------- shared catbash look ----------
# 256-color palette: accent 81 · brand 222 · ok 114 · warn 214 · err 203 · rule 73.
USE_COLOR=0
C_ACC=""; C_HDR=""; C_OK=""; C_WARN=""; C_ERR=""; C_BAR=""; C_META=""
C_CHIP=""; BG_FILL=""; BG_EMPTY=""; BOLD=""; DIM=""; NC=""
SYM_OK="✓"; SYM_FAIL="✗"; SYM_WARN="!"; SYM_TRI="△"; SYM_DOT="·"
SPIN_FRAMES=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)

setup_colors() {
  if [[ "${TERM:-}" == "linux" || -n "${CATBASH_ASCII:-}" ]]; then
    SYM_OK="+"; SYM_FAIL="x"; SYM_WARN="!"; SYM_TRI="~"; SYM_DOT="-"
    SPIN_FRAMES=('|' '/' '-' '\')
  fi
  [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]] || return 0
  $NO_COLOR_FLAG && return 0
  USE_COLOR=1
  C_ACC=$'\033[38;5;81m'
  C_HDR=$'\033[1;38;5;222m'
  C_OK=$'\033[38;5;114m'
  C_WARN=$'\033[38;5;214m'
  C_ERR=$'\033[38;5;203m'
  C_BAR=$'\033[38;5;73m'
  C_META=$'\033[38;5;245m'
  C_CHIP=$'\033[1;48;5;81;38;5;16m'
  BG_FILL=$'\033[48;5;81m'
  BG_EMPTY=$'\033[48;5;238m'
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  NC=$'\033[0m'
}

T() { # T "english" "中文"
  if [[ "$LANG_MODE" == "zh" ]]; then printf '%s' "${2:-$1}"; else printf '%s' "$1"; fi
}

chip() {
  if ((USE_COLOR)); then printf '%s %s %s' "$C_CHIP" "$1" "$NC"; else printf '[%s]' "$1"; fi
}

mkbar() { # mkbar PERCENT WIDTH -> sets BAR (fork-free)
  local p="${1:-0}" w="${2:-16}" f e hashes dashes
  ((p < 0)) && p=0; ((p > 100)) && p=100
  f=$((p * w / 100)); e=$((w - f))
  if ((USE_COLOR)); then
    printf -v BAR '%s%*s%s%*s%s' "$BG_FILL" "$f" "" "$BG_EMPTY" "$e" "" "$NC"
  else
    printf -v hashes '%*s' "$f" ""; printf -v dashes '%*s' "$e" ""
    BAR="[${hashes// /#}${dashes// /-}]"
  fi
}

clear_line() {
  if [[ -n "${TICKER_PID:-}" && -t 1 ]]; then printf '\r\033[K'; fi
  return 0
}
log()  { clear_line; printf '%s\n' "$*"; }
info() { clear_line; printf '  %s\n' "${DIM}$*${NC}"; }
ok()   { clear_line; printf '  %s\n' "${C_OK}${SYM_OK}${NC} $*"; }
warn() { clear_line; printf '  %s\n' "${C_WARN}${SYM_WARN} $*${NC}"; }
err()  { clear_line; printf '  %s\n' "${C_ERR}${SYM_FAIL} $*${NC}" >&2; }

fmt_dur() { # sets DUR: 129 -> 2m09s
  local s="${1:-0}"
  if ((s >= 60)); then printf -v DUR '%dm%02ds' "$((s / 60))" "$((s % 60))"
  else printf -v DUR '%ds' "$s"; fi
}

# Display width for UTF-8 strings (ASCII/2-byte=1 col, 3/4-byte CJK=2 cols).
# Sets DWIDTH (fork-free).
display_width_to() {
  local s="$1"
  if [[ -z "$s" ]]; then DWIDTH=0; return; fi
  local chars=${#s} bytes
  local LC_ALL=C
  bytes=${#s}
  unset LC_ALL
  if ((bytes == chars)); then
    DWIDTH=$chars
  else
    # Count 2-byte UTF-8 glyphs (e.g. · °) as 1 col; 3-byte CJK as 2 cols.
    # For strings without 2-byte glyphs, bytes - chars = 2 * cjk_count.
    local extra=$((bytes - chars))
    DWIDTH=$((chars + extra / 2))
  fi
}

# Truncate string to at most W display columns. Sets FIT_OUT.
fit_str_to() {
  local s="$1" w="$2"
  display_width_to "$s"
  if ((DWIDTH <= w)); then
    FIT_OUT="$s"
    return
  fi
  local out="" ch cw=0
  local i len=${#s} lim=$((w - 1))
  ((lim < 1)) && lim=1
  for ((i = 0; i < len; i++)); do
    ch="${s:i:1}"
    display_width_to "$ch"
    if ((cw + DWIDTH > lim)); then break; fi
    out+="$ch"
    cw=$((cw + DWIDTH))
  done
  FIT_OUT="${out}~"
}

lcell() { # width text [color]
  local w="$1" txt="$2" col="${3:-}" pad
  fit_str_to "$txt" "$w"
  txt="$FIT_OUT"
  display_width_to "$txt"
  pad=$((w - DWIDTH)); ((pad < 0)) && pad=0
  if [[ -n "$col" ]]; then
    printf '%s%s%s%*s' "$col" "$txt" "$NC" "$pad" ""
  else
    printf '%s%*s' "$txt" "$pad" ""
  fi
}

rcell() { # width text [color]
  local w="$1" txt="$2" col="${3:-}" pad
  display_width_to "$txt"
  pad=$((w - DWIDTH)); ((pad < 0)) && pad=0
  if [[ -n "$col" ]]; then
    printf '%*s%s%s%s' "$pad" "" "$col" "$txt" "$NC"
  else
    printf '%*s%s' "$pad" "" "$txt"
  fi
}

section_rule() { # title
  local title="$1" w=78 pad
  display_width_to "$title"
  pad=$((w - DWIDTH - 5)); ((pad < 4)) && pad=4
  local dashes
  printf -v dashes '%*s' "$pad" ""
  dashes="${dashes// /-}"
  log ""
  log "${C_BAR}-- ${C_HDR}${title}${C_BAR} ${dashes}${NC}"
}

have_tty() { (exec </dev/tty) 2>/dev/null; }

read_tty() { # prompt -> sets REPLY_TEXT; returns 1 on EOF
  REPLY_TEXT=""
  printf '%s' "$1" >/dev/tty
  IFS= read -r REPLY_TEXT </dev/tty
}

ask_yn() {
  local prompt="$1" reply=""
  have_tty || return 1
  printf '%s' "$prompt" >/dev/tty
  IFS= read -r reply </dev/tty || true
  case "$reply" in
    [Yy]|[Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

clear_screen() {
  if [[ -t 1 && -z "${CATBASH_NO_CLEAR:-}" ]] && ! $NO_CLEAR && ! $JSON_MODE; then
    printf '\033[2J\033[H'
  fi
  return 0
}

# ---------- live ticker ----------
status_set() {
  [[ -n "${STATUS_FILE:-}" ]] || return 0
  printf '%s\t%s\n' "$1" "$2" >"$STATUS_FILE" 2>/dev/null || true
}

ticker_start() {
  [[ -t 1 && -n "${STATUS_FILE:-}" ]] || return 0
  local label="$1"
  : >"$STATUS_FILE"
  (
    trap 'exit 0' TERM
    local i=0 n=${#SPIN_FRAMES[@]} t0=$SECONDS line="" prev="" secs=0 text="" ta=$SECONDS el bar pct
    printf '\033[?25l\033[?7l'
    while :; do
      if [[ -r "$STATUS_FILE" ]] && IFS= read -r line <"$STATUS_FILE" && [[ -n "$line" ]]; then
        if [[ "$line" != "$prev" ]]; then prev="$line"; ta=$SECONDS; fi
        secs="${line%%$'\t'*}"; text="${line#*$'\t'}"
      fi
      bar=""
      if [[ "$secs" =~ ^[0-9]+$ ]] && ((secs > 0)); then
        pct=$(((SECONDS - ta) * 100 / secs)); ((pct > 99)) && pct=99
        mkbar "$pct" 14; bar="$BAR "
      fi
      el=$((SECONDS - t0))
      printf '\r  %s%s%s %s  %s%s  %s%d:%02d%s\033[K' \
        "$C_ACC" "${SPIN_FRAMES[i % n]}" "$NC" "$label" "$bar" "$text" "$DIM" $((el / 60)) $((el % 60)) "$NC"
      i=$((i + 1))
      sleep 0.12
    done
  ) &
  TICKER_PID=$!
}

ticker_stop() {
  if [[ -n "${TICKER_PID:-}" ]]; then
    kill "$TICKER_PID" 2>/dev/null || true
    wait "$TICKER_PID" 2>/dev/null || true
    TICKER_PID=""
    [[ -t 1 ]] && printf '\r\033[K\033[?25h\033[?7h'
  fi
  return 0
}

# ---------- cleanup & signals ----------
cleanup_test_dirs() {
  local d
  for d in "${TEST_DIRS[@]}"; do
    [[ -n "$d" && -d "$d" ]] && rm -rf "$d" 2>/dev/null || true
  done
  TEST_DIRS=()
}

cleanup() {
  ticker_stop
  if [[ -n "${ACTIVE_CHILD_PID:-}" ]]; then
    kill "$ACTIVE_CHILD_PID" 2>/dev/null || true
    wait "$ACTIVE_CHILD_PID" 2>/dev/null || true
    ACTIVE_CHILD_PID=""
  fi
  cleanup_test_dirs
  [[ -n "${STATUS_FILE:-}" ]] && rm -f "$STATUS_FILE" 2>/dev/null || true
  STATUS_FILE=""
  return 0
}

on_interrupt() {
  local code="${1:-130}"
  trap - INT TERM
  cleanup
  warn "$(T "Interrupted; temporary test files removed." "已中断；临时测试文件已全部清除。")"
  exit "$code"
}

# ---------- human formatting ----------
human_bytes() { # bytes -> "1.8T", "59G", "512M"
  awk -v b="${1:-0}" 'BEGIN{
    if (b < 0) b = 0
    if (b >= 1099511627776)      printf "%.1fT", b / 1099511627776
    else if (b >= 1073741824)    printf "%.1fG", b / 1073741824
    else if (b >= 1048576)       printf "%.0fM", b / 1048576
    else if (b >= 1024)          printf "%.0fK", b / 1024
    else                         printf "%.0fB", b
  }'
}

human_bytes_exact() { # bytes -> "6.42 GiB"
  awk -v b="${1:-0}" 'BEGIN{
    if (b < 0) b = 0
    if (b >= 1073741824)         printf "%.2f GiB", b / 1073741824
    else if (b >= 1048576)       printf "%.1f MiB", b / 1048576
    else if (b >= 1024)          printf "%.1f KiB", b / 1024
    else                         printf "%.0f B", b
  }'
}

fmt_mbps() { # decimal MB/s -> "4.82 GB/s" or "548 MB/s" or "78.4 MB/s" or "-"
  awk -v v="${1:-0}" 'BEGIN{
    if (v <= 0)        { printf "-"; exit }
    if (v >= 1000)     printf "%.2f GB/s", v / 1000
    else if (v >= 100) printf "%.0f MB/s", v
    else if (v >= 10)  printf "%.1f MB/s", v
    else               printf "%.2f MB/s", v
  }'
}

fmt_iops() { # iops -> "302k", "20.1k", "640", "-"
  awk -v v="${1:-0}" 'BEGIN{
    if (v <= 0)           { printf "-"; exit }
    if (v >= 100000)      printf "%.0fk", v / 1000
    else if (v >= 1000)   printf "%.1fk", v / 1000
    else                  printf "%.0f", v
  }'
}

fmt_lat() { # ms -> "0.04 ms", "1.92 ms", "14.2 ms", "-"
  awk -v v="${1:-0}" 'BEGIN{
    if (v <= 0)         { printf "-"; exit }
    if (v >= 100)       printf "%.0f ms", v
    else if (v >= 10)   printf "%.1f ms", v
    else                printf "%.2f ms", v
  }'
}

fmt_lat_pair() { # avg_ms p99_ms -> "0.04 / 0.09 ms"
  awk -v a="${1:-0}" -v p="${2:-0}" 'BEGIN{
    if (a <= 0 && p <= 0) { printf "-"; exit }
    sa = (a >= 100) ? sprintf("%.0f", a) : (a >= 10 ? sprintf("%.1f", a) : sprintf("%.2f", a))
    if (p <= 0) { printf "%s ms", sa; exit }
    sp = (p >= 100) ? sprintf("%.0f", p) : (p >= 10 ? sprintf("%.1f", p) : sprintf("%.2f", p))
    printf "%s / %s ms", sa, sp
  }'
}

# ---------- usage ----------
usage() {
  cat <<EOF
DISK v${VERSION} — Disk I/O Speed Kit

Usage: disk.sh [options]

Options:
  -q, --quick           Quick pass (~25s/disk, low write volume)
  --full, --sustained   Deep pass (+60s sustained write cliff test & 64K mixed)
  --path <dir>          Test a specific path/mountpoint (repeatable)
  --sys-only            Test system disk (/) only
  --data-only           Test mounted data disk(s) only
  -a, --all             Test all detected mounted disks without prompting
  -l, --list            List detected system/data/unmounted disks and exit
  --engine fio|dd       Force benchmark engine (default: fio, fallback dd)
  --size <size>         Override test file size (e.g. 256M, 512M, 1G)
  -t, --time <sec>      Override subtest duration in seconds
  -cn, --chinese        Chinese output
  -us, --english        English output (default)
  -j, --json            JSON result on stdout (progress on stderr)
  -y, --yes             Non-interactive: auto-install fio, test all targets
  --no-install          Never install packages (fallback to dd if fio missing)
  --cleanup             Remove fio afterwards if this run installed it
  --keep-packages       Keep installed packages without asking
  --no-clear            Do not clear the screen
  --no-color            Disable colors (NO_COLOR honoured)
  -h, --help            Show help
  -v, --version         Show version

Examples:
  curl -sL https://ba.sh/disck | bash
  curl -sL https://ba.sh/disck | bash -s -- -cn
  curl -sL https://ba.sh/disck | bash -s -- -q -y
  curl -sL https://ba.sh/disck | bash -s -- --full --path /data
  curl -sL https://ba.sh/disck | bash -s -- --no-install
  curl -sL https://ba.sh/disck | bash -s -- -l
  curl -sL https://ba.sh/disck | bash -s -- -y --json > disk.json
EOF
}

# ---------- host info ----------
collect_host_info() {
  HOST_NAME="${HOSTNAME:-$(hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown)}"
  HOST_KERNEL="$(uname -r 2>/dev/null || echo unknown)"
  HOST_OS="Linux"
  if [[ -r /etc/os-release ]]; then
    local line
    while IFS= read -r line; do
      case "$line" in
        PRETTY_NAME=*)
          HOST_OS="${line#PRETTY_NAME=}"
          HOST_OS="${HOST_OS#\"}"; HOST_OS="${HOST_OS%\"}"
          break
          ;;
      esac
    done </etc/os-release
  fi
  HOST_VIRT="bare-metal"
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    local v
    v="$(systemd-detect-virt 2>/dev/null || true)"
    [[ -n "$v" && "$v" != "none" ]] && HOST_VIRT="$v"
  fi
  if [[ -f /.dockerenv || -f /run/.containerenv ]]; then
    [[ "$HOST_VIRT" == "bare-metal" ]] && HOST_VIRT="container"
  fi
  if [[ -r /proc/meminfo ]]; then
    HOST_RAM_MB="$(awk '/^MemTotal:/ { printf "%.0f", $2 / 1024; exit }' /proc/meminfo 2>/dev/null || echo 0)"
  fi
}

# ---------- package manager & fio dependency ----------
detect_pkg_manager() {
  local pm
  for pm in apt-get dnf yum pacman zypper apk; do
    if command -v "$pm" >/dev/null 2>&1; then
      [[ "$pm" == apt-get ]] && pm=apt
      echo "$pm"; return
    fi
  done
  echo "unknown"
}

ensure_engine() {
  if [[ "$ENGINE_REQ" == "dd" ]]; then
    ENGINE_USED="dd"
    ENGINE_VER="$(dd --version 2>/dev/null | head -n 1 | awk '{print $1, $NF}' || echo dd)"
    return 0
  fi

  if command -v fio >/dev/null 2>&1; then
    FIO_BIN="$(command -v fio)"
    ENGINE_USED="fio"
    ENGINE_VER="$("$FIO_BIN" --version 2>/dev/null | head -n 1 || echo fio)"
    return 0
  fi

  if $NO_INSTALL; then
    if [[ "$ENGINE_REQ" == "fio" ]]; then
      err "$(T "--engine fio requested with --no-install, but fio is not installed." "已指定 --engine fio 且禁止安装，但未找到 fio。")"
      return 1
    fi
    warn "$(T "fio not found (--no-install); falling back to dd engine." "未检测到 fio（已设 --no-install），回退至 dd 模式。")"
    ENGINE_USED="dd"
    ENGINE_VER="dd"
    return 0
  fi

  local pm sudo_prefix=()
  pm="$(detect_pkg_manager)"
  if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo_prefix=(sudo)
    else
      if [[ "$ENGINE_REQ" == "fio" ]]; then
        err "$(T "fio is missing and no root/sudo is available to install it." "缺少 fio，且无 root/sudo 权限安装。")"
        return 1
      fi
      warn "$(T "fio not found and no root/sudo; falling back to dd engine." "未检测到 fio 且无 root/sudo 权限，回退至 dd 模式。")"
      ENGINE_USED="dd"; ENGINE_VER="dd"; return 0
    fi
  fi

  if [[ "$pm" == "unknown" ]]; then
    if [[ "$ENGINE_REQ" == "fio" ]]; then
      err "$(T "Unknown package manager; install fio manually." "未识别包管理器，请手动安装 fio。")"
      return 1
    fi
    warn "$(T "Unknown package manager; falling back to dd engine." "未识别包管理器，回退至 dd 模式。")"
    ENGINE_USED="dd"; ENGINE_VER="dd"; return 0
  fi

  local want_install=false
  if $AUTO_YES; then
    want_install=true
  elif have_tty && ! $JSON_MODE; then
    warn "$(T "fio is not installed (recommended for accurate 4K IOPS, latency & fsync)." "未安装 fio（推荐安装以获得准确的 4K IOPS、延迟与同步刷盘数据）。")"
    if ask_yn "  $(T "Install fio via ${pm}? [y/N] (n = fallback to dd): " "是否通过 ${pm} 安装 fio？[y/N]（选 n 则回退 dd）: ")"; then
      want_install=true
    else
      want_install=false
    fi
  else
    # Non-interactive without -y: fallback cleanly to dd unless --engine fio was forced.
    if [[ "$ENGINE_REQ" == "fio" ]]; then
      err "$(T "fio is missing and there is no terminal to ask. Re-run with -y to install it." "缺少 fio 且无交互终端。请加 -y 自动安装，或改用 --engine dd。")"
      return 1
    fi
    warn "$(T "fio not found (no interactive TTY; pass -y to install). Falling back to dd." "未检测到 fio（无交互终端，加 -y 可自动安装），自动回退至 dd 模式。")"
    ENGINE_USED="dd"; ENGINE_VER="dd"; return 0
  fi

  if ! $want_install; then
    if [[ "$ENGINE_REQ" == "fio" ]]; then
      err "$(T "Skipped fio install; cannot continue with --engine fio." "已跳过安装 fio，无法使用 --engine fio。")"
      return 1
    fi
    info "$(T "Using dd fallback engine (sequential & sync write only)." "将使用 dd 回退模式（仅顺序读写与同步写延迟）。")"
    ENGINE_USED="dd"; ENGINE_VER="dd"; return 0
  fi

  local -a install_cmd=()
  case "$pm" in
    apt)
      info "$(T "Running apt-get update..." "正在刷新 apt 索引...")"
      "${sudo_prefix[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update -qq </dev/null >/dev/null 2>&1 || true
      install_cmd=("${sudo_prefix[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends)
      ;;
    dnf)    install_cmd=("${sudo_prefix[@]}" dnf install -y -q) ;;
    yum)    install_cmd=("${sudo_prefix[@]}" yum install -y -q) ;;
    pacman) install_cmd=("${sudo_prefix[@]}" pacman -S --noconfirm --needed) ;;
    zypper) install_cmd=("${sudo_prefix[@]}" zypper --non-interactive install) ;;
    apk)    install_cmd=("${sudo_prefix[@]}" apk add --no-cache) ;;
  esac

  info "$(T "Installing fio..." "正在安装 fio...")"
  if "${install_cmd[@]}" fio </dev/null >/dev/null 2>&1 && command -v fio >/dev/null 2>&1; then
    FIO_BIN="$(command -v fio)"
    ENGINE_USED="fio"
    ENGINE_VER="$("$FIO_BIN" --version 2>/dev/null | head -n 1 || echo fio)"
    INSTALLED_PKG="fio"
    INSTALL_PM="$pm"
    INSTALL_SUDO=("${sudo_prefix[@]}")
    ok "$(T "Installed ${ENGINE_VER}" "已安装 ${ENGINE_VER}")"
    return 0
  fi

  if [[ "$ENGINE_REQ" == "fio" ]]; then
    err "$(T "Failed to install fio." "安装 fio 失败。")"
    return 1
  fi
  warn "$(T "Failed to install fio; falling back to dd engine." "安装 fio 失败，自动回退至 dd 模式。")"
  ENGINE_USED="dd"; ENGINE_VER="dd"; return 0
}

maybe_cleanup_packages() {
  [[ -n "$INSTALLED_PKG" ]] || return 0
  local -a cmd=()
  case "$CLEANUP_MODE" in
    no) return 0 ;;
    ask)
      if $JSON_MODE || ! have_tty; then
        info "$(T "Installed for this run: ${INSTALLED_PKG} (pass --cleanup to remove it automatically)." "本次临时安装了 ${INSTALLED_PKG}（加 --cleanup 可测完自动卸载）。")"
        return 0
      fi
      ask_yn "  $(T "Remove ${INSTALLED_PKG} (installed for this run)? [y/N]: " "是否卸载本次安装的 ${INSTALLED_PKG}？[y/N]: ")" || return 0
      ;;
  esac
  case "$INSTALL_PM" in
    apt)    cmd=("${INSTALL_SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq --auto-remove) ;;
    dnf)    cmd=("${INSTALL_SUDO[@]}" dnf remove -y -q) ;;
    yum)    cmd=("${INSTALL_SUDO[@]}" yum remove -y -q) ;;
    pacman) cmd=("${INSTALL_SUDO[@]}" pacman -Rs --noconfirm) ;;
    zypper) cmd=("${INSTALL_SUDO[@]}" zypper --non-interactive remove --clean-deps) ;;
    apk)    cmd=("${INSTALL_SUDO[@]}" apk del) ;;
    *) return 0 ;;
  esac
  if "${cmd[@]}" "$INSTALLED_PKG" </dev/null >/dev/null 2>&1; then
    ok "$(T "Removed ${INSTALLED_PKG} ${SYM_DOT} nothing left behind." "已卸载 ${INSTALLED_PKG} ${SYM_DOT} 零残留。")"
  else
    warn "$(T "Could not remove ${INSTALLED_PKG}; remove it manually if desired." "卸载 ${INSTALLED_PKG} 失败，如需清理请手动卸载。")"
  fi
}

# ---------- pure classifiers (unit-tested offline) ----------

is_pseudo_fs() {
  local fs="$1" mnt="${2:-}"
  case "$fs" in
    tmpfs|devtmpfs|proc|sysfs|cgroup|cgroup2|securityfs|pstore|bpf|autofs|hugetlbfs|\
    mqueue|debugfs|tracefs|fusectl|configfs|binfmt_misc|efivarfs|devpts|nsfs|ramfs|\
    squashfs|iso9660|udf|rpc_pipefs|fuse.lxcfs|fuse.gvfsd-fuse|fuse.portal|fuse.snapfuse|\
    selinuxfs|overlayfs)
      return 0
      ;;
    overlay)
      # Inside containers, / is often overlay — keep it only for /
      [[ "$mnt" == "/" ]] && return 1
      return 0
      ;;
  esac
  return 1
}

is_net_fs() {
  case "$1" in
    nfs|nfs4|cifs|smb3|smbfs|fuse.sshfs|sshfs|ceph|fuse.ceph|glusterfs|fuse.glusterfs|lustre)
      return 0 ;;
  esac
  return 1
}

is_system_submount() {
  case "$1" in
    /boot|/boot/*|/efi|/efi/*|/snap|/snap/*|/run|/run/*|/dev|/dev/*|/proc|/proc/*|\
    /sys|/sys/*|/var/lib/docker/*|/var/lib/containerd/*|/var/lib/kubelet/*|\
    /var/lib/lxcfs|/var/lib/lxcfs/*|/var/lib/flatpak/*|/etc/*)
      return 0 ;;
  esac
  return 1
}

# Pure media classifier:
#   classify_media_fields KNAME TRAN ROTA MODEL VENDOR SYSPATH PCIE_SPD PCIE_W SATA_SPD RAID_LVL VIRT FSTYPE
# Outputs: "media_class|media_label|link_info"
classify_media_fields() {
  local kname="$1" tran="${2,,}" rota="${3:-}" model="$4" vendor="$5" syspath="${6,,}"
  local pcie_spd="$7" pcie_w="$8" sata_spd="$9" raid_lvl="${10}" virt="${11,,}" fstype="${12,,}"

  if [[ "$fstype" == "tmpfs" || "$fstype" == "ramfs" ]]; then
    printf 'ram|RAM Disk (%s)|\n' "$fstype"; return
  fi
  if is_net_fs "$fstype"; then
    printf 'network|Network FS (%s)|\n' "$fstype"; return
  fi

  local combined="${model,,} ${vendor,,} ${syspath}"
  local link=""

  # Format PCIe link (e.g. "16.0 GT/s PCIe" + "4" -> "PCIe 4.0 x4")
  if [[ -n "$pcie_spd" && "$pcie_spd" != "Unknown" ]]; then
    local gen=""
    case "$pcie_spd" in
      32.0*|32*) gen="PCIe 5.0" ;;
      16.0*|16*) gen="PCIe 4.0" ;;
      8.0*|8*)   gen="PCIe 3.0" ;;
      5.0*|5*)   gen="PCIe 2.0" ;;
      2.5*)      gen="PCIe 1.0" ;;
    esac
    if [[ -n "$gen" ]]; then
      link="$gen"
      [[ "$pcie_w" =~ ^[0-9]+$ && "$pcie_w" -gt 0 ]] && link+=" x${pcie_w}"
    fi
  elif [[ -n "$sata_spd" && "$sata_spd" != "<unknown>" && "$sata_spd" != "unknown" ]]; then
    link="$sata_spd"
  fi

  # Container with no block device
  if [[ -z "$kname" ]]; then
    if [[ "$virt" =~ (docker|podman|lxc|container|openvz) || "$fstype" == "overlay" ]]; then
      printf 'container|Container FS (%s)|\n' "$fstype"; return
    fi
    printf 'unknown|Unknown (%s)|\n' "${fstype:-fs}"; return
  fi

  # Hardware RAID controllers
  if [[ "$combined" =~ (megaraid|perc|avago|lsi|smart[[:space:]]*array|adaptec|logical[[:space:]]*volume|mr9[0-9]|h7[0-9]{2}) ]]; then
    printf 'raid|HW RAID%s|%s\n' "${raid_lvl:+ ($raid_lvl)}" "$link"; return
  fi

  # Virtual / Cloud block devices (do NOT trust rota=0/1 on virtual disks!)
  local mv_combined="${model,,} ${vendor,,}"
  if [[ "$kname" =~ ^(vd|xvd) || "$tran" == "virtio" || \
        "$mv_combined" =~ (qemu|virtio|vmware|virtual[[:space:]]*disk|vbox|xen|vmbus|hyper-v|amazon[[:space:]]*ebs|elastic[[:space:]]*block|google[[:space:]]*persistent|ephemeral|alicloud|cloud[[:space:]]*disk|rbd) || \
        ( -z "$tran" && "$syspath" =~ (virtio|xen|vmbus) ) ]]; then
    local vtag="VirtIO / Cloud"
    if [[ "$combined" =~ amazon|ebs ]]; then vtag="AWS EBS / Cloud"
    elif [[ "$combined" =~ google|persistent ]]; then vtag="GCE PD / Cloud"
    elif [[ "$combined" =~ vmware ]]; then vtag="VMware Virtual"
    elif [[ "$combined" =~ hyper-v|vmbus ]]; then vtag="Hyper-V Virtual"
    elif [[ "$kname" =~ ^xvd || "$combined" =~ xen ]]; then vtag="Xen Virtual"
    elif [[ "$combined" =~ qemu ]]; then vtag="VirtIO / QEMU"
    fi
    if [[ -n "$raid_lvl" ]]; then
      printf 'cloud_virt|%s %s|%s\n' "$vtag" "${raid_lvl^^}" "$link"
    else
      printf 'cloud_virt|%s|%s\n' "$vtag" "$link"
    fi
    return
  fi

  # NVMe
  if [[ "$kname" =~ ^nvme || "$tran" == "nvme" ]]; then
    if [[ -n "$raid_lvl" ]]; then
      printf 'raid_nvme|NVMe %s%s|%s\n' "${raid_lvl^^}" "${link:+ ($link)}" "$link"
    else
      printf 'nvme|NVMe%s|%s\n' "${link:+ ($link)}" "$link"
    fi
    return
  fi

  # eMMC / SD / USB
  if [[ "$kname" =~ ^mmcblk || "$tran" == "mmc" ]]; then
    printf 'emmc_usb|eMMC / SD|%s\n' "$link"; return
  fi
  if [[ "$tran" == "usb" ]]; then
    printf 'emmc_usb|USB Storage|%s\n' "$link"; return
  fi

  # Physical SATA / SAS / SCSI SSD vs HDD
  if [[ "$rota" == "0" ]]; then
    if [[ "$tran" == "sas" ]]; then
      if [[ -n "$raid_lvl" ]]; then printf 'raid_ssd|SAS SSD %s|%s\n' "${raid_lvl^^}" "$link"
      else printf 'sas_ssd|SAS SSD|%s\n' "$link"; fi
    elif [[ "$tran" == "sata" || "$tran" == "ata" ]]; then
      if [[ -n "$raid_lvl" ]]; then printf 'raid_ssd|SATA SSD %s%s|%s\n' "${raid_lvl^^}" "${link:+ ($link)}" "$link"
      else printf 'sata_ssd|SATA SSD%s|%s\n' "${link:+ ($link)}" "$link"; fi
    else
      if [[ -n "$raid_lvl" ]]; then printf 'raid_ssd|SSD %s|%s\n' "${raid_lvl^^}" "$link"
      else printf 'ssd|SSD|%s\n' "$link"; fi
    fi
    return
  fi

  if [[ "$rota" == "1" ]]; then
    local bus="HDD"
    [[ "$tran" == "sata" || "$tran" == "ata" ]] && bus="SATA HDD"
    [[ "$tran" == "sas" ]] && bus="SAS HDD"
    if [[ -n "$raid_lvl" ]]; then
      printf 'raid_hdd|%s %s|%s\n' "$bus" "${raid_lvl^^}" "$link"
    else
      printf 'hdd|%s|%s\n' "$bus" "$link"
    fi
    return
  fi

  if [[ -n "$raid_lvl" ]]; then
    printf 'raid|RAID %s|%s\n' "${raid_lvl^^}" "$link"
  else
    printf 'unknown|Block Disk|%s\n' "$link"
  fi
}

# Pure fio JSON parser (gawk + mawk compatible; handles fio 2.x _us and 3.x _ns).
# Reads fio --output-format=json from stdin.
# Outputs:
#   ok|r_mbps|r_iops|r_lat_avg|r_lat_p99|r_bytes|w_mbps|w_iops|w_lat_avg|w_lat_p99|w_bytes|s_ios|s_lat_avg|s_lat_p99
# or:
#   fail|...
parse_fio_json() {
  awk '
    function numval(line,   v) {
      v = line
      sub(/^[^:]*:[ \t]*/, "", v)
      sub(/[ \t]*,?[ \t]*$/, "", v)
      return v + 0
    }
    BEGIN {
      depth = 0; in_jobs = 0; job_seen = 0; job_done = 0
      sec = ""; subsec = ""; in_pct = 0; unit_div = 1e6
      sec_d = 0; sub_d = 0; pct_d = 0
      r_bytes = 0; r_bw_b = 0; r_bw_k = 0; r_iops = 0; r_avg = 0; r_p99 = 0
      w_bytes = 0; w_bw_b = 0; w_bw_k = 0; w_iops = 0; w_avg = 0; w_p99 = 0
      s_ios = 0; s_avg = 0; s_p99 = 0
    }
    {
      line = $0
      # Track start of jobs array and only read the first (group_reporting) job
      if (line ~ /"jobs"[ \t]*:[ \t]*\[/) { in_jobs = 1 }

      # Count opening/closing braces on this line
      opens = gsub(/\{/, "{", line)
      closes = gsub(/\}/, "}", line)

      if (in_jobs && !job_done) {
        if (job_seen == 0 && opens > 0 && depth >= 1) {
          job_seen = 1; job_d = depth + 1
        }
        if (job_seen) {
          if (sec == "" && line ~ /"read"[ \t]*:[ \t]*\{/)  { sec = "r"; sec_d = depth + 1 }
          else if (sec == "" && line ~ /"write"[ \t]*:[ \t]*\{/) { sec = "w"; sec_d = depth + 1 }
          else if (sec == "" && line ~ /"sync"[ \t]*:[ \t]*\{/)  { sec = "s"; sec_d = depth + 1 }

          if (sec != "" && subsec == "") {
            if (line ~ /"clat_ns"[ \t]*:[ \t]*\{/) { subsec = "clat"; unit_div = 1e6; sub_d = depth + 1 }
            else if (line ~ /"clat"[ \t]*:[ \t]*\{/) { subsec = "clat"; unit_div = 1e3; sub_d = depth + 1 }
            else if (line ~ /"lat_ns"[ \t]*:[ \t]*\{/) { subsec = "lat"; unit_div = 1e6; sub_d = depth + 1 }
            else if (line ~ /"lat"[ \t]*:[ \t]*\{/) { subsec = "lat"; unit_div = 1e3; sub_d = depth + 1 }
          }

          if (subsec != "" && !in_pct && line ~ /"percentile"[ \t]*:[ \t]*\{/) {
            in_pct = 1; pct_d = depth + 1
          }

          # Top-level metrics inside read / write / sync
          if (sec == "r" && subsec == "") {
            if (line ~ /"io_bytes"[ \t]*:/)      r_bytes = numval(line)
            else if (line ~ /"bw_bytes"[ \t]*:/) r_bw_b = numval(line)
            else if (line ~ /"bw"[ \t]*:/)       r_bw_k = numval(line)
            else if (line ~ /"iops"[ \t]*:/)     r_iops = numval(line)
          } else if (sec == "w" && subsec == "") {
            if (line ~ /"io_bytes"[ \t]*:/)      w_bytes = numval(line)
            else if (line ~ /"bw_bytes"[ \t]*:/) w_bw_b = numval(line)
            else if (line ~ /"bw"[ \t]*:/)       w_bw_k = numval(line)
            else if (line ~ /"iops"[ \t]*:/)     w_iops = numval(line)
          } else if (sec == "s" && subsec == "") {
            if (line ~ /"total_ios"[ \t]*:/)     s_ios = numval(line)
          }

          # fio 3.x reports fdatasync sample count under sync.lat_ns.N (total_ios may be 0)
          if (sec == "s" && subsec != "" && !in_pct && line ~ /"N"[ \t]*:/) {
            nv = numval(line)
            if (s_ios == 0 && nv > 0) s_ios = nv
          }

          # Latency mean & P99 (prefer clat for r/w, lat for sync or fallback)
          if (subsec != "" && !in_pct && line ~ /"mean"[ \t]*:/) {
            mv = numval(line) / unit_div
            if (sec == "r" && (subsec == "clat" || r_avg == 0)) r_avg = mv
            else if (sec == "w" && (subsec == "clat" || w_avg == 0)) w_avg = mv
            else if (sec == "s") s_avg = mv
          }
          if (in_pct && line ~ /"99\.000000"[ \t]*:/) {
            pv = numval(line) / unit_div
            if (sec == "r" && (subsec == "clat" || r_p99 == 0)) r_p99 = pv
            else if (sec == "w" && (subsec == "clat" || w_p99 == 0)) w_p99 = pv
            else if (sec == "s") s_p99 = pv
          }
        }
      }

      depth = depth + opens - closes
      if (in_pct && depth < pct_d)   { in_pct = 0; pct_d = 0 }
      if (subsec != "" && depth < sub_d) { subsec = ""; sub_d = 0 }
      if (sec != "" && depth < sec_d)    { sec = ""; sec_d = 0 }
      if (job_seen && depth < job_d)     { job_done = 1 }
    }
    END {
      if (!job_seen) { print "fail|0|0|0|0|0|0|0|0|0|0|0|0|0"; exit }
      r_mb = (r_bw_b > 0) ? (r_bw_b / 1e6) : (r_bw_k * 1024 / 1e6)
      w_mb = (w_bw_b > 0) ? (w_bw_b / 1e6) : (w_bw_k * 1024 / 1e6)
      printf "ok|%.2f|%.1f|%.3f|%.3f|%.0f|%.2f|%.1f|%.3f|%.3f|%.0f|%.0f|%.3f|%.3f\n", \
        r_mb, r_iops, r_avg, r_p99, r_bytes, \
        w_mb, w_iops, w_avg, w_p99, w_bytes, \
        s_ios, s_avg, s_p99
    }
  '
}

# Pure fio bw log parser for sustained write stability.
# Input: lines of "msec, bw_kbs, dir, bsize[, offset]"
# Output: "ok|start_mbps|tail_mbps|min_mbps|drop_pct|cv_pct"
parse_fio_bw_log() {
  awk -F',' '
    NF >= 2 {
      v = $2 + 0
      if (v > 0) {
        n++
        mb[n] = v * 1024 / 1e6
        sum += mb[n]
        if (n == 1 || mb[n] < mn) mn = mb[n]
      }
    }
    END {
      if (n < 2) { print "fail|0|0|0|0|0"; exit }
      # Start: average of first 2 samples (or 1 if n < 4)
      k1 = (n >= 4) ? 2 : 1
      s1 = 0; for (i = 1; i <= k1; i++) s1 += mb[i]
      start = s1 / k1
      # Tail: average of last 3 samples (or last half if n < 6)
      k2 = (n >= 6) ? 3 : int(n / 2)
      if (k2 < 1) k2 = 1
      s2 = 0; for (i = n - k2 + 1; i <= n; i++) s2 += mb[i]
      tail = s2 / k2
      drop = (start > 0) ? ((start - tail) * 100 / start) : 0
      if (drop < 0) drop = 0
      mean = sum / n
      sq = 0; for (i = 1; i <= n; i++) sq += (mb[i] - mean) * (mb[i] - mean)
      cv = (mean > 0) ? (sqrt(sq / n) * 100 / mean) : 0
      printf "ok|%.1f|%.1f|%.1f|%.1f|%.1f\n", start, tail, mn, drop, cv
    }
  '
}

# Pure dd stderr parser (GNU coreutils & BusyBox, LC_ALL=C).
# Output: "ok|mbps|bytes|secs" or "fail|0|0|0"
parse_dd_output() {
  awk '
    /bytes/ && /copied/ {
      bytes = $1 + 0
      # Find time before " s," or " seconds,"
      secs = 0
      for (i = 2; i <= NF; i++) {
        tok = $i; gsub(/,/, "", tok)
        if (tok == "s" || tok == "seconds" || tok == "second") {
          secs = $(i - 1) + 0
          break
        }
      }
      if (bytes > 0 && secs > 0) {
        mbps = (bytes / secs) / 1e6
        printf "ok|%.2f|%.0f|%.4f\n", mbps, bytes, secs
        ok = 1; exit
      }
      # Fallback: parse speed token like "435 MB/s" or "414.7MB/s"
      for (i = NF; i >= 2; i--) {
        if ($i ~ /\/s$/) {
          u = $i; val = 0
          if (u ~ /^[0-9]/) {
            val = u + 0
            sub(/^[0-9.]+/, "", u)
          } else {
            val = $(i - 1) + 0
          }
          if (u == "GB/s")       mbps = val * 1000
          else if (u == "GiB/s") mbps = val * 1073.741824
          else if (u == "MB/s")  mbps = val
          else if (u == "MiB/s") mbps = val * 1.048576
          else if (u == "kB/s")  mbps = val / 1000
          else if (u == "KiB/s") mbps = val / 976.5625
          else if (u == "B/s")   mbps = val / 1e6
          else mbps = 0
          if (mbps > 0) {
            printf "ok|%.2f|%.0f|%.4f\n", mbps, bytes, (bytes > 0 ? bytes / (mbps * 1e6) : 0)
            ok = 1; exit
          }
        }
      }
    }
    END { if (!ok) print "fail|0|0|0" }
  '
}

# Pure grading, in-class verdict, anomaly & workload suitability evaluator.
# Args (15):
#   media_class engine direct_io size_bytes seq_r seq_w
#   r4q1_lat_r r4q1_p99_r r4q32_ri r4q32_wi
#   mix_tot sync_iops sync_p99 sus_drop low_space
# Output:
#   grade|estimated|class_verdict|inferred_tier|warnings_csv|db|os|web|media|cold
evaluate_disk_metrics() {
  awk \
    -v media="$1" -v engine="$2" -v direct="${3:-1}" -v size_b="${4:-0}" \
    -v seq_r="${5:-0}" -v seq_w="${6:-0}" \
    -v q1_lat="${7:-0}" -v q1_p99="${8:-0}" \
    -v q32_ri="${9:-0}" -v q32_wi="${10:-0}" \
    -v mix_tot="${11:-0}" -v sync_i="${12:-0}" -v sync_p99="${13:-0}" \
    -v sus_drop="${14:--1}" -v low_sp="${15:-0}" '
    function addw(code) {
      if (warns == "") warns = code
      else warns = warns "," code
    }
    BEGIN {
      warns = ""
      est = (engine == "dd") ? 1 : 0
      # Effective mixed IOPS if quick mode skipped randrw
      mix_eff = mix_tot
      if (mix_eff <= 0 && engine == "fio") {
        mn = (q32_ri < q32_wi) ? q32_ri : q32_wi
        mix_eff = mn * 1.15
      }

      # ---- 1. Absolute performance grade (S/A/B/C/D/E) ----
      if (engine == "fio") {
        if (seq_r >= 2800 && seq_w >= 1800 && q32_ri >= 120000 && q32_wi >= 60000 && (q1_lat <= 0.15 || q1_lat == 0) && sync_i >= 3000) {
          grade = "S"
        } else if (seq_r >= 1200 && seq_w >= 800 && q32_ri >= 40000 && q32_wi >= 25000 && (q1_lat <= 0.35 || q1_lat == 0) && (sync_i >= 250 || sync_i == 0)) {
          grade = "A"
        } else if (seq_r >= 320 && seq_w >= 200 && q32_ri >= 10000 && q32_wi >= 6000 && (q1_lat <= 0.85 || q1_lat == 0)) {
          grade = "B"
        } else if (seq_r >= 120 && seq_w >= 80 && q32_ri >= 1500 && (q1_lat <= 3.5 || q1_lat == 0)) {
          grade = "C"
        } else if (seq_r >= 50 && seq_w >= 40 && q32_ri >= 80 && (q1_lat <= 28.0 || q1_lat == 0)) {
          grade = "D"
        } else {
          grade = "E"
        }
        # Severe tail latency penalty
        if (q1_p99 > 200 && grade != "E") grade = "E"
      } else {
        # dd fallback estimation from sequential + sync write
        if (seq_r >= 2800 && seq_w >= 1800 && sync_i >= 2000)      grade = "S"
        else if (seq_r >= 1200 && seq_w >= 800 && sync_i >= 400)   grade = "A"
        else if (seq_r >= 320 && seq_w >= 200 && sync_i >= 150)    grade = "B"
        else if (seq_r >= 120 && seq_w >= 80 && sync_i >= 60)      grade = "C"
        else if (seq_r >= 50 && seq_w >= 40)                       grade = "D"
        else                                                       grade = "E"
      }

      # ---- 2. Inferred real-world equivalent tier ----
      if (grade == "S")      inferred = "enterprise_nvme"
      else if (grade == "A") inferred = "nvme"
      else if (grade == "B") inferred = "sata_ssd"
      else if (grade == "C") inferred = "entry_ssd"
      else if (grade == "D") inferred = "hdd"
      else                   inferred = "degraded"

      # ---- 3. In-class verdict (excellent | good | normal | below_par | poor) ----
      large_vol = (size_b >= 1649267441664) ? 1 : 0   # >= 1.5 TiB
      if (media == "nvme" || media == "raid_nvme") {
        if (grade == "S")      cv = "excellent"
        else if (grade == "A") cv = "good"
        else if (grade == "B") cv = "below_par"
        else                   cv = "poor"
      } else if (media == "sata_ssd" || media == "sas_ssd" || media == "ssd" || media == "raid_ssd") {
        if (grade == "S" || grade == "A") cv = "excellent"
        else if (grade == "B") cv = (seq_r >= 420 && (engine == "dd" || q32_ri >= 25000)) ? "good" : "normal"
        else if (grade == "C") cv = "below_par"
        else                   cv = "poor"
      } else if (media == "hdd" || media == "raid_hdd") {
        if (grade == "S" || grade == "A" || grade == "B" || grade == "C") cv = "excellent"
        else if (grade == "D") {
          if (seq_r >= 170 && seq_w >= 140 && (q1_lat <= 14 || q1_lat == 0)) cv = "good"
          else if (seq_r >= 90 && seq_w >= 70)                               cv = "normal"
          else                                                               cv = "below_par"
        } else {
          cv = "poor"
        }
      } else {
        # cloud_virt / raid / container / emmc_usb / unknown
        if (grade == "S")      cv = "excellent"
        else if (grade == "A") cv = "good"
        else if (grade == "B") cv = "normal"
        else if (grade == "C") cv = "below_par"
        else if (grade == "D" && large_vol && seq_r >= 130 && seq_w >= 100) cv = "normal"
        else                   cv = "poor"
      }

      # ---- 4. Diagnostic anomaly warnings ----
      if (direct == 0) addw("buffered_io")
      if (low_sp == 1) addw("low_space")
      if (engine == "dd") addw("dd_fallback")
      if (engine == "fio" && q32_wi >= 15000 && sync_i > 0 && sync_i < 600) addw("low_sync_plp")
      if (engine == "fio" && seq_r >= 300 && q32_ri > 0 && q32_ri <= 6500 && (q1_lat > 0 && q1_lat <= 2.0)) addw("iops_capped")
      if (sus_drop >= 45) addw("sustained_drop")
      if (engine == "fio" && q1_lat > 0 && q1_p99 > 15 && q1_p99 > q1_lat * 10) addw("high_tail_lat")
      if (grade == "E") addw("severe_poor")

      # ---- 5. Workload suitability (rec | ok | no) ----
      if (engine == "fio") {
        # Database / OLTP / etcd
        if (mix_eff >= 15000 && sync_i >= 1000 && (sync_p99 <= 2.5 || sync_p99 == 0)) db = "rec"
        else if (mix_eff >= 3000 && sync_i >= 250 && (sync_p99 <= 15 || sync_p99 == 0)) db = "ok"
        else db = "no"

        # OS / Docker / VM / Compile
        if (q1_lat > 0 && q1_lat <= 0.7 && q32_ri >= 10000 && seq_r >= 250) os = "rec"
        else if (q1_lat > 0 && q1_lat <= 3.0 && q32_ri >= 1500 && seq_r >= 100) os = "ok"
        else os = "no"

        # General Web / Light Apps
        if (q1_lat > 0 && q1_lat <= 2.5 && seq_r >= 150 && seq_w >= 100) web = "rec"
        else if (q1_lat > 0 && q1_lat <= 10.0 && seq_r >= 80 && seq_w >= 50) web = "ok"
        else web = "no"
      } else {
        # Conservative dd suitability
        if (grade == "S" || grade == "A") { db = "ok"; os = "rec"; web = "rec" }
        else if (grade == "B")            { db = "ok"; os = "rec"; web = "rec" }
        else if (grade == "C")            { db = "no"; os = "ok";  web = "ok" }
        else                              { db = "no"; os = "no";  web = (seq_r >= 80 ? "ok" : "no") }
      }

      # Large files / Media / Backup
      if (seq_r >= 220 && seq_w >= 160 && sus_drop < 60) media_s = "rec"
      else if (seq_r >= 90 && seq_w >= 70)               media_s = "ok"
      else                                               media_s = "no"

      # PT/BT Seeding / Archive / Cold Storage
      if (seq_r >= 80 && seq_w >= 60)      cold = "rec"
      else if (seq_r >= 30 && seq_w >= 15) cold = "ok"
      else                                 cold = "no"

      printf "%s|%d|%s|%s|%s|%s|%s|%s|%s|%s\n", \
        grade, est, cv, inferred, warns, db, os, web, media_s, cold
    }
  '
}

# ---------- storage topology discovery ----------

# Resolve a /dev/... source to backing physical disk(s) & RAID level.
# Sets BACK_DISKS (comma-separated kname) and BACK_RAID (e.g. "raid1" or "").
resolve_source_topology() {
  local src="$1" fstype="$2"
  BACK_DISKS=""; BACK_RAID=""
  [[ "$src" == /dev/* ]] || return 0

  local real_src
  real_src="$(readlink -f "$src" 2>/dev/null || echo "$src")"

  if command -v lsblk >/dev/null 2>&1; then
    local line nm tp
    local -A seen_d=()
    while IFS=' ' read -r nm tp; do
      [[ -z "$nm" ]] && continue
      case "$tp" in
        raid*) [[ -z "$BACK_RAID" ]] && BACK_RAID="$tp" ;;
        disk)
          if [[ -z "${seen_d[$nm]+_}" ]]; then
            seen_d[$nm]=1
            BACK_DISKS+="${BACK_DISKS:+,}$nm"
          fi
          ;;
      esac
    done < <(lsblk -nsro NAME,TYPE "$real_src" 2>/dev/null || true)
  fi

  # Fallback without lsblk or when lsblk returned nothing
  if [[ -z "$BACK_DISKS" ]]; then
    local base="${real_src#/dev/}"
    if [[ -d "/sys/block/$base/slaves" ]]; then
      local s
      for s in "/sys/block/$base/slaves"/*; do
        [[ -e "$s" ]] || continue
        local sn
        sn="$(basename "$s")"
        sn="$(strip_part_suffix "$sn")"
        BACK_DISKS+="${BACK_DISKS:+,}$sn"
      done
    else
      BACK_DISKS="$(strip_part_suffix "$base")"
    fi
  fi
}

strip_part_suffix() {
  local d="$1"
  if [[ "$d" =~ ^(nvme[0-9]+n[0-9]+)p[0-9]+$ ]]; then printf '%s' "${BASH_REMATCH[1]}"
  elif [[ "$d" =~ ^(mmcblk[0-9]+)p[0-9]+$ ]]; then printf '%s' "${BASH_REMATCH[1]}"
  elif [[ "$d" =~ ^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+)[0-9]+$ ]]; then printf '%s' "${BASH_REMATCH[1]}"
  else printf '%s' "$d"; fi
}

# Read sysfs/lsblk details for a physical disk kname (e.g. sda, nvme0n1).
# Sets D_MEDIA D_LABEL D_MODEL D_LINK.
inspect_physical_disk() {
  local kname="$1" raid_lvl="$2" fstype="$3"
  local tran="" rota="" model="" vendor="" syspath="" pcie_spd="" pcie_w="" sata_spd=""

  if [[ -n "$kname" ]]; then
    if command -v lsblk >/dev/null 2>&1; then
      local kv
      kv="$(lsblk -dnPo TRAN,ROTA,MODEL,VENDOR "/dev/$kname" 2>/dev/null | head -n 1 || true)"
      if [[ -n "$kv" ]]; then
        tran="$(kv_extract "$kv" TRAN)"
        rota="$(kv_extract "$kv" ROTA)"
        model="$(kv_extract "$kv" MODEL)"
        vendor="$(kv_extract "$kv" VENDOR)"
      fi
    fi
    [[ -z "$rota" && -r "/sys/block/$kname/queue/rotational" ]] && rota="$(cat "/sys/block/$kname/queue/rotational" 2>/dev/null || true)"
    [[ -z "$model" && -r "/sys/block/$kname/device/model" ]] && model="$(cat "/sys/block/$kname/device/model" 2>/dev/null || true)"
    [[ -z "$vendor" && -r "/sys/block/$kname/device/vendor" ]] && vendor="$(cat "/sys/block/$kname/device/vendor" 2>/dev/null || true)"
    syspath="$(readlink -f "/sys/block/$kname" 2>/dev/null || true)"

    # NVMe PCIe link speed/width
    if [[ "$kname" =~ ^(nvme[0-9]+)n[0-9]+$ ]]; then
      local ctrl="${BASH_REMATCH[1]}"
      [[ -r "/sys/class/nvme/$ctrl/device/current_link_speed" ]] && pcie_spd="$(cat "/sys/class/nvme/$ctrl/device/current_link_speed" 2>/dev/null || true)"
      [[ -r "/sys/class/nvme/$ctrl/device/current_link_width" ]] && pcie_w="$(cat "/sys/class/nvme/$ctrl/device/current_link_width" 2>/dev/null || true)"
    fi

    # SATA link speed (match this disk's specific ata* parent in syspath)
    if [[ "$syspath" =~ /(ata[0-9]+)/ ]]; then
      local ata="${BASH_REMATCH[1]}"
      local lnk
      for lnk in /sys/devices/*/*/"$ata"/link*/ata_link/link*/sata_spd /sys/class/ata_link/link*/sata_spd; do
        if [[ -r "$lnk" ]]; then
          local lp
          lp="$(readlink -f "$lnk" 2>/dev/null || true)"
          if [[ "$lp" == *"/$ata/"* ]]; then
            sata_spd="$(cat "$lnk" 2>/dev/null || true)"
            break
          fi
        fi
      done
    fi
  fi

  # Trim whitespace on model/vendor
  model="$(printf '%s' "$model" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//;s/  */ /g')"
  vendor="$(printf '%s' "$vendor" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//;s/  */ /g')"

  local res
  res="$(classify_media_fields "$kname" "$tran" "$rota" "$model" "$vendor" "$syspath" "$pcie_spd" "$pcie_w" "$sata_spd" "$raid_lvl" "$HOST_VIRT" "$fstype")"
  IFS='|' read -r D_MEDIA D_LABEL D_LINK <<<"$res"
  D_MODEL="$model"
  if [[ -z "$D_MODEL" && -n "$vendor" ]]; then D_MODEL="$vendor"; fi
}

# Extract KEY="VAL" from lsblk -P line (no eval — safe against weird models).
kv_extract() {
  awk -v key="$2" 'BEGIN{
    s = ARGV[1]; ARGV[1] = ""
    pat = key "=\""
    idx = index(s, pat)
    if (idx == 0) exit
    rest = substr(s, idx + length(pat))
    out = ""
    for (i = 1; i <= length(rest); i++) {
      c = substr(rest, i, 1)
      if (c == "\\" && i < length(rest)) { out = out substr(rest, i + 1, 1); i++ }
      else if (c == "\"") break
      else out = out c
    }
    print out
  }' "$1"
}

# Find a writable base directory on the same filesystem as TARGET_DIR.
# Sets WRITABLE_OK (1/0) and WRITABLE_DIR.
find_writable_dir() {
  local dir="$1"
  WRITABLE_OK=0; WRITABLE_DIR=""
  if [[ -n "${DISK_WORKDIR:-}" && -d "${DISK_WORKDIR}" && -w "${DISK_WORKDIR}" ]]; then
    WRITABLE_OK=1; WRITABLE_DIR="${DISK_WORKDIR}"
    return 0
  fi
  if [[ -d "$dir" && -w "$dir" ]]; then
    local probe="$dir/.catbash-disk-probe.$$"
    if : >"$probe" 2>/dev/null; then
      rm -f "$probe" 2>/dev/null || true
      WRITABLE_OK=1; WRITABLE_DIR="$dir"
      return 0
    fi
  fi
  # Non-root fallback for /: try /var/tmp or $HOME if on the SAME device ID
  local target_dev cand cand_dev
  target_dev="$(stat -c '%d' "$dir" 2>/dev/null || echo "")"
  [[ -n "$target_dev" ]] || return 1
  for cand in /var/tmp "${HOME:-}" /tmp; do
    [[ -n "$cand" && -d "$cand" && -w "$cand" ]] || continue
    cand_dev="$(stat -c '%d' "$cand" 2>/dev/null || echo "")"
    if [[ "$cand_dev" == "$target_dev" ]]; then
      local probe="$cand/.catbash-disk-probe.$$"
      if : >"$probe" 2>/dev/null; then
        rm -f "$probe" 2>/dev/null || true
        WRITABLE_OK=1; WRITABLE_DIR="$cand"
        return 0
      fi
    fi
  done
  return 1
}

df_sizes_bytes() { # dir -> "size_bytes avail_bytes fstype"
  df -PTk "$1" 2>/dev/null | awk 'NR==2 { printf "%.0f %.0f %s\n", $3 * 1024, $5 * 1024, $2 }'
}

# Register a custom --path target
discover_custom_paths() {
  local p
  for p in "${CUSTOM_PATHS[@]}"; do
    if [[ ! -d "$p" ]]; then
      warn "$(T "Path does not exist or is not a directory: ${p}" "路径不存在或不是目录：${p}")"
      continue
    fi
    local rp src fstype size_b avail_b
    rp="$(cd "$p" 2>/dev/null && pwd -P || echo "$p")"
    if command -v findmnt >/dev/null 2>&1; then
      read -r src fstype < <(findmnt -rn -T "$rp" -o SOURCE,FSTYPE 2>/dev/null | head -n 1 || true)
    fi
    read -r size_b avail_b df_fs < <(df_sizes_bytes "$rp")
    [[ -z "${fstype:-}" ]] && fstype="${df_fs:-unknown}"
    [[ -z "${src:-}" ]] && src="$(df -Pk "$rp" 2>/dev/null | awk 'NR==2{print $1}')"

    resolve_source_topology "$src" "$fstype"
    local first_disk="${BACK_DISKS%%,*}"
    inspect_physical_disk "$first_disk" "$BACK_RAID" "$fstype"
    find_writable_dir "$rp"

    local role="custom"
    [[ "$rp" == "/" ]] && role="sys"
    T_ROLE+=("$role")
    T_MOUNT+=("$rp")
    T_WORKDIR+=("${WRITABLE_DIR:-$rp}")
    T_SRC+=("${src:-unknown}")
    T_BACKING+=("${BACK_DISKS:-}")
    T_FSTYPE+=("${fstype:-unknown}")
    T_SIZE_B+=("${size_b:-0}")
    T_AVAIL_B+=("${avail_b:-0}")
    T_MEDIA+=("$D_MEDIA")
    T_MEDIA_LABEL+=("$D_LABEL")
    T_MODEL+=("$D_MODEL")
    T_LINK+=("$D_LINK")
    T_RAID+=("$BACK_RAID")
    T_WRITABLE+=("$WRITABLE_OK")
    T_NOTE+=("$( ((WRITABLE_OK)) && echo "" || T "no write permission" "无写权限" )")
  done
}

# Auto-discover system disk (/), mounted data disks, and unmounted raw disks.
discover_storage() {
  if ((${#CUSTOM_PATHS[@]} > 0)); then
    discover_custom_paths
    return 0
  fi

  local -A seen_backing=()
  local -A seen_devid=()
  local -A used_disks=()

  # Build mount list: target \t source \t fstype \t options
  # Ensure "/" is processed first so root's backing disk is registered first.
  local mounts_raw=""
  if command -v findmnt >/dev/null 2>&1; then
    mounts_raw="$(findmnt -rn -o TARGET,SOURCE,FSTYPE,OPTIONS 2>/dev/null || true)"
  else
    mounts_raw="$(awk '{print $2, $1, $3, $4}' /proc/mounts 2>/dev/null || true)"
  fi

  # Sort so "/" comes first, then shorter mount paths first
  local sorted_mounts
  sorted_mounts="$(printf '%s\n' "$mounts_raw" | awk '
    NF >= 3 {
      pri = ($1 == "/") ? 0 : length($1)
      printf "%04d\t%s\t%s\t%s\t%s\n", pri, $1, $2, $3, $4
    }
  ' | sort -n | cut -f2-)"

  local mnt src fstype opts
  while IFS=$'\t' read -r mnt src fstype opts; do
    [[ -n "$mnt" && -n "$fstype" ]] || continue
    # Skip pseudo filesystems
    if is_pseudo_fs "$fstype" "$mnt"; then continue; fi
    # Record network mounts as skipped informational entries
    if is_net_fs "$fstype"; then
      local nsz
      read -r nsz _ _ < <(df_sizes_bytes "$mnt")
      S_ROLE+=("net")
      S_DEV+=("$src")
      S_MOUNT+=("$mnt")
      S_FSTYPE+=("$fstype")
      S_SIZE_B+=("${nsz:-0}")
      S_MEDIA_LABEL+=("Network FS ($fstype)")
      S_MODEL+=("")
      S_HINT+=("")
      continue
    fi
    # Skip system submounts (unless /)
    if [[ "$mnt" != "/" ]] && is_system_submount "$mnt"; then continue; fi
    # Skip read-only mounts
    if [[ ",$opts," == *",ro,"* ]]; then continue; fi

    local devid
    devid="$(stat -c '%d' "$mnt" 2>/dev/null || echo "")"
    if [[ -n "$devid" && -n "${seen_devid[$devid]+_}" ]]; then
      continue
    fi

    local size_b avail_b _fs
    read -r size_b avail_b _fs < <(df_sizes_bytes "$mnt")
    [[ -z "${size_b:-}" || "$size_b" -eq 0 ]] && continue

    resolve_source_topology "$src" "$fstype"
    local backing_key="${BACK_DISKS:-$src}"
    local d
    if [[ -n "$BACK_DISKS" ]]; then
      IFS=',' read -ra _bds <<<"$BACK_DISKS"
      for d in "${_bds[@]}"; do used_disks[$d]=1; done
    fi

    if [[ "$mnt" != "/" ]]; then
      # Same physical disk as "/" or an already-registered mount?
      if [[ -n "$backing_key" && -n "${seen_backing[$backing_key]+_}" ]]; then
        local first_d="${BACK_DISKS%%,*}"
        inspect_physical_disk "$first_d" "$BACK_RAID" "$fstype"
        S_ROLE+=("shared")
        S_DEV+=("$src")
        S_MOUNT+=("$mnt")
        S_FSTYPE+=("$fstype")
        S_SIZE_B+=("${size_b:-0}")
        S_MEDIA_LABEL+=("$D_LABEL")
        S_MODEL+=("$D_MODEL")
        S_HINT+=("${seen_backing[$backing_key]}")
        [[ -n "$devid" ]] && seen_devid[$devid]=1
        continue
      fi
    fi

    [[ -n "$devid" ]] && seen_devid[$devid]=1
    [[ -n "$backing_key" ]] && seen_backing[$backing_key]="$mnt"

    local first_disk="${BACK_DISKS%%,*}"
    inspect_physical_disk "$first_disk" "$BACK_RAID" "$fstype"
    find_writable_dir "$mnt"

    local role="data"
    [[ "$mnt" == "/" ]] && role="sys"

    T_ROLE+=("$role")
    T_MOUNT+=("$mnt")
    T_WORKDIR+=("${WRITABLE_DIR:-$mnt}")
    T_SRC+=("$src")
    T_BACKING+=("$BACK_DISKS")
    T_FSTYPE+=("$fstype")
    T_SIZE_B+=("${size_b:-0}")
    T_AVAIL_B+=("${avail_b:-0}")
    T_MEDIA+=("$D_MEDIA")
    T_MEDIA_LABEL+=("$D_LABEL")
    T_MODEL+=("$D_MODEL")
    T_LINK+=("$D_LINK")
    T_RAID+=("$BACK_RAID")
    T_WRITABLE+=("$WRITABLE_OK")
    T_NOTE+=("$( ((WRITABLE_OK)) && echo "" || T "no write permission" "无写权限" )")
  done <<<"$sorted_mounts"

  # Mark swap-backing disks as used too
  if [[ -r /proc/swaps ]]; then
    local swdev
    while read -r swdev _; do
      [[ "$swdev" == /dev/* ]] || continue
      resolve_source_topology "$swdev" "swap"
      if [[ -n "$BACK_DISKS" ]]; then
        local sd
        IFS=',' read -ra _sds <<<"$BACK_DISKS"
        for sd in "${_sds[@]}"; do used_disks[$sd]=1; done
      fi
    done </proc/swaps
  fi

  # Discover unmounted raw block disks (safe read-only inspection!)
  if command -v lsblk >/dev/null 2>&1; then
    local lsblk_all
    lsblk_all="$(lsblk -Pb -o NAME,KNAME,PKNAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,TRAN,ROTA,MODEL,VENDOR 2>/dev/null || true)"

    # Map parent disk -> child info & mounted flag
    local -A disk_mounted=()
    local -A disk_child_fs=()
    local -A disk_child_dev=()
    local line
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      local nm pk tp fs mp
      nm="$(kv_extract "$line" NAME)"
      pk="$(kv_extract "$line" PKNAME)"
      tp="$(kv_extract "$line" TYPE)"
      fs="$(kv_extract "$line" FSTYPE)"
      mp="$(kv_extract "$line" MOUNTPOINT)"
      if [[ -n "$pk" ]]; then
        local root_pk="$pk"
        # Simple 1-level parent tracking covers disk -> part -> mount
        [[ -n "$mp" || "$fs" == "swap" || "$fs" == "linux_raid_member" || "$fs" == "LVM2_member" ]] && disk_mounted[$root_pk]=1
        if [[ -n "$fs" && "$fs" != "swap" && -z "${disk_child_fs[$root_pk]+_}" ]]; then
          disk_child_fs[$root_pk]="${nm}: ${fs}"
          disk_child_dev[$root_pk]="/dev/${nm}"
        fi
      fi
    done <<<"$lsblk_all"

    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      local nm tp sz fs mp
      nm="$(kv_extract "$line" NAME)"
      tp="$(kv_extract "$line" TYPE)"
      sz="$(kv_extract "$line" SIZE)"
      fs="$(kv_extract "$line" FSTYPE)"
      mp="$(kv_extract "$line" MOUNTPOINT)"
      [[ "$tp" == "disk" ]] || continue
      # Ignore virtual pseudo block devices & ROMs
      case "$nm" in loop*|ram*|zram*|sr*|fd*|nbd*|dm-*|md*) continue ;; esac
      # Ignore cloud-init / ISO drives & tiny < 64 MiB config disks
      case "${fs,,}" in iso9660|udf|squashfs) continue ;; esac
      [[ "$sz" =~ ^[0-9]+$ ]] || sz=0
      ((sz < 67108864)) && continue
      # Already backing a mount / swap / RAID / LVM?
      [[ -n "$mp" ]] && continue
      [[ -n "${used_disks[$nm]+_}" ]] && continue
      [[ -n "${disk_mounted[$nm]+_}" ]] && continue

      inspect_physical_disk "$nm" "" "${fs:-}"
      local fs_desc="unformatted"
      local hint_dev="/dev/$nm"
      if [[ -n "$fs" ]]; then
        fs_desc="$fs"
      elif [[ -n "${disk_child_fs[$nm]+_}" ]]; then
        fs_desc="${disk_child_fs[$nm]}"
        hint_dev="${disk_child_dev[$nm]}"
      fi

      S_ROLE+=("raw")
      S_DEV+=("/dev/$nm")
      S_MOUNT+=("-")
      S_FSTYPE+=("$fs_desc")
      S_SIZE_B+=("$sz")
      S_MEDIA_LABEL+=("$D_LABEL")
      S_MODEL+=("$D_MODEL")
      S_HINT+=("$hint_dev")
    done <<<"$lsblk_all"
  fi
}

# ---------- target selection (interactive when >=2 disks) ----------
select_targets() {
  SELECTED_IDX=()
  local i
  for ((i = 0; i < ${#T_MOUNT[@]}; i++)); do
    if $SYS_ONLY && [[ "${T_ROLE[i]}" != "sys" ]]; then continue; fi
    if $DATA_ONLY && [[ "${T_ROLE[i]}" != "data" ]]; then continue; fi
    if ((T_WRITABLE[i] == 0)); then
      warn "$(T "Skipping ${T_MOUNT[i]}: ${T_NOTE[i]} (re-run with sudo or --path)" "跳过 ${T_MOUNT[i]}：${T_NOTE[i]}（请用 sudo 或 --path 指定可写目录）")"
      continue
    fi
    SELECTED_IDX+=("$i")
  done

  if ((${#SELECTED_IDX[@]} == 0)); then
    err "$(T "No writable target disk found to benchmark." "未找到可写入的测试目标磁盘。")"
    return 1
  fi

  # Interactive disk picker when >=2 disks and no explicit auto/filter flag
  if ((${#SELECTED_IDX[@]} >= 2)) && ! $AUTO_YES && ! $ALL_DISKS && ! $JSON_MODE && \
     ! $SYS_ONLY && ! $DATA_ONLY && ((${#CUSTOM_PATHS[@]} == 0)) && have_tty; then
    log ""
    log "  ${BOLD}$(T "Multiple disks detected — choose which to benchmark:" "检测到多块已挂载磁盘，请选择要测试的目标：")${NC}"
    local n=0 idx rtag avail_h size_h
    for idx in "${SELECTED_IDX[@]}"; do
      n=$((n + 1))
      rtag="$(role_text "${T_ROLE[idx]}")"
      avail_h="$(human_bytes "${T_AVAIL_B[idx]}")"
      size_h="$(human_bytes "${T_SIZE_B[idx]}")"
      printf '  %s%d%s  %s  %s  %s  %s%s / %s · %s%s\n' \
        "${C_ACC}${BOLD}" "$n" "$NC" \
        "$(lcell 8 "$rtag" "$BOLD")" \
        "$(lcell 14 "${T_MOUNT[idx]}" "$C_ACC")" \
        "$(lcell 18 "${T_MEDIA_LABEL[idx]}")" \
        "$DIM" "$avail_h" "$size_h" "${T_FSTYPE[idx]}" "$NC"
    done
    printf '  %s%s%s  %s\n' "${C_ACC}${BOLD}" "a" "$NC" "$(T "All mounted disks (default)" "测试以上全部磁盘（默认）")"
    printf '  %s%s%s  %s\n' "${C_ACC}${BOLD}" "0" "$NC" "$(T "Exit" "退出")"
    log ""

    local prompt
    prompt="$(T "  Select [1-${n}, e.g. 1,2 or a=all, 0=exit] (default a): " "  请选择 [1-${n}，支持如 1,2，a=全部，0=退出]（默认 a）: ")"
    if ! read_tty "$prompt"; then
      log ""
      return 2
    fi
    local ans="${REPLY_TEXT//[[:space:]]/ }"
    ans="${ans,,}"
    ans="$(printf '%s' "$ans" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"

    if [[ -z "$ans" || "$ans" == "a" || "$ans" == "all" ]]; then
      return 0
    fi
    if [[ "$ans" == "0" || "$ans" == "q" || "$ans" == "quit" || "$ans" == "exit" ]]; then
      return 2
    fi

    # Parse comma/space separated indices
    local -a picked=()
    local -A seen_pick=()
    local tok
    ans="${ans//,/ }"
    for tok in $ans; do
      if [[ "$tok" =~ ^[0-9]+$ ]] && ((tok >= 1 && tok <= ${#SELECTED_IDX[@]})); then
        if [[ -z "${seen_pick[$tok]+_}" ]]; then
          seen_pick[$tok]=1
          picked+=("${SELECTED_IDX[$((tok - 1))]}")
        fi
      else
        err "$(T "Invalid selection: $tok" "无效选择：$tok")"
        return 1
      fi
    done
    if ((${#picked[@]} == 0)); then
      err "$(T "No disks selected." "未选择任何磁盘。")"
      return 1
    fi
    SELECTED_IDX=("${picked[@]}")
  fi
  return 0
}

# ---------- benchmark execution ----------

calc_test_size_mb() { # avail_bytes media_class -> sets TEST_MB LOW_SPACE_FLAG
  local avail_b="$1" media="$2"
  local avail_mb=$((avail_b / 1048576))
  LOW_SPACE_FLAG=0

  if ((avail_mb < 350)); then
    TEST_MB=0
    return 1
  fi

  local want=512
  case "$PROFILE" in
    quick)
      want=256
      [[ "$media" == "hdd" || "$media" == "emmc_usb" ]] && want=128
      ;;
    standard)
      want=512
      [[ "$media" == "hdd" || "$media" == "emmc_usb" ]] && want=256
      ;;
    full)
      want=2048
      [[ "$media" == "hdd" ]] && want=1024
      [[ "$media" == "emmc_usb" ]] && want=512
      ;;
  esac
  ((SIZE_OVERRIDE_MB > 0)) && want=$SIZE_OVERRIDE_MB

  # Safety margin: keep max(512 MiB, 15% of avail) untouched
  local keep_a=512
  local keep_b=$((avail_mb * 15 / 100))
  local keep=$((keep_a > keep_b ? keep_a : keep_b))
  local safe=$((avail_mb - keep))
  # For tiny disks (350..600 MiB), allow up to 60% of avail
  if ((safe < 64)); then
    safe=$((avail_mb * 60 / 100))
  fi

  if ((want > safe)); then
    want=$safe
    ((want < 64)) && want=64
    LOW_SPACE_FLAG=1
  fi
  TEST_MB=$want
  return 0
}

subtest_time() {
  if ((TIME_OVERRIDE_SEC > 0)); then
    printf '%d' "$TIME_OVERRIDE_SEC"; return
  fi
  case "$PROFILE" in
    quick)    printf '4' ;;
    standard) printf '6' ;;
    full)     printf '8' ;;
  esac
}

# Probe O_DIRECT & ioengine support on target dir. Sets USE_DIRECT FIO_IOENG.
probe_direct_io() {
  local dir="$1"
  USE_DIRECT=1
  FIO_IOENG="libaio"
  local pfile="$dir/.probe.bin"
  local -a tmo=()
  command -v timeout >/dev/null 2>&1 && tmo=(timeout 15)

  if [[ "$ENGINE_USED" == "fio" ]]; then
    if "${tmo[@]}" "$FIO_BIN" --name=probe --filename="$pfile" --rw=write --bs=4k --size=4k \
         --ioengine=libaio --direct=1 --iodepth=1 --eta=never --output-format=json \
         >/dev/null 2>&1; then
      rm -f "$pfile" 2>/dev/null || true
      return 0
    fi
    rm -f "$pfile" 2>/dev/null || true
    # Try psync + direct=1
    if "${tmo[@]}" "$FIO_BIN" --name=probe --filename="$pfile" --rw=write --bs=4k --size=4k \
         --ioengine=psync --direct=1 --iodepth=1 --eta=never --output-format=json \
         >/dev/null 2>&1; then
      FIO_IOENG="psync"
      rm -f "$pfile" 2>/dev/null || true
      return 0
    fi
    rm -f "$pfile" 2>/dev/null || true
    # Fallback: buffered I/O (e.g. older OpenZFS, overlayfs, FUSE)
    USE_DIRECT=0
    FIO_IOENG="psync"
    return 0
  else
    # dd probe
    if "${tmo[@]}" env LC_ALL=C "$DD_BIN" if=/dev/urandom of="$pfile" bs=4k count=1 oflag=direct >/dev/null 2>&1 && \
       "${tmo[@]}" env LC_ALL=C "$DD_BIN" if="$pfile" of=/dev/null bs=4k count=1 iflag=direct >/dev/null 2>&1; then
      rm -f "$pfile" 2>/dev/null || true
      return 0
    fi
    rm -f "$pfile" 2>/dev/null || true
    USE_DIRECT=0
    return 0
  fi
}

# Run one fio job and parse output into F_* vars.
run_fio_job() {
  local file="$1" rw="$2" bs="$3" qd="$4" size_mb="$5" rt="$6" ramp="$7" extra="${8:-}"
  local ioeng="$FIO_IOENG" jobs=1
  local -a cmd=(
    "$FIO_BIN" --name=job --filename="$file" --rw="$rw" --bs="$bs"
    --size="${size_mb}m" --runtime="$rt" --time_based=1 --ramp_time="$ramp"
    --direct="$USE_DIRECT" --randrepeat=0 --norandommap=1 --group_reporting=1
    --eta=never --output-format=json
  )

  # Special modes
  case "$extra" in
    sync)
      ioeng="psync"; qd=1; jobs=1
      cmd+=(--fdatasync=1 --refill_buffers=1)
      ;;
    mix70)
      cmd+=(--rwmixread=70 --refill_buffers=1)
      ;;
    mix50)
      cmd+=(--rwmixread=50 --refill_buffers=1)
      ;;
    write)
      cmd+=(--refill_buffers=1)
      ;;
  esac

  if [[ "$ioeng" == "psync" && "$qd" -gt 1 ]]; then
    jobs=4; qd=1
  fi
  cmd+=(--ioengine="$ioeng" --iodepth="$qd" --numjobs="$jobs")
  if ((USE_DIRECT == 0)); then
    cmd+=(--end_fsync=1)
  fi

  local jout="${file}.json"
  "${cmd[@]}" >"$jout" 2>/dev/null &
  ACTIVE_CHILD_PID=$!
  wait "$ACTIVE_CHILD_PID" 2>/dev/null || true
  ACTIVE_CHILD_PID=""

  local parsed
  parsed="$(parse_fio_json <"$jout")"
  rm -f "$jout" 2>/dev/null || true
  IFS='|' read -r F_ST F_RMB F_RIOPS F_RLAT F_RP99 _ F_WMB F_WIOPS F_WLAT F_WP99 F_WBY _ F_SLAT F_SP99 <<<"$parsed"
  if [[ "$F_ST" == "ok" ]]; then
    # Accumulate bytes written
    local wb="${F_WBY%%.*}"
    [[ "$wb" =~ ^[0-9]+$ ]] && DISK_WRITTEN_B=$((DISK_WRITTEN_B + wb))
  fi
}

# Run sustained write test (--full mode) using write_bw_log.
run_fio_sustained() {
  local dir="$1" size_mb="$2" rt="$3"
  local sfile="$dir/sustained.bin"
  local logbase="$dir/sus"
  rm -f "$sfile" "${logbase}"*.log 2>/dev/null || true

  local jout="${sfile}.json"
  "$FIO_BIN" --name=sus --filename="$sfile" --rw=write --bs=1m --iodepth=8 --numjobs=1 \
    --ioengine="$FIO_IOENG" --direct="$USE_DIRECT" --size="${size_mb}m" \
    --runtime="$rt" --time_based=1 --refill_buffers=1 --group_reporting=1 \
    --write_bw_log="$logbase" --log_avg_msec=5000 --eta=never --output-format=json >"$jout" 2>/dev/null &
  ACTIVE_CHILD_PID=$!
  wait "$ACTIVE_CHILD_PID" 2>/dev/null || true
  ACTIVE_CHILD_PID=""

  local parsed
  parsed="$(parse_fio_json <"$jout")"
  rm -f "$jout" 2>/dev/null || true
  IFS='|' read -r _ _ _ _ _ _ _ _ _ _ F_WBY _ _ _ <<<"$parsed"
  local wb="${F_WBY%%.*}"
  [[ "$wb" =~ ^[0-9]+$ ]] && DISK_WRITTEN_B=$((DISK_WRITTEN_B + wb))

  local bwlog=""
  for bwlog in "${logbase}"_bw*.log; do
    [[ -r "$bwlog" ]] && break
    bwlog=""
  done
  if [[ -n "$bwlog" && -r "$bwlog" ]]; then
    local sp
    sp="$(parse_fio_bw_log <"$bwlog")"
    IFS='|' read -r SUS_ST SUS_START SUS_TAIL SUS_MIN SUS_DROP SUS_CV <<<"$sp"
  else
    SUS_ST="fail"; SUS_START=0; SUS_TAIL=0; SUS_MIN=0; SUS_DROP=-1; SUS_CV=0
  fi
  rm -f "$sfile" "${logbase}"*.log 2>/dev/null || true
}

# dd fallback benchmark (sequential 1M write/read + 4K sync write).
run_dd_benchmark() {
  local dir="$1" size_mb="$2"
  local dfile="$dir/ddtest.bin"
  local sfile="$dir/ddsync.bin"
  local seed="$dir/seed.bin"

  # Create a 4 MiB incompressible random seed to repeat (avoids /dev/zero cheating & urandom CPU bottleneck)
  status_set 3 "$(T "dd preparing random seed" "dd 生成随机数据块")"
  LC_ALL=C "$DD_BIN" if=/dev/urandom of="$seed" bs=1M count=4 >/dev/null 2>&1 || true

  local wflags="oflag=direct" rflags="iflag=direct"
  if ((USE_DIRECT == 0)); then
    wflags="conv=fdatasync"
    rflags=""
  fi

  # Cap dd test size so slow HDDs don't take too long (max 512M, quick 256M)
  local dd_mb=$size_mb
  ((dd_mb > 512)) && dd_mb=512
  local chunks=$((dd_mb / 4))
  ((chunks < 8)) && chunks=8
  dd_mb=$((chunks * 4))

  # Sequential Write (concatenate 4M random seed chunks into dd)
  status_set 8 "$(T "dd seq write (${dd_mb} MiB)" "dd 顺序写入 (${dd_mb} MiB)")"
  local wout
  # shellcheck disable=SC2086
  wout="$( (for ((c = 0; c < chunks; c++)); do cat "$seed"; done) | \
    LC_ALL=C "$DD_BIN" of="$dfile" bs=1M count="$dd_mb" iflag=fullblock $wflags 2>&1 || true )"
  local wp
  wp="$(printf '%s\n' "$wout" | parse_dd_output)"
  IFS='|' read -r _ DD_WMB DD_WBY _ <<<"$wp"
  [[ "${DD_WBY%%.*}" =~ ^[0-9]+$ ]] && DISK_WRITTEN_B=$((DISK_WRITTEN_B + ${DD_WBY%%.*}))

  # Sequential Read
  status_set 6 "$(T "dd seq read (${dd_mb} MiB)" "dd 顺序读取 (${dd_mb} MiB)")"
  local rout
  # shellcheck disable=SC2086
  rout="$(LC_ALL=C "$DD_BIN" if="$dfile" of=/dev/null bs=1M $rflags 2>&1 || true)"
  local rp
  rp="$(printf '%s\n' "$rout" | parse_dd_output)"
  IFS='|' read -r _ DD_RMB _ _ <<<"$rp"

  # 4K Sync Write (dsync) — estimate commit latency & sync IOPS
  local sync_cnt=500
  status_set 6 "$(T "dd sync 4K (${sync_cnt} commits)" "dd 同步 4K 刷盘 (${sync_cnt} 次)")"
  local sout
  sout="$(LC_ALL=C "$DD_BIN" if="$seed" of="$sfile" bs=4k count="$sync_cnt" oflag=dsync 2>&1 || true)"
  local sp
  sp="$(printf '%s\n' "$sout" | parse_dd_output)"
  IFS='|' read -r s_st DD_SMB DD_SBY DD_SSEC <<<"$sp"
  [[ "${DD_SBY%%.*}" =~ ^[0-9]+$ ]] && DISK_WRITTEN_B=$((DISK_WRITTEN_B + ${DD_SBY%%.*}))
  if [[ "$s_st" == "ok" ]]; then
    DD_SIOPS="$(awk -v c="$sync_cnt" -v s="$DD_SSEC" 'BEGIN{ printf "%.1f", (s > 0 ? c / s : 0) }')"
    DD_SLAT="$(awk -v c="$sync_cnt" -v s="$DD_SSEC" 'BEGIN{ printf "%.2f", (c > 0 ? (s * 1000) / c : 0) }')"
  else
    DD_SIOPS=0; DD_SLAT=0; DD_SMB=0
  fi

  rm -f "$dfile" "$sfile" "$seed" 2>/dev/null || true
}

# Benchmark one discovered target (index into T_*).
benchmark_one_target() {
  local tidx="$1" pos="$2" total="$3"
  local mnt="${T_MOUNT[tidx]}" wbase="${T_WORKDIR[tidx]}" media="${T_MEDIA[tidx]}"
  local avail_b="${T_AVAIL_B[tidx]}" size_b="${T_SIZE_B[tidx]}"

  if ! calc_test_size_mb "$avail_b" "$media"; then
    warn "$(T "Skipping ${mnt}: less than 350 MiB free ($(human_bytes "$avail_b"))." "跳过 ${mnt}：剩余空间不足 350 MiB（当前 $(human_bytes "$avail_b")）。")"
    return 1
  fi

  local tdir slug="${T_ROLE[tidx]}"
  tdir="$(mktemp -d "${wbase%/}/.catbash-disk-test.${slug}.XXXXXX" 2>/dev/null)" || {
    err "$(T "Cannot create temp directory in ${wbase}" "无法在 ${wbase} 创建临时测试目录")"
    return 1
  }
  TEST_DIRS+=("$tdir")

  local t0=$SECONDS
  DISK_WRITTEN_B=0

  local rlabel
  rlabel="$(role_text "${T_ROLE[tidx]}")"
  ticker_start "[${pos}/${total}] ${rlabel} ${mnt}"

  status_set 2 "$(T "probing O_DIRECT" "探测 O_DIRECT 缓存绕过")"
  probe_direct_io "$tdir"

  # Initialize metrics
  local seq8_r=0 seq8_w=0 seq8_rl=0 seq8_wl=0
  local seq1_r=0 seq1_w=0
  local r4q1_ri=0 r4q1_rm=0 r4q1_rl=0 r4q1_rp99=0
  local r4q1_wi=0 r4q1_wm=0 r4q1_wl=0 r4q1_wp99=0
  local r4q32_ri=0 r4q32_rm=0 r4q32_rl=0 r4q32_rp99=0
  local r4q32_wi=0 r4q32_wm=0 r4q32_wp99=0
  local mix_ri=0 mix_rm=0 mix_wi=0 mix_wm=0 mix_tot=0 mix_p99=0
  local sync_i=0 sync_mb=0 sync_avg=0 sync_p99=0
  local r64_rm=0 r64_wm=0 r64_ri=0 r64_wi=0
  local sus_start=0 sus_tail=0 sus_min=0 sus_drop=-1 sus_cv=0

  if [[ "$ENGINE_USED" == "fio" ]]; then
    local rt seq_rt ramp=1 main_file="$tdir/bench.bin" sync_file="$tdir/sync.bin"
    rt="$(subtest_time)"
    ((rt <= 2)) && ramp=0
    [[ "$PROFILE" == "full" && "$rt" -ge 6 ]] && ramp=2
    # Cap sequential write/read subtest duration to keep SSD wear gentle
    seq_rt=$rt; ((seq_rt > 4)) && seq_rt=4
    local step_est=$((rt + ramp))
    local seq_est=$((seq_rt + ramp))

    # 1. Seq 1M Write (QD8) — populates main_file with real non-zero random blocks
    status_set "$seq_est" "$(T "Seq 1M Write (QD8)" "顺序 1M 写入 (QD8)")"
    run_fio_job "$main_file" write 1m 8 "$TEST_MB" "$seq_rt" "$ramp" write
    seq8_w="$F_WMB"; seq8_wl="$F_WLAT"

    # Guard against sparse holes on ultra-slow disks: cap read working size to bytes actually written
    local work_mb="$TEST_MB"
    local written_mb=$(( (${F_WBY%%.*} + 0) / 1048576 ))
    if ((written_mb > 0 && written_mb < work_mb)); then
      work_mb=$written_mb
      ((work_mb < 32)) && work_mb=32
    fi

    # 2. Seq 1M Read (QD8)
    status_set "$seq_est" "$(T "Seq 1M Read (QD8)" "顺序 1M 读取 (QD8)")"
    run_fio_job "$main_file" read 1m 8 "$work_mb" "$seq_rt" "$ramp"
    seq8_r="$F_RMB"; seq8_rl="$F_RLAT"

    # 3. Seq 1M QD1 (standard & full)
    if [[ "$PROFILE" != "quick" ]]; then
      status_set "$seq_est" "$(T "Seq 1M Write (QD1)" "顺序 1M 单流写 (QD1)")"
      run_fio_job "$main_file" write 1m 1 "$work_mb" "$seq_rt" "$ramp" write
      seq1_w="$F_WMB"

      status_set "$seq_est" "$(T "Seq 1M Read (QD1)" "顺序 1M 单流读 (QD1)")"
      run_fio_job "$main_file" read 1m 1 "$work_mb" "$seq_rt" "$ramp"
      seq1_r="$F_RMB"
    fi

    # 4. Rand 4K Read & Write (QD1 — responsiveness & real latency)
    status_set "$step_est" "$(T "Rand 4K Read (QD1)" "随机 4K 读取 (QD1)")"
    run_fio_job "$main_file" randread 4k 1 "$work_mb" "$rt" "$ramp"
    r4q1_ri="$F_RIOPS"; r4q1_rm="$F_RMB"; r4q1_rl="$F_RLAT"; r4q1_rp99="$F_RP99"

    status_set "$step_est" "$(T "Rand 4K Write (QD1)" "随机 4K 写入 (QD1)")"
    run_fio_job "$main_file" randwrite 4k 1 "$work_mb" "$rt" "$ramp" write
    r4q1_wi="$F_WIOPS"; r4q1_wm="$F_WMB"; r4q1_wl="$F_WLAT"; r4q1_wp99="$F_WP99"

    # 5. Rand 4K Read & Write (QD32 — concurrency ceiling)
    status_set "$step_est" "$(T "Rand 4K Read (QD32)" "随机 4K 读取 (QD32)")"
    run_fio_job "$main_file" randread 4k 32 "$work_mb" "$rt" "$ramp"
    r4q32_ri="$F_RIOPS"; r4q32_rm="$F_RMB"; r4q32_rl="$F_RLAT"; r4q32_rp99="$F_RP99"

    status_set "$step_est" "$(T "Rand 4K Write (QD32)" "随机 4K 写入 (QD32)")"
    run_fio_job "$main_file" randwrite 4k 32 "$work_mb" "$rt" "$ramp" write
    r4q32_wi="$F_WIOPS"; r4q32_wm="$F_WMB"; r4q32_wp99="$F_WP99"

    # 6. Mixed Rand 4K 70R/30W (QD32, standard & full)
    if [[ "$PROFILE" != "quick" ]]; then
      status_set "$step_est" "$(T "Mix 4K 70R/30W (QD32)" "混合随机 4K 70读/30写")"
      run_fio_job "$main_file" randrw 4k 32 "$work_mb" "$rt" "$ramp" mix70
      mix_ri="$F_RIOPS"; mix_rm="$F_RMB"; mix_wi="$F_WIOPS"; mix_wm="$F_WMB"
      mix_tot="$(awk -v a="$mix_ri" -v b="$mix_wi" 'BEGIN{ printf "%.1f", a + b }')"
      mix_p99="$(awk -v a="$F_RP99" -v b="$F_WP99" 'BEGIN{ printf "%.3f", (a > b ? a : b) }')"
    fi

    # 7. Sync 4K Write (fsync / WAL commit latency)
    status_set "$step_est" "$(T "Sync 4K Write (fsync)" "同步 4K 刷盘 (fsync)")"
    run_fio_job "$sync_file" write 4k 1 16 "$rt" "$ramp" sync
    sync_i="$F_WIOPS"; sync_mb="$F_WMB"
    # Total commit latency = write + fdatasync; prefer 1000/iops for avg and (w_p99 + s_p99) or max
    sync_avg="$(awk -v i="$sync_i" -v wl="$F_WLAT" -v sl="$F_SLAT" 'BEGIN{
      if (i > 0) printf "%.3f", 1000.0 / i
      else printf "%.3f", wl + sl
    }')"
    sync_p99="$(awk -v wp="$F_WP99" -v sp="$F_SP99" 'BEGIN{
      if (sp > 0) printf "%.3f", wp + sp
      else printf "%.3f", wp
    }')"
    rm -f "$sync_file" 2>/dev/null || true

    # 8. Full mode extras: 64K mixed + 60s sustained write stability
    if [[ "$PROFILE" == "full" ]]; then
      status_set "$step_est" "$(T "Mix 64K 50R/50W (QD32)" "混合随机 64K 50/50")"
      run_fio_job "$main_file" randrw 64k 32 "$work_mb" "$rt" "$ramp" mix50
      r64_rm="$F_RMB"; r64_wm="$F_WMB"; r64_ri="$F_RIOPS"; r64_wi="$F_WIOPS"

      rm -f "$main_file" 2>/dev/null || true
      local sus_rt=60
      ((TIME_OVERRIDE_SEC > 0 && TIME_OVERRIDE_SEC < 60)) && sus_rt=$((TIME_OVERRIDE_SEC * 4))
      ((sus_rt < 20)) && sus_rt=20
      status_set "$sus_rt" "$(T "Sustained 1M Write (${sus_rt}s)" "持续 1M 写入稳定性 (${sus_rt}s)")"
      run_fio_sustained "$tdir" "$TEST_MB" "$sus_rt"
      if [[ "$SUS_ST" == "ok" ]]; then
        sus_start="$SUS_START"; sus_tail="$SUS_TAIL"; sus_min="$SUS_MIN"
        sus_drop="$SUS_DROP"; sus_cv="$SUS_CV"
      fi
    fi
  else
    run_dd_benchmark "$tdir" "$TEST_MB"
    seq8_r="$DD_RMB"; seq8_w="$DD_WMB"
    seq1_r="$DD_RMB"; seq1_w="$DD_WMB"
    sync_i="$DD_SIOPS"; sync_mb="$DD_SMB"; sync_avg="$DD_SLAT"; sync_p99=0
  fi

  # Clean up this disk's temp dir immediately before moving on
  rm -rf "$tdir" 2>/dev/null || true
  ticker_stop

  local elapsed=$((SECONDS - t0))
  TOTAL_WRITTEN_BYTES=$((TOTAL_WRITTEN_BYTES + DISK_WRITTEN_B))

  # Evaluate grade, class verdict, warnings & workload suitability
  local eval_out
  eval_out="$(evaluate_disk_metrics \
    "$media" "$ENGINE_USED" "$USE_DIRECT" "$size_b" "$seq8_r" "$seq8_w" \
    "$r4q1_rl" "$r4q1_rp99" "$r4q32_ri" "$r4q32_wi" \
    "$mix_tot" "$sync_i" "$sync_p99" "$sus_drop" "$LOW_SPACE_FLAG")"
  local e_grade e_est e_cv e_inf e_warns e_db e_os e_web e_med e_cold
  IFS='|' read -r e_grade e_est e_cv e_inf e_warns e_db e_os e_web e_med e_cold <<<"$eval_out"

  R_TIDX+=("$tidx")
  R_ENGINE+=("$ENGINE_USED")
  R_DIRECT+=("$USE_DIRECT")
  R_TEST_MB+=("$TEST_MB")
  R_SEQ8_R+=("$seq8_r"); R_SEQ8_W+=("$seq8_w"); R_SEQ8_RLAT+=("$seq8_rl"); R_SEQ8_WLAT+=("$seq8_wl")
  R_SEQ1_R+=("$seq1_r"); R_SEQ1_W+=("$seq1_w")
  R_R4Q1_RI+=("$r4q1_ri"); R_R4Q1_RM+=("$r4q1_rm"); R_R4Q1_RL+=("$r4q1_rl"); R_R4Q1_RP99+=("$r4q1_rp99")
  R_R4Q1_WI+=("$r4q1_wi"); R_R4Q1_WM+=("$r4q1_wm"); R_R4Q1_WL+=("$r4q1_wl"); R_R4Q1_WP99+=("$r4q1_wp99")
  R_R4Q32_RI+=("$r4q32_ri"); R_R4Q32_RM+=("$r4q32_rm"); R_R4Q32_RL+=("$r4q32_rl"); R_R4Q32_RP99+=("$r4q32_rp99")
  R_R4Q32_WI+=("$r4q32_wi"); R_R4Q32_WM+=("$r4q32_wm"); R_R4Q32_WP99+=("$r4q32_wp99")
  R_MIX_RI+=("$mix_ri"); R_MIX_RM+=("$mix_rm"); R_MIX_WI+=("$mix_wi"); R_MIX_WM+=("$mix_wm")
  R_MIX_TOT+=("$mix_tot"); R_MIX_P99+=("$mix_p99")
  R_SYNC_IOPS+=("$sync_i"); R_SYNC_MB+=("$sync_mb"); R_SYNC_AVG+=("$sync_avg"); R_SYNC_P99+=("$sync_p99")
  R_R64_RM+=("$r64_rm"); R_R64_WM+=("$r64_wm"); R_R64_RI+=("$r64_ri"); R_R64_WI+=("$r64_wi")
  R_SUS_START+=("$sus_start"); R_SUS_TAIL+=("$sus_tail"); R_SUS_MIN+=("$sus_min")
  R_SUS_DROP+=("$sus_drop"); R_SUS_CV+=("$sus_cv")
  R_GRADE+=("$e_grade"); R_EST+=("$e_est"); R_CLASS_VERDICT+=("$e_cv"); R_INFERRED+=("$e_inf")
  R_WARNINGS+=("$e_warns")
  R_SUIT_DB+=("$e_db"); R_SUIT_OS+=("$e_os"); R_SUIT_WEB+=("$e_web")
  R_SUIT_MEDIA+=("$e_med"); R_SUIT_COLD+=("$e_cold")
  R_WRITTEN_B+=("$DISK_WRITTEN_B"); R_ELAPSED+=("$elapsed")

  print_disk_result "$((${#R_TIDX[@]} - 1))" "$pos" "$total"
  return 0
}

# ---------- localized label helpers ----------
role_text() {
  case "$1" in
    sys)    T "SYS" "系统盘" ;;
    data)   T "DATA" "数据盘" ;;
    custom) T "PATH" "指定路径" ;;
    raw)    T "RAW" "未挂载" ;;
    shared) T "SHARED" "同盘分区" ;;
    net)    T "NETFS" "网络盘" ;;
    *)      printf '%s' "$1" ;;
  esac
}

grade_color() {
  case "$1" in
    S) printf '%s' "${C_OK}${BOLD}" ;;
    A) printf '%s' "${C_ACC}${BOLD}" ;;
    B) printf '%s' "${C_OK}" ;;
    C) printf '%s' "${C_WARN}" ;;
    D) printf '%s' "${C_WARN}" ;;
    E) printf '%s' "${C_ERR}${BOLD}" ;;
    *) printf '%s' "" ;;
  esac
}

grade_title() {
  case "$1" in
    S) T "Flagship" "旗舰级" ;;
    A) T "Fast" "高性能" ;;
    B) T "Solid" "主流良好" ;;
    C) T "Modest" "入门可用" ;;
    D) T "Basic" "基础/机械级" ;;
    E) T "Poor / Bottlenecked" "性能异常/受限" ;;
    *) printf '%s' "$1" ;;
  esac
}

class_verdict_text() {
  case "$1" in
    excellent) T "Excellent in class" "同类优秀" ;;
    good)      T "Good in class" "同类良好" ;;
    normal)    T "Normal in class" "同类正常" ;;
    below_par) T "Below par for class" "同类偏低" ;;
    poor)      T "Poor for class" "同类偏差" ;;
    *)         printf '%s' "$1" ;;
  esac
}

class_verdict_color() {
  case "$1" in
    excellent|good) printf '%s' "$C_OK" ;;
    normal)         printf '%s' "$C_ACC" ;;
    below_par)      printf '%s' "$C_WARN" ;;
    poor)           printf '%s' "$C_ERR" ;;
    *)              printf '%s' "" ;;
  esac
}

inferred_text() {
  case "$1" in
    enterprise_nvme) T "Enterprise NVMe" "企业级 NVMe" ;;
    nvme)            T "Mainstream NVMe" "主流 NVMe" ;;
    sata_ssd)        T "SATA SSD / Mid-tier Cloud SSD" "SATA SSD / 主流云 SSD" ;;
    entry_ssd)       T "Entry / Throttled SSD" "入门 / 限速云 SSD" ;;
    hdd)             T "HDD / Basic Storage" "机械硬盘 / 基础盘" ;;
    degraded)        T "Severely Throttled / Degraded" "严重受限 / 异常盘" ;;
    *)               printf '%s' "$1" ;;
  esac
}

warning_text() {
  case "$1" in
    buffered_io)    T "O_DIRECT unsupported — buffered I/O used; page cache may inflate results" \
                      "未绕过页缓存 (Page Cache)，测得结果可能偏高" ;;
    low_space)      T "Low free space — test file auto-shrunk; sustained speed may look optimistic" \
                      "剩余空间较小，测试文件已自动缩容，持续写入结果可能偏乐观" ;;
    dd_fallback)    T "dd fallback mode — high-QD random 4K IOPS & P99 tail latency not measured" \
                      "当前为 dd 回退模式，未测高并发随机 4K IOPS 与 P99 尾延迟" ;;
    low_sync_plp)   T "Slow fsync commits — likely no Power Loss Protection (PLP) or network flush lag; cautious for heavy DB/etcd" \
                      "同步刷盘 (fsync) 偏慢：疑似无掉电保护 (PLP) 或云盘刷盘延迟，慎跑重写入数据库 / etcd" ;;
    iops_capped)    T "Likely IOPS-capped (cloud QoS ceiling: good seq throughput, flat 4K IOPS)" \
                      "疑似存在云盘 IOPS 限速 / QoS 封顶（顺序尚可但 4K 随机受限）" ;;
    sustained_drop) T "Sustained write cliff detected — SLC cache or cloud burst credit exhausted" \
                      "持续写入掉速显著：疑似 SLC 缓存耗尽或云盘突发积分用尽" ;;
    high_tail_lat)  T "High P99 tail latency spikes — possible noisy neighbor I/O contention or aging disk" \
                      "P99 尾延迟抖动大：可能存在宿主机 I/O 争抢或盘体老化" ;;
    severe_poor)    T "Severe bottleneck — check host I/O limits/contention (VPS) or SMART health with SICK (bare metal)" \
                      "磁盘性能严重受限：VPS/云盘常见为宿主机限速或 I/O 争抢，物理机建议用 SICK 检查 SMART 健康度与坏道" ;;
    *)              printf '%s' "$1" ;;
  esac
}

suit_badge() { # status label
  local st="$1" lbl="$2"
  case "$st" in
    rec) printf '%s%s%s %s' "$C_OK" "$SYM_OK" "$NC" "$lbl" ;;
    ok)  printf '%s%s%s %s' "$C_WARN" "$SYM_TRI" "$NC" "$lbl" ;;
    no)  printf '%s%s%s %s' "$C_ERR" "$SYM_FAIL" "$NC" "$lbl" ;;
  esac
}

# ---------- rendering ----------

print_header() {
  local prof_lbl
  case "$PROFILE" in
    quick)    prof_lbl="$(T "quick" "快速")" ;;
    standard) prof_lbl="$(T "standard" "标准")" ;;
    full)     prof_lbl="$(T "full (+sustained)" "深度（含持续写掉速）")" ;;
  esac

  log ""
  log "$(chip "DISK") ${BOLD}v${VERSION}${NC} ${DIM}${SYM_DOT} $(T "Disk I/O Speed Kit" "磁盘读写与盘质评估")${NC}"
  log "  ${DIM}$(T "Host" "主机")${NC}     ${HOST_NAME} ${DIM}${SYM_DOT} ${HOST_OS} ${SYM_DOT} ${HOST_KERNEL} ${SYM_DOT} ${HOST_VIRT}${NC}"
  if ! $LIST_ONLY; then
    log "  ${DIM}$(T "Mode" "模式")${NC}     ${prof_lbl} ${DIM}${SYM_DOT} $(T "engine" "引擎") ${ENGINE_VER} ${SYM_DOT} $(T "temp files removed after each disk" "临时文件测完即删")${NC}"
  fi
}

print_discovery_table() {
  section_rule "$(T "Detected Storage" "发现的存储设备")"
  printf '  %s  %s  %s  %s  %s  %s\n' \
    "$(lcell 8 "$(T "Role" "角色")" "$DIM")" \
    "$(lcell 12 "$(T "Mount" "挂载点")" "$DIM")" \
    "$(lcell 14 "$(T "Device" "设备")" "$DIM")" \
    "$(lcell 12 "$(T "FS" "文件系统")" "$DIM")" \
    "$(lcell 13 "$(T "Avail / Size" "可用 / 总量")" "$DIM")" \
    "$(lcell 26 "$(T "Detected Media" "识别介质")" "$DIM")"
  log "  ${C_META}--------  ------------  --------------  ------------  -------------  --------------------------${NC}"

  local i rcol rtxt cap
  for ((i = 0; i < ${#T_MOUNT[@]}; i++)); do
    rcol="$C_ACC"
    [[ "${T_ROLE[i]}" == "sys" ]] && rcol="${C_HDR}"
    rtxt="$(role_text "${T_ROLE[i]}")"
    cap="$(human_bytes "${T_AVAIL_B[i]}") / $(human_bytes "${T_SIZE_B[i]}")"
    local mcol="${T_MEDIA_LABEL[i]}"
    [[ -n "${T_MODEL[i]}" && "${T_MEDIA[i]}" != "cloud_virt" ]] && mcol+=" ${SYM_DOT} ${T_MODEL[i]}"
    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 8 "$rtxt" "$rcol")" \
      "$(lcell 12 "${T_MOUNT[i]}" "$C_ACC")" \
      "$(lcell 14 "${T_SRC[i]}")" \
      "$(lcell 12 "${T_FSTYPE[i]}")" \
      "$(lcell 13 "$cap")" \
      "$mcol"
  done

  local has_raw=false
  for ((i = 0; i < ${#S_DEV[@]}; i++)); do
    rtxt="$(role_text "${S_ROLE[i]}")"
    cap="- / $(human_bytes "${S_SIZE_B[i]}")"
    local note=""
    case "${S_ROLE[i]}" in
      raw)
        has_raw=true
        note="${S_MEDIA_LABEL[i]} ${SYM_DOT} $(T "skipped (unmounted)" "已跳过(未挂载)")"
        ;;
      shared)
        note="$(T "same disk as ${S_HINT[i]} (skipped)" "与 ${S_HINT[i]} 同物理盘(已跳过)")"
        ;;
      net)
        note="$(T "network mount (skipped)" "网络存储(已跳过)")"
        ;;
    esac
    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 8 "$rtxt" "$C_WARN")" \
      "$(lcell 12 "${S_MOUNT[i]}" "$DIM")" \
      "$(lcell 14 "${S_DEV[i]}" "$DIM")" \
      "$(lcell 12 "${S_FSTYPE[i]}" "$DIM")" \
      "$(lcell 13 "$cap" "$DIM")" \
      "${DIM}${note}${NC}"
  done

  if $has_raw; then
    log ""
    info "$(T "Unmounted raw disks are never written to (prevents data loss). Mount a partition or pass --path <dir> to test it." \
              "未挂载的数据盘绝不会执行写入（防止破坏数据）。挂载后运行本脚本或传 --path <目录> 即可测试。")"
  fi
}

print_disk_result() {
  local ri="$1" pos="$2" total="$3"
  local ti="${R_TIDX[ri]}"
  local rtxt
  rtxt="$(role_text "${T_ROLE[ti]}")"
  local title="[${pos}/${total}] ${rtxt}  ${T_MOUNT[ti]}  ${SYM_DOT}  ${T_MEDIA_LABEL[ti]}"
  [[ -n "${T_MODEL[ti]}" ]] && title+=" (${T_MODEL[ti]})"
  section_rule "$title"

  local dio_tag
  if ((R_DIRECT[ri] == 1)); then
    dio_tag="O_DIRECT"
  else
    dio_tag="$(T "Buffered (page cache)" "缓冲 I/O (未绕过缓存)")"
  fi
  info "$(T "Device" "设备") ${T_SRC[ti]} (${T_FSTYPE[ti]}) ${SYM_DOT} $(T "Avail" "可用") $(human_bytes "${T_AVAIL_B[ti]}") / $(human_bytes "${T_SIZE_B[ti]}") ${SYM_DOT} ${R_ENGINE[ri]} (${dio_tag}, ${R_TEST_MB[ri]} MiB)"
  log ""

  if [[ "${R_ENGINE[ri]}" == "fio" ]]; then
    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 18 "$(T "Workload" "测试项")" "$DIM")" \
      "$(rcell 11 "$(T "Read" "读速")" "$DIM")" \
      "$(rcell 11 "$(T "Write" "写速")" "$DIM")" \
      "$(rcell 9 "$(T "Read IOPS" "读 IOPS")" "$DIM")" \
      "$(rcell 9 "$(T "Write IOPS" "写 IOPS")" "$DIM")" \
      "$(rcell 16 "$(T "Avg / P99 Lat" "平均 / P99延迟")" "$DIM")"
    log "  ${C_META}------------------  -----------  -----------  ---------  ---------  ----------------${NC}"

    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 18 "$(T "Seq 1M   (QD8)" "顺序 1M  (QD8)")")" \
      "$(rcell 11 "$(fmt_mbps "${R_SEQ8_R[ri]}")" "$C_ACC")" \
      "$(rcell 11 "$(fmt_mbps "${R_SEQ8_W[ri]}")" "$C_OK")" \
      "$(rcell 9 "-")" "$(rcell 9 "-")" \
      "$(rcell 16 "$(fmt_lat "${R_SEQ8_RLAT[ri]}")" "$DIM")"

    if [[ "$PROFILE" != "quick" ]]; then
      printf '  %s  %s  %s  %s  %s  %s\n' \
        "$(lcell 18 "$(T "Seq 1M   (QD1)" "顺序 1M  (QD1)")")" \
        "$(rcell 11 "$(fmt_mbps "${R_SEQ1_R[ri]}")" "$C_ACC")" \
        "$(rcell 11 "$(fmt_mbps "${R_SEQ1_W[ri]}")" "$C_OK")" \
        "$(rcell 9 "-")" "$(rcell 9 "-")" "$(rcell 16 "-")"
    fi

    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 18 "$(T "Rand 4K  (QD1)" "随机 4K  (QD1)")")" \
      "$(rcell 11 "$(fmt_mbps "${R_R4Q1_RM[ri]}")" "$C_ACC")" \
      "$(rcell 11 "$(fmt_mbps "${R_R4Q1_WM[ri]}")" "$C_OK")" \
      "$(rcell 9 "$(fmt_iops "${R_R4Q1_RI[ri]}")")" \
      "$(rcell 9 "$(fmt_iops "${R_R4Q1_WI[ri]}")")" \
      "$(rcell 16 "$(fmt_lat_pair "${R_R4Q1_RL[ri]}" "${R_R4Q1_RP99[ri]}")")"

    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 18 "$(T "Rand 4K  (QD32)" "随机 4K  (QD32)")")" \
      "$(rcell 11 "$(fmt_mbps "${R_R4Q32_RM[ri]}")" "$C_ACC")" \
      "$(rcell 11 "$(fmt_mbps "${R_R4Q32_WM[ri]}")" "$C_OK")" \
      "$(rcell 9 "$(fmt_iops "${R_R4Q32_RI[ri]}")" "$BOLD")" \
      "$(rcell 9 "$(fmt_iops "${R_R4Q32_WI[ri]}")" "$BOLD")" \
      "$(rcell 16 "$(fmt_lat_pair "${R_R4Q32_RL[ri]}" "${R_R4Q32_RP99[ri]}")" "$DIM")"

    if [[ "$PROFILE" != "quick" ]]; then
      printf '  %s  %s  %s  %s  %s  %s\n' \
        "$(lcell 18 "$(T "Mix 4K  70R/30W" "混合 4K 70读/30写")")" \
        "$(rcell 11 "$(fmt_mbps "${R_MIX_RM[ri]}")" "$C_ACC")" \
        "$(rcell 11 "$(fmt_mbps "${R_MIX_WM[ri]}")" "$C_OK")" \
        "$(rcell 9 "$(fmt_iops "${R_MIX_RI[ri]}")")" \
        "$(rcell 9 "$(fmt_iops "${R_MIX_WI[ri]}")")" \
        "$(rcell 16 "P99 $(fmt_lat "${R_MIX_P99[ri]}")")"
    fi

    printf '  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 18 "$(T "Sync 4K (fsync)" "同步 4K (fsync)")")" \
      "$(rcell 11 "-")" \
      "$(rcell 11 "$(fmt_mbps "${R_SYNC_MB[ri]}")" "$C_OK")" \
      "$(rcell 9 "-")" \
      "$(rcell 9 "$(fmt_iops "${R_SYNC_IOPS[ri]}")" "$BOLD")" \
      "$(rcell 16 "$(fmt_lat_pair "${R_SYNC_AVG[ri]}" "${R_SYNC_P99[ri]}")")"

    if [[ "$PROFILE" == "full" ]]; then
      printf '  %s  %s  %s  %s  %s  %s\n' \
        "$(lcell 18 "$(T "Mix 64K 50R/50W" "混合 64K 50/50")")" \
        "$(rcell 11 "$(fmt_mbps "${R_R64_RM[ri]}")" "$C_ACC")" \
        "$(rcell 11 "$(fmt_mbps "${R_R64_WM[ri]}")" "$C_OK")" \
        "$(rcell 9 "$(fmt_iops "${R_R64_RI[ri]}")")" \
        "$(rcell 9 "$(fmt_iops "${R_R64_WI[ri]}")")" \
        "$(rcell 16 "-")"

      if awk -v d="${R_SUS_DROP[ri]}" 'BEGIN{ exit !(d >= 0) }'; then
        local dcol="$C_OK"
        awk -v d="${R_SUS_DROP[ri]}" 'BEGIN{ exit !(d >= 45) }' && dcol="$C_ERR"
        awk -v d="${R_SUS_DROP[ri]}" 'BEGIN{ exit !(d >= 20 && d < 45) }' && dcol="$C_WARN"
        log ""
        printf '  %s  %s %s → %s (%s-%s%%%s, min %s, CV %s%%)\n' \
          "$(lcell 8 "$(T "Sustain" "持续写")" "$DIM")" \
          "$(T "Start" "初段")" "$(fmt_mbps "${R_SUS_START[ri]}")" \
          "$(fmt_mbps "${R_SUS_TAIL[ri]}")" "$dcol" "${R_SUS_DROP[ri]}" "$NC" \
          "$(fmt_mbps "${R_SUS_MIN[ri]}")" "${R_SUS_CV[ri]}"
      fi
    fi
  else
    # dd fallback table
    printf '  %s  %s  %s  %s  %s\n' \
      "$(lcell 20 "$(T "Workload (dd)" "测试项 (dd)")" "$DIM")" \
      "$(rcell 12 "$(T "Read" "读速")" "$DIM")" \
      "$(rcell 12 "$(T "Write" "写速")" "$DIM")" \
      "$(rcell 11 "$(T "Sync IOPS" "同步 IOPS")" "$DIM")" \
      "$(rcell 12 "$(T "Avg Lat" "平均延迟")" "$DIM")"
    log "  ${C_META}--------------------  ------------  ------------  -----------  ------------${NC}"
    printf '  %s  %s  %s  %s  %s\n' \
      "$(lcell 20 "$(T "Seq 1M (dd)" "顺序 1M (dd)")")" \
      "$(rcell 12 "$(fmt_mbps "${R_SEQ8_R[ri]}")" "$C_ACC")" \
      "$(rcell 12 "$(fmt_mbps "${R_SEQ8_W[ri]}")" "$C_OK")" \
      "$(rcell 11 "-")" "$(rcell 12 "-")"
    printf '  %s  %s  %s  %s  %s\n' \
      "$(lcell 20 "$(T "Sync 4K (dsync)" "同步 4K (dsync)")")" \
      "$(rcell 12 "-")" \
      "$(rcell 12 "$(fmt_mbps "${R_SYNC_MB[ri]}")" "$C_OK")" \
      "$(rcell 11 "$(fmt_iops "${R_SYNC_IOPS[ri]}")" "$BOLD")" \
      "$(rcell 12 "$(fmt_lat "${R_SYNC_AVG[ri]}")")"
  fi

  # Verdict & suitability block
  local g="${R_GRADE[ri]}" est_sfx=""
  ((R_EST[ri] == 1)) && est_sfx="~"
  local gc cvc
  gc="$(grade_color "$g")"
  cvc="$(class_verdict_color "${R_CLASS_VERDICT[ri]}")"

  log ""
  local extra_tier=""
  if [[ "${T_MEDIA[ti]}" == "cloud_virt" || "${T_MEDIA[ti]}" == "container" || "${T_MEDIA[ti]}" == "unknown" || "${T_MEDIA[ti]}" == "raid" ]]; then
    extra_tier=" ${SYM_DOT} $(T "Acts like: " "实测相当于：")$(inferred_text "${R_INFERRED[ri]}")"
  fi
  printf '  %s  %s[%s%s]%s %s %s %s%s%s%s\n' \
    "$(lcell 8 "$(T "Verdict" "评级")" "$DIM")" \
    "$gc" "$g" "$est_sfx" "$NC" \
    "$(grade_title "$g")" \
    "$SYM_DOT" \
    "$cvc" "$(class_verdict_text "${R_CLASS_VERDICT[ri]}")" "$NC" \
    "$extra_tier"

  # Suitability row
  printf '  %s  %s   %s   %s\n' \
    "$(lcell 8 "$(T "Best for" "适用场景")" "$DIM")" \
    "$(suit_badge "${R_SUIT_DB[ri]}" "$(T "DB/WAL/etcd" "数据库/WAL")")" \
    "$(suit_badge "${R_SUIT_OS[ri]}" "$(T "OS/Docker/VM" "系统/容器/虚拟化")")" \
    "$(suit_badge "${R_SUIT_WEB[ri]}" "$(T "Web/Apps" "Web/应用")")"
  printf '  %s  %s   %s\n' \
    "$(lcell 8 "" "$DIM")" \
    "$(suit_badge "${R_SUIT_MEDIA[ri]}" "$(T "Media/Backup" "大文件/影音备份")")" \
    "$(suit_badge "${R_SUIT_COLD[ri]}" "$(T "PT/Cold Storage" "PT做种/冷存储")")"

  # Diagnostic warnings
  if [[ -n "${R_WARNINGS[ri]}" ]]; then
    local w
    IFS=',' read -ra _wl <<<"${R_WARNINGS[ri]}"
    for w in "${_wl[@]}"; do
      [[ -z "$w" ]] && continue
      if [[ "$w" == "severe_poor" ]]; then
        printf '  %s  %s%s %s%s\n' "$(lcell 8 "$(T "Alert" "告警")" "$DIM")" "$C_ERR" "$SYM_FAIL" "$(warning_text "$w")" "$NC"
      else
        printf '  %s  %s%s %s%s\n' "$(lcell 8 "$(T "Note" "注意")" "$DIM")" "$C_WARN" "$SYM_WARN" "$(warning_text "$w")" "$NC"
      fi
    done
  fi
}

print_summary() {
  local elapsed="$1"
  ((${#R_TIDX[@]} > 0)) || return 0

  section_rule "$(T "Summary" "汇总与建议")"
  printf '  %s  %s  %s  %s  %s  %s  %s\n' \
    "$(lcell 8 "$(T "Role" "角色")" "$DIM")" \
    "$(lcell 10 "$(T "Mount" "挂载点")" "$DIM")" \
    "$(lcell 16 "$(T "Media" "介质")" "$DIM")" \
    "$(rcell 22 "$(T "Seq R / W" "顺序 读 / 写")" "$DIM")" \
    "$(rcell 14 "$(T "4K QD32 R/W" "4K QD32 读/写")" "$DIM")" \
    "$(rcell 9 "$(T "fsync" "同步刷盘")" "$DIM")" \
    "$(lcell 12 "$(T "Grade" "评级")" "$DIM")"
  log "  ${C_META}--------  ----------  ----------------  ----------------------  --------------  ---------  ------------${NC}"

  local i ti g gc est_sfx seq_pair q32_pair fsync_s
  local best_fast_idx=-1 best_fast_score=-1 best_cap_idx=-1 best_cap_bytes=0
  for ((i = 0; i < ${#R_TIDX[@]}; i++)); do
    ti="${R_TIDX[i]}"
    g="${R_GRADE[i]}"
    gc="$(grade_color "$g")"
    est_sfx=""; ((R_EST[i] == 1)) && est_sfx="~"
    seq_pair="$(fmt_mbps "${R_SEQ8_R[i]}") / $(fmt_mbps "${R_SEQ8_W[i]}")"
    if [[ "${R_ENGINE[i]}" == "fio" ]]; then
      q32_pair="$(fmt_iops "${R_R4Q32_RI[i]}") / $(fmt_iops "${R_R4Q32_WI[i]}")"
    else
      q32_pair="-"
    fi
    fsync_s="$(fmt_iops "${R_SYNC_IOPS[i]}")"

    printf '  %s  %s  %s  %s  %s  %s  %s\n' \
      "$(lcell 8 "$(role_text "${T_ROLE[ti]}")")" \
      "$(lcell 10 "${T_MOUNT[ti]}" "$C_ACC")" \
      "$(lcell 16 "${T_MEDIA_LABEL[ti]}")" \
      "$(rcell 22 "$seq_pair")" \
      "$(rcell 14 "$q32_pair")" \
      "$(rcell 9 "$fsync_s")" \
      "${gc}[${g}${est_sfx}]${NC} $(grade_title "$g")"

    local gscore=0
    case "$g" in S) gscore=6;; A) gscore=5;; B) gscore=4;; C) gscore=3;; D) gscore=2;; E) gscore=1;; esac
    if ((gscore > best_fast_score)); then best_fast_score=$gscore; best_fast_idx=$i; fi
    if ((T_SIZE_B[ti] > best_cap_bytes)); then best_cap_bytes=${T_SIZE_B[ti]}; best_cap_idx=$i; fi
  done

  # Cross-disk placement advice when multiple disks were tested with different tiers
  if ((${#R_TIDX[@]} >= 2 && best_fast_idx >= 0 && best_cap_idx >= 0 && best_fast_idx != best_cap_idx)); then
    local fti="${R_TIDX[best_fast_idx]}" cti="${R_TIDX[best_cap_idx]}"
    log ""
    log "  $(lcell 8 "$(T "Layout" "布局建议")" "$DIM")  ${SYM_DOT} $(T "DB / Docker / small-file workloads → ${T_MOUNT[fti]} ([${R_GRADE[best_fast_idx]}] ${T_MEDIA_LABEL[fti]})" \
                                                                   "数据库 / 容器 / 高频小文件 → 优先放 ${T_MOUNT[fti]}（[${R_GRADE[best_fast_idx]}] ${T_MEDIA_LABEL[fti]}）")"
    if [[ "${R_GRADE[best_cap_idx]}" == "E" ]]; then
      log "            ${SYM_DOT} $(T "Large volume ${T_MOUNT[cti]} ($(human_bytes "${T_SIZE_B[cti]}"), [E]) is heavily bottlenecked — use only for low-priority cold backups" \
                                   "大容量盘 ${T_MOUNT[cti]}（$(human_bytes "${T_SIZE_B[cti]}")，[E]）性能偏弱，仅建议用于低频冷备份 / 归档")"
    else
      log "            ${SYM_DOT} $(T "Large media / backups / PT archive → ${T_MOUNT[cti]} ($(human_bytes "${T_SIZE_B[cti]}"), [${R_GRADE[best_cap_idx]}])" \
                                   "影音 / 大文件备份 / PT 归档 → 放 ${T_MOUNT[cti]}（$(human_bytes "${T_SIZE_B[cti]}")，[${R_GRADE[best_cap_idx]}]）")"
    fi
  fi

  fmt_dur "$elapsed"
  log ""
  log "  $(lcell 8 "$(T "Written" "本次写入")" "$DIM")  $(human_bytes_exact "$TOTAL_WRITTEN_BYTES") ${DIM}${SYM_DOT} $(T "Elapsed" "耗时") ${DUR} ${SYM_DOT} $(T "0 B left on disk" "临时文件已全部清除 (0 B 残留)")${NC}"
  log ""
  ok "$(T "Done ${SYM_DOT} DISK v${VERSION}" "完成 ${SYM_DOT} DISK v${VERSION}")"
}

# ---------- JSON emission ----------
json_str() {
  awk 'BEGIN{
    s = ARGV[1]; ARGV[1] = ""
    gsub(/\\/, "\\\\", s)
    gsub(/"/, "\\\"", s)
    gsub(/\t/, "\\t", s)
    gsub(/\r/, "\\r", s)
    gsub(/\n/, "\\n", s)
    printf "\"%s\"", s
  }' "$1"
}

json_num() {
  if [[ "$1" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then printf '%s' "$1"; else printf '0'; fi
}

emit_json() {
  local elapsed="$1"
  local ts
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo "")"
  {
    printf '{'
    printf '"tool":"disk","version":%s,"generated_at":%s,' "$(json_str "$VERSION")" "$(json_str "$ts")"
    printf '"host":{"hostname":%s,"os":%s,"kernel":%s,"virt":%s,"ram_mb":%s},' \
      "$(json_str "$HOST_NAME")" "$(json_str "$HOST_OS")" "$(json_str "$HOST_KERNEL")" \
      "$(json_str "$HOST_VIRT")" "$(json_num "$HOST_RAM_MB")"
    printf '"config":{"profile":%s,"engine":%s,"engine_version":%s},' \
      "$(json_str "$PROFILE")" "$(json_str "${ENGINE_USED:-none}")" "$(json_str "${ENGINE_VER:-}")"

    # Discovered mounted targets
    printf '"detected_mounts":['
    local i
    for ((i = 0; i < ${#T_MOUNT[@]}; i++)); do
      ((i > 0)) && printf ','
      printf '{"role":%s,"mount":%s,"device":%s,"backing_disks":%s,"fstype":%s,"size_bytes":%s,"avail_bytes":%s,"media_class":%s,"media_label":%s,"model":%s,"link":%s,"writable":%s}' \
        "$(json_str "${T_ROLE[i]}")" "$(json_str "${T_MOUNT[i]}")" "$(json_str "${T_SRC[i]}")" \
        "$(json_str "${T_BACKING[i]}")" "$(json_str "${T_FSTYPE[i]}")" \
        "$(json_num "${T_SIZE_B[i]}")" "$(json_num "${T_AVAIL_B[i]}")" \
        "$(json_str "${T_MEDIA[i]}")" "$(json_str "${T_MEDIA_LABEL[i]}")" \
        "$(json_str "${T_MODEL[i]}")" "$(json_str "${T_LINK[i]}")" \
        "$( ((T_WRITABLE[i] == 1)) && echo true || echo false )"
    done
    printf '],'

    # Skipped / unmounted disks
    printf '"skipped_disks":['
    for ((i = 0; i < ${#S_DEV[@]}; i++)); do
      ((i > 0)) && printf ','
      printf '{"role":%s,"device":%s,"mount":%s,"fstype":%s,"size_bytes":%s,"media_label":%s,"model":%s}' \
        "$(json_str "${S_ROLE[i]}")" "$(json_str "${S_DEV[i]}")" "$(json_str "${S_MOUNT[i]}")" \
        "$(json_str "${S_FSTYPE[i]}")" "$(json_num "${S_SIZE_B[i]}")" \
        "$(json_str "${S_MEDIA_LABEL[i]}")" "$(json_str "${S_MODEL[i]}")"
    done
    printf '],'

    # Benchmark results
    printf '"results":['
    local ti w first_w
    for ((i = 0; i < ${#R_TIDX[@]}; i++)); do
      ti="${R_TIDX[i]}"
      ((i > 0)) && printf ','
      printf '{'
      printf '"role":%s,"mount":%s,"device":%s,"backing_disks":%s,"fstype":%s,' \
        "$(json_str "${T_ROLE[ti]}")" "$(json_str "${T_MOUNT[ti]}")" "$(json_str "${T_SRC[ti]}")" \
        "$(json_str "${T_BACKING[ti]}")" "$(json_str "${T_FSTYPE[ti]}")"
      printf '"size_bytes":%s,"avail_bytes":%s,"media_class":%s,"media_label":%s,"model":%s,' \
        "$(json_num "${T_SIZE_B[ti]}")" "$(json_num "${T_AVAIL_B[ti]}")" \
        "$(json_str "${T_MEDIA[ti]}")" "$(json_str "${T_MEDIA_LABEL[ti]}")" "$(json_str "${T_MODEL[ti]}")"
      printf '"engine":%s,"direct_io":%s,"test_file_mb":%s,' \
        "$(json_str "${R_ENGINE[i]}")" "$( ((R_DIRECT[i] == 1)) && echo true || echo false )" "$(json_num "${R_TEST_MB[i]}")"
      printf '"tests":{'
      printf '"seq_1m_qd8":{"read_mbps":%s,"write_mbps":%s,"read_lat_ms":%s,"write_lat_ms":%s},' \
        "$(json_num "${R_SEQ8_R[i]}")" "$(json_num "${R_SEQ8_W[i]}")" "$(json_num "${R_SEQ8_RLAT[i]}")" "$(json_num "${R_SEQ8_WLAT[i]}")"
      printf '"seq_1m_qd1":{"read_mbps":%s,"write_mbps":%s},' \
        "$(json_num "${R_SEQ1_R[i]}")" "$(json_num "${R_SEQ1_W[i]}")"
      printf '"rand_4k_qd1":{"read_iops":%s,"read_mbps":%s,"read_lat_avg_ms":%s,"read_lat_p99_ms":%s,"write_iops":%s,"write_mbps":%s,"write_lat_avg_ms":%s,"write_lat_p99_ms":%s},' \
        "$(json_num "${R_R4Q1_RI[i]}")" "$(json_num "${R_R4Q1_RM[i]}")" "$(json_num "${R_R4Q1_RL[i]}")" "$(json_num "${R_R4Q1_RP99[i]}")" \
        "$(json_num "${R_R4Q1_WI[i]}")" "$(json_num "${R_R4Q1_WM[i]}")" "$(json_num "${R_R4Q1_WL[i]}")" "$(json_num "${R_R4Q1_WP99[i]}")"
      printf '"rand_4k_qd32":{"read_iops":%s,"read_mbps":%s,"read_lat_p99_ms":%s,"write_iops":%s,"write_mbps":%s,"write_lat_p99_ms":%s},' \
        "$(json_num "${R_R4Q32_RI[i]}")" "$(json_num "${R_R4Q32_RM[i]}")" "$(json_num "${R_R4Q32_RP99[i]}")" \
        "$(json_num "${R_R4Q32_WI[i]}")" "$(json_num "${R_R4Q32_WM[i]}")" "$(json_num "${R_R4Q32_WP99[i]}")"
      printf '"mix_4k_70_30":{"read_iops":%s,"read_mbps":%s,"write_iops":%s,"write_mbps":%s,"total_iops":%s,"p99_ms":%s},' \
        "$(json_num "${R_MIX_RI[i]}")" "$(json_num "${R_MIX_RM[i]}")" "$(json_num "${R_MIX_WI[i]}")" "$(json_num "${R_MIX_WM[i]}")" \
        "$(json_num "${R_MIX_TOT[i]}")" "$(json_num "${R_MIX_P99[i]}")"
      printf '"sync_4k_qd1":{"iops":%s,"mbps":%s,"lat_avg_ms":%s,"lat_p99_ms":%s},' \
        "$(json_num "${R_SYNC_IOPS[i]}")" "$(json_num "${R_SYNC_MB[i]}")" "$(json_num "${R_SYNC_AVG[i]}")" "$(json_num "${R_SYNC_P99[i]}")"
      printf '"mix_64k_50_50":{"read_mbps":%s,"write_mbps":%s,"read_iops":%s,"write_iops":%s},' \
        "$(json_num "${R_R64_RM[i]}")" "$(json_num "${R_R64_WM[i]}")" "$(json_num "${R_R64_RI[i]}")" "$(json_num "${R_R64_WI[i]}")"
      printf '"sustained_write":{"start_mbps":%s,"tail_mbps":%s,"min_mbps":%s,"drop_pct":%s,"cv_pct":%s}' \
        "$(json_num "${R_SUS_START[i]}")" "$(json_num "${R_SUS_TAIL[i]}")" "$(json_num "${R_SUS_MIN[i]}")" \
        "$(json_num "${R_SUS_DROP[i]}")" "$(json_num "${R_SUS_CV[i]}")"
      printf '},'
      printf '"assessment":{"grade":%s,"estimated":%s,"class_verdict":%s,"inferred_tier":%s,"warnings":[' \
        "$(json_str "${R_GRADE[i]}")" "$( ((R_EST[i] == 1)) && echo true || echo false )" \
        "$(json_str "${R_CLASS_VERDICT[i]}")" "$(json_str "${R_INFERRED[i]}")"
      first_w=1
      if [[ -n "${R_WARNINGS[i]}" ]]; then
        IFS=',' read -ra _jw <<<"${R_WARNINGS[i]}"
        for w in "${_jw[@]}"; do
          [[ -z "$w" ]] && continue
          ((first_w == 0)) && printf ','
          printf '%s' "$(json_str "$w")"
          first_w=0
        done
      fi
      printf '],"suitability":{"database_oltp":%s,"os_containers_vm":%s,"web_apps":%s,"media_backup":%s,"cold_pt":%s}},' \
        "$(json_str "${R_SUIT_DB[i]}")" "$(json_str "${R_SUIT_OS[i]}")" "$(json_str "${R_SUIT_WEB[i]}")" \
        "$(json_str "${R_SUIT_MEDIA[i]}")" "$(json_str "${R_SUIT_COLD[i]}")"
      printf '"written_bytes":%s,"elapsed_sec":%s' "$(json_num "${R_WRITTEN_B[i]}")" "$(json_num "${R_ELAPSED[i]}")"
      printf '}'
    done
    printf '],'
    printf '"totals":{"written_bytes":%s,"elapsed_sec":%s}' "$(json_num "$TOTAL_WRITTEN_BYTES")" "$(json_num "$elapsed")"
    printf '}\n'
  } >&3
}

# ---------- arg parsing ----------
parse_size_mb() {
  local raw="${1^^}"
  if [[ "$raw" =~ ^([0-9]+)G(B|IB)?$ ]]; then
    echo $((BASH_REMATCH[1] * 1024))
  elif [[ "$raw" =~ ^([0-9]+)M(B|IB)?$ ]]; then
    echo "${BASH_REMATCH[1]}"
  elif [[ "$raw" =~ ^[0-9]+$ ]]; then
    echo "$raw"
  else
    echo 0
  fi
}

need_arg() {
  [[ -n "${2:-}" ]] || { err "Missing value for $1"; exit 1; }
}

parse_args() {
  # Env defaults
  [[ -n "${DISK_ENGINE:-}" ]] && ENGINE_REQ="${DISK_ENGINE,,}"
  if [[ -n "${DISK_SIZE:-}" ]]; then
    SIZE_OVERRIDE_MB="$(parse_size_mb "$DISK_SIZE")"
  fi
  if [[ -n "${DISK_TIME:-}" && "${DISK_TIME}" =~ ^[0-9]+$ ]]; then
    TIME_OVERRIDE_SEC="$DISK_TIME"
  fi

  while (($# > 0)); do
    case "$1" in
      -q|--quick)         PROFILE="quick" ;;
      --full|--sustained) PROFILE="full" ;;
      --path)             need_arg "$1" "${2:-}"; CUSTOM_PATHS+=("$2"); shift ;;
      --sys-only)         SYS_ONLY=true ;;
      --data-only)        DATA_ONLY=true ;;
      -a|--all)           ALL_DISKS=true ;;
      -l|--list)          LIST_ONLY=true ;;
      --engine)
        need_arg "$1" "${2:-}"
        case "${2,,}" in
          fio|dd|auto) ENGINE_REQ="${2,,}" ;;
          *) err "Invalid --engine: $2 (expected fio | dd | auto)"; exit 1 ;;
        esac
        shift
        ;;
      --size)
        need_arg "$1" "${2:-}"
        SIZE_OVERRIDE_MB="$(parse_size_mb "$2")"
        if ((SIZE_OVERRIDE_MB < 32)); then
          err "Invalid --size: $2 (minimum 32M)"
          exit 1
        fi
        shift
        ;;
      -t|--time)
        need_arg "$1" "${2:-}"
        if [[ ! "$2" =~ ^[0-9]+$ || "$2" -lt 1 || "$2" -gt 300 ]]; then
          err "Invalid --time: $2 (1..300 seconds)"
          exit 1
        fi
        TIME_OVERRIDE_SEC="$2"
        shift
        ;;
      -cn|--chinese)      LANG_MODE="zh" ;;
      -us|--english)      LANG_MODE="en" ;;
      -j|--json)          JSON_MODE=true ;;
      -y|--yes)           AUTO_YES=true ;;
      --no-install)       NO_INSTALL=true ;;
      --cleanup)          CLEANUP_MODE="yes" ;;
      --keep-packages)    CLEANUP_MODE="no" ;;
      --no-clear)         NO_CLEAR=true ;;
      --no-color)         NO_COLOR_FLAG=true ;;
      -h|--help)          usage; exit 0 ;;
      -v|--version)       echo "DISK v${VERSION}"; exit 0 ;;
      *)
        err "Unknown option: $1 (try -h)"
        exit 1
        ;;
    esac
    shift
  done

  if $SYS_ONLY && $DATA_ONLY; then
    err "Cannot combine --sys-only and --data-only"
    exit 1
  fi
}

main() {
  parse_args "$@"

  if $JSON_MODE; then exec 3>&1 1>&2; else exec 3>&1; fi
  setup_colors
  trap cleanup EXIT
  trap 'on_interrupt 130' INT
  trap 'on_interrupt 143' TERM

  collect_host_info
  discover_storage

  if $LIST_ONLY; then
    print_header
    print_discovery_table
    $JSON_MODE && emit_json 0
    exit 0
  fi

  ensure_engine || exit 1
  STATUS_FILE="$(mktemp "${TMPDIR:-/tmp}/disk-status.XXXXXX" 2>/dev/null || echo "")"

  clear_screen
  print_header
  print_discovery_table

  local sel_rc=0
  select_targets || sel_rc=$?
  if ((sel_rc == 2)); then
    info "$(T "Cancelled." "已取消。")"
    exit 0
  elif ((sel_rc != 0)); then
    exit 1
  fi

  RUN_START=$SECONDS
  local total=${#SELECTED_IDX[@]} pos=0 tidx ok_cnt=0
  for tidx in "${SELECTED_IDX[@]}"; do
    pos=$((pos + 1))
    if benchmark_one_target "$tidx" "$pos" "$total"; then
      ok_cnt=$((ok_cnt + 1))
    fi
  done

  local elapsed=$((SECONDS - RUN_START))
  print_summary "$elapsed"
  $JSON_MODE && emit_json "$elapsed"
  maybe_cleanup_packages

  ((ok_cnt > 0)) && exit 0
  exit 1
}

main "$@"
