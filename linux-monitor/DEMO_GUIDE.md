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
