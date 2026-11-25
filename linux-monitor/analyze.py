#!/usr/bin/env python3
"""
analyze.py - Log-based anomaly detection for monitor.sh logs.
Part 2 of the final project (the "twist"): reads the timestamped log
produced by monitor.sh and flags suspicious readings two ways:

  1. Threshold mode   - absolute limits (e.g. cpu > 90%). Configurable
                        via --config (see thresholds.conf). Triggers CRITICAL.
  2. Baseline mode    - statistical: compares each reading against the log's
                        normal baseline. Uses a robust Median + MAD estimator
                        by default so sustained spikes do not mask themselves;
                        also supports classic mean/stddev and rolling prior
                        window modes. Triggers WARNING (or CRITICAL if paired
                        with a threshold breach).

Exit codes (automation / cron friendly):
  0  - analysis succeeded, no anomalies found
  2  - analysis succeeded, one or more anomalies found
  1  - error (invalid arguments, missing/empty log, I/O error)

No third-party packages required (Python 3.6+ standard library only).
"""

import argparse
import csv
import datetime as dt
import io
import json
import os
from pathlib import Path
import re
import statistics
import sys
import zipfile

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_LOGS_DIR = SCRIPT_DIR / "logs"
ARCHIVE_DIR = DEFAULT_LOGS_DIR / "archives"
DEFAULT_REPORTS_DIR = SCRIPT_DIR / "reports"
DEFAULT_CONFIG = SCRIPT_DIR / "thresholds.conf"

METRICS = ("cpu", "mem", "disk", "disk_io", "net_in", "net_out")
REQUIRED_METRICS = ("cpu", "mem", "disk", "net_in", "net_out")
UNITS = {
    "cpu": "%",
    "mem": "%",
    "disk": "%",
    "disk_io": "KB/s",
    "net_in": "KB/s",
    "net_out": "KB/s",
}
NAMES = {
    "cpu": "CPU",
    "mem": "Memory",
    "disk": "Disk Space",
    "disk_io": "Disk I/O",
    "net_in": "Download",
    "net_out": "Upload",
}
TIPS = {
    "cpu": "High CPU slows down the computer — check or close the busiest app listed above.",
    "mem": "High memory usage — close unused browser tabs or memory-heavy apps.",
    "disk": "Disk space is getting full — delete unneeded files to keep the system responsive.",
    "disk_io": "Heavy disk reading/writing detected (for example, a large file copy, backup, or scan).",
    "net_in": "Unusual download spike — check active downloads, updates, or streaming.",
    "net_out": "Unusual upload spike — check file uploads, backups, or background transfers.",
}
# Minimum scale floor for robust baseline so normal background chatter on an
# idle desktop (e.g. a 30 KB/s log write or 4 KB/s packet) does not trigger
# false alarms, while real spikes (hundreds of KB/s or MB/s) still stand out.
MIN_SCALE = {
    "cpu": 5.0,
    "mem": 2.0,
    "disk": 1.0,
    "disk_io": 250.0,
    "net_in": 25.0,
    "net_out": 25.0,
}

# Built-in defaults; overridden by --config values.
DEFAULT_THRESHOLDS = {"cpu": 90.0, "mem": 85.0, "disk": 90.0}
MIN_BASELINE_READINGS = 5   # minimum samples required for a trustworthy baseline

LINE_RE = re.compile(
    r"^(?P<date>\d{4}-\d{2}-\d{2})\s+(?P<time>\d{2}:\d{2}:\d{2})\s+(?P<rest>.*)$"
)
TOKEN_RE = re.compile(r"([a-z_]+)=(\S+)")
NUM_RE = re.compile(r"(-?\d+(?:\.\d+)?)")
REL_TIME_RE = re.compile(r"^(\d+)([smhd])$", re.IGNORECASE)
APP_TOKEN_RE = re.compile(
    r"^(?P<name>.+?)\s*\((?:(?P<pid>\d+):)?(?P<pct>\d+(?:\.\d+)?)%\)$"
)

# Short-lived CLI utility commands that should never be listed as "apps"
IGNORED_HELPER_CMDS = {
    "ps", "awk", "gawk", "mawk", "sort", "head", "tail", "grep", "egrep",
    "fgrep", "sed", "wc", "date", "df", "tr", "cut", "cat", "sleep",
    "dirname", "basename", "readlink", "id", "hostname", "nproc",
}

