# Linux System Performance Monitor with Log-Based Anomaly Detection
**Complete Final Project Documentation Suite (Proposal + System Design + User Manual + Live Demo Guide)**

---

# Part 0: Final Project Proposal (Choice A — System Monitoring with a Twist)

* **Project Title:** Linux System Performance Monitor with Log-Based Anomaly Detection
* **Student / Team:** [Your Name / Team Members]
* **Course / Section:** [Course Name / Code]
* **Date Submitted:** November 2026

## 1. Problem Statement and Objective
* **Problem:** Administrators often watch CPU, memory, disk, and network usage by hand, and only notice a performance problem after it has already affected the system. When something is slow, it is hard to tell which part of the system (or which application) is responsible. This project makes that check automatic.
* **Objective:** Build a Task Manager-like tool for Linux that monitors system performance and records it in plain-English, timestamped logs. A built-in log analysis tool then reads those logs, flags performance discrepancies using both configurable thresholds and a robust statistical baseline, summarizes the most resource-heavy applications, and reports which part of the system (CPU, memory, disk space, disk I/O, or network) shows the anomaly.

## 2. Proposed Solution and Key Functionality
* **Feature 1 (Live Task-Manager Monitoring):** Live terminal monitoring of CPU, memory, disk space, disk I/O, and network usage with ASCII/UTF-8 usage bars and core-normalized Top 5 CPU & Memory process tables (`monitor.sh --ui`).
* **Feature 2 (Timestamped Per-Session Logging):** Every monitoring run automatically records aligned, plain-English readings to its own date-and-time-stamped session log (`logs/monitor_YYYY-MM-DD_HH-MM-SS.log`).
* **Feature 3 (Dual-Mode Log Analysis — "The Twist"):** `analyze.py` flags readings above configurable static thresholds (`CRITICAL`) or far above the system's typical median usage (`WARNING` via Median + MAD robust baseline), and groups consecutive spikes into time-bounded **Incidents**.
* **Feature 4 (Anomaly & App Resource Report + Safe App Closer):** Identifies the affected component, timestamp, value, and culprit application; ranks the heaviest CPU/Memory apps across the log; and allows users to safely close unused heavy user apps while protecting core desktop/OS services.
* **Feature 5 (Guided Two-Section Menu, ZIP Archiving, Validation & Tests):** `sysmon.sh` separates **1. Systems Monitoring** and **2. Logs Analysis**, supports collision-free ZIP log archiving (`logs/archives/archived_<name>_YYYY-MM-DD_HH-MM-SS.zip`), validates all inputs, and ships with 14 Python unit tests and a Linux CLI test suite.

## 3. Technologies and Resources
* **Primary Languages:** Bash 4+ (collector, live TUI, interactive control center, installer, demo) and Python 3.6+ standard library (`analyze.py`).
* **Core Linux Sources & Utilities:** `/proc/stat`, `/proc/meminfo`, `/proc/diskstats`, `/proc/net/dev`, `/proc/loadavg`, `/proc/uptime`, `df -P`, `ps`, `sort`, `awk`, `grep`, `date`, `nproc`, `dd`, `ip`, `cron`.
* **Special Considerations:** Requires **no root (`sudo`) privileges** and **no third-party packages**. Includes deterministic synthetic sample logs in `tests/samples/` and an automated 45-second live stress demo (`demo.sh`).

---

# System Design Document (`DESIGN.md`)
**Project:** Linux System Performance Monitor with Log-Based Anomaly Detection  
**Architecture:** Modular Bash Telemetry Collector + Python 3 Statistical Anomaly Engine

---

## 1. Executive Summary & Scope

### 1.1 Problem Statement
Linux systems administrators frequently rely on ad-hoc interactive tools (`top`, `htop`, `free`, `df`) to diagnose performance degradation. Because these tools only expose transient state while an operator is actively watching a terminal, short-lived resource spikes, overnight batch bottlenecks, and multi-subsystem contention go unnoticed until service-level degradation has already occurred.

