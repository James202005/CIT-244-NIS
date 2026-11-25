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