# Maps raw Linux process / thread names to friendly, human-recognizable labels
FRIENDLY_APP_NAMES = {
    "x-www-browser": "Firefox Web Browser",
    "firefox": "Firefox Web Browser",
    "firefox-esr": "Firefox Web Browser",
    " firefox-esr": "Firefox Web Browser",
    "mainthread": "Firefox Web Browser",
    "web content": "Firefox Web Browser",
    "web_content": "Firefox Web Browser",
    "isolated web co": "Firefox Web Browser",
    "isolated_web_co": "Firefox Web Browser",
    "privileged cont": "Firefox Web Browser",
    "privileged_cont": "Firefox Web Browser",
    "privileged": "Firefox Web Browser",
    "socket process": "Firefox Web Browser",
    "utility process": "Firefox Web Browser",
    "rdd process": "Firefox Web Browser",
    "chromium": "Chromium Web Browser",
    "chromium-browser": "Chromium Web Browser",
    "chrome": "Google Chrome",
    "google-chrome": "Google Chrome",
    "code": "VS Code Editor",
    "code-oss": "VS Code Editor",
    "codium": "VSCodium Editor",
    "mousepad": "Mousepad Text Editor",
    "gedit": "Text Editor (gedit)",
    "nano": "Nano Text Editor",
    "vim": "Vim Text Editor",
    "nvim": "Neovim Text Editor",
    "thunar": "File Manager (Thunar)",
    "nautilus": "File Manager (Files)",
    "nemo": "File Manager (Nemo)",
    "dolphin": "File Manager (Dolphin)",
    "vlc": "VLC Media Player",
    "libreoffice": "LibreOffice",
    "soffice.bin": "LibreOffice",
    "burpsuite": "Burp Suite",
    "wireshark": "Wireshark",
    "nmap": "Nmap Scanner",
    "metasploit": "Metasploit",
    "msfconsole": "Metasploit",
    "stress-ng": "CPU Stress Test (stress-ng)",
    "dd": "Disk Write Tool (dd)",
    "python3": "Python Script (python3)",
    "python": "Python Script (python)",
    "node": "Node.js App (node)",
    "java": "Java App (java)",
    "curl": "Download Tool (curl)",
    "wget": "Download Tool (wget)",
    "ping": "Network Ping (ping)",
    # Protected Desktop / System Services
    "xfwm4": "Kali Desktop Manager (xfwm4)",
    "xfdesktop": "Kali Desktop Wallpaper (xfdesktop)",
    "xfsettingsd": "Kali Desktop Settings (xfsettingsd)",
    "xfce4-panel": "Kali Top Panel (xfce4-panel)",
    "xfce4-session": "Kali Desktop Session",
    "xfce4-terminal": "Terminal App",
    "qterminal": "Terminal App (QTerminal)",
    "gnome-terminal": "Terminal App",
    "konsole": "Terminal App",
    "xorg": "Display Server (Xorg)",
    "xwayland": "Display Server (Xwayland)",
    "systemd": "Linux System Core (systemd)",
    "init": "Linux System Core (init)",
    "networkmanager": "Network Service (NetworkManager)",
    "dbus-daemon": "System Message Bus (dbus)",
    "dbus-broker": "System Message Bus (dbus)",
    "pulseaudio": "Audio Service (PulseAudio)",
    "pipewire": "Audio Service (PipeWire)",
    "wireplumber": "Audio Service (WirePlumber)",
    "glycin-svg": "System Image Loader (glycin)",
    "glycin-image-rs": "System Image Loader (glycin)",
    "tumblerd": "File Thumbnail Service",
    "vboxclient": "VirtualBox Guest Service",
    "vboxservice": "VirtualBox Guest Service",
    "vmtoolsd": "VMware Guest Service",
    "sshd": "SSH Remote Service (sshd)",
    "bash": "Terminal Shell (bash)",
    "zsh": "Terminal Shell (zsh)",
    "sh": "Terminal Shell (sh)",
}

PROTECTED_APPS = {
    "systemd", "init", "kthreadd", "xorg", "xwayland", "xfwm4", "xfdesktop",
    "xfsettingsd", "lightdm", "gdm", "gdm3", "sddm", "dbus-daemon",
    "dbus-broker", "networkmanager", "wpa_supplicant", "sshd", "udevd",
    "systemd-udevd", "systemd-journald", "systemd-logind", "systemd-resolved",
    "polkitd", "rtkit-daemon", "pulseaudio", "pipewire", "wireplumber",
    "vboxclient", "vboxservice", "vmtoolsd", "vmware-vmblock-fuse", "bash",
    "zsh", "sh", "tmux", "screen", "qterminal", "xfce4-terminal",
    "gnome-terminal", "konsole", "sysmon.sh", "monitor.sh",
    "glycin-svg", "glycin-image-rs", "tumblerd",
}
PROTECTED_PREFIXES = (
    "xfce4-", "kworker", "ksoftirqd", "migration", "rcu_", "jbd2", "gvfs",
    "systemd-", "glycin-",
)

# Maps human-readable pipe-separated labels to canonical metric keys
HUMAN_LABEL_MAP = {
    "cpu": "cpu",
    "memory": "mem",
    "mem": "mem",
    "disk": "disk",
    "disk space": "disk",
    "disk i/o": "disk_io",
    "disk io": "disk_io",
    "disk activity": "disk_io",
    "download": "net_in",
    "network in": "net_in",
    "net in": "net_in",
    "upload": "net_out",
    "network out": "net_out",
    "net out": "net_out",
}


def parse_timestamp(text):
    """Parse 'YYYY-MM-DD HH:MM:SS', 'YYYY-MM-DD', or relative '30m'/'2h'/'1d'."""
    text = text.strip()
    m = REL_TIME_RE.match(text)
    if m:
        amount = int(m.group(1))
        unit = m.group(2).lower()
        delta = {
            "s": dt.timedelta(seconds=amount),
            "m": dt.timedelta(minutes=amount),
            "h": dt.timedelta(hours=amount),
            "d": dt.timedelta(days=amount),
        }[unit]
        return dt.datetime.now() - delta
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%d"):
        try:
            return dt.datetime.strptime(text, fmt)
        except ValueError:
            continue
    raise ValueError(
        f"invalid timestamp '{text}' (use 'YYYY-MM-DD HH:MM:SS', 'YYYY-MM-DD', or e.g. '30m'/'2h')"
    )


def _parse_human_segments(rest, reading):
    """Parse pipe-separated human-readable log fields into reading dict."""
    found = {}
    for seg in rest.split("|"):
        part = seg.strip()
        if not part:
            continue
        if ":" not in part:
            if part.upper() in ("OK", "HIGH", "ALERT", "WARN"):
                reading["status"] = part.upper()
            continue
        label, _, val_str = part.partition(":")
        key_l = label.strip().lower()
        val_str = val_str.strip()
        if key_l in HUMAN_LABEL_MAP:
            mnum = NUM_RE.search(val_str)
            if not mnum:
                return False
            found[HUMAN_LABEL_MAP[key_l]] = float(mnum.group(1))
        elif key_l in ("top cpu", "busiest app"):
            reading["top_cpu"] = val_str
        elif key_l in ("top memory", "top mem"):
            reading["top_mem"] = val_str
        elif key_l in ("network", "adapter", "iface"):
            reading["iface"] = val_str
    for metric in REQUIRED_METRICS:
        if metric not in found:
            return False
        reading[metric] = found[metric]
    reading["disk_io"] = found.get("disk_io")
    return True


def format_value(value, unit):
    """Format a metric value with auto-scaled units for human-readable output."""
    if unit == "KB/s" and value >= 1024.0:
        return f"{value / 1024.0:.1f} MB/s"
    if unit == "%":
        return f"{value:.1f}%"
    return f"{value:.1f} {unit}"