### 1.2 Objectives
1. **Continuous Unprivileged Telemetry Collection:** Sample CPU utilization, memory saturation, filesystem capacity, block-device I/O throughput, network interface throughput, and top offending processes at deterministic intervals using Linux kernel pseudo-filesystems (`/proc`) and POSIX utilities without requiring `root` privileges.
2. **Human- and Machine-Readable Logging:** Persist each telemetry sample as a single timestamped record that is immediately readable by non-technical operators while remaining strictly parseable by automated analysis pipelines.
3. **Dual-Mode Log Anomaly Detection ("The Twist"):** Evaluate historical and live logs using both **static threshold rules** (`CRITICAL` severity) and a **robust statistical baseline** (`WARNING` severity) that resists outlier masking.
4. **Incident Aggregation & Root-Cause Attribution:** Collapse consecutive anomalous samples into time-bounded **Incidents**, attribute CPU and memory spikes to the offending user-space application, and allow operators to safely terminate non-essential resource hogs.

### 1.3 Non-Goals
* Kernel-module or eBPF instrumentation requiring `CAP_SYS_ADMIN` or `root` privileges.
* Distributed multi-node time-series clustering (e.g., Prometheus/Grafana); this system is purpose-built as a zero-dependency, self-contained single-host package.

---

## 2. System Architecture Diagram

```mermaid
graph TD
    subgraph Kernel["Linux Kernel & User-Land Sources"]
        P1["/proc/stat (CPU Jiffies)"]
        P2["/proc/meminfo (RAM Pages)"]
        P3["/proc/diskstats (Block Sectors)"]
        P4["/proc/net/dev (NIC Bytes)"]
        U1["df -P (Mount Capacity)"]
        U2["ps + sort (Process Table)"]
    end

    subgraph Collector["1. Systems Monitoring (monitor.sh)"]
        C1["Delta & Rate Engine (awk)"]
        C2["Live Task Manager TUI (--ui)"]
        C3["Structured Log Writer"]
        C4["Desktop Notifier (notify-send)"]
    end

    subgraph Storage["Package Storage & Config"]
        CFG["thresholds.conf (Alert Limits)"]
        LOG["logs/system_monitor.log"]
        ZIP["logs/archives/archived_*.zip"]
        RPT["reports/health_report_*.txt"]
    end

    subgraph Analyzer["2. Logs Analysis (analyze.py)"]
        A1["Dual-Format & ZIP Log Parser"]
        A2["Static Threshold Evaluator"]
        A3["Robust Baseline Engine (Median + MAD)"]
        A4["Incident Grouper & App Summarizer"]
    end

    subgraph Hub["Interactive Control Center (sysmon.sh)"]
        M1["1. Systems Monitoring Menu"]
        M2["2. Logs Analysis & Safe App Closer"]
    end

    P1 & P2 & P3 & P4 & U1 & U2 --> C1
    CFG --> C1
    C1 --> C2
    C1 --> C3
    C1 -.-> C4
    C3 --> LOG
    LOG --> A1
    ZIP --> A1
    CFG --> A2
    A1 --> A2 & A3
    A2 & A3 --> A4
    A4 --> RPT
    M1 --> Collector
    M2 --> Analyzer
```

---

## 3. Directory & File Structure

The toolkit is designed as a self-contained, relocatable package where every script resolves paths relative to its own physical directory (`readlink -f "$0"` in Bash; `Path(__file__).resolve().parent` in Python):

