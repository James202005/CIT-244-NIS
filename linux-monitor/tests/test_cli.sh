#!/usr/bin/env bash
#
# tests/test_cli.sh - Linux CLI validation & end-to-end integration tests
# for sysmon.sh, monitor.sh, and analyze.py.
#
set -u

SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")/.." && pwd)"
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1" >&2; }

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

printf '=== Running sysmon.sh, monitor.sh & analyze.py CLI tests ===\n'

# 1. --help exits 0
bash "$DIR/sysmon.sh" --help >/dev/null 2>&1 && ok "sysmon.sh --help" || fail "sysmon.sh --help"
! bash "$DIR/sysmon.sh" unknown_cmd >/dev/null 2>&1 && ok "sysmon.sh rejects unknown command" || fail "sysmon.sh rejects unknown command"
bash "$DIR/monitor.sh" --help >/dev/null 2>&1 && ok "monitor.sh --help" || fail "monitor.sh --help"
python3 "$DIR/analyze.py" --help >/dev/null 2>&1 && ok "analyze.py --help" || fail "analyze.py --help"
bash "$DIR/install.sh" --help >/dev/null 2>&1 && ok "install.sh --help" || fail "install.sh --help"

# 2. Invalid options rejected with non-zero exit
! bash "$DIR/monitor.sh" -i 0 >/dev/null 2>&1 && ok "rejects -i 0" || fail "rejects -i 0"
! bash "$DIR/monitor.sh" -i abc >/dev/null 2>&1 && ok "rejects -i abc" || fail "rejects -i abc"
! bash "$DIR/monitor.sh" -c -5 >/dev/null 2>&1 && ok "rejects -c -5" || fail "rejects -c -5"
! bash "$DIR/monitor.sh" -m /nonexistent_dir_xyz >/dev/null 2>&1 && ok "rejects missing mount" || fail "rejects missing mount"
! bash "$DIR/monitor.sh" -n no_such_iface99 >/dev/null 2>&1 && ok "rejects unknown iface" || fail "rejects unknown iface"
! bash "$DIR/monitor.sh" -f /no_such_config.conf >/dev/null 2>&1 && ok "rejects missing config" || fail "rejects missing config"

# 3. End-to-end live collection (2 samples, 1s apart, quiet) + log format check
TESTLOG="$TMPDIR/live.log"
if bash "$DIR/monitor.sh" -i 1 -c 2 -q -l "$TESTLOG" -f "$DIR/thresholds.conf"; then
  ok "monitor.sh short quiet run (-i 1 -c 2 -q)"
else
  fail "monitor.sh short quiet run (-i 1 -c 2 -q)"
fi

READING_COUNT=$(awk '!/^[ \t]*(#|$)/ { c++ } END { print c + 0 }' "$TESTLOG" 2>/dev/null)
if [[ "$READING_COUNT" == "2" ]]; then
  ok "collected exactly 2 readings"
else
  fail "expected 2 readings, got $READING_COUNT"
fi

if grep -q 'Disk I/O:.*Top CPU:.*Top Memory:' "$TESTLOG"; then
  ok "log uses human-readable format with Disk I/O, Top CPU, and Top Memory"
else
  fail "log missing expected readable fields"
fi

# 4. Run analyzer on collected live log (should exit 0 or 2, never 1)
rc=0
python3 "$DIR/analyze.py" -l "$TESTLOG" -c "$DIR/thresholds.conf" -q || rc=$?
if (( rc == 0 || rc == 2 )); then
  ok "analyze.py parsed live log (exit code $rc)"
else
  fail "analyze.py failed on live log (exit code $rc)"
fi

# 5. Python unittest suite
if python3 -m unittest discover -s "$DIR/tests" -v; then
  ok "Python unittest suite"
else
  fail "Python unittest suite"
fi

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
