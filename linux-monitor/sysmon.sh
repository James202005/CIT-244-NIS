#!/usr/bin/env bash
#
# sysmon.sh - Self-contained launcher & interactive menu for the
# Linux System Performance Monitor package.
#
# Organized into two clear main sections matching the project architecture:
#   1. Systems Monitoring  (Live Task Manager UI, Scrolling Monitor, Alert Limits)
#   2. Logs Analysis       (Anomaly Check, Activity Log Reader, Saved Reports, ZIP Archiving)
#
# All logs and reports are stored automatically inside the package's own
# logs/ and reports/ folders so users never need to type file paths.
#
set -u

PROG="${0##*/}"
SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"
LOG_DIR="$DIR/logs"
REPORT_DIR="$DIR/reports"
CONFIG="$DIR/thresholds.conf"
DEFAULT_LOG="$LOG_DIR/system_monitor.log"

mkdir -p -- "$LOG_DIR" "$REPORT_DIR" 2>/dev/null || true

# Colors when attached to a terminal
if [[ -t 1 ]]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'
  CYN=$'\033[36m'; BLD=$'\033[1m';  DIM=$'\033[2m'; RST=$'\033[0m'
else
  RED=""; YEL=""; GRN=""; CYN=""; BLD=""; DIM=""; RST=""
fi

usage() {
  cat <<EOF
Usage: $PROG [COMMAND [ARGS...]]

Self-contained launcher for the Linux System Performance Monitor.
Run with no arguments to open the guided menu with separate options for:
  1. Systems Monitoring
  2. Logs Analysis

All logs and reports are automatically stored inside:
  Logs    : $LOG_DIR
  Reports : $REPORT_DIR

Commands:
  (none)                  Open the interactive main menu
  ui [ARGS...]            Start live Task Manager dashboard (default: 2s)
  monitor [ARGS...]       Start scrolling monitor (default: 5s)
  analyze [ARGS...]       Analyze the newest log automatically (or pass flags)
  apps                    Show App Resource Summary & close heavy unused apps
  archive                 Zip active logs into logs/archives/
  thresholds              View / edit alert limits interactively
  demo                    Run the 45-second automated demo
  test                    Run the automated test suite
  -h, --help              Show this help text

Examples:
  bash $PROG              # open the interactive menu
  bash $PROG ui           # terminal Task Manager dashboard
  bash $PROG analyze      # one-command anomaly check on latest log
  bash $PROG demo         # run full automated demo
EOF
}

pause_prompt() {
  printf '\n%sPress Enter to continue...%s' "$DIM" "$RST"
  local _dummy=""
  read -r _dummy || true
}

clear_screen() {
  if [[ -t 1 ]]; then
    printf '\033[H\033[2J'
  fi
}

rel_path() {
  local p="$1"
  if [[ "$p" == "$DIR/"* ]]; then
    printf '%s' "${p#"$DIR/"}"
  else
    printf '%s' "$p"
  fi
}

prompt_default() {
  local label="$1" def="$2" input=""
  printf '  %s [%s]: ' "$label" "$def"
  read -r input || true
  if [[ -z "$input" ]]; then
    REPLY="$def"
  else
    REPLY="$input"
  fi
}