```text
linux-monitor/
├── sysmon.sh                         # Interactive 2-section control center & CLI dispatcher
├── monitor.sh                        # Telemetry collector & live Task-Manager TUI
├── analyze.py                        # Statistical log analyzer, app summarizer & ZIP archiver
├── thresholds.conf                   # Shared static alert thresholds (CPU, RAM, Disk, I/O, Net)
├── demo.sh                           # Automated 45-second baseline + stress + analysis pipeline
├── install.sh                        # User-space desktop launcher & ~/.local/bin installer
├── package.sh                        # Verification runner & release archive builder (tar.gz/zip)
├── DESIGN.md                         # System architecture & mathematical specification
├── README.md                         # User manual, configuration reference & troubleshooting
├── DEMO_GUIDE.md                     # Live classroom demonstration script & stress one-liners
├── logs/                             # Active plain-English telemetry logs (auto-created)
│   ├── monitor_YYYY-MM-DD_HH-MM-SS.log  # Per-session monitoring logs (one file per run)
│   ├── demo_YYYY-MM-DD_HH-MM-SS.log     # Per-session automated demo logs
│   └── archives/                     # Timestamped ZIP archives (archived_<name>_<ts>.zip)
├── reports/                          # Saved anomaly reports (health_report_<ts>.txt/.json/.csv)
└── tests/                            # Automated verification suite
    ├── test_analyze.py               # 14 Python unittest cases (parser, MAD, incidents, ZIP)
    ├── test_cli.sh                   # End-to-end Linux CLI validation & integration tests
    └── samples/                      # Synthetic fixture logs for deterministic testing
        ├── normal.log
        ├── cpu_mem_spike.log
        ├── disk_net_spike.log
        └── malformed.log
```

---

## 4. Data Pipeline & Log Schema

### 4.1 Metric Derivation Formulas
1. **CPU Utilization (%)**: Computed from two snapshots of the aggregate `cpu` line in `/proc/stat` separated by actual elapsed time $\Delta t$:
   $$\text{CPU\%} = \frac{(\text{Total}_2 - \text{Total}_1) - (\text{Idle}_2 - \text{Idle}_1)}{\text{Total}_2 - \text{Total}_1} \times 100$$
   where $\text{Idle} = \text{idle} + \text{iowait}$ and $\text{Total} = \sum_{i=2}^{9} \text{field}_i$.
2. **Memory Utilization (%)**: Derived from `/proc/meminfo` using `MemAvailable` (which accounts for reclaimable page cache and slabs):
   $$\text{Mem\%} = \frac{\text{MemTotal} - \text{MemAvailable}}{\text{MemTotal}} \times 100$$
3. **Disk Capacity (%) & Block I/O Rate (KB/s)**: Mount capacity is read via `df -P <mount>`. Block I/O throughput sums read sectors (column 6) and written sectors (column 10) across whole physical block devices (`sd[a-z]+`, `vd[a-z]+`, `nvme[0-9]+n[0-9]+`, `mmcblk[0-9]+`) in `/proc/diskstats` over actual elapsed seconds $\Delta t$ (measured via `date +%s%3N`):
   $$\text{Disk I/O (KB/s)} = \frac{(\text{Sectors}_2 - \text{Sectors}_1) \times 0.5}{\Delta t}$$
4. **Network Throughput (KB/s)**: Derived from RX bytes (column 2) and TX bytes (column 10) in `/proc/net/dev` for the active non-loopback interface over $\Delta t$.
5. **Process Attribution**: Extracted via `ps -eo pid=,pcpu=,pmem=,comm=`, normalized across logical CPU cores (`nproc`) to a $0\text{--}100\%$ machine scale, and mapped to human-recognizable application names.

### 4.2 Log Record Specification
Logs use an aligned, pipe-delimited plain-English schema (with full backwards compatibility for legacy `key=value` logs):

```text
YYYY-MM-DD HH:MM:SS | <STATUS> | CPU: <pct>% | Memory: <pct>% | Disk: <pct>% | Disk I/O: <rate> KB/s | Download: <rate> KB/s | Upload: <rate> KB/s | Top CPU: <app> (<pct>%) | Top Memory: <app> (<pct>%)
```

