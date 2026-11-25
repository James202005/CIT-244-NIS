# Linux System Performance Monitor with Log-Based Anomaly Detection

A self-contained, zero-dependency Linux performance monitoring and anomaly detection toolkit. Combines a **Task-Manager-style live terminal dashboard** (`monitor.sh`), a **robust statistical log analyzer & app resource summarizer** (`analyze.py`), and a **guided two-section control center** (`sysmon.sh`).

* **No root privileges required** — reads directly from `/proc`, `df`, and `ps`.
* **No third-party packages required** — pure Bash 4+ and Python 3.6+ standard library.
* **Plain-English logs & reports** — readable by non-technical users while remaining strictly structured for automated analysis and `cron` jobs.

---

## 1. Prerequisites & Installation

### 1.1 Verify Standard Dependencies
All required utilities ship preinstalled on Kali Linux, Debian, Ubuntu, and Fedora:

```bash
bash --version        # Bash 4.0+
python3 --version     # Python 3.6+ (standard library only)
which awk grep df ps sort date nproc dd ip
```

*(Optional)* Install `stress-ng` for synthetic multi-core load testing during live demonstrations (`demo.sh` automatically falls back to pure-Bash busy loops if `stress-ng` is absent):

```bash
sudo apt update && sudo apt install -y stress-ng
```

### 1.2 Set Permissions & Launch
```bash
cd /path/to/linux-monitor
chmod +x sysmon.sh monitor.sh analyze.py demo.sh install.sh package.sh tests/test_cli.sh

# Launch the interactive control center
bash sysmon.sh
```

*(Optional)* Add a clickable **System Performance Monitor** icon to your Linux Applications menu and install the `sysmon` command into `~/.local/bin` (no `sudo` required):

```bash
bash install.sh
```

### 1.3 Configure Automated Background Monitoring (`cron`)
To collect 1 minute of samples every 5 minutes and run an automated anomaly check every hour (`analyze.py` exits with `0` when healthy, `2` when anomalies are detected, and `1` on runtime error):

```cron
# crontab -e
*/5 * * * * /path/to/linux-monitor/monitor.sh -i 5 -c 12 -q -l /path/to/linux-monitor/logs/system_monitor.log
0 * * * * /path/to/linux-monitor/analyze.py -l /path/to/linux-monitor/logs/system_monitor.log --since 1h -q -r /path/to/linux-monitor/reports/hourly_health.txt
```

---

## 2. Configuration Reference (`thresholds.conf`)

Both `monitor.sh` and `analyze.py` automatically load `thresholds.conf` from the package directory (or via `-f` / `-c`). You can edit it directly or interactively via **`bash sysmon.sh` → `1) Systems Monitoring` → `3) Change Alert Limits`**.

| Setting / Parameter | Default Value | Unit | Description |
| :--- | :--- | :--- | :--- |
| `cpu` | `90` | `%` | Static CPU usage alert limit ($1\text{--}100\%$). Readings above this trigger `CRITICAL`. |
| `mem` | `85` | `%` | Static RAM usage alert limit ($1\text{--}100\%$). Readings above this trigger `CRITICAL`. |
| `disk` | `90` | `%` | Static root/target mount capacity limit ($1\text{--}100\%$). Readings above this trigger `CRITICAL`. |
| `disk_io` | *(Auto baseline)* | `KB/s` | Optional static block I/O limit (e.g., `51200` for $50\text{ MB/s}$). Commented by default so spikes are caught by the statistical baseline. |
| `net_in` | *(Auto baseline)* | `KB/s` | Optional static download rate limit (e.g., `512`). Commented by default (covered by statistical baseline). |
| `net_out` | *(Auto baseline)* | `KB/s` | Optional static upload rate limit (e.g., `512`). Commented by default (covered by statistical baseline). |
| `--interval` (`-i`) | `2` (UI) / `5` (CLI) | `seconds` | Polling interval between metric snapshots (minimum `1`). |
| `--window` (`-w`) | `0` (All readings) | `samples` | Number of trailing readings used to compute the statistical baseline (`0` uses the entire log). |
| `--sigma` (`-s`) | `2.0` | $\sigma$ (spread) | Statistical sensitivity multiplier for baseline spike detection. |

---