thresholds_summary() {
  if [[ ! -r "$CONFIG" ]]; then
    printf 'CPU>90%%, Memory>85%%, Disk>90%%'
    return
  fi
  awk '
    {
      sub(/#.*/, "")
      gsub(/^[ \t]+|[ \t]+$/, "")
      if ($0 == "" || index($0, "=") == 0) next
      split($0, a, "=")
      k = a[1]; v = a[2]
      gsub(/[ \t]+/, "", k); gsub(/[ \t]+/, "", v)
      unit = (k == "cpu" || k == "mem" || k == "disk") ? "%" : "KB/s"
      out = out (out ? ", " : "") k ">" v unit
    }
    END { print (out ? out : "baseline only") }
  ' "$CONFIG"
}

# Discover active logs sorted newest-first so default [1] is always the latest log
discover_logs() {
  LOG_FILES=()
  local f
  while IFS= read -r f; do
    [[ -n "$f" && -f "$f" && -s "$f" ]] && LOG_FILES+=("$f")
  done < <(ls -1t "$LOG_DIR"/*.log 2>/dev/null || true)
}

# Discover saved reports sorted newest-first so default [1] is always the latest report
discover_reports() {
  REPORT_FILES=()
  local f
  while IFS= read -r f; do
    [[ -n "$f" && -f "$f" ]] && REPORT_FILES+=("$f")
  done < <(ls -1t "$REPORT_DIR"/*.txt "$REPORT_DIR"/*.json "$REPORT_DIR"/*.csv 2>/dev/null || true)
}

latest_log() {
  local newest="" f
  shopt -s nullglob
  for f in "$LOG_DIR"/*.log; do
    [[ -f "$f" && -s "$f" ]] || continue
    if [[ -z "$newest" || "$f" -nt "$newest" ]]; then
      newest="$f"
    fi
  done
  shopt -u nullglob
  printf '%s' "$newest"
}

print_analyzer_status() {
  local rc="$1"
  if (( rc == 0 )); then
    printf '%s[OK] System looks healthy - no anomalies detected.%s\n' "$GRN" "$RST"
  elif (( rc == 2 )); then
    printf '%s[ALERT] Performance anomalies were detected (see details above).%s\n' "$YEL" "$RST"
  else
    printf '%s[ERROR] Could not analyze the log (exit code %d).%s\n' "$RED" "$rc" "$RST"
  fi
}

# ==============================================================================
# SECTION 1: SYSTEMS MONITORING ACTIONS
# ==============================================================================

action_quick_monitor() {
  local ui_flag="$1"
  local interval=5
  (( ui_flag )) && interval=2

  local session_log="$LOG_DIR/monitor_$(date '+%Y-%m-%d_%H-%M-%S').log"
  mkdir -p -- "$LOG_DIR" "$REPORT_DIR"
  clear_screen
  if (( ui_flag )); then
    printf '%sStarting Live Task Manager (updates every %ss)...%s\n' "$GRN" "$interval" "$RST"
  else
    printf '%sStarting Scrolling System Monitor (updates every %ss)...%s\n' "$GRN" "$interval" "$RST"
  fi
  printf '%sSaving session log to: %s%s\n' "$DIM" "$(rel_path "$session_log")" "$RST"
  printf '%sPress q or Ctrl+C whenever you want to stop.%s\n\n' "$DIM" "$RST"

  local cmd=(bash "$DIR/monitor.sh" -i "$interval" -l "$session_log")
  [[ -r "$CONFIG" ]] && cmd+=(-f "$CONFIG")
  (( ui_flag )) && cmd+=(-u)

  trap ':' INT
  "${cmd[@]}"
  trap - INT
}

action_custom_monitor() {
  clear_screen
  printf '%s=== Custom Monitoring Session ===%s\n\n' "$CYN" "$RST"

  local mode_ui=1 interval logfile count iface
  prompt_default "Use Live Task Manager UI? (y/n)" "y"
  [[ "$REPLY" =~ ^[Nn]$ ]] && mode_ui=0

  while true; do
    prompt_default "Sampling interval in seconds" "$( (( mode_ui )) && echo 2 || echo 5 )"
    interval="$REPLY"
    if [[ "$interval" =~ ^[0-9]+$ ]] && (( 10#$interval >= 1 )); then
      interval=$(( 10#$interval )); break
    fi
    printf '  %sPlease enter a positive integer.%s\n' "$RED" "$RST"
  done

  local def_log="monitor_$(date '+%Y-%m-%d_%H-%M-%S').log"
  prompt_default "Log filename inside logs/" "$def_log"
  if [[ "$REPLY" == */* ]]; then
    logfile="$REPLY"
  else
    logfile="$LOG_DIR/$REPLY"
  fi

  while true; do
    prompt_default "Number of readings (0 = until q / Ctrl+C)" "0"
    count="$REPLY"
    if [[ "$count" =~ ^[0-9]+$ ]]; then
      count=$(( 10#$count )); break
    fi
    printf '  %sPlease enter 0 or a positive integer.%s\n' "$RED" "$RST"
  done

  prompt_default "Network interface (blank = auto)" ""
  iface="$REPLY"

  local cmd=(bash "$DIR/monitor.sh" -i "$interval" -l "$logfile" -c "$count")
  [[ -r "$CONFIG" ]] && cmd+=(-f "$CONFIG")
  [[ -n "$iface" ]] && cmd+=(-n "$iface")
  (( mode_ui )) && cmd+=(-u)

  printf '\n%sStarting monitor... (press q or Ctrl+C to stop)%s\n\n' "$GRN" "$RST"
  trap ':' INT
  "${cmd[@]}"
  trap - INT
}

get_conf_val() {
  local key="$1"
  [[ -r "$CONFIG" ]] || { printf ''; return; }
  awk -v k="$key" '
    {
      sub(/#.*/, "")
      gsub(/^[ \t]+|[ \t]+$/, "")
      if ($0 == "" || index($0, "=") == 0) next
      split($0, a, "=")
      n = a[1]; v = a[2]
      gsub(/[ \t]+/, "", n); gsub(/[ \t]+/, "", v)
      if (n == k) val = v
    }
    END { print val }
  ' "$CONFIG"
}

write_thresholds_file() {
  local v_cpu="$1" v_mem="$2" v_disk="$3" v_dio="$4" v_nin="$5" v_nout="$6"
  {
    printf '# thresholds.conf - shared detection & display limits for monitor.sh and analyze.py\n'
    printf '# One per line:  metric=value     (anything after '\''#'\'' is ignored)\n'
    printf '#\n'
    printf '#   cpu, mem, disk           -> percentages (%%)\n'
    printf '#   disk_io, net_in, net_out -> KB/s\n\n'
    [[ -n "$v_cpu"  ]] && printf 'cpu=%s\n' "$v_cpu"       || printf '# cpu=90\n'
    [[ -n "$v_mem"  ]] && printf 'mem=%s\n' "$v_mem"       || printf '# mem=85\n'
    [[ -n "$v_disk" ]] && printf 'disk=%s\n' "$v_disk"     || printf '# disk=90\n'
    [[ -n "$v_dio"  ]] && printf 'disk_io=%s\n' "$v_dio"   || printf '# disk_io=51200\n'
    [[ -n "$v_nin"  ]] && printf 'net_in=%s\n' "$v_nin"    || printf '# net_in=512\n'
    [[ -n "$v_nout" ]] && printf 'net_out=%s\n' "$v_nout"  || printf '# net_out=512\n'
  } > "$CONFIG"
}

action_thresholds() {
  while true; do
    local v_cpu v_mem v_disk v_dio v_nin v_nout
    v_cpu=$(get_conf_val cpu)
    v_mem=$(get_conf_val mem)
    v_disk=$(get_conf_val disk)
    v_dio=$(get_conf_val disk_io)
    v_nin=$(get_conf_val net_in)
    v_nout=$(get_conf_val net_out)

    clear_screen
    printf '%s=== Alert Limits (thresholds.conf) ===%s\n\n' "$CYN" "$RST"
    printf '  %s1)%s CPU alert limit         : %s\n' "$BLD" "$RST" "${v_cpu:+${v_cpu}%}${v_cpu:-default (90%)}"
    printf '  %s2)%s Memory alert limit      : %s\n' "$BLD" "$RST" "${v_mem:+${v_mem}%}${v_mem:-default (85%)}"
    printf '  %s3)%s Disk space alert limit  : %s\n' "$BLD" "$RST" "${v_disk:+${v_disk}%}${v_disk:-default (90%)}"
    printf '  %s4)%s Disk Speed alert limit  : %s\n' "$BLD" "$RST" "${v_dio:+${v_dio} KB/s}${v_dio:-auto (smart baseline)}"
    printf '  %s5)%s Download alert limit    : %s\n' "$BLD" "$RST" "${v_nin:+${v_nin} KB/s}${v_nin:-auto (smart baseline)}"
    printf '  %s6)%s Upload alert limit      : %s\n' "$BLD" "$RST" "${v_nout:+${v_nout} KB/s}${v_nout:-auto (smart baseline)}"
    printf '\n  %sr)%s Reset all to defaults (CPU 90%%, Memory 85%%, Disk 90%%)\n' "$BLD" "$RST"
    printf '  %s0)%s Back\n\n' "$BLD" "$RST"

    printf '  Select limit to change [0]: '
    local choice="" new_val=""
    read -r choice || break
    [[ -z "$choice" || "$choice" == "0" ]] && break

    if [[ "$choice" =~ ^[Rr]$ ]]; then
      write_thresholds_file "90" "85" "90" "" "" ""
      printf '  %sAlert limits reset to defaults.%s\n' "$GRN" "$RST"
      sleep 1
      continue
    fi

    case "$choice" in
      1|2|3|4|5|6)
        printf '  Enter new number (or type "auto" for smart baseline only): '
        read -r new_val || continue
        if [[ "$new_val" =~ ^([Aa][Uu][Tt][Oo]|[Oo][Ff][Ff])$ ]]; then
          new_val=""
        elif ! [[ "$new_val" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
          printf '  %sPlease enter a valid non-negative number.%s\n' "$RED" "$RST"
          sleep 1
          continue
        elif [[ "$choice" =~ ^[123]$ ]] && ! awk -v v="$new_val" 'BEGIN{exit !(v>=1 && v<=100)}'; then
          printf '  %sPercentage limits must be between 1 and 100.%s\n' "$RED" "$RST"
          sleep 1
          continue
        fi
        case "$choice" in
          1) v_cpu="$new_val" ;;
          2) v_mem="$new_val" ;;
          3) v_disk="$new_val" ;;
          4) v_dio="$new_val" ;;
          5) v_nin="$new_val" ;;
          6) v_nout="$new_val" ;;
        esac
        write_thresholds_file "$v_cpu" "$v_mem" "$v_disk" "$v_dio" "$v_nin" "$v_nout"
        printf '  %sSaved.%s\n' "$GRN" "$RST"
        sleep 1 ;;
      *)
        printf '  %sInvalid choice.%s\n' "$RED" "$RST"
        sleep 1 ;;
    esac
  done
}