### 4.3 File & Archive Naming Convention (`YYYY-MM-DD_HH-MM-SS`)
Because an operator may run multiple monitoring sessions in a single day, every session automatically generates a unique timestamped file. When archived to `.zip`, both the archive and the inner `.log` file carry an `archived_` prefix without duplicating timestamps, preventing overwrite collisions when unzipped:

| Artifact Type | Automatic Naming Pattern | Concrete Example |
| :--- | :--- | :--- |
| **Live / Scrolling Monitor Session** | `logs/monitor_YYYY-MM-DD_HH-MM-SS.log` | `logs/monitor_2026-11-25_22-48-10.log` |
| **Automated 45s Demo Session** | `logs/demo_YYYY-MM-DD_HH-MM-SS.log` | `logs/demo_2026-11-25_22-48-10.log` |
| **Saved Health & Anomaly Report** | `reports/health_report_YYYY-MM-DD_HH-MM-SS.txt` | `reports/health_report_2026-11-25_22-49-05.txt` |
| **Saved Demo Anomaly Report** | `reports/demo_report_YYYY-MM-DD_HH-MM-SS.txt` | `reports/demo_report_2026-11-25_22-48-55.txt` |
| **Single-Session ZIP Archive** | `logs/archives/archived_monitor_YYYY-MM-DD_HH-MM-SS.zip` | `logs/archives/archived_monitor_2026-11-25_22-48-10.zip` |
| **Unzipped Log Inside Archive** | `archived_monitor_YYYY-MM-DD_HH-MM-SS.log` | `archived_monitor_2026-11-25_22-48-10.log` |
| **Multi-Log Batch ZIP Archive** | `logs/archives/archived_logs_YYYY-MM-DD_HH-MM-SS.zip` | `logs/archives/archived_logs_2026-11-25_22-50-00.zip` |

### 4.4 Realistic Sample Log Entries (Normal Baseline + CPU/Disk Spike)
```text
# ==========================================================================================
# Linux System Performance Log  |  Started: 2026-11-25 21:45:00  |  Checks every 2s
# Network adapter: eth0  |  Disk drive: /
# Status guide: OK = Normal  |  HIGH = Near alert limit  |  ALERT = Over alert limit
# ==========================================================================================
2026-11-25 21:45:02 | OK    | CPU:  12.4% | Memory:  28.1% | Disk:  64% | Disk I/O:     14.0 KB/s | Download:      3.2 KB/s | Upload:      1.1 KB/s | Top CPU: xfwm4 (2.1%) | Top Memory: firefox (11.4%)
2026-11-25 21:45:04 | OK    | CPU:  13.1% | Memory:  28.1% | Disk:  64% | Disk I/O:      8.5 KB/s | Download:      2.8 KB/s | Upload:      0.9 KB/s | Top CPU: xfwm4 (2.2%) | Top Memory: firefox (11.4%)
2026-11-25 21:45:06 | OK    | CPU:  11.9% | Memory:  28.2% | Disk:  64% | Disk I/O:     12.0 KB/s | Download:      3.0 KB/s | Upload:      1.0 KB/s | Top CPU: xfwm4 (2.0%) | Top Memory: firefox (11.5%)
2026-11-25 21:45:08 | OK    | CPU:  14.0% | Memory:  28.2% | Disk:  64% | Disk I/O:     16.2 KB/s | Download:      4.1 KB/s | Upload:      1.2 KB/s | Top CPU: firefox (4.5%) | Top Memory: firefox (11.5%)
2026-11-25 21:45:10 | ALERT | CPU:  98.6% | Memory:  87.4% | Disk:  64% | Disk I/O:  48240.0 KB/s | Download:      3.5 KB/s | Upload:      1.0 KB/s | Top CPU: stress-ng (96.2%) | Top Memory: python3 (64.8%)
```

---

## 5. Anomaly Detection Logic

### 5.1 Mathematical Rules
Every reading $x_t$ for metric $m \in \{\text{cpu}, \text{mem}, \text{disk}, \text{disk\_io}, \text{net\_in}, \text{net\_out}\}$ is evaluated by two independent detectors:

1. **Static Threshold Rule (`CRITICAL`)**:
   Flags any reading exceeding the configured upper bound $T_m$ in `thresholds.conf`:
   $$x_t > T_m \implies \text{CRITICAL}$$
   *(Defaults: $T_{\text{cpu}} = 90\%$, $T_{\text{mem}} = 85\%$, $T_{\text{disk}} = 90\%$.)*

2. **Robust Statistical Baseline Rule (`WARNING`)**:
   Standard mean and standard deviation ($\mu \pm k\sigma$) suffer from **outlier masking**: a sustained $100\%$ CPU spike inflates both $\mu$ and $\sigma$, causing the detector to miss the spike itself. To prevent masking, `analyze.py` computes the sample **median** ($M_m$) and **Median Absolute Deviation** ($\text{MAD}_m$) across the baseline window (requiring $N \ge 5$ samples):
   $$M_m = \text{median}(X_m), \qquad \text{MAD}_m = \text{median}\left(|x_i - M_m|\right)$$
   The normal-consistent robust scale estimate $S_m$ is bounded below by a per-metric idle noise floor $F_m$ (preventing false alarms on trivial idle chatter such as $20\text{ KB/s}$ log writes):
   $$S_m = \begin{cases} \max(1.4826 \times \text{MAD}_m,\, F_m) & \text{if } \text{MAD}_m > 0 \\ \max(1.2533 \times \text{mean}(|x_i - M_m|),\, F_m) & \text{if } \text{MAD}_m = 0 \text{ and } \max(X_m) \neq \min(X_m) \\ 0 & \text{if } \max(X_m) = \min(X_m) \end{cases}$$
   A reading is flagged when its deviation above typical usage exceeds $k \cdot S_m$ (default $k = 2.0$):
   $$x_t - M_m > k \cdot S_m \implies \text{WARNING (or CRITICAL if } x_t > T_m\text{)}$$

3. **Incident Grouping**: Consecutive anomalies on the same subsystem separated by $\Delta t \le 30\text{ s}$ are merged into a single **Incident** with start time, end time, duration, sample count, peak reading, and top offending application.

### 5.2 Per-Reading Evaluation Flowchart

```mermaid
flowchart LR
    IN["Read Log Line"] --> PARSE{"Valid Timestamp & Metrics?"}
    PARSE -- "No" --> SKIP["Increment Skipped Counter"]
    PARSE -- "Yes" --> THR{"x_t > Static Threshold T_m?"}
    THR -- "Yes" --> CRIT["Flag CRITICAL + Record Reason"]
    THR -- "No" --> BASE{"N >= 5 & x_t - M_m > k * S_m?"}
    CRIT --> BASE2{"Also Breached Baseline?"}
    BASE2 -- "Yes" --> APPEND["Append Baseline Context"]
    BASE2 -- "No" --> INC["Group into Incident & Attribute App"]
    APPEND --> INC
    BASE -- "Yes" --> WARN["Flag WARNING + Record Reason"]
    BASE -- "No" --> OK["Normal Reading"]
    WARN --> INC
```

---

## 6. Error Handling & Security Model

| Concern | Mitigation & Safeguard Implementation |
| :--- | :--- |
| **Unprivileged Execution** | All metrics are read from world-readable `/proc` endpoints and user-space `df`/`ps`. Zero `sudo` calls exist in any collector, analyzer, or installer script. |
| **Malformed Log & Config Lines** | `analyze.py` counts and skips corrupted log lines without aborting; invalid or negative entries in `thresholds.conf` emit `stderr` warnings and fall back to safe defaults. |
| **Signal Handling & Clean Teardown** | `sysmon.sh` uses a no-op `trap ':' INT` handler (avoiding POSIX `SIG_IGN` inheritance) so `q` or `Ctrl+C` in `monitor.sh` immediately restores terminal cursor state (`\033[?25h`), clears the TUI frame, and returns to the menu. |
| **Safe Application Termination** | The interactive app closer in `sysmon.sh` restricts candidates to processes owned by `$USER`, excludes protected OS/desktop services (`systemd`, `Xorg`, `xfwm4`, `bash`, `zsh`, `glycin-*`), and sends graceful `SIGTERM` (`kill -TERM`) only after explicit `y/n` confirmation. |
| **Collision-Free Log Archiving** | Archiving compresses logs into `logs/archives/archived_<name>_YYYY-MM-DD_HH-MM-SS.zip` with matching date-stamped internal filenames so unzipping never overwrites active logs. |

