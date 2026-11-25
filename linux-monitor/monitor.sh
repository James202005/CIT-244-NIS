#!/usr/bin/env bash
#
# monitor.sh - Linux System Performance Monitor (collector + live TUI)
# -------------------------------------------------------------
# Part 1 of the final project: monitors CPU, memory, disk space, disk I/O,
# and network usage at a fixed interval, appending one timestamped line per
# reading to a log file (the data source for analyze.py).
#
# Log line format (human-readable aligned columns, also parsed by analyze.py):
#   YYYY-MM-DD HH:MM:SS | OK    | CPU:  12.3% | Memory:  45.1% | Disk:  71% | Disk I/O:     24.5 KB/s | Download:     12.4 KB/s | Upload:      3.1 KB/s | Top CPU: python3 (11.2%) | Top Memory: firefox (18.4%)
# Lines starting with '#' are comments and are ignored by analyze.py.
#
# No root privileges required: all data comes from /proc and standard
# user-land tools (df, ps, sort, date, awk).
# -------------------------------------------------------------

set -u

PROG="${0##*/}"
SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"
DEFAULT_LOG_DIR="$SCRIPT_DIR/logs"

INTERVAL=5            # seconds between readings
RUN_STAMP="$(date '+%Y-%m-%d_%H-%M-%S')"
LOGFILE="$DEFAULT_LOG_DIR/monitor_${RUN_STAMP}.log"
COUNT=0               # 0 = run until Ctrl+C
MOUNT="/"             # mount point whose disk usage is tracked
IFACE=""              # network interface; empty = auto-detect
CONFIG_FILE=""        # thresholds.conf path (optional; auto-loaded if present)
CONFIG_EXPLICIT=0
UI_MODE=0             # 1 = live-refreshing Task Manager dashboard
QUIET=0               # 1 = suppress terminal output (useful for cron/background)
NOTIFY=0              # 1 = send Linux desktop notification (notify-send) on ALERT
MAX_LOG_MB=0          # manual archiving by default; set via --max-size MB for auto-zip rotation
LAST_NOTIFY_SEC=0

# Display thresholds (overridden by thresholds.conf when loaded)
T_CPU=90
T_MEM=85
T_DISK=90
T_DISK_IO=""
T_NET_IN=""
T_NET_OUT=""

die()  { printf '%s: error: %s\n' "$PROG" "$*" >&2; exit 1; }
warn() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }

usage() {
  cat <<EOF
Usage: $PROG [OPTIONS]

Collect CPU, memory, disk space, disk I/O, and network usage every SECONDS
and append one timestamped reading per line to LOGFILE. Runs until COUNT
readings are taken or until Ctrl+C (COUNT=0 means run forever).

Options:
  -i, --interval SECONDS  sampling interval in seconds (default: $INTERVAL, min: 1)
  -l, --log LOGFILE       log file path (default: logs/monitor_YYYY-MM-DD_HH-MM-SS.log)
  -c, --count COUNT       number of readings to collect, 0 = unlimited (default: 0)
  -n, --iface IFACE       network interface to monitor (default: first non-loopback)
  -m, --mount MOUNT       mount point for disk usage (default: /)
  -f, --config FILE       threshold config file (default: thresholds.conf if present)
  -u, --ui                live Task-Manager dashboard with bars and top processes
  -q, --quiet             suppress terminal output (logging only; good for cron)
  --notify                show Linux desktop alert popup on CRITICAL spikes (opt-in)
  --max-size MB           optional auto-zip rotation when log exceeds MB (default: 0 = manual)
  -h, --help              show this help text

Examples:
  $PROG -i 5 -l system.log                # sample every 5s until Ctrl+C
  $PROG -i 2 -u -l system.log             # live Task Manager dashboard
  $PROG -i 2 -c 30 -f thresholds.conf     # 30 readings with shared thresholds
  $PROG -i 5 -c 12 -q -l /tmp/cron.log    # quiet batch run (e.g. from cron)
EOF
}

# ---------- config loader (shares thresholds.conf with analyze.py) ----------