def _parse_lines(lines):
    """Parse an iterable of text lines into (readings, skipped)."""
    readings, skipped = [], 0
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = LINE_RE.match(line)
        if not m:
            skipped += 1
            continue
        ts_str = f"{m.group('date')} {m.group('time')}"
        try:
            ts_dt = dt.datetime.strptime(ts_str, "%Y-%m-%d %H:%M:%S")
        except ValueError:
            skipped += 1
            continue
        rest = m.group("rest").strip()
        reading = {"ts": ts_str, "dt": ts_dt}

        if rest.startswith("|") or " | " in rest:
            if not _parse_human_segments(rest, reading):
                skipped += 1
                continue
        else:
            kv = dict(TOKEN_RE.findall(rest))
            try:
                for metric in REQUIRED_METRICS:
                    reading[metric] = float(kv[metric])
                reading["disk_io"] = (
                    float(kv["disk_io"]) if "disk_io" in kv else None
                )
            except (KeyError, ValueError):
                skipped += 1
                continue
            if "iface" in kv:
                reading["iface"] = kv["iface"]
            if "top_cpu" in kv:
                reading["top_cpu"] = kv["top_cpu"]
            if "top_mem" in kv:
                reading["top_mem"] = kv["top_mem"]
        readings.append(reading)
    return readings, skipped


def parse_log(path):
    """Parse a monitor.sh log (plain text or .zip archive) into reading dicts.

    Supports BOTH the human-readable pipe-separated format AND the legacy
    key=value format, as well as zipped log archives (.zip). Returns
    (readings, skipped) where 'skipped' counts malformed lines (never fatal).
    """
    p = Path(path)
    try:
        if p.suffix.lower() == ".zip":
            all_readings, total_skipped = [], 0
            with zipfile.ZipFile(p, "r") as zf:
                members = [n for n in sorted(zf.namelist()) if n.lower().endswith(".log")]
                for name in members:
                    with zf.open(name, "r") as member_fh:
                        text = member_fh.read().decode("utf-8", errors="replace")
                    r, s = _parse_lines(text.splitlines())
                    all_readings.extend(r)
                    total_skipped += s
            all_readings.sort(key=lambda item: item["dt"])
            return all_readings, total_skipped

        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            return _parse_lines(fh)
    except (OSError, zipfile.BadZipFile) as exc:
        sys.exit(f"analyze.py: error: cannot read log '{path}': {exc}")


def load_thresholds(path):
    """Load 'metric=value' lines from a config file; blank/# lines ignored.
    Unknown metric names and bad values produce warnings, not crashes."""
    thresholds = {}
    if not path:
        return thresholds
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for lineno, raw in enumerate(fh, 1):
                line = raw.split("#", 1)[0].strip()
                if not line:
                    continue
                if "=" not in line:
                    print(
                        f"analyze.py: warning: {path}:{lineno}: "
                        f"ignoring malformed line '{raw.rstrip()}'",
                        file=sys.stderr,
                    )
                    continue
                name, _, value = line.partition("=")
                name = name.strip()
                try:
                    val = float(value.strip())
                except ValueError:
                    print(
                        f"analyze.py: warning: {path}:{lineno}: "
                        f"bad number '{value.strip()}'",
                        file=sys.stderr,
                    )
                    continue
                if name not in METRICS:
                    print(
                        f"analyze.py: warning: {path}:{lineno}: "
                        f"unknown metric '{name}'",
                        file=sys.stderr,
                    )
                    continue
                if val < 0:
                    print(
                        f"analyze.py: warning: {path}:{lineno}: "
                        f"negative threshold for '{name}' ignored",
                        file=sys.stderr,
                    )
                    continue
                thresholds[name] = val
    except OSError as exc:
        sys.exit(f"analyze.py: error: cannot read config '{path}': {exc}")
    return thresholds


def estimate_center_scale(vals, metric, method):
    """Return (center, scale) for a numeric sample using 'robust' or 'mean'.

    'robust' uses Median + 1.4826 * MAD (scaled to match normal stddev) so
    sustained spikes do not inflate the baseline and mask themselves. When
    >50% of readings are identical (MAD == 0) but variance exists, falls back
    to 1.2533 * mean(|x - median|) with a small per-metric noise floor.
    """
    if method == "mean":
        return statistics.mean(vals), statistics.pstdev(vals)

    # Robust (Median + MAD)
    center = statistics.median(vals)
    if min(vals) == max(vals):
        return center, 0.0
    devs = [abs(v - center) for v in vals]
    mad = statistics.median(devs)
    if mad > 0:
        scale = max(1.4826 * mad, MIN_SCALE[metric])
    else:
        mean_ad = statistics.mean(devs)
        scale = max(1.2533 * mean_ad, MIN_SCALE[metric])
    return center, scale


def compute_stats(readings, metrics, window, method):
    """Per-metric summary stats over the baseline window."""
    base = readings[-window:] if window and window > 0 else readings
    stats = {}
    est_method = "mean" if method == "mean" else "robust"
    for metric in metrics:
        vals = [r[metric] for r in base if r[metric] is not None]
        if len(vals) >= MIN_BASELINE_READINGS:
            center, scale = estimate_center_scale(vals, metric, est_method)
            stats[metric] = {
                "center": center,
                "scale": scale,
                "min": min(vals),
                "max": max(vals),
                "count": len(vals),
            }
    return stats


def _baseline_breach(value, center, scale, sigma, direction):
    """Check if value breaches baseline; return 'HIGH', 'LOW', or None."""
    if scale <= 0:
        return None
    diff = value - center
    if diff > sigma * scale:
        return "HIGH"
    if direction == "both" and -diff > sigma * scale:
        return "LOW"
    return None