---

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

---

# Live Demonstration & Test Guide (`DEMO_GUIDE.md`)
**Project:** Linux System Performance Monitor with Log-Based Anomaly Detection  
**Target Duration:** 5 Minutes (Classroom / Lab Presentation)

---

## 1. Safe Synthetic Anomaly Injection One-Liners

Use these self-terminating one-liners during a live demonstration to force reproducible CPU, memory, disk I/O, or network anomalies without hanging or crashing the presentation machine:

### 1.1 Multi-Core CPU Spike (15 Seconds)
```bash
# With stress-ng (if installed):
stress-ng --cpu "$(nproc)" --timeout 15s --quiet

# Dependency-free pure-Bash fallback (auto-stops after 15s):
pids=""; for _ in $(seq 1 "$(nproc)"); do (while :; do :; done) & pids="$pids $!"; done; (sleep 15; kill $pids 2>/dev/null) &
```

### 1.2 Memory Allocation Spike (~512 MB for 12 Seconds)
```bash
python3 -c "import time; buf = bytearray(512 * 1024 * 1024); time.sleep(12)"
```

### 1.3 Physical Disk I/O Write Burst (256 MB Synced to `/var/tmp`)
*Note: Writing to `/var/tmp` forces physical block-device writes in `/proc/diskstats`, whereas `/tmp` is often RAM-backed `tmpfs`.*
```bash
dd if=/dev/zero of=/var/tmp/sysmon_demo_io bs=1M count=256 conv=fdatasync status=none && rm -f /var/tmp/sysmon_demo_io
```

### 1.4 Network Interface Traffic Burst (Gateway Ping Flood, 8 Seconds)
```bash
GW=$(ip route | awk '/^default/ {print $3; exit}'); [[ -n "$GW" ]] && ping -c 40 -i 0.2 -s 1400 -W 1 "$GW" >/dev/null 2>&1
```

---

## 2. Step-by-Step 5-Minute Live Demo Script

### Minute 0:00–1:00 — Architecture & Two-Section Control Center
1. Open a terminal in the project folder and launch the interactive hub:
   ```bash
   bash sysmon.sh
   ```
2. **What to point out on screen:**
   * The top header displays the active alert limits loaded from `thresholds.conf` (`cpu>90%, disk>90%, mem>85%`) and the number of active logs and saved reports.
   * The menu is split into two primary operational pillars matching the project rubric:
     * **`1) Systems Monitoring`** (real-time data collection & TUI)
     * **`2) Logs Analysis`** (anomaly detection, app resource summarizer, and ZIP archiving)

### Minute 1:00–2:15 — Live Task Manager UI (`1. Systems Monitoring`)
1. Press **`1`** (`Systems Monitoring`), then press **`1`** (`Start Live Task Manager (UI Mode)`).
2. Let the dashboard refresh for 4–5 samples (`8–10 seconds`).
3. **What to point out on screen:**
   * **Kernel Telemetry Without Root:** CPU, Memory, Disk capacity, Disk I/O (`KB/s`), and Network RX/TX (`KB/s`) are calculated live from `/proc/stat`, `/proc/meminfo`, `/proc/diskstats`, `/proc/net/dev`, and `df -P`.
   * **Normalized Process Tables (`ps` + `sort`):** The Top 5 CPU and Top 5 Memory tables normalize per-process CPU usage across all cores ($0\text{--}100\%$ scale), exclude short-lived helper tools (`ps`, `awk`, `sort`), and translate cryptic thread names (`MainThread`, `x-www-browser`) into `firefox`.