## 2.1 File, Log & Archive Naming Guide (`YYYY-MM-DD_HH-MM-SS`)

Because you may run the monitor multiple times in a single day, each session automatically creates its own date-and-time-stamped file inside `logs/` and `reports/` (sorted **newest-first** in the menu so option `[1]` is always your latest run):

| What You Run | Where It Is Saved | Filename Inside When Unzipped |
| :--- | :--- | :--- |
| **Live Task Manager / Scrolling Monitor** | `logs/monitor_2026-11-25_22-48-10.log` | — |
| **45-Second Automated Demo** | `logs/demo_2026-11-25_22-48-10.log`<br>`reports/demo_report_2026-11-25_22-48-10.txt` | — |
| **Quick / Custom Anomaly Check** | `reports/health_report_2026-11-25_22-49-05.txt` | — |
| **Archive Single Log to ZIP** | `logs/archives/archived_monitor_2026-11-25_22-48-10.zip` | `archived_monitor_2026-11-25_22-48-10.log` |
| **Archive All Active Logs to ZIP** | `logs/archives/archived_logs_2026-11-25_22-50-00.zip` | `archived_monitor_2026-11-25_22-48-10.log`<br>`archived_demo_2026-11-25_22-48-10.log` |

* **Why this matters:** Archiving a log moves it out of `logs/` into `logs/archives/` so your active log list stays clean, and prefixing the inner file with `archived_` guarantees that unzipping an archive never overwrites active logs or other unzipped backups.

---

## 3. CLI Usage & Examples

### 3.1 Interactive Menu (`sysmon.sh`)
Running `bash sysmon.sh` opens the two-part guided menu:
* **`1) Systems Monitoring`**: Launch the live Task Manager UI, start the scrolling monitor, edit alert limits, or run a custom monitoring session.
* **`2) Logs Analysis`**: Run a 1-click anomaly check on the latest log, view the **App Resource Summary & Safe App Closer**, pick any active log to analyze, read plain-English activity logs, view saved reports, or archive logs into `logs/archives/*.zip`.

### 3.2 Collector CLI (`monitor.sh --help`)
```text
Usage: monitor.sh [OPTIONS]

Collect CPU, memory, disk space, disk I/O, and network usage every SECONDS
and append one timestamped reading per line to LOGFILE. Runs until COUNT
readings are taken or until Ctrl+C (COUNT=0 means run forever).

Options:
  -i, --interval SECONDS  sampling interval in seconds (default: 5, min: 1)
  -l, --log LOGFILE       log file to append readings to (default: logs/system_monitor.log)
  -c, --count COUNT       number of readings to collect, 0 = unlimited (default: 0)
  -n, --iface IFACE       network interface to monitor (default: first non-loopback)
  -m, --mount MOUNT       mount point for disk usage (default: /)
  -f, --config FILE       threshold config file (default: thresholds.conf if present)
  -u, --ui                live Task-Manager dashboard with bars and top processes
  -q, --quiet             suppress terminal output (logging only; good for cron)
  --notify                show Linux desktop alert popup on CRITICAL spikes (opt-in)
  --max-size MB           optional auto-zip rotation when log exceeds MB (default: 0 = manual)
  -h, --help              show this help text
```

### 3.3 Analyzer CLI (`analyze.py --help`)
```text
usage: analyze.py [-h] [-l LOG] [-c CONFIG] [-r REPORT] [-w WINDOW] [-s SIGMA]
                  [-b {robust,mean,rolling}] [-d {high,both}] [-m METRIC]
                  [--since SINCE] [--until UNTIL] [-f {text,json,csv}] [-q]
                  [--apps-only]

Analyze monitor.sh logs and flag performance anomalies.

optional arguments:
  -h, --help            show this help message and exit
  -l LOG, --log LOG     log file to analyze (default: newest .log in package logs/)
  -c CONFIG, --config CONFIG
                        threshold config file (default: package thresholds.conf if present)
  -r REPORT, --report REPORT
                        also write the report to this file
  -w WINDOW, --window WINDOW
                        use only the last N readings as the baseline (default: 0 = all)
  -s SIGMA, --sigma SIGMA
                        baseline anomaly sensitivity in sigma (default: 2.0)
  -b {robust,mean,rolling}, --baseline {robust,mean,rolling}
                        baseline estimator: robust (Median+MAD, default), mean, or rolling
  -d {high,both}, --direction {high,both}
                        baseline anomaly direction: high spikes only (default) or both
  -m METRIC, --metric METRIC
                        comma-separated metrics to check (e.g. cpu,mem,disk_io)
  --since SINCE         include readings at/after timestamp ('YYYY-MM-DD HH:MM:SS' or '30m', '1h')
  --until UNTIL         include readings at/before timestamp ('YYYY-MM-DD HH:MM:SS' or 'YYYY-MM-DD')
  -f {text,json,csv}, --format {text,json,csv}
                        report output format (default: text)
  -q, --quiet           suppress report on stdout (still writes --report and sets exit code)
  --apps-only           print only the App Resource Summary table (heaviest CPU & Memory apps)
```