load_config() {
  local cfg="$1" lineno=0 raw line name val
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    lineno=$(( lineno + 1 ))
    line="${raw%%#*}"
    line="$(printf '%s' "$line" | awk '{$1=$1; print}')"
    [[ -z "$line" ]] && continue
    if [[ "$line" != *=* ]]; then
      warn "${cfg}:${lineno}: ignoring malformed line '${raw}'"
      continue
    fi
    name="$(printf '%s' "${line%%=*}" | awk '{$1=$1; print}')"
    val="$(printf '%s' "${line#*=}" | awk '{$1=$1; print}')"
    if ! [[ "$val" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      warn "${cfg}:${lineno}: ignoring invalid value '${val}' for '${name}'"
      continue
    fi
    case "$name" in
      cpu)     T_CPU="$val" ;;
      mem)     T_MEM="$val" ;;
      disk)    T_DISK="$val" ;;
      disk_io) T_DISK_IO="$val" ;;
      net_in)  T_NET_IN="$val" ;;
      net_out) T_NET_OUT="$val" ;;
      *)       warn "${cfg}:${lineno}: unknown metric '${name}'" ;;
    esac
  done < "$cfg"
}

# ---------- metric collectors (all read /proc or standard tools) ----------

# Current epoch milliseconds (for accurate rate deltas under heavy load)
now_ms() {
  local ms
  ms=$(date +%s%3N 2>/dev/null || true)
  if [[ "$ms" =~ ^[0-9]+$ ]]; then
    printf '%s' "$ms"
  else
    printf '%s000' "$(date +%s)"
  fi
}

# Print "total idle" jiffies from the aggregate cpu line of /proc/stat
read_cpu() {
  awk '/^cpu / { idle=$5+$6;
                 total=$2+$3+$4+$5+$6+$7+$8+$9;
                 print total, idle }' /proc/stat
}

# Memory used % from /proc/meminfo (MemAvailable is the honest "free" number)
mem_usage() {
  awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2}
       END{ if (t>0) printf "%.1f", (t-a)*100/t; else printf "0.0" }' /proc/meminfo
}

# Disk used % for a mount point, via df -P (POSIX mode: one line, no wrapping)
disk_usage() {
  df -P "$1" 2>/dev/null | awk 'NR==2 { gsub(/%/,"", $5); print $5 }'
}

# Total sectors (read + written) across whole block devices from /proc/diskstats.
# Matches whole disks only (sdX, vdX, xvdX, hdX, nvmeXnY, mmcblkX) to avoid
# double-counting partitions or device-mapper layers.
read_disk_sectors() {
  if [[ ! -r /proc/diskstats ]]; then
    printf '0'
    return
  fi
  awk '$3 ~ /^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)$/ {
         sum += $6 + $10
       }
       END { printf "%.0f", sum + 0 }' /proc/diskstats
}

# Shared parser for /proc/net/dev lines: trims leading whitespace, splits
# into whitespace-separated columns, strips the trailing ':' from the name.
_dev_fields() {
  awk -v ifc="$1" '{
    line = $0
    sub(/^[ \t]+/, "", line)
    split(line, a, /[ \t]+/)
    iface = a[1]; sub(/:$/, "", iface)
    if (NR > 2 && (ifc == "" || iface == ifc) && iface != "")
      print iface, a[2], a[10]
  }' /proc/net/dev
}

# First non-loopback interface that carries counters (fallback to lo if none)
detect_iface() {
  local iface
  iface=$(_dev_fields "" | awk '$1 != "lo" { print $1; exit }')
  if [[ -z "$iface" ]]; then
    iface=$(_dev_fields "" | awk '{ print $1; exit }')
  fi
  printf '%s' "$iface"
}

# "rx_bytes tx_bytes" for an interface from /proc/net/dev
net_read() {
  _dev_fields "$1" | awk '{ print $2, $3 }'
}

