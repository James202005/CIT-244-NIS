#!/usr/bin/env bash
#
# demo.sh - automated demonstration of the monitor + analyzer pipeline.
# Collects ~30 seconds of normal baseline readings, then induces CPU,
# disk I/O, and optional network load for ~15 seconds, and finally runs
# analyze.py to produce a timestamped anomaly report (with severity and
# offending process attribution).
#
# Usage:  ./demo.sh
#
set -u

SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"
LOG_DIR="$DIR/logs"
REPORT_DIR="$DIR/reports"
mkdir -p -- "$LOG_DIR" "$REPORT_DIR"
STAMP="$(date '+%Y-%m-%d_%H-%M-%S')"
LOG="$LOG_DIR/demo_${STAMP}.log"
REPORT="$REPORT_DIR/demo_report_${STAMP}.txt"
DEMO_SECONDS=45      # total collection time
STRESS_SECONDS=15    # how long the artificial load lasts
CORES=$(nproc 2>/dev/null || echo 2)
DISK_TMP="/var/tmp/demo_diskload_$$"

MONPID=""
STRESS_PIDS=()
DDPID=""
NETPID=""

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

cleanup() {
  [[ -n "$MONPID" ]] && kill -TERM "$MONPID" 2>/dev/null
  if (( ${#STRESS_PIDS[@]} > 0 )); then
    kill "${STRESS_PIDS[@]}" 2>/dev/null
  fi
  [[ -n "$DDPID" ]] && kill "$DDPID" 2>/dev/null
  [[ -n "$NETPID" ]] && kill "$NETPID" 2>/dev/null
  rm -f "$DISK_TMP"
}
trap cleanup INT TERM EXIT

# Start fresh so repeated demo runs don't mix old and new logs
rm -f "$LOG" "$REPORT"

say "Phase 1: collecting baseline for $((DEMO_SECONDS - STRESS_SECONDS))s (normal load)"
bash "$DIR/monitor.sh" -i 2 -l "$LOG" -f "$DIR/thresholds.conf" &
MONPID=$!

sleep $(( DEMO_SECONDS - STRESS_SECONDS ))

say "Phase 2: inducing CPU ($CORES worker(s)), disk I/O, and network burst for ${STRESS_SECONDS}s"
if command -v stress-ng >/dev/null 2>&1; then
  stress-ng --cpu "$CORES" --timeout "${STRESS_SECONDS}s" --quiet &
  STRESS_PIDS+=("$!")
else
  # fallback: pure-bash busy loops (keeps the demo dependency-free)
  for _ in $(seq 1 "$CORES"); do
    ( while :; do :; done ) &
    STRESS_PIDS+=("$!")
  done
  ( sleep "$STRESS_SECONDS"; kill "${STRESS_PIDS[@]}" 2>/dev/null ) &
fi

# Real disk I/O write to /var/tmp (avoids RAM-backed /tmp tmpfs) with fdatasync
( dd if=/dev/zero of="$DISK_TMP" bs=1M count=256 conv=fdatasync status=none 2>/dev/null \
    || dd if=/dev/zero of="$DISK_TMP" bs=1M count=256 status=none 2>/dev/null
  rm -f "$DISK_TMP" ) &
DDPID=$!

# Brief network traffic burst to default gateway (harmless, skipped if offline)
GW=$(ip route 2>/dev/null | awk '/^default/ { print $3; exit }')
if [[ -n "$GW" ]] && command -v ping >/dev/null 2>&1; then
  ( ping -c 40 -i 0.2 -s 1400 -W 1 "$GW" >/dev/null 2>&1 || true ) &
  NETPID=$!
fi

for pid in "${STRESS_PIDS[@]}"; do
  wait "$pid" 2>/dev/null
done
STRESS_PIDS=()
[[ -n "$DDPID" ]] && wait "$DDPID" 2>/dev/null; DDPID=""
[[ -n "$NETPID" ]] && wait "$NETPID" 2>/dev/null; NETPID=""

say "Phase 3: stopping the monitor"
kill -TERM "$MONPID" 2>/dev/null
wait "$MONPID" 2>/dev/null
MONPID=""

say "Phase 4: running the log analyzer"
rc=0
python3 "$DIR/analyze.py" --log "$LOG" --config "$DIR/thresholds.conf" \
                          --report "$REPORT" --sigma 2.0 || rc=$?

if (( rc == 2 )); then
  say "Demo complete (anomalies detected as expected, exit code: $rc)"
elif (( rc == 0 )); then
  say "Demo complete (no anomalies crossed limits, exit code: $rc)"
else
  printf 'demo.sh: analyzer failed with exit code %d\n' "$rc" >&2
  exit "$rc"
fi

echo "Log:    $LOG"
echo "Report: $REPORT"