menu_monitoring() {
  while true; do
    clear_screen
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '%s  1. SYSTEMS MONITORING%s\n' "$BLD" "$RST"
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '  %sAlert limits :%s %s\n' "$DIM" "$RST" "$(thresholds_summary)"
    printf '  %sSession logs :%s logs/monitor_YYYY-MM-DD_HH-MM-SS.log\n' "$DIM" "$RST"
    printf '%s--------------------------------------------------------------------%s\n\n' "$CYN" "$RST"

    printf '  %s1)%s Start Live Task Manager (UI Mode)   %s(bars + top processes, 2s)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s2)%s Start Scrolling Monitor             %s(simple live log table, 5s)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s3)%s Change Alert Limits                 %s(CPU / Memory / Disk / Network)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s4)%s Custom Monitoring Session           %s(choose interval, count, interface)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s0)%s Back to Main Menu\n\n' "$BLD" "$RST"

    printf '  Choose an option [0-4]: '
    local choice=""
    read -r choice || break
    case "$choice" in
      1) action_quick_monitor 1 ;;
      2) action_quick_monitor 0 ;;
      3) action_thresholds ;;
      4) action_custom_monitor ;;
      0|""|b|B|q|Q) break ;;
      *) printf '  %sInvalid choice "%s". Please enter 0-4.%s\n' "$RED" "$choice" "$RST"; sleep 1 ;;
    esac
  done
}