# Top CPU and top MEM processes in plain readable form: "name (pct%)"
# Normalizes per-process CPU% across total cores (0-100% machine scale),
# translates cryptic Firefox thread names (MainThread, Isolated Web Co, etc.),
# and excludes short-lived CLI helper utilities.
read_top_procs() {
  local cores
  cores=$(nproc 2>/dev/null || echo 1)
  (( cores >= 1 )) || cores=1
  ps -eo pid=,pcpu=,pmem=,comm= 2>/dev/null | awk -v self="$$" -v cores="$cores" '
    function clean_name(c,   lc) {
      lc = tolower(c)
      if (lc == "x-www-browser" || lc == "mainthread" || lc ~ /^(isolated web|privileged con|web content|socket process|utility process|rdd process)/)
        return "firefox"
      return c
    }
    {
      pid = $1
      cpu = ($2 + 0) / cores
      if (cpu > 100) cpu = 100
      mem = $3 + 0
      cmd = $0
      sub(/^[ \t]*[0-9]+[ \t]+[0-9.]+[ \t]+[0-9.]+[ \t]+/, "", cmd)
      gsub(/^[ \t]+|[ \t\r\n]+$/, "", cmd)
      gsub(/\|/, "_", cmd)
      if (pid == self || cmd ~ /^(ps|awk|gawk|mawk|sort|head|tail|grep|sed|wc|date|df|sleep)$/) next
      cmd = clean_name(cmd)
      if (cpu > max_c || !seen_c) { max_c = cpu; top_c = sprintf("%s (%.1f%%)", cmd, cpu); seen_c = 1 }
      if (mem > max_m || !seen_m) { max_m = mem; top_m = sprintf("%s (%.1f%%)", cmd, mem); seen_m = 1 }
    }
    END {
      if (!seen_c) top_c = "none (0.0%)"
      if (!seen_m) top_m = "none (0.0%)"
      printf "%s\t%s\n", top_c, top_m
    }'
}

# Formatted system uptime & load average for Task Manager header
read_uptime_load() {
  local load up_s days hrs mins
  load=$(awk '{ printf "%s, %s, %s", $1, $2, $3 }' /proc/loadavg 2>/dev/null || printf 'n/a')
  up_s=$(awk '{ printf "%d", $1 }' /proc/uptime 2>/dev/null || printf '0')
  days=$(( up_s / 86400 ))
  hrs=$(( (up_s % 86400) / 3600 ))
  mins=$(( (up_s % 3600) / 60 ))
  printf 'up %dd %02dh %02dm | load: %s' "$days" "$hrs" "$mins" "$load"
}

# ---------- display helpers ----------

# Choose color for an individual metric value against its threshold
metric_color() {
  local val="$1" thr="$2"
  if [[ -z "$thr" ]]; then
    printf '%s' "$GRN"
    return
  fi
  awk -v v="$val" -v t="$thr" -v r="$RED" -v y="$YEL" -v g="$GRN" '
    BEGIN {
      if (t > 0 && v >= t)          printf "%s", r
      else if (t > 0 && v >= t*0.8) printf "%s", y
      else                          printf "%s", g
    }'
}

# Draw an ASCII/UTF-8 usage bar of fixed width for percentages (0..100)
draw_bar() {
  local pct="$1" width="${2:-24}" fill_ch="#" empty_ch="-"
  if [[ "${LC_ALL:-${LANG:-}}" =~ [Uu][Tt][Ff]-?8 ]]; then
    fill_ch="█"; empty_ch="░"
  fi
  awk -v p="$pct" -v w="$width" -v f="$fill_ch" -v e="$empty_ch" '
    BEGIN {
      if (p < 0) p = 0; if (p > 100) p = 100
      n = int((p * w / 100) + 0.5)
      printf "["
      for (i = 0; i < w; i++) printf "%s", (i < n ? f : e)
      printf "]"
    }'
}