def find_anomalies(readings, metrics, thresholds, stats, sigma, method, window, direction):
    """Return list of anomaly dicts in chronological order."""
    found = []
    # Pre-collect series for rolling prior baseline
    series = {m: [] for m in metrics}

    for reading in readings:
        for metric in metrics:
            value = reading[metric]
            if value is None:
                continue

            reasons = []
            hit_threshold = False
            hit_direction = None

            if metric in thresholds and value > thresholds[metric]:
                hit_threshold = True
                hit_direction = "HIGH"
                reasons.append(f"exceeded {thresholds[metric]:g}{UNITS[metric]} alert limit")

            if method == "rolling":
                prior = series[metric][-window:] if window and window > 0 else series[metric]
                if len(prior) >= MIN_BASELINE_READINGS:
                    center, scale = estimate_center_scale(prior, metric, "robust")
                    bdir = _baseline_breach(value, center, scale, sigma, direction)
                    if bdir:
                        hit_direction = hit_direction or bdir
                        word = "higher" if bdir == "HIGH" else "lower"
                        reasons.append(
                            f"much {word} than recent typical ({center:.1f}{UNITS[metric]})"
                        )
            elif metric in stats:
                center = stats[metric]["center"]
                scale = stats[metric]["scale"]
                bdir = _baseline_breach(value, center, scale, sigma, direction)
                if bdir:
                    hit_direction = hit_direction or bdir
                    word = "higher" if bdir == "HIGH" else "lower"
                    reasons.append(
                        f"much {word} than typical ({center:.1f}{UNITS[metric]})"
                    )

            series[metric].append(value)

            if reasons:
                culprit = None
                if metric == "cpu":
                    culprit = format_culprit(reading.get("top_cpu"))
                elif metric == "mem":
                    culprit = format_culprit(reading.get("top_mem"))
                severity = "CRITICAL" if hit_threshold else "WARNING"
                found.append(
                    {
                        "ts": reading["ts"],
                        "severity": severity,
                        "metric": metric,
                        "component": NAMES[metric],
                        "value": value,
                        "unit": UNITS[metric],
                        "direction": hit_direction or "HIGH",
                        "culprit": culprit,
                        "reasons": reasons,
                    }
                )
    return found


def group_incidents(anomalies, max_gap_seconds=30):
    """Group consecutive anomalies on the same component into incidents.

    Reduces alert noise (e.g. 5 consecutive 100% CPU readings become one
    incident with start/end times, duration, count, and peak reading).
    """
    open_by_metric = {}
    incidents = []

    for a in anomalies:
        a_dt = dt.datetime.strptime(a["ts"], "%Y-%m-%d %H:%M:%S")
        m = a["metric"]
        cur = open_by_metric.get(m)
        if cur is not None and (a_dt - cur["_end_dt"]).total_seconds() <= max_gap_seconds:
            cur["end_ts"] = a["ts"]
            cur["_end_dt"] = a_dt
            cur["duration_sec"] = int((a_dt - cur["_start_dt"]).total_seconds())
            cur["count"] += 1
            if a["severity"] == "CRITICAL":
                cur["severity"] = "CRITICAL"
            if a["value"] >= cur["peak_value"]:
                cur["peak_value"] = a["value"]
                if a["culprit"]:
                    cur["culprit"] = a["culprit"]
        else:
            inc = {
                "metric": m,
                "component": a["component"],
                "severity": a["severity"],
                "start_ts": a["ts"],
                "end_ts": a["ts"],
                "duration_sec": 0,
                "count": 1,
                "peak_value": a["value"],
                "unit": a["unit"],
                "culprit": a["culprit"],
                "_start_dt": a_dt,
                "_end_dt": a_dt,
            }
            incidents.append(inc)
            open_by_metric[m] = inc

    cleaned = []
    for idx, inc in enumerate(incidents, 1):
        cleaned.append(
            {
                "id": idx,
                "metric": inc["metric"],
                "component": inc["component"],
                "severity": inc["severity"],
                "start_ts": inc["start_ts"],
                "end_ts": inc["end_ts"],
                "duration_sec": inc["duration_sec"],
                "count": inc["count"],
                "peak_value": inc["peak_value"],
                "unit": inc["unit"],
                "culprit": inc["culprit"],
            }
        )
    return cleaned


FRIENDLY_VALUES_SET = set(FRIENDLY_APP_NAMES.values())


def friendly_app_name(raw_name):
    """Translate cryptic Linux process/thread names into friendly app names."""
    if not raw_name:
        return ""
    clean = raw_name.strip()
    if clean in FRIENDLY_VALUES_SET:
        return clean
    low = clean.lower()
    if low in FRIENDLY_APP_NAMES:
        return FRIENDLY_APP_NAMES[low]
    base = os.path.basename(clean)
    if base in FRIENDLY_VALUES_SET:
        return base
    base_low = base.lower()
    if base_low in FRIENDLY_APP_NAMES:
        return FRIENDLY_APP_NAMES[base_low]
    for pref, label in (
        ("isolated web", "Firefox Web Browser"),
        ("privileged con", "Firefox Web Browser"),
        ("web content", "Firefox Web Browser"),
        ("xfce4-", f"Kali Desktop ({base})"),
        ("glycin-", "System Image Loader (glycin)"),
        ("gvfs", "File System Service (gvfs)"),
        ("kworker", "Linux Kernel Worker"),
    ):
        if base_low.startswith(pref):
            return label
    return base


def format_culprit(raw_token):
    """Format a raw culprit token like 'x-www-browser (24.1%)' with friendly name."""
    if not raw_token:
        return None
    name, pct = parse_app_token(raw_token)
    if not name or name.lower() in IGNORED_HELPER_CMDS:
        return None
    friendly = friendly_app_name(name)
    if pct > 0:
        return f"{friendly} ({pct:.1f}%)"
    return friendly


def parse_app_token(raw):
    """Extract (app_name, pct) from 'firefox (14.2%)' or 'stress-ng(4120:98.1%)'."""
    if not raw:
        return None, 0.0
    text = raw.strip()
    m = APP_TOKEN_RE.match(text)
    if m:
        name = m.group("name").strip()
        if name.lower() == "none":
            return None, 0.0
        return name, float(m.group("pct"))
    if text.lower().startswith("none"):
        return None, 0.0
    return text, 0.0