### 3.4 Common Command Examples
```bash
# 1. Start the live Task Manager dashboard (2s refresh, press 'q' or Ctrl+C to stop)
bash monitor.sh -i 2 --ui

# 2. Collect 30 samples quietly in the background (2s interval)
bash monitor.sh -i 2 -c 30 -q -l logs/session.log

# 3. Analyze the newest log automatically and save a timestamped report
python3 analyze.py -r reports/latest_health.txt

# 4. Print only the App Resource Summary (heaviest CPU/Memory apps & close advice)
python3 analyze.py --apps-only

# 5. Analyze a sample log and export structured JSON
python3 analyze.py -l tests/samples/cpu_mem_spike.log --format json -r reports/spike.json
```

---

## 4. Sample Terminal Outputs

### 4.1 Live Task Manager Dashboard (`monitor.sh -i 2 --ui`)
```text
========================================================================
  LINUX SYSTEM PERFORMANCE MONITOR  (KaliLinux)  [2026-11-25 21:45:10]
  up 0d 06h 44m | load: 1.05, 0.79, 0.54
  Log: logs/system_monitor.log | Interval: 2s | Sample #15 | iface: eth0 | mount: /
========================================================================

  CPU        [████████░░░░░░░░░░░░░░░░]   31.8%   (limit: 90%)
  Memory     [███████░░░░░░░░░░░░░░░░░]   28.4%   (limit: 85%)
  Disk (/)   [████████████████████░░░░]     85%   (limit: 90%)

  Disk I/O :      14.2 KB/s    Net In:       3.2 KB/s    Net Out:       1.1 KB/s

  [OK] All threshold checks normal

--- Top 5 Processes by CPU (ps + sort) ---------------------------------
  PID      USER            CPU%    MEM%  COMMAND
  1610     jamesga+        4.8%    1.4%  xfwm4
  210441   jamesga+        4.5%    4.8%  firefox (x-www-browser)
  1237     root            2.9%    2.2%  Xorg
  235712   jamesga+        1.2%    0.2%  qterminal
  884      root            0.4%    0.6%  NetworkManager

--- Top 5 Processes by Memory (ps + sort) ------------------------------
  PID      USER            CPU%    MEM%  COMMAND
  210441   jamesga+        4.5%    4.8%  firefox (x-www-browser)
  33043    jamesga+        0.2%    3.4%  firefox (MainThread)
  33010    jamesga+        0.0%    2.5%  firefox (Isolated Web Co)
  1237     root            2.9%    2.2%  Xorg
  1610     jamesga+        4.8%    1.4%  xfwm4

  Press q or Ctrl+C to stop.
```