# Render live-refreshing Task Manager screen
render_ui() {
  local ts="$1" cpu="$2" mem="$3" disk="$4" dio="$5" nin="$6" nout="$7"
  local c_cpu="$8" c_mem="$9" c_dsk="${10}" c_dio="${11}" c_nin="${12}" c_nout="${13}"
  local alerts="${14}"
  local host up_info bar_cpu bar_mem bar_dsk

  host=$(hostname 2>/dev/null || printf 'linux')
  up_info=$(read_uptime_load)
  bar_cpu=$(draw_bar "$cpu" 24)
  bar_mem=$(draw_bar "$mem" 24)
  bar_dsk=$(draw_bar "$disk" 24)

  # Move cursor to top-left and clear to bottom (avoids flicker vs full clear)
  printf '\033[H\033[J'
  printf '%s========================================================================%s\n' "$CYN" "$RST"
  printf '%s  LINUX SYSTEM PERFORMANCE MONITOR  %s(%s)  [%s]\n' "$BLD" "$RST" "$host" "$ts"
  printf '  %s\n' "$up_info"
  printf '  Log: %s | Interval: %ss | Sample #%d | iface: %s | mount: %s\n' \
         "$LOGFILE" "$INTERVAL" "$((n + 1))" "$IFACE" "$MOUNT"
  printf '%s========================================================================%s\n' "$CYN" "$RST"
  printf '\n'
  printf '  %-10s %s%s %6s%%%s   (limit: %s%%)\n' \
         "CPU" "$c_cpu" "$bar_cpu" "$cpu" "$RST" "${T_CPU:-n/a}"
  printf '  %-10s %s%s %6s%%%s   (limit: %s%%)\n' \
         "Memory" "$c_mem" "$bar_mem" "$mem" "$RST" "${T_MEM:-n/a}"
  printf '  %-10s %s%s %6s%%%s   (limit: %s%%)\n' \
         "Disk ($MOUNT)" "$c_dsk" "$bar_dsk" "$disk" "$RST" "${T_DISK:-n/a}"
  printf '\n'
  printf '  Disk I/O : %s%9s KB/s%s    Net In: %s%9s KB/s%s    Net Out: %s%9s KB/s%s\n' \
         "$c_dio" "$dio" "$RST" "$c_nin" "$nin" "$RST" "$c_nout" "$nout" "$RST"

  if [[ -n "$alerts" ]]; then
    printf '\n  %s[ALERT] Threshold exceeded: %s%s\n' "$RED" "$alerts" "$RST"
  else
    printf '\n  %s[OK] All threshold checks normal%s\n' "$GRN" "$RST"
  fi

  local cores
  cores=$(nproc 2>/dev/null || echo 1)
  (( cores >= 1 )) || cores=1

  printf '\n%s--- Top 5 Processes by CPU (ps + sort) ---------------------------------%s\n' "$CYN" "$RST"
  printf '  %-8s %-12s %7s %7s  %s\n' "PID" "USER" "CPU%" "MEM%" "COMMAND"
  ps -eo pid=,user=,pcpu=,pmem=,comm= 2>/dev/null \
    | awk -v self="$$" -v cores="$cores" '{
        pid = $1; usr = $2; c = ($3 + 0) / cores; if (c > 100) c = 100; m = $4 + 0
        cmd = $0
        sub(/^[ \t]*[0-9]+[ \t]+[^ \t]+[ \t]+[0-9.]+[ \t]+[0-9.]+[ \t]+/, "", cmd)
        if (pid == self || cmd ~ /^(ps|awk|gawk|mawk|sort|head|tail|grep|sed|wc|date|df|sleep)$/) next
        lc = tolower(cmd)
        if (lc == "x-www-browser" || lc == "mainthread" || lc ~ /^(isolated web|privileged con|web content|socket process|utility process|rdd process)/)
          cmd = "firefox (" cmd ")"
        printf "%s\t%s\t%.1f\t%.1f\t%s\n", pid, usr, c, m, cmd
      }' \
    | sort -t$'\t' -k3 -nr | head -n 5 \
    | awk -F'\t' '{ printf "  %-8s %-12.12s %6.1f%% %6.1f%%  %s\n", $1, $2, $3, $4, $5 }'

  printf '\n%s--- Top 5 Processes by Memory (ps + sort) ------------------------------%s\n' "$CYN" "$RST"
  printf '  %-8s %-12s %7s %7s  %s\n' "PID" "USER" "CPU%" "MEM%" "COMMAND"
  ps -eo pid=,user=,pcpu=,pmem=,comm= 2>/dev/null \
    | awk -v self="$$" -v cores="$cores" '{
        pid = $1; usr = $2; c = ($3 + 0) / cores; if (c > 100) c = 100; m = $4 + 0
        cmd = $0
        sub(/^[ \t]*[0-9]+[ \t]+[^ \t]+[ \t]+[0-9.]+[ \t]+[0-9.]+[ \t]+/, "", cmd)
        if (pid == self || cmd ~ /^(ps|awk|gawk|mawk|sort|head|tail|grep|sed|wc|date|df|sleep)$/) next
        lc = tolower(cmd)
        if (lc == "x-www-browser" || lc == "mainthread" || lc ~ /^(isolated web|privileged con|web content|socket process|utility process|rdd process)/)
          cmd = "firefox (" cmd ")"
        printf "%s\t%s\t%.1f\t%.1f\t%s\n", pid, usr, c, m, cmd
      }' \
    | sort -t$'\t' -k4 -nr | head -n 5 \
    | awk -F'\t' '{ printf "  %-8s %-12.12s %6.1f%% %6.1f%%  %s\n", $1, $2, $3, $4, $5 }'

  printf '\n  Press q or Ctrl+C to stop.\n'
}