def is_protected_app(name):
    """Return True if process is a core OS/desktop service that should not be closed."""
    if not name:
        return True
    low = name.strip().lower()
    if low in PROTECTED_APPS or low in IGNORED_HELPER_CMDS:
        return True
    if any(low.startswith(pref) for pref in PROTECTED_PREFIXES):
        return True
    # Also check if friendly name maps to a system/desktop/terminal service
    friendly_low = friendly_app_name(name).lower()
    return any(
        kw in friendly_low
        for kw in (
            "system ", "kali desktop", "kali top panel", "display server",
            "terminal ", "audio service", "network service", "message bus",
            "guest service", "thumbnail service", "kernel worker", "ssh remote",
        )
    )


def summarize_top_apps(readings):
    """Aggregate top_cpu and top_mem across readings using friendly app names."""
    buckets = {}  # (friendly_name, resource) -> {"vals": [], "raw_names": set()}
    total = len(readings)
    for r in readings:
        for field, resource in (("top_cpu", "CPU"), ("top_mem", "Memory")):
            raw_name, pct = parse_app_token(r.get(field))
            if not raw_name or raw_name.lower() in IGNORED_HELPER_CMDS:
                continue
            disp_name = friendly_app_name(raw_name)
            entry = buckets.setdefault(
                (disp_name, resource), {"vals": [], "raw": raw_name}
            )
            entry["vals"].append(pct)

    items = []
    for (disp_name, resource), info in buckets.items():
        vals = info["vals"]
        protected = is_protected_app(info["raw"]) or is_protected_app(disp_name)
        peak = max(vals)
        avg = statistics.mean(vals)
        items.append(
            {
                "name": disp_name,
                "raw_name": info["raw"],
                "resource": resource,
                "peak_pct": round(peak, 1),
                "avg_pct": round(avg, 1),
                "count": len(vals),
                "total_readings": total,
                "protected": protected,
                "advice": (
                    "System service (keep running)"
                    if protected
                    else "Safe to close if unused"
                ),
            }
        )
    items.sort(key=lambda x: (-x["peak_pct"], -x["count"], x["name"]))
    return items


def build_apps_only_report(log_path, readings):
    """Build a focused plain-English summary of the heaviest apps in the log."""
    apps = summarize_top_apps(readings)
    bar = "=" * 84
    out = [
        bar,
        "  APP RESOURCE SUMMARY (Which Apps Used the Most CPU & Memory)",
        bar,
        f"Log checked      : {log_path}",
        f"Readings checked : {len(readings)}",
        "",
    ]
    if not apps:
        out.append("No per-app process data was recorded in this log.")
    else:
        out.append(
            f"{'App Name':<28} {'Resource':<8} {'Peak':>7} {'Typical':>8} "
            f"{'Times #1':>10}  {'Recommendation'}"
        )
        out.append("-" * 84)
        for a in apps:
            times_str = f"{a['count']}/{a['total_readings']}"
            out.append(
                f"{a['name'][:28]:<28} {a['resource']:<8} "
                f"{a['peak_pct']:>6.1f}% {a['avg_pct']:>7.1f}% "
                f"{times_str:>10}  {a['advice']}"
            )
        closable = [a["name"] for a in apps if not a["protected"]]
        seen_closable = list(dict.fromkeys(closable))
        out.append("")
        if seen_closable:
            out.append(
                "Closable user apps taking the most resources: "
                + ", ".join(seen_closable)
            )
        else:
            out.append(
                "Only core system/desktop services led resource usage — nothing needs closing."
            )
    out.append(bar)
    return "\n".join(out) + "\n"


def build_summary(anomalies):
    """Build per-component and per-severity counts."""
    by_metric = {}
    by_severity = {"CRITICAL": 0, "WARNING": 0}
    for a in anomalies:
        by_metric[a["metric"]] = by_metric.get(a["metric"], 0) + 1
        by_severity[a["severity"]] = by_severity.get(a["severity"], 0) + 1
    return by_metric, by_severity