### 4.2 Generated System Health & Anomaly Report (`analyze.py`)
```text
============================================================================
  SYSTEM HEALTH & ANOMALY REPORT
============================================================================
Overall status    : ATTENTION NEEDED - 7 unusual reading(s) (6 critical, 1 warnings)
Log checked       : tests/samples/cpu_mem_spike.log
Readings checked  : 17
Alert limits      : CPU over 90%, Disk Space over 90%, Memory over 85%
Spike detection   : automatic (smart baseline)

--- Typical System Usage (What Was Normal In This Log) ---
Component     Unit     Typical     Lowest       Peak
CPU           %           14.1       11.0      100.0
Memory        %           25.1       25.0       89.5
Disk Space    %           60.0       60.0       60.0
Disk I/O      KB/s        11.5       10.0       13.0
Download      KB/s         2.1        1.8        2.3
Upload        KB/s         1.0        0.9        1.1

--- Unusual Activity Found: 7 reading(s) across 2 incident(s) (CRITICAL: 6, WARNING: 1) ---

Grouped Incidents:
  #1 [CRITICAL] CPU         peak     100.0% | 2026-11-25 11:00:26 -> 11:00:34 (8s, 5 readings) | Top app: CPU Stress Test (stress-ng) (99.5%)
  #2 [CRITICAL] Memory      peak      89.5% | 2026-11-25 11:00:30 -> 11:00:32 (2s, 2 readings) | Top app: Python Script (python3) (68.2%)

Detailed Readings:
  [2026-11-25 11:00:26] CRITICAL CPU              98.5% -> exceeded 90% alert limit; much higher than typical (14.1%) | Top app: CPU Stress Test (stress-ng) (98.1%)
  [2026-11-25 11:00:28] CRITICAL CPU             100.0% -> exceeded 90% alert limit; much higher than typical (14.1%) | Top app: CPU Stress Test (stress-ng) (99.4%)
  [2026-11-25 11:00:30] CRITICAL CPU             100.0% -> exceeded 90% alert limit; much higher than typical (14.1%) | Top app: CPU Stress Test (stress-ng) (99.5%)
  [2026-11-25 11:00:30] WARNING  Memory           48.0% -> much higher than typical (25.1%) | Top app: Python Script (python3) (28.7%)
  [2026-11-25 11:00:32] CRITICAL CPU             100.0% -> exceeded 90% alert limit; much higher than typical (14.1%) | Top app: CPU Stress Test (stress-ng) (99.3%)
  [2026-11-25 11:00:32] CRITICAL Memory           89.5% -> exceeded 85% alert limit; much higher than typical (25.1%) | Top app: Python Script (python3) (68.2%)
  [2026-11-25 11:00:34] CRITICAL CPU              99.2% -> exceeded 90% alert limit; much higher than typical (14.1%) | Top app: CPU Stress Test (stress-ng) (98.8%)

Affected parts    : CPU (5), Memory (2)
Severity breakdown: 6 Critical, 1 Warning (2 grouped incident(s))

--- What This Means ---
  * CPU: High CPU slows down the computer — check or close the busiest app listed above.
  * Memory: High memory usage — close unused browser tabs or memory-heavy apps.

--- Top Resource-Heavy Apps (Log Summary) ---
App Name                     Resource    Peak  Typical   Times #1  Recommendation
CPU Stress Test (stress-ng)  CPU        99.5%    99.0%       5/17  Safe to close if unused
Python Script (python3)      Memory     68.2%    48.5%       2/17  Safe to close if unused
VS Code Editor               Memory     10.3%    10.1%      15/17  Safe to close if unused
Terminal Shell (bash)        CPU         1.9%     1.6%      12/17  System service (keep running)
============================================================================
```

---

## 5. Troubleshooting Guide

| Symptom / Error Message | Probable Cause | Resolution |
| :--- | :--- | :--- |
| `Permission denied` when running `./sysmon.sh` or `./monitor.sh` | Package resides on a VMware/VirtualBox shared folder mounted without Unix execute bits (`noexec`). | Run via `bash sysmon.sh` or `bash monitor.sh` (all internal calls already invoke `bash` and `python3` explicitly). |
| `interface 'eth0' not found in /proc/net/dev` | System uses predictable network interface naming (e.g., `ens33`, `enp0s3`, `wlan0`). | Omit `-n` so `monitor.sh` auto-detects the active non-loopback interface, or check `ip -br link` and pass `-n <iface>`. |
| `(Need at least 5 readings to measure typical usage)` | Log contains fewer than 5 samples, so statistical baseline detection is skipped. | Run `monitor.sh` for at least 5 intervals (e.g., `10s` at `-i 2`) before running `analyze.py`. |
| `No active .log files found in logs/` | All logs were previously archived into `logs/archives/*.zip`. | Run **`1) Systems Monitoring`** to collect a fresh log, or analyze an archive directly via `python3 analyze.py -l logs/archives/<file>.zip`. |
| `stress-ng: command not found` during `demo.sh` | `stress-ng` package is not installed. | No action required — `demo.sh` automatically falls back to built-in multi-core Bash busy loops. |