# ==============================================================================
# SECTION 2: LOGS ANALYSIS ACTIONS
# ==============================================================================

action_quick_analyze() {
  clear_screen
  printf '%s=== Quick Anomaly Check (Latest Log) ===%s\n\n' "$CYN" "$RST"

  local target
  target=$(latest_log)
  if [[ -z "$target" ]]; then
    printf '  %sNo logs have been collected yet.%s\n' "$YEL" "$RST"
    printf '  Go to "1. Systems Monitoring" or run the Demo first.\n'
    pause_prompt
    return
  fi

  local rpt="$REPORT_DIR/health_report_$(date '+%Y-%m-%d_%H-%M-%S').txt"
  printf '  %sAnalyzing:%s %s\n\n' "$DIM" "$RST" "$(rel_path "$target")"

  local rc=0
  python3 "$DIR/analyze.py" -l "$target" -c "$CONFIG" -r "$rpt" || rc=$?
  printf '\n'
  print_analyzer_status "$rc"
  pause_prompt
}

action_custom_analyze() {
  clear_screen
  printf '%s=== Choose a Log to Analyze ===%s\n\n' "$CYN" "$RST"

  discover_logs
  if (( ${#LOG_FILES[@]} == 0 )); then
    printf '  %sNo active .log files found in logs/.%s\n' "$YEL" "$RST"
    pause_prompt
    return
  fi

  printf '  Available active logs:\n'
  local idx=1 f readings
  for f in "${LOG_FILES[@]}"; do
    readings="$(awk '!/^[ \t]*(#|$)/ { c++ } END { print c + 0 }' "$f" 2>/dev/null) readings"
    printf '    %s%2d)%s %-34s %s(%s)%s\n' \
           "$BLD" "$idx" "$RST" "$(rel_path "$f")" "$DIM" "$readings" "$RST"
    idx=$(( idx + 1 ))
  done
  printf '    %s 0)%s Cancel\n\n' "$BLD" "$RST"

  local logfile=""
  while true; do
    prompt_default "Choose log number" "1"
    [[ "$REPLY" == "0" ]] && return
    if [[ "$REPLY" =~ ^[0-9]+$ ]] && (( 10#$REPLY >= 1 && 10#$REPLY <= ${#LOG_FILES[@]} )); then
      logfile="${LOG_FILES[$(( 10#$REPLY - 1 ))]}"
      break
    fi
    printf '  %sInvalid choice.%s\n' "$RED" "$RST"
  done

  local rpt="$REPORT_DIR/health_report_$(date '+%Y-%m-%d_%H-%M-%S').txt"
  local cmd=(python3 "$DIR/analyze.py" -l "$logfile" --baseline robust -r "$rpt")
  [[ -r "$CONFIG" ]] && cmd+=(-c "$CONFIG")

  printf '\n'
  local rc=0
  "${cmd[@]}" || rc=$?
  printf '\n'
  print_analyzer_status "$rc"
  pause_prompt
}

action_read_logs() {
  clear_screen
  printf '%s=== Read Activity Logs (Plain-English View) ===%s\n\n' "$CYN" "$RST"
  discover_logs
  if (( ${#LOG_FILES[@]} == 0 )); then
    printf '  %sNo logs found yet. Start Systems Monitoring first.%s\n' "$YEL" "$RST"
    pause_prompt
    return
  fi

  local idx=1 f
  for f in "${LOG_FILES[@]}"; do
    printf '    %s%2d)%s %s\n' "$BLD" "$idx" "$RST" "$(rel_path "$f")"
    idx=$(( idx + 1 ))
  done
  printf '    %s 0)%s Back\n\n' "$BLD" "$RST"

  prompt_default "Choose log number to read" "1"
  if [[ "$REPLY" =~ ^[0-9]+$ ]] && (( 10#$REPLY >= 1 && 10#$REPLY <= ${#LOG_FILES[@]} )); then
    local chosen="${LOG_FILES[$(( 10#$REPLY - 1 ))]}"
    printf '\n'
    python3 - "$DIR" "$chosen" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import analyze
data = analyze.read_log_entries(sys.argv[2], only_issues=False, limit=40)
print(f"Showing latest {len(data['entries'])} of {data['total']} readings:\n")
print(f"{'Time':<19}  {'Status':<7}  {'CPU':>6}  {'Memory':>6}  {'Disk':>5}  {'Disk I/O':>10}  {'Summary'}")
print("-" * 88)
for e in data["entries"]:
    dio = analyze.format_value(e["disk_io"], "KB/s") if e["disk_io"] is not None else "n/a"
    print(f"{e['ts']:<19}  {e['status']:<7}  {e['cpu']:>5.1f}%  {e['mem']:>5.1f}%  {e['disk']:>4.0f}%  {dio:>10}  {e['summary']}")
PYEOF
    pause_prompt
  fi
}

action_reports() {
  clear_screen
  printf '%s=== Saved Anomaly Reports (reports/) ===%s\n\n' "$CYN" "$RST"
  discover_reports
  if (( ${#REPORT_FILES[@]} == 0 )); then
    printf '  %sNo saved reports yet. Run "Quick Anomaly Check" first.%s\n' "$YEL" "$RST"
    pause_prompt
    return
  fi

  local idx=1 f
  for f in "${REPORT_FILES[@]}"; do
    printf '    %s%2d)%s %s\n' "$BLD" "$idx" "$RST" "$(rel_path "$f")"
    idx=$(( idx + 1 ))
  done
  printf '    %s 0)%s Back\n\n' "$BLD" "$RST"

  prompt_default "Choose report number" "1"
  if [[ "$REPLY" =~ ^[0-9]+$ ]] && (( 10#$REPLY >= 1 && 10#$REPLY <= ${#REPORT_FILES[@]} )); then
    local chosen="${REPORT_FILES[$(( 10#$REPLY - 1 ))]}"
    printf '\n'
    cat -- "$chosen"
    pause_prompt
  fi
}

action_archive_logs() {
  clear_screen
  printf '%s=== Archive Logs to ZIP (logs/archives/) ===%s\n\n' "$CYN" "$RST"

  discover_logs
  if (( ${#LOG_FILES[@]} == 0 )); then
    printf '  %sNo active .log files in logs/ right now (all logs are already archived).%s\n' "$YEL" "$RST"
    pause_prompt
    return
  fi

  printf '  Select which active log to archive (moves it into logs/archives/*.zip):\n'
  local idx=1 f readings
  for f in "${LOG_FILES[@]}"; do
    readings="$(awk '!/^[ \t]*(#|$)/ { c++ } END { print c + 0 }' "$f" 2>/dev/null) readings"
    printf '    %s%2d)%s %-34s %s(%s)%s\n' \
           "$BLD" "$idx" "$RST" "$(rel_path "$f")" "$DIM" "$readings" "$RST"
    idx=$(( idx + 1 ))
  done
  printf '    %s a)%s Archive ALL active logs into one .zip\n' "$BLD" "$RST"
  printf '    %s 0)%s Cancel\n\n' "$BLD" "$RST"

  prompt_default "Choose log number or 'a' for all" "a"
  local mode="" target_log=""
  if [[ "$REPLY" == "0" || "$REPLY" =~ ^[Qq]$ ]]; then
    return
  elif [[ "$REPLY" =~ ^[Aa]$ ]]; then
    mode="all"
  elif [[ "$REPLY" =~ ^[0-9]+$ ]] && (( 10#$REPLY >= 1 && 10#$REPLY <= ${#LOG_FILES[@]} )); then
    mode="single"
    target_log="${LOG_FILES[$(( 10#$REPLY - 1 ))]}"
  else
    printf '  %sInvalid choice.%s\n' "$RED" "$RST"
    sleep 1
    return
  fi

  python3 - "$DIR" "$mode" "$target_log" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import analyze
try:
    res = analyze.create_archive(mode=sys.argv[2], log_path=sys.argv[3], clear_after=True)
    print(f"\n  ZIP archive     : {res['path']}")
    print(f"  File(s) inside  : {', '.join(res['inner_files'])}")
    print(f"  Compression     : {res['raw_bytes']} B -> {res['zip_bytes']} B ({res['saved_pct']}% smaller)")
    if res["cleared"]:
        print(f"  Removed from active logs/: {', '.join(res['cleared'])}")
except Exception as exc:
    print(f"\n  Error: {exc}", file=sys.stderr)
PYEOF
  pause_prompt
}

action_app_summary_and_close() {
  clear_screen
  printf '%s=== App Resource Summary & Safe App Closer ===%s\n\n' "$CYN" "$RST"

  local target
  target=$(latest_log)
  if [[ -z "$target" ]]; then
    printf '  %sNo logs have been collected yet.%s\n' "$YEL" "$RST"
    printf '  Go to "1. Systems Monitoring" or run the Demo first.\n'
    pause_prompt
    return
  fi

  python3 "$DIR/analyze.py" -l "$target" --apps-only || true

  # Gather currently running user apps that are safe to close
  local cur_user
  cur_user=$(id -un 2>/dev/null || printf '%s' "${USER:-}")
  local proc_lines
  proc_lines=$(python3 - "$DIR" "$target" "$cur_user" "$$" "$PPID" <<'PYEOF'
import os
import subprocess
import sys

root, log_path, cur_user, self_pid, ppid = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
sys.path.insert(0, root)
import analyze

readings, _ = analyze.parse_log(log_path)
logged_apps = {a["name"].lower() for a in analyze.summarize_top_apps(readings) if not a["protected"]}

try:
    out = subprocess.check_output(
        ["ps", "-eo", "pid=,user=,pcpu=,pmem=,comm=", "--sort=-pcpu"],
        text=True,
        stderr=subprocess.DEVNULL,
        timeout=2,
    )
except Exception:
    sys.exit(0)

cores = max(1, os.cpu_count() or 1)
# Firefox internal child tab/helper thread names (close the main browser process instead)
SUBTHREAD_NAMES = {
    "mainthread", "isolated web co", "isolated_web_co", "privileged cont",
    "privileged_cont", "privileged", "web content", "web_content",
    "socket process", "utility process", "rdd process",
}
by_app = {}
for line in out.splitlines():
    parts = line.split(None, 4)
    if len(parts) < 5:
        continue
    try:
        pid = int(parts[0])
        user = parts[1]
        cpu = min(100.0, round(float(parts[2]) / cores, 1))
        mem = round(float(parts[3]), 1)
        cmd = parts[4].strip()
    except ValueError:
        continue
    if pid in (self_pid, ppid) or cmd in ("ps", "python3", "python"):
        continue
    if cur_user and user != cur_user:
        continue
    if cmd.lower() in SUBTHREAD_NAMES or analyze.is_protected_app(cmd):
        continue
    friendly = analyze.friendly_app_name(cmd)
    in_log = friendly.lower() in logged_apps or cmd.lower() in logged_apps
    if in_log or cpu >= 1.0 or mem >= 1.0:
        tag = "seen in log" if in_log else "active now"
        prev = by_app.get(friendly)
        if prev is None or (cpu + mem) > (prev[2] + prev[3]):
            by_app[friendly] = (pid, friendly, cpu, mem, tag)

candidates = list(by_app.values())
candidates.sort(key=lambda x: (x[4] != "seen in log", -(x[2] + x[3])))
for pid, friendly, cpu, mem, tag in candidates[:8]:
    print(f"{pid}\t{friendly}\t{cpu:.1f}\t{mem:.1f}\t{tag}")
PYEOF
  )

  if [[ -z "$proc_lines" ]]; then
    printf '\n  %sNo resource-heavy user apps are currently running that need closing.%s\n' "$GRN" "$RST"
    pause_prompt
    return
  fi

  printf '\n  %sCurrently running user apps you can safely close:%s\n' "$BLD" "$RST"
  local pids=() cmds=() idx=1 pid cmd cpu mem tag
  while IFS=$'\t' read -r pid cmd cpu mem tag; do
    [[ -z "$pid" ]] && continue
    pids+=("$pid")
    cmds+=("$cmd")
    printf '    %s%2d)%s %-28s (PID %-7s)  CPU: %5s%% | Memory: %5s%%  %s[%s]%s\n' \
           "$BLD" "$idx" "$RST" "$cmd" "$pid" "$cpu" "$mem" "$DIM" "$tag" "$RST"
    idx=$(( idx + 1 ))
  done <<< "$proc_lines"
  printf '    %s 0)%s Do not close anything (Back)\n\n' "$BLD" "$RST"

  prompt_default "Select an app number to close [0]" "0"
  if [[ "$REPLY" =~ ^[0-9]+$ ]] && (( 10#$REPLY >= 1 && 10#$REPLY <= ${#pids[@]} )); then
    local sel_idx=$(( 10#$REPLY - 1 ))
    local sel_pid="${pids[$sel_idx]}"
    local sel_cmd="${cmds[$sel_idx]}"
    prompt_default "Close '$sel_cmd' (PID $sel_pid)? (y/n)" "n"
    if [[ "$REPLY" =~ ^[Yy]$ ]]; then
      if kill -TERM "$sel_pid" 2>/dev/null; then
        printf '\n  %s[OK] Sent graceful close signal to %s (PID %s).%s\n' "$GRN" "$sel_cmd" "$sel_pid" "$RST"
      else
        printf '\n  %sCould not close %s (PID %s) - process may have already exited.%s\n' "$YEL" "$sel_cmd" "$sel_pid" "$RST"
      fi
    else
      printf '\n  %sCancelled - no app was closed.%s\n' "$DIM" "$RST"
    fi
  fi
  pause_prompt
}

menu_analysis() {
  while true; do
    discover_logs
    discover_reports
    clear_screen
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '%s  2. LOGS ANALYSIS (Anomaly Detection, App Summary & Archiving)%s\n' "$BLD" "$RST"
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '  %sAvailable data :%s %d active log(s), %d saved report(s)\n' \
           "$DIM" "$RST" "${#LOG_FILES[@]}" "${#REPORT_FILES[@]}"
    printf '%s--------------------------------------------------------------------%s\n\n' "$CYN" "$RST"

    printf '  %s1)%s Quick Anomaly Check (Latest Log)        %s(1-click health + app report)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s2)%s App Resource Summary                    %s(see top apps)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s3)%s Choose a Log to Analyze                 %s(pick from active logs in logs/)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s4)%s Read Activity Logs                      %s(plain-English log table)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s5)%s View Saved Anomaly Reports              %s(browse reports/ folder)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s6)%s Archive Logs to ZIP                     %s(manual .zip backup or bundle)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s0)%s Back to Main Menu\n\n' "$BLD" "$RST"

    printf '  Choose an option [0-6]: '
    local choice=""
    read -r choice || break
    case "$choice" in
      1) action_quick_analyze ;;
      2) action_app_summary_and_close ;;
      3) action_custom_analyze ;;
      4) action_read_logs ;;
      5) action_reports ;;
      6) action_archive_logs ;;
      0|""|b|B|q|Q) break ;;
      *) printf '  %sInvalid choice "%s". Please enter 0-6.%s\n' "$RED" "$choice" "$RST"; sleep 1 ;;
    esac
  done
}

# ==============================================================================
# DEMO, TOOLS & HELP
# ==============================================================================

action_demo() {
  clear_screen
  printf '%s=== Running 45-Second Automated Demo ===%s\n\n' "$CYN" "$RST"
  trap ':' INT
  bash "$DIR/demo.sh"
  trap - INT
  pause_prompt
}

menu_tools_help() {
  while true; do
    clear_screen
    printf '%s=== Help, Desktop Installer & Automated Tests ===%s\n\n' "$CYN" "$RST"
    cat <<EOF
  Package Folders & File Naming Guide (YYYY-MM-DD_HH-MM-SS):
    Every run creates its own timestamped file so multiple runs in a day
    never overwrite each other (and are listed newest-first):
    - Session logs : logs/monitor_YYYY-MM-DD_HH-MM-SS.log
    - Demo logs    : logs/demo_YYYY-MM-DD_HH-MM-SS.log
    - Reports      : reports/health_report_YYYY-MM-DD_HH-MM-SS.txt
    - ZIP archives : logs/archives/archived_monitor_YYYY-MM-DD_HH-MM-SS.zip
                     (unzips as archived_monitor_YYYY-MM-DD_HH-MM-SS.log)
    - Alert limits : $(rel_path "$CONFIG")

  How to use:
    - Choose "1. Systems Monitoring" to watch live CPU, Memory, Disk,
      Network, and Top Processes in the terminal Task Manager.
    - Choose "2. Logs Analysis" to scan logs for anomalies, read plain-English
      activity logs, view saved reports, or manually zip logs into archives.

EOF
    printf '  %s1)%s Install Desktop App Icon  %s(adds to Kali Applications menu, no sudo)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s2)%s Run Automated Test Suite  %s(tests/test_cli.sh + Python unit tests)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s0)%s Back to Main Menu\n\n' "$BLD" "$RST"

    printf '  Select an option [0-2]: '
    local choice=""
    read -r choice || break
    case "$choice" in
      1)
        clear_screen
        bash "$DIR/install.sh" || true
        pause_prompt ;;
      2)
        clear_screen
        printf '%s=== Running Automated Test Suite ===%s\n\n' "$CYN" "$RST"
        bash "$DIR/tests/test_cli.sh" || true
        pause_prompt ;;
      0|""|b|B|q|Q) break ;;
      *) printf '  %sInvalid choice.%s\n' "$RED" "$RST"; sleep 1 ;;
    esac
  done
}

# ---------- Main Menu (Clean Two-Pillar Navigation) ----------

main_menu() {
  while true; do
    discover_logs
    discover_reports
    clear_screen
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '%s  LINUX SYSTEM PERFORMANCE MONITOR%s\n' "$BLD" "$RST"
    printf '%s====================================================================%s\n' "$CYN" "$RST"
    printf '  %sAlert limits :%s %s\n' "$DIM" "$RST" "$(thresholds_summary)"
    printf '  %sStored data  :%s %d log(s) in logs/, %d report(s) in reports/\n' \
           "$DIM" "$RST" "${#LOG_FILES[@]}" "${#REPORT_FILES[@]}"
    printf '%s--------------------------------------------------------------------%s\n\n' "$CYN" "$RST"

    printf '  %s1) Systems Monitoring%s            %s(Live Task Manager UI, Scrolling Monitor, Alert Limits)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s2) Logs Analysis%s                 %s(Anomaly Check, Read Logs, Saved Reports, ZIP Archive)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '\n'
    printf '  %s3)%s Run 45-Second Demo            %s(Baseline -> Stress -> Anomaly Report)%s\n' "$BLD" "$RST" "$DIM" "$RST"
    printf '  %s4)%s Help, Desktop Install & Tests\n' "$BLD" "$RST"
    printf '  %s0)%s Exit\n\n' "$BLD" "$RST"

    printf '  Choose an option [0-4]: '
    local choice=""
    read -r choice || break
    case "$choice" in
      1) menu_monitoring ;;
      2) menu_analysis ;;
      3) action_demo ;;
      4) menu_tools_help ;;
      0|q|Q) printf '\nGoodbye.\n'; break ;;
      *) printf '  %sInvalid choice "%s". Please enter 0-4.%s\n' "$RED" "$choice" "$RST"; sleep 1 ;;
    esac
  done
}

# ---------- Subcommand Dispatch ----------

if (( $# == 0 )); then
  main_menu
  exit 0
fi

cmd="$1"
shift
case "$cmd" in
  -h|--help|help)
    usage; exit 0 ;;
  ui)
    if (( $# == 0 )); then
      exec bash "$DIR/monitor.sh" -i 2 --ui
    else
      exec bash "$DIR/monitor.sh" --ui "$@"
    fi ;;
  monitor)
    exec bash "$DIR/monitor.sh" "$@" ;;
  analyze)
    exec python3 "$DIR/analyze.py" "$@" ;;
  apps)
    action_app_summary_and_close ;;
  archive)
    action_archive_logs ;;
  thresholds)
    action_thresholds ;;
  demo)
    exec bash "$DIR/demo.sh" "$@" ;;
  test)
    exec bash "$DIR/tests/test_cli.sh" "$@" ;;
  *)
    printf '%s: error: unknown command "%s" (use --help for usage)\n' "$PROG" "$cmd" >&2
    exit 1 ;;
esac