def build_text_report(
    log_path, readings, total_readings, skipped, metrics, thresholds,
    window, sigma, method, direction, stats, anomalies
):
    base_len = len(readings[-window:]) if window and window > 0 else len(readings)
    by_metric, by_severity = build_summary(anomalies)

    bar = "=" * 76
    health_line = (
        "HEALTHY - everything is running normally"
        if not anomalies
        else f"ATTENTION NEEDED - {len(anomalies)} unusual reading(s) "
             f"({by_severity['CRITICAL']} critical, {by_severity['WARNING']} warnings)"
    )
    out = [
        bar,
        "  SYSTEM HEALTH & ANOMALY REPORT",
        bar,
        f"Overall status    : {health_line}",
        f"Log checked       : {log_path}",
        f"Readings checked  : {len(readings)}"
        + (f" of {total_readings} (filtered)" if len(readings) != total_readings else ""),
    ]
    if skipped:
        out.append(f"Unreadable lines  : {skipped} (safely skipped)")

    thr = ", ".join(
        f"{NAMES[m]} over {v:g}{UNITS[m]}"
        for m, v in sorted(thresholds.items())
        if m in metrics
    ) or "none"
    out.append(f"Alert limits      : {thr}")
    out.append("Spike detection   : automatic (smart baseline)")

    out.append("")
    out.append("--- Typical System Usage (What Was Normal In This Log) ---")
    if not stats:
        out.append(f"(Need at least {MIN_BASELINE_READINGS} readings to measure typical usage)")
    else:
        c_hdr = "Average" if method == "mean" else "Typical"
        out.append(
            f"{'Component':<13} {'Unit':<5} {c_hdr:>10} {'Lowest':>10} {'Peak':>10}"
        )
        for metric in metrics:
            if metric in stats:
                st = stats[metric]
                out.append(
                    f"{NAMES[metric]:<13} {UNITS[metric]:<5} "
                    f"{st['center']:>10.1f} {st['min']:>10.1f} {st['max']:>10.1f}"
                )

    out.append("")
    incidents = group_incidents(anomalies)
    out.append(
        f"--- Unusual Activity Found: {len(anomalies)} reading(s) across "
        f"{len(incidents)} incident(s) "
        f"(CRITICAL: {by_severity['CRITICAL']}, WARNING: {by_severity['WARNING']}) ---"
    )
    if not anomalies:
        out.append("None - all readings are within normal ranges.")
    else:
        out.append("")
        out.append("Grouped Incidents:")
        for inc in incidents:
            peak_str = format_value(inc["peak_value"], inc["unit"])
            span = (
                f"{inc['start_ts']} -> {inc['end_ts'][11:]} ({inc['duration_sec']}s, {inc['count']} readings)"
                if inc["count"] > 1
                else f"{inc['start_ts']} (1 reading)"
            )
            culprit = f" | Top app: {inc['culprit']}" if inc["culprit"] else ""
            out.append(
                f"  #{inc['id']} [{inc['severity']:<8}] {inc['component']:<11} "
                f"peak {peak_str:>10} | {span}{culprit}"
            )

        out.append("")
        out.append("Detailed Readings:")
        for a in anomalies:
            reasons = "; ".join(a["reasons"])
            val_str = format_value(a["value"], a["unit"])
            culprit = f" | Top app: {a['culprit']}" if a["culprit"] else ""
            out.append(
                f"  [{a['ts']}] {a['severity']:<8} {a['component']:<11} "
                f"{val_str:>10} -> {reasons}{culprit}"
            )
        summary = ", ".join(
            f"{NAMES[m]} ({c})"
            for m, c in sorted(by_metric.items(), key=lambda kv: -kv[1])
        )
        out.append("")
        out.append(f"Affected parts    : {summary}")
        out.append(
            f"Severity breakdown: {by_severity['CRITICAL']} Critical, "
            f"{by_severity['WARNING']} Warning ({len(incidents)} grouped incident(s))"
        )
        out.append("")
        out.append("--- What This Means ---")
        for m, _ in sorted(by_metric.items(), key=lambda kv: -kv[1]):
            if m in TIPS:
                out.append(f"  * {NAMES[m]}: {TIPS[m]}")

    top_apps = summarize_top_apps(readings)
    if top_apps:
        out.append("")
        out.append("--- Top Resource-Heavy Apps (Log Summary) ---")
        out.append(
            f"{'App Name':<28} {'Resource':<8} {'Peak':>7} {'Typical':>8} "
            f"{'Times #1':>10}  {'Recommendation'}"
        )
        for a in top_apps[:8]:
            times_str = f"{a['count']}/{a['total_readings']}"
            out.append(
                f"{a['name'][:28]:<28} {a['resource']:<8} "
                f"{a['peak_pct']:>6.1f}% {a['avg_pct']:>7.1f}% "
                f"{times_str:>10}  {a['advice']}"
            )
    out.append(bar)
    return "\n".join(out) + "\n"


def build_json_report(
    log_path, readings, total_readings, skipped, metrics, thresholds,
    window, sigma, method, direction, stats, anomalies
):
    by_metric, by_severity = build_summary(anomalies)
    incidents = group_incidents(anomalies)
    top_apps = summarize_top_apps(readings)
    payload = {
        "meta": {
            "log_file": log_path,
            "readings_analyzed": len(readings),
            "total_readings": total_readings,
            "malformed_lines_skipped": skipped,
            "metrics": list(metrics),
            "thresholds": {m: thresholds[m] for m in metrics if m in thresholds},
            "baseline_method": method,
            "baseline_window": window,
            "sigma": sigma,
            "direction": direction,
        },
        "baseline_stats": {
            m: {
                "component": NAMES[m],
                "unit": UNITS[m],
                "center": round(stats[m]["center"], 2),
                "scale": round(stats[m]["scale"], 2),
                "min": round(stats[m]["min"], 2),
                "max": round(stats[m]["max"], 2),
                "count": stats[m]["count"],
            }
            for m in metrics
            if m in stats
        },
        "top_apps": top_apps,
        "incidents": incidents,
        "anomalies": anomalies,
        "summary": {
            "total_anomalies": len(anomalies),
            "total_incidents": len(incidents),
            "by_severity": by_severity,
            "by_component": {NAMES[m]: c for m, c in by_metric.items()},
            "tips": {NAMES[m]: TIPS[m] for m in by_metric if m in TIPS},
        },
    }
    return json.dumps(payload, indent=2) + "\n"


def build_csv_report(anomalies):
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")
    writer.writerow(
        [
            "timestamp",
            "severity",
            "metric",
            "component",
            "value",
            "unit",
            "direction",
            "culprit",
            "reasons",
        ]
    )
    for a in anomalies:
        writer.writerow(
            [
                a["ts"],
                a["severity"],
                a["metric"],
                a["component"],
                f"{a['value']:.1f}",
                a["unit"],
                a["direction"],
                a["culprit"] or "",
                "; ".join(a["reasons"]),
            ]
        )
    return buf.getvalue()


STAMP_SUFFIX_RE = re.compile(r"_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}$")


def _archived_stem(stem, stamp):
    """Build 'archived_<stem>' without doubling an existing date-time suffix."""
    base = stem[9:] if stem.startswith("archived_") else stem
    if STAMP_SUFFIX_RE.search(base):
        return f"archived_{base}"
    return f"archived_{base}_{stamp}"