4. Press **`q`** to stop monitoring. Point out that the TUI clears cleanly and returns straight to the **Systems Monitoring** menu without cluttering the terminal, then press **`0`** to return to the Main Menu.

### Minute 2:15–3:30 — Automated Stress & Anomaly Detection (`demo.sh` or Sample Fixtures)
*Option A (Live 45-Second Stress Pipeline):*
1. From the Main Menu, press **`3`** (`Run 45-Second Demo`).
2. **What to narrate while it runs:**
   * **Phase 1 (30s):** Collects 15 normal baseline readings at 2-second intervals into `logs/demo_monitor.log`.
   * **Phase 2 (15s):** Spawns multi-core CPU workers, writes $256\text{ MB}$ to `/var/tmp` via `dd conv=fdatasync`, and sends a network burst to the default gateway.
   * **Phase 3 & 4:** Stops the collector and runs `analyze.py` on the resulting log.

*Option B (Instant Verification Using Deterministic Sample Logs):*
1. If classroom time is tight, run the analyzer directly on the synthetic fixture logs:
   ```bash
   python3 analyze.py -l tests/samples/cpu_mem_spike.log
   python3 analyze.py -l tests/samples/disk_net_spike.log
   ```

### Minute 3:30–4:30 — Walkthrough of the Anomaly Report & App Summarizer
1. In `bash sysmon.sh`, press **`2`** (`Logs Analysis`).
2. Press **`1`** (`Quick Anomaly Check`) and point out the four parts of the report:
   * **Typical System Usage:** Shows typical (median), lowest, and peak values for every component.
   * **Grouped Incidents:** Instead of spamming 10 identical alert lines, consecutive spikes collapse into numbered incidents (`#1 [CRITICAL] CPU peak 100.0% | 8s, 5 readings | Top app: CPU Stress Test (stress-ng)`).
   * **Dual Detection Modes:** Point out how a $48\%$ memory surge (below the $85\%$ hard limit) is still caught as a `WARNING` by the robust Median + MAD baseline, while the $89.5\%$ reading triggers `CRITICAL`.
   * **What This Means & Top Resource-Heavy Apps:** Plain-English guidance plus an aggregated table ranking every app by Peak % and Times #1.
3. Press **`2`** (`App Resource Summary`) to demonstrate how the tool identifies currently running user apps (`Safe to close if unused`) while protecting core desktop services (`Kali Desktop Manager (xfwm4)` → `System service (keep running)`), offering a safe `y/n` prompt to close unused heavy apps.

### Minute 4:30–5:00 — Plain-English Logs, Collision-Free ZIP Archiving & Test Suite
1. In **`2. Logs Analysis`**, press **`4`** (`Read Activity Logs`) to show the aligned, plain-English log table (`Time | Status | CPU | Memory | Disk | Disk I/O | Summary`).
2. Press **`6`** (`Archive Logs to ZIP`) and archive the latest demo log (`logs/demo_YYYY-MM-DD_HH-MM-SS.log`).
   * Point out the per-session naming convention: every monitoring or demo run gets its own `YYYY-MM-DD_HH-MM-SS` timestamp so multiple runs in a single day never overwrite each other.
   * Point out that archiving compresses the log into `logs/archives/archived_demo_YYYY-MM-DD_HH-MM-SS.zip` (with `archived_demo_YYYY-MM-DD_HH-MM-SS.log` inside so unzipping never causes filename collisions) and removes it from the active log list.
3. Return to the Main Menu, press **`4`** (`Help, Desktop Install & Tests`) → **`2`** (`Run Automated Test Suite`) to show all **Bash CLI checks** and **14 Python unit tests** passing.