# Wait INTERVAL seconds; in interactive terminals also lets 'q' stop cleanly
wait_interval() {
  local secs="$1"
  if (( ! QUIET )) && [[ -t 0 && -t 1 ]]; then
    local end=$(( SECONDS + secs )) key="" rem rc
    while (( SECONDS < end )); do
      rem=$(( end - SECONDS ))
      rc=0
      read -rsn1 -t "$rem" key 2>/dev/null || rc=$?
      if (( rc == 0 )); then
        if [[ "$key" == "q" || "$key" == "Q" ]]; then
          return 1
        fi
      elif (( rc <= 128 )); then
        # EOF or non-timeout read error -> fall back to plain sleep
        sleep "$rem"
        break
      fi
    done
  else
    sleep "$secs"
  fi
  return 0
}

# ---------- option parsing with validation ----------

while (( $# > 0 )); do
  case "$1" in
    -h|--help)
      usage; exit 0 ;;
    -i|--interval)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ "$2" =~ ^[0-9]+$ ]] && (( 10#$2 >= 1 )) \
        || die "$1 requires a positive integer (got '$2')"
      INTERVAL=$(( 10#$2 )); shift 2 ;;
    --interval=*)
      val="${1#*=}"
      [[ "$val" =~ ^[0-9]+$ ]] && (( 10#$val >= 1 )) \
        || die "--interval requires a positive integer (got '$val')"
      INTERVAL=$(( 10#$val )); shift ;;
    -l|--log)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ -n "$2" ]] || die "$1 requires a non-empty path"
      LOGFILE="$2"; shift 2 ;;
    --log=*)
      val="${1#*=}"
      [[ -n "$val" ]] || die "--log requires a non-empty path"
      LOGFILE="$val"; shift ;;
    -c|--count)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ "$2" =~ ^[0-9]+$ ]] || die "$1 requires a non-negative integer (got '$2')"
      COUNT=$(( 10#$2 )); shift 2 ;;
    --count=*)
      val="${1#*=}"
      [[ "$val" =~ ^[0-9]+$ ]] || die "--count requires a non-negative integer (got '$val')"
      COUNT=$(( 10#$val )); shift ;;
    -n|--iface)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ -n "$2" ]] || die "$1 requires an interface name"
      IFACE="$2"; shift 2 ;;
    --iface=*)
      val="${1#*=}"
      [[ -n "$val" ]] || die "--iface requires an interface name"
      IFACE="$val"; shift ;;
    -m|--mount)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ -d "$2" ]] || die "mount point '$2' does not exist"
      MOUNT="$2"; shift 2 ;;
    --mount=*)
      val="${1#*=}"
      [[ -d "$val" ]] || die "mount point '$val' does not exist"
      MOUNT="$val"; shift ;;
    -f|--config)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ -n "$2" ]] || die "$1 requires a file path"
      CONFIG_FILE="$2"; CONFIG_EXPLICIT=1; shift 2 ;;
    --config=*)
      val="${1#*=}"
      [[ -n "$val" ]] || die "--config requires a file path"
      CONFIG_FILE="$val"; CONFIG_EXPLICIT=1; shift ;;
    -u|--ui)
      UI_MODE=1; shift ;;
    -q|--quiet)
      QUIET=1; shift ;;
    --notify)
      NOTIFY=1; shift ;;
    --max-size)
      (( $# >= 2 )) || die "option $1 requires an argument"
      [[ "$2" =~ ^[0-9]+$ ]] || die "$1 requires a non-negative integer MB (got '$2')"
      MAX_LOG_MB=$(( 10#$2 )); shift 2 ;;
    --max-size=*)
      val="${1#*=}"
      [[ "$val" =~ ^[0-9]+$ ]] || die "--max-size requires a non-negative integer MB (got '$val')"
      MAX_LOG_MB=$(( 10#$val )); shift ;;
    -*)
      die "unknown option '$1' (use -h for help)" ;;
    *)
      die "unexpected argument '$1' (use -h for help)" ;;
  esac
done

# ---------- pre-flight checks ----------

if (( CONFIG_EXPLICIT )); then
  [[ -r "$CONFIG_FILE" ]] || die "cannot read config file '$CONFIG_FILE'"
  load_config "$CONFIG_FILE"
elif [[ -r "$SCRIPT_DIR/thresholds.conf" ]]; then
  CONFIG_FILE="$SCRIPT_DIR/thresholds.conf"
  load_config "$CONFIG_FILE"
fi

logdir=$(dirname -- "$LOGFILE")
mkdir -p -- "$logdir" 2>/dev/null || die "cannot create log directory '$logdir'"
[[ -d "$logdir" && -w "$logdir" ]] || die "cannot write log file to '$logdir'"
touch -- "$LOGFILE" 2>/dev/null || die "cannot create '$LOGFILE'"

[[ -n "$IFACE" ]] || IFACE=$(detect_iface)
[[ -n "$IFACE" ]] || die "no network interface found in /proc/net/dev"
grep -q "^ *${IFACE}:" /proc/net/dev || die "interface '$IFACE' not found in /proc/net/dev"

if (( UI_MODE && QUIET )); then
  UI_MODE=0
fi

# ---------- main collection loop ----------

n=0
cleanup() {
  if (( UI_MODE )) && [[ -t 1 ]]; then
    printf '\033[H\033[J\033[?25h'
  fi
}
trap cleanup EXIT
trap 'cleanup; (( QUIET || UI_MODE )) || printf "\nStopped by user. %d reading(s) written to %s\n" "$n" "$LOGFILE" >&2; exit 0' INT TERM

write_log_header() {
  {
    printf '# ==========================================================================================\n'
    printf '# Linux System Performance Log  |  Started: %s  |  Checks every %ss\n' \
           "$(date '+%F %T')" "$INTERVAL"
    printf '# Network adapter: %s  |  Disk drive: %s\n' "$IFACE" "$MOUNT"
    printf '# Status guide: OK = Normal  |  HIGH = Near alert limit  |  ALERT = Over alert limit\n'
    printf '# ==========================================================================================\n'
  } >> "$LOGFILE"
}

# Auto-archive LOGFILE into <logdir>/archives/archived_<name>_YYYY-MM-DD_HH-MM-SS.zip when too large
rotate_log_if_needed() {
  (( MAX_LOG_MB > 0 )) || return 0
  [[ -f "$LOGFILE" ]] || return 0
  local max_bytes=$(( MAX_LOG_MB * 1024 * 1024 ))
  local cur_bytes
  cur_bytes=$(wc -c < "$LOGFILE" 2>/dev/null || echo 0)
  (( cur_bytes >= max_bytes )) || return 0

  local dir base stem arch_dir stamp zpath
  dir=$(dirname -- "$LOGFILE")
  base=$(basename -- "$LOGFILE")
  stem="${base%.log}"
  arch_dir="$dir/archives"
  stamp=$(date '+%Y-%m-%d_%H-%M-%S')
  mkdir -p -- "$arch_dir" 2>/dev/null || return 0
  zpath="$arch_dir/archived_${stem}_${stamp}.zip"

  if command -v python3 >/dev/null 2>&1; then
    python3 -c "import sys, zipfile; zf=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); zf.write(sys.argv[2], arcname=sys.argv[3]); zf.close()" \
      "$zpath" "$LOGFILE" "archived_${stem}_${stamp}.log" 2>/dev/null \
      && : > "$LOGFILE" \
      && write_log_header
  else
    mv -f -- "$LOGFILE" "$arch_dir/archived_${stem}_${stamp}.log" 2>/dev/null \
      && write_log_header
  fi
}

# header comments in the log (human-readable banner; ignored by analyze.py)
rotate_log_if_needed
write_log_header

read -r pt pi <<< "$(read_cpu)"                # previous CPU jiffies
psec=$(read_disk_sectors)                      # previous disk sectors
read -r prx ptx <<< "$(net_read "$IFACE")" || die "cannot read counters for interface '$IFACE'"
prev_ms=$(now_ms)

# colors only when attached to a real terminal
if [[ -t 1 ]]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'
  CYN=$'\033[36m'; BLD=$'\033[1m';  RST=$'\033[0m'
else
  RED=""; YEL=""; GRN=""; CYN=""; BLD=""; RST=""
fi

if (( UI_MODE )) && [[ -t 1 ]]; then
  printf '\033[?25l'
elif (( ! QUIET )); then
  printf 'Logging to %s every %ss  (iface=%s, mount=%s%s). Press q or Ctrl+C to stop.\n' \
         "$LOGFILE" "$INTERVAL" "$IFACE" "$MOUNT" \
         "${CONFIG_FILE:+, config=$CONFIG_FILE}"
  printf '%-19s %8s %8s %7s %12s %21s\n' \
         "TIME" "CPU(%)" "MEM(%)" "DISK(%)" "DISK_IO" "NET in/out (KB/s)"
fi

while (( COUNT == 0 || n < COUNT )); do
  wait_interval "$INTERVAL" || break

  cur_ms=$(now_ms)
  elapsed=$(awk -v c="$cur_ms" -v p="$prev_ms" -v fb="$INTERVAL" \
            'BEGIN{ d=(c-p)/1000.0; if (d<=0.1) d=fb; printf "%.3f", d }')

  # --- CPU: usage over the delta between two /proc/stat snapshots ---
  read -r ct ci <<< "$(read_cpu)"
  cpu=$(awk -v pt="$pt" -v pi="$pi" -v ct="$ct" -v ci="$ci" \
        'BEGIN{ dt=ct-pt; if (dt<=0) { printf "0.0"; exit }
               printf "%.1f", (dt-(ci-pi))*100/dt }')

  # --- memory ---
  mem=$(mem_usage)

  # --- disk space & disk I/O throughput ---
  disk=$(disk_usage "$MOUNT")
  csec=$(read_disk_sectors)
  disk_io=$(awk -v c="$csec" -v p="$psec" -v t="$elapsed" \
            'BEGIN{ d=c-p; if (d<0) d=0; printf "%.1f", (d*0.5)/t }')

  # --- network: byte-counter delta over actual elapsed seconds ---
  read -r rx tx <<< "$(net_read "$IFACE")" || die "lost interface '$IFACE'"
  net_in=$(awk  -v c="$rx" -v p="$prx" -v t="$elapsed" \
           'BEGIN{ d=c-p; if (d<0) d=0; printf "%.1f", (d/1024.0)/t }')
  net_out=$(awk -v c="$tx" -v p="$ptx" -v t="$elapsed" \
            'BEGIN{ d=c-p; if (d<0) d=0; printf "%.1f", (d/1024.0)/t }')

  # --- top offending processes (CPU & MEM) ---
  IFS=$'\t' read -r top_cpu top_mem <<< "$(read_top_procs)"

  # --- per-metric status evaluation (used for both plain-English log status & display) ---
  c_cpu=$(metric_color "$cpu"     "$T_CPU")
  c_mem=$(metric_color "$mem"     "$T_MEM")
  c_dsk=$(metric_color "$disk"    "$T_DISK")
  c_dio=$(metric_color "$disk_io" "$T_DISK_IO")
  c_nin=$(metric_color "$net_in"  "$T_NET_IN")
  c_nout=$(metric_color "$net_out" "$T_NET_OUT")

  status_tag="OK"
  alerts=""
  [[ -n "$T_CPU"     ]] && awk -v v="$cpu"     -v t="$T_CPU"     'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }CPU=${cpu}%"; }
  [[ -n "$T_MEM"     ]] && awk -v v="$mem"     -v t="$T_MEM"     'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }Memory=${mem}%"; }
  [[ -n "$T_DISK"    ]] && awk -v v="$disk"    -v t="$T_DISK"    'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }Disk=${disk}%"; }
  [[ -n "$T_DISK_IO" ]] && awk -v v="$disk_io" -v t="$T_DISK_IO" 'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }Disk I/O=${disk_io}KB/s"; }
  [[ -n "$T_NET_IN"  ]] && awk -v v="$net_in"  -v t="$T_NET_IN"  'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }Download=${net_in}KB/s"; }
  [[ -n "$T_NET_OUT" ]] && awk -v v="$net_out" -v t="$T_NET_OUT" 'BEGIN{exit !(v>=t)}' && { status_tag="ALERT"; alerts="${alerts:+$alerts, }Upload=${net_out}KB/s"; }
  if [[ "$status_tag" == "OK" ]]; then
    { [[ -n "$T_CPU"  ]] && awk -v v="$cpu"  -v t="$T_CPU"  'BEGIN{exit !(t>0 && v>=t*0.8)}'; } && status_tag="HIGH"
    { [[ -n "$T_MEM"  ]] && awk -v v="$mem"  -v t="$T_MEM"  'BEGIN{exit !(t>0 && v>=t*0.8)}'; } && status_tag="HIGH"
    { [[ -n "$T_DISK" ]] && awk -v v="$disk" -v t="$T_DISK" 'BEGIN{exit !(t>0 && v>=t*0.8)}'; } && status_tag="HIGH"
  fi

  rotate_log_if_needed
  ts=$(date '+%F %T')
  line=$(printf '%s | %-5s | CPU: %5s%% | Memory: %5s%% | Disk: %3s%% | Disk I/O: %8s KB/s | Download: %8s KB/s | Upload: %8s KB/s | Top CPU: %s | Top Memory: %s' \
                "$ts" "$status_tag" "$cpu" "$mem" "$disk" "$disk_io" "$net_in" "$net_out" "$top_cpu" "$top_mem")
  printf '%s\n' "$line" >> "$LOGFILE" || die "write to '$LOGFILE' failed"

  # Optional desktop notification (opt-in via --notify, throttled to once per 30s)
  if (( NOTIFY )) && [[ "$status_tag" == "ALERT" ]] && command -v notify-send >/dev/null 2>&1; then
    if (( SECONDS - LAST_NOTIFY_SEC >= 30 || LAST_NOTIFY_SEC == 0 )); then
      notify-send -u critical "System Monitor Alert" "$alerts (Top app: $top_cpu)" 2>/dev/null || true
      LAST_NOTIFY_SEC=$SECONDS
    fi
  fi

  # --- per-metric live display ---
  if (( ! QUIET )); then
    if (( UI_MODE )); then
      render_ui "$ts" "$cpu" "$mem" "$disk" "$disk_io" "$net_in" "$net_out" \
                "$c_cpu" "$c_mem" "$c_dsk" "$c_dio" "$c_nin" "$c_nout" "$alerts"
    else
      printf '[%s] %-5s | CPU:%s%6s%%%s | Mem:%s%6s%%%s | Disk:%s%4s%%%s | Disk I/O:%s%8s KB/s%s | Down:%s%8s KB/s%s | Up:%s%8s KB/s%s\n' \
             "$ts" "$status_tag" \
             "$c_cpu" "$cpu" "$RST" \
             "$c_mem" "$mem" "$RST" \
             "$c_dsk" "$disk" "$RST" \
             "$c_dio" "$disk_io" "$RST" \
             "$c_nin" "$net_in" "$RST" \
             "$c_nout" "$net_out" "$RST"
    fi
  fi

  pt=$ct; pi=$ci; psec=$csec; prx=$rx; ptx=$tx; prev_ms=$cur_ms
  n=$(( n + 1 ))
done

(( QUIET || UI_MODE )) || printf 'Done. %d reading(s) written to %s\n' "$n" "$LOGFILE"