def create_archive(mode="all", log_path="", clear_after=True):
    """Archive logs (or a full support bundle) into logs/archives/*.zip.

    Both the .zip archive and each .log file stored inside it are given a
    clear 'archived_<name>_YYYY-MM-DD_HH-MM-SS.log' filename (without
    doubling timestamps if the log already has a session timestamp) so
    unzipping never confuses files or overwrites active logs.
    """
    ARCHIVE_DIR.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now().strftime("%Y-%m-%d_%H-%M-%S")
    files_to_zip = []
    clear_candidates = []

    if mode == "single":
        target = Path(log_path).resolve() if log_path else None
        if not target or not target.is_file():
            raise ValueError("Please select a valid log file to archive.")
        if target.suffix.lower() == ".zip":
            raise ValueError("This file is already a .zip archive.")
        if target.stat().st_size == 0:
            raise ValueError("This log file is currently empty.")
        astem = _archived_stem(target.stem, stamp)
        inner_name = f"{astem}.log"
        files_to_zip.append((target, inner_name))
        if target.parent == DEFAULT_LOGS_DIR.resolve():
            clear_candidates.append(target)
        zip_name = f"{astem}.zip"
    elif mode == "all":
        if DEFAULT_LOGS_DIR.is_dir():
            for p in sorted(DEFAULT_LOGS_DIR.glob("*.log")):
                if p.is_file() and p.stat().st_size > 0:
                    inner_name = f"{_archived_stem(p.stem, stamp)}.log"
                    files_to_zip.append((p, inner_name))
                    clear_candidates.append(p)
        if not files_to_zip:
            raise ValueError("No non-empty log files found in logs/ to archive.")
        zip_name = f"archived_logs_{stamp}.zip"
    elif mode == "bundle":
        if DEFAULT_LOGS_DIR.is_dir():
            for p in sorted(DEFAULT_LOGS_DIR.glob("*.log")):
                if p.is_file() and p.stat().st_size > 0:
                    files_to_zip.append((p, f"logs/{_archived_stem(p.stem, stamp)}.log"))
        if DEFAULT_REPORTS_DIR.is_dir():
            for pat in ("*.txt", "*.json", "*.csv"):
                for p in sorted(DEFAULT_REPORTS_DIR.glob(pat)):
                    if p.is_file():
                        files_to_zip.append((p, f"reports/{p.name}"))
        if DEFAULT_CONFIG.is_file():
            files_to_zip.append((DEFAULT_CONFIG, "thresholds.conf"))
        if not files_to_zip:
            raise ValueError("Nothing to bundle yet (no logs or reports found).")
        zip_name = f"support_bundle_{stamp}.zip"
    else:
        raise ValueError("Invalid archive mode (use 'single', 'all', or 'bundle').")

    out_path = ARCHIVE_DIR / zip_name
    raw_bytes = sum(p.stat().st_size for p, _ in files_to_zip)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for src, arcname in files_to_zip:
            zf.write(src, arcname=arcname)
    zip_bytes = out_path.stat().st_size

    cleared = []
    if clear_after and clear_candidates:
        for p in clear_candidates:
            try:
                p.unlink()
                cleared.append(p.name)
            except OSError:
                pass

    ratio = round((1 - zip_bytes / raw_bytes) * 100, 1) if raw_bytes > 0 else 0.0
    return {
        "name": zip_name,
        "path": str(out_path.relative_to(SCRIPT_DIR)).replace("\\", "/"),
        "inner_files": [arcname for _, arcname in files_to_zip],
        "files_count": len(files_to_zip),
        "raw_bytes": raw_bytes,
        "zip_bytes": zip_bytes,
        "saved_pct": max(0.0, ratio),
        "cleared": cleared,
    }


def read_log_entries(log_path, only_issues=False, limit=40):
    """Return plain-English structured entries from a log or .zip archive."""
    readings, skipped = parse_log(log_path)
    thr = dict(DEFAULT_THRESHOLDS)
    if DEFAULT_CONFIG.is_file():
        thr.update(load_thresholds(str(DEFAULT_CONFIG)))
    entries = []
    for r in reversed(readings[-limit:]):
        issues = []
        status = "Normal"
        if r["cpu"] >= thr.get("cpu", 90):
            status = "Alert"
            issues.append(f"CPU very high ({r['cpu']:.1f}%)")
        elif r["cpu"] >= thr.get("cpu", 90) * 0.8:
            status = "High"
            issues.append(f"CPU busy ({r['cpu']:.1f}%)")

        if r["mem"] >= thr.get("mem", 85):
            status = "Alert"
            issues.append(f"Memory very high ({r['mem']:.1f}%)")
        elif r["mem"] >= thr.get("mem", 85) * 0.8:
            if status != "Alert":
                status = "High"
            issues.append(f"Memory busy ({r['mem']:.1f}%)")

        if r["disk"] >= thr.get("disk", 90):
            status = "Alert"
            issues.append(f"Disk nearly full ({r['disk']:.0f}%)")
        elif r["disk"] >= thr.get("disk", 90) * 0.8:
            if status != "Alert":
                status = "High"
            issues.append(f"Disk filling up ({r['disk']:.0f}%)")

        if r["disk_io"] is not None and r["disk_io"] >= 50000:
            if status == "Normal":
                status = "High"
            issues.append(f"Heavy disk activity ({format_value(r['disk_io'], 'KB/s')})")

        if only_issues and status == "Normal":
            continue

        top_cpu = format_culprit(r.get("top_cpu")) or ""
        if issues:
            summary = "; ".join(issues)
            if top_cpu:
                summary += f" — busiest app: {top_cpu}"
        else:
            summary = "Running smoothly"

        entries.append({
            "ts": r["ts"],
            "status": status,
            "cpu": r["cpu"],
            "mem": r["mem"],
            "disk": r["disk"],
            "disk_io": r["disk_io"],
            "net_in": r["net_in"],
            "net_out": r["net_out"],
            "top_cpu": top_cpu,
            "top_mem": r.get("top_mem") or "",
            "summary": summary,
        })
    return {
        "path": str(log_path),
        "total": len(readings),
        "skipped": skipped,
        "entries": entries,
    }


def find_default_log():
    """Return the most recently modified non-empty .log in package logs/."""
    candidates = []
    for folder in (DEFAULT_LOGS_DIR, SCRIPT_DIR):
        if folder.is_dir():
            candidates.extend(
                p for p in folder.glob("*.log")
                if p.is_file() and p.stat().st_size > 0
            )
    if not candidates:
        return None
    newest = max(candidates, key=lambda p: p.stat().st_mtime)
    return str(newest)


def main():
    ap = argparse.ArgumentParser(
        description="Analyze monitor.sh logs and flag performance anomalies.",
        epilog=(
            "examples:\n"
            "  ./analyze.py                                # auto-pick latest log & thresholds.conf\n"
            "  ./analyze.py -l logs/system_monitor.log -r reports/report.txt\n"
            "  ./analyze.py --since 1h --format json -q -r reports/out.json\n"
            "exit codes: 0 = healthy, 2 = anomalies found, 1 = error"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument(
        "-l", "--log",
        help="log file to analyze (default: newest .log in package logs/)",
    )
    ap.add_argument(
        "-c", "--config",
        help="threshold config file (default: package thresholds.conf if present)",
    )
    ap.add_argument("-r", "--report", help="also write the report to this file")
    ap.add_argument(
        "-w", "--window", type=int, default=0,
        help="use only the last N readings as the baseline (default: 0 = all)",
    )
    ap.add_argument(
        "-s", "--sigma", type=float, default=2.0,
        help="baseline anomaly sensitivity in sigma (default: 2.0)",
    )
    ap.add_argument(
        "-b", "--baseline", choices=("robust", "mean", "rolling"), default="robust",
        help="baseline estimator: robust (Median+MAD, default), mean, or rolling",
    )
    ap.add_argument(
        "-d", "--direction", choices=("high", "both"), default="high",
        help="baseline anomaly direction: high spikes only (default) or both",
    )
    ap.add_argument(
        "-m", "--metric",
        help="comma-separated metrics to check (e.g. cpu,mem,disk_io)",
    )
    ap.add_argument(
        "--since",
        help="include readings at/after timestamp ('YYYY-MM-DD HH:MM:SS' or e.g. '30m', '1h')",
    )
    ap.add_argument(
        "--until",
        help="include readings at/before timestamp ('YYYY-MM-DD HH:MM:SS' or 'YYYY-MM-DD')",
    )
    ap.add_argument(
        "-f", "--format", choices=("text", "json", "csv"), default="text",
        help="report output format (default: text)",
    )
    ap.add_argument(
        "-q", "--quiet", action="store_true",
        help="suppress report on stdout (still writes --report and sets exit code)",
    )
    ap.add_argument(
        "--apps-only", action="store_true",
        help="print only the App Resource Summary table (heaviest CPU & Memory apps)",
    )
    args = ap.parse_args()

    if args.window < 0:
        ap.error("--window must be >= 0")
    if args.sigma <= 0:
        ap.error("--sigma must be > 0")

    since_dt = None
    until_dt = None
    if args.since:
        try:
            since_dt = parse_timestamp(args.since)
        except ValueError as exc:
            ap.error(f"--since: {exc}")
    if args.until:
        try:
            until_dt = parse_timestamp(args.until)
            if len(args.until.strip()) == 10:  # YYYY-MM-DD -> end of day
                until_dt = until_dt.replace(hour=23, minute=59, second=59)
        except ValueError as exc:
            ap.error(f"--until: {exc}")
    if since_dt and until_dt and since_dt > until_dt:
        ap.error("--since must be earlier than or equal to --until")

    if args.metric:
        selected = [m.strip() for m in args.metric.split(",") if m.strip()]
        invalid = [m for m in selected if m not in METRICS]
        if invalid:
            ap.error(
                f"unknown metric(s): {', '.join(invalid)} "
                f"(valid: {', '.join(METRICS)})"
            )
        selected_metrics = tuple(dict.fromkeys(selected))
    else:
        selected_metrics = METRICS

    log_path = args.log
    if not log_path:
        log_path = find_default_log()
        if not log_path:
            sys.exit(
                "analyze.py: error: no log file specified and no .log files "
                f"found in '{DEFAULT_LOGS_DIR}' (run monitor.sh or sysmon.sh first)"
            )

    config_path = args.config
    if not config_path and DEFAULT_CONFIG.is_file():
        config_path = str(DEFAULT_CONFIG)

    all_readings, skipped = parse_log(log_path)
    if not all_readings:
        sys.exit(
            f"analyze.py: error: no valid readings found in '{log_path}' "
            f"(is this a monitor.sh log?)"
        )

    readings = [
        r for r in all_readings
        if (since_dt is None or r["dt"] >= since_dt)
        and (until_dt is None or r["dt"] <= until_dt)
    ]
    if not readings:
        sys.exit(
            f"analyze.py: error: no readings matched time filter in '{log_path}'"
        )

    # Drop optional metrics (like disk_io) that are completely absent from legacy logs
    active_metrics = tuple(
        m for m in selected_metrics
        if any(r[m] is not None for r in readings)
    )
    if not active_metrics:
        sys.exit(
            f"analyze.py: error: selected metric(s) not present in '{log_path}'"
        )

    thresholds = dict(DEFAULT_THRESHOLDS)
    thresholds.update(load_thresholds(config_path))

    stats = compute_stats(readings, active_metrics, args.window, args.baseline)
    anomalies = find_anomalies(
        readings, active_metrics, thresholds, stats,
        args.sigma, args.baseline, args.window, args.direction,
    )

    if args.apps_only:
        report = build_apps_only_report(log_path, readings)
        if not args.quiet:
            print(report, end="")
        sys.exit(0)

    if args.format == "json":
        report = build_json_report(
            log_path, readings, len(all_readings), skipped, active_metrics,
            thresholds, args.window, args.sigma, args.baseline, args.direction,
            stats, anomalies,
        )
    elif args.format == "csv":
        report = build_csv_report(anomalies)
    else:
        report = build_text_report(
            log_path, readings, len(all_readings), skipped, active_metrics,
            thresholds, args.window, args.sigma, args.baseline, args.direction,
            stats, anomalies,
        )

    if not args.quiet:
        print(report, end="")

    if args.report:
        try:
            report_dir = os.path.dirname(os.path.abspath(args.report))
            if report_dir:
                os.makedirs(report_dir, exist_ok=True)
            with open(args.report, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(report)
            if not args.quiet:
                print(f"Report also written to: {args.report}")
        except OSError as exc:
            sys.exit(f"analyze.py: error: cannot write report: {exc}")

    sys.exit(2 if anomalies else 0)


if __name__ == "__main__":
    main()
