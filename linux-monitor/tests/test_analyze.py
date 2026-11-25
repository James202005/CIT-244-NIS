#!/usr/bin/env python3
"""Unit tests for analyze.py (standard library unittest, Linux & Windows)."""

import csv
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ANALYZE = ROOT / "analyze.py"
THRESHOLDS = ROOT / "thresholds.conf"
SAMPLES = ROOT / "tests" / "samples"


def run_analyze(*args):
    return subprocess.run(
        [sys.executable, str(ANALYZE), *args],
        capture_output=True,
        text=True,
    )


class TestAnalyze(unittest.TestCase):
    def test_normal_log_exits_zero_with_no_anomalies(self):
        res = run_analyze("-l", str(SAMPLES / "normal.log"), "-c", str(THRESHOLDS))
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertIn("Unusual Activity Found: 0", res.stdout)
        self.assertIn("all readings are within normal ranges", res.stdout)

    def test_sustained_cpu_spikes_not_masked_by_robust_baseline(self):
        # 5 out of 17 readings are ~100% CPU; classic mean+2*sd gets masked,
        # while robust Median+MAD catches every single spike.
        res = run_analyze(
            "-l", str(SAMPLES / "cpu_mem_spike.log"),
            "-c", str(THRESHOLDS),
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        cpu_anoms = [a for a in data["anomalies"] if a["metric"] == "cpu"]
        self.assertEqual(len(cpu_anoms), 5)
        for a in cpu_anoms:
            self.assertEqual(a["severity"], "CRITICAL")
            self.assertTrue(
                any("much higher than typical" in r for r in a["reasons"]),
                msg=f"expected robust baseline reason in {a['reasons']}",
            )
            self.assertIn("stress-ng", a["culprit"])

        mem_anoms = [a for a in data["anomalies"] if a["metric"] == "mem"]
        self.assertEqual(len(mem_anoms), 2)
        severities = {a["value"]: a["severity"] for a in mem_anoms}
        self.assertEqual(severities[48.0], "WARNING")   # baseline only
        self.assertEqual(severities[89.5], "CRITICAL")  # > 85% threshold
        for a in mem_anoms:
            self.assertIn("python3", a["culprit"])

    def test_disk_io_and_network_baseline_detection(self):
        res = run_analyze(
            "-l", str(SAMPLES / "disk_net_spike.log"),
            "-c", str(THRESHOLDS),
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        flagged = {a["metric"] for a in data["anomalies"]}
        self.assertEqual(flagged, {"disk_io", "net_in", "net_out"})
        for a in data["anomalies"]:
            self.assertEqual(a["severity"], "WARNING")

    def test_malformed_lines_skipped_gracefully(self):
        res = run_analyze("-l", str(SAMPLES / "malformed.log"), "--format", "json")
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["meta"]["readings_analyzed"], 6)
        self.assertEqual(data["meta"]["malformed_lines_skipped"], 4)

    def test_legacy_log_without_disk_io_still_works(self):
        legacy_content = (
            "# legacy monitor.sh log (no disk_io or top_cpu/top_mem)\n"
            "2026-11-25 17:30:41 cpu=10.8 mem=22.4 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
            "2026-11-25 17:30:43 cpu=12.0 mem=22.4 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
            "2026-11-25 17:30:45 cpu=11.5 mem=22.3 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
            "2026-11-25 17:30:47 cpu=12.3 mem=22.4 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
            "2026-11-25 17:30:49 cpu=11.2 mem=22.4 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
            "2026-11-25 17:30:51 cpu=98.5 mem=22.4 disk=85 net_in=0.0 net_out=0.0 iface=eth0\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            legacy = Path(tmp) / "legacy.log"
            legacy.write_text(legacy_content, encoding="utf-8")
            res = run_analyze("-l", str(legacy), "-c", str(THRESHOLDS))
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        self.assertNotIn("Disk I/O", res.stdout)
        # Verify fixed table alignment: header and Download row have identical column layout
        lines = res.stdout.splitlines()
        hdr = next(l for l in lines if l.startswith("Component"))
        net = next(l for l in lines if l.startswith("Download"))
        self.assertEqual(len(hdr), len(net))

    def test_human_readable_pipe_log_format_parses_cleanly(self):
        readable = (
            "# Linux System Performance Log\n"
            "2026-11-25 20:00:02 | OK    | CPU:  12.0% | Memory:  30.0% | Disk:  50% | Disk I/O:     10.0 KB/s | Download:      2.0 KB/s | Upload:      1.0 KB/s | Top CPU: firefox (4.2%) | Top Memory: firefox (14.1%)\n"
            "2026-11-25 20:00:04 | OK    | CPU:  13.1% | Memory:  30.2% | Disk:  50% | Disk I/O:     12.0 KB/s | Download:      2.2 KB/s | Upload:      1.1 KB/s | Top CPU: firefox (4.5%) | Top Memory: firefox (14.1%)\n"
            "2026-11-25 20:00:06 | OK    | CPU:  11.8% | Memory:  30.1% | Disk:  50% | Disk I/O:      9.5 KB/s | Download:      1.9 KB/s | Upload:      0.9 KB/s | Top CPU: firefox (4.0%) | Top Memory: firefox (14.1%)\n"
            "2026-11-25 20:00:08 | OK    | CPU:  12.4% | Memory:  30.0% | Disk:  50% | Disk I/O:     11.0 KB/s | Download:      2.1 KB/s | Upload:      1.0 KB/s | Top CPU: firefox (4.1%) | Top Memory: firefox (14.1%)\n"
            "2026-11-25 20:00:10 | OK    | CPU:  12.9% | Memory:  30.1% | Disk:  50% | Disk I/O:     10.5 KB/s | Download:      2.0 KB/s | Upload:      1.0 KB/s | Top CPU: firefox (4.3%) | Top Memory: firefox (14.1%)\n"
            "2026-11-25 20:00:12 | ALERT | CPU:  96.4% | Memory:  30.4% | Disk:  50% | Disk I/O:  48500.0 KB/s | Download:      2.1 KB/s | Upload:      1.0 KB/s | Top CPU: stress-ng (95.0%) | Top Memory: firefox (14.2%)\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "readable.log"
            p.write_text(readable, encoding="utf-8")
            res = run_analyze("-l", str(p), "-c", str(THRESHOLDS), "--format", "json")
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["meta"]["readings_analyzed"], 6)
        self.assertEqual(data["meta"]["malformed_lines_skipped"], 0)
        flagged = {a["metric"]: a for a in data["anomalies"]}
        self.assertIn("cpu", flagged)
        self.assertIn("disk_io", flagged)
        self.assertIn("stress-ng", flagged["cpu"]["culprit"])

    def test_zero_argument_auto_discovers_latest_log_and_config(self):
        # Running analyze.py with no -l or -c should auto-pick latest log & thresholds.conf
        res = run_analyze()
        self.assertIn(res.returncode, (0, 2), msg=res.stderr)
        self.assertIn("SYSTEM HEALTH & ANOMALY REPORT", res.stdout)

    def test_incident_grouping_and_zip_archive_analysis(self):
        # 5 consecutive CPU spikes + 2 consecutive Memory spikes should collapse into 2 incidents
        res = run_analyze(
            "-l", str(SAMPLES / "cpu_mem_spike.log"),
            "-c", str(THRESHOLDS),
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["summary"]["total_anomalies"], 7)
        self.assertEqual(data["summary"]["total_incidents"], 2)
        cpu_inc = next(i for i in data["incidents"] if i["metric"] == "cpu")
        self.assertEqual(cpu_inc["count"], 5)
        self.assertEqual(cpu_inc["duration_sec"], 8)

        # Also verify analyze.py reads directly from a .zip archived log
        with tempfile.TemporaryDirectory() as tmp:
            zpath = Path(tmp) / "archived.zip"
            with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as zf:
                zf.write(SAMPLES / "cpu_mem_spike.log", arcname="cpu_mem_spike.log")
            zres = run_analyze("-l", str(zpath), "-c", str(THRESHOLDS), "--format", "json")
            self.assertEqual(zres.returncode, 2, msg=zres.stderr)
            zdata = json.loads(zres.stdout)
            self.assertEqual(zdata["summary"]["total_anomalies"], 7)
            self.assertEqual(zdata["summary"]["total_incidents"], 2)

    def test_create_archive_and_read_log_entries_helpers(self):
        if str(ROOT) not in sys.path:
            sys.path.insert(0, str(ROOT))
        import analyze as az

        entries = az.read_log_entries(str(SAMPLES / "cpu_mem_spike.log"))
        self.assertEqual(entries["total"], 17)
        self.assertTrue(any(e["status"] == "Alert" for e in entries["entries"]))

        arch = az.create_archive(
            mode="single",
            log_path=str(SAMPLES / "cpu_mem_spike.log"),
            clear_after=False,
        )
        arch_file = ROOT / arch["path"]
        try:
            self.assertTrue(arch_file.is_file())
            self.assertEqual(arch["files_count"], 1)
            self.assertGreater(arch["zip_bytes"], 0)
            self.assertTrue(arch["name"].startswith("archived_cpu_mem_spike_"))
            with zipfile.ZipFile(arch_file, "r") as zf:
                names = zf.namelist()
                self.assertEqual(len(names), 1)
                self.assertTrue(names[0].startswith("archived_cpu_mem_spike_"))
                self.assertTrue(names[0].endswith(".log"))
        finally:
            if arch_file.exists():
                arch_file.unlink()

    def test_app_resource_summarizer_and_protection_classification(self):
        res = run_analyze(
            "-l", str(SAMPLES / "cpu_mem_spike.log"),
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        apps = data["top_apps"]
        self.assertGreater(len(apps), 0)
        by_raw = {(a["raw_name"], a["resource"]): a for a in apps}
        self.assertIn(("stress-ng", "CPU"), by_raw)
        self.assertEqual(by_raw[("stress-ng", "CPU")]["name"], "CPU Stress Test (stress-ng)")
        self.assertEqual(by_raw[("stress-ng", "CPU")]["peak_pct"], 99.5)
        self.assertFalse(by_raw[("stress-ng", "CPU")]["protected"])
        self.assertEqual(by_raw[("stress-ng", "CPU")]["advice"], "Safe to close if unused")
        self.assertIn(("bash", "CPU"), by_raw)
        self.assertTrue(by_raw[("bash", "CPU")]["protected"])

        # Verify cryptic Linux thread/service names map to friendly names
        if str(ROOT) not in sys.path:
            sys.path.insert(0, str(ROOT))
        import analyze as az
        self.assertEqual(az.friendly_app_name("MainThread"), "Firefox Web Browser")
        self.assertEqual(az.friendly_app_name("x-www-browser"), "Firefox Web Browser")
        self.assertTrue(az.is_protected_app("glycin-svg"))
        self.assertTrue(az.is_protected_app("xfwm4"))

        # Also test --apps-only CLI output
        ares = run_analyze("-l", str(SAMPLES / "cpu_mem_spike.log"), "--apps-only")
        self.assertEqual(ares.returncode, 0, msg=ares.stderr)
        self.assertIn("APP RESOURCE SUMMARY", ares.stdout)
        self.assertIn("CPU Stress Test (stress-ng)", ares.stdout)
        self.assertIn("Safe to close if unused", ares.stdout)

    def test_time_and_metric_filtering(self):
        res = run_analyze(
            "-l", str(SAMPLES / "cpu_mem_spike.log"),
            "--metric", "mem",
            "--since", "2026-11-25 11:00:02",
            "--until", "2026-11-25 11:00:30",
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["meta"]["metrics"], ["mem"])
        self.assertEqual(len(data["anomalies"]), 1)
        self.assertEqual(data["anomalies"][0]["value"], 48.0)

    def test_csv_format_and_quiet_report_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "report.csv")
            res = run_analyze(
                "-l", str(SAMPLES / "disk_net_spike.log"),
                "--format", "csv",
                "--quiet",
                "--report", out_path,
            )
            self.assertEqual(res.returncode, 2)
            self.assertEqual(res.stdout, "")
            with open(out_path, "r", encoding="utf-8") as fh:
                rows = list(csv.DictReader(io.StringIO(fh.read())))
            self.assertEqual(len(rows), 3)
            self.assertEqual({r["metric"] for r in rows}, {"disk_io", "net_in", "net_out"})

    def test_rolling_baseline_mode(self):
        res = run_analyze(
            "-l", str(SAMPLES / "cpu_mem_spike.log"),
            "--baseline", "rolling",
            "--window", "8",
            "--format", "json",
        )
        self.assertEqual(res.returncode, 2, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertGreaterEqual(len(data["anomalies"]), 5)

    def test_invalid_arguments_and_bad_config_handling(self):
        # Missing file -> exit 1
        res = run_analyze("-l", str(SAMPLES / "does_not_exist.log"))
        self.assertEqual(res.returncode, 1)

        # Invalid sigma -> exit 2 (argparse error)
        res = run_analyze("-l", str(SAMPLES / "normal.log"), "--sigma", "0")
        self.assertNotEqual(res.returncode, 0)

        # Bad config lines -> warnings on stderr, still runs cleanly
        with tempfile.TemporaryDirectory() as tmp:
            bad_cfg = os.path.join(tmp, "bad.conf")
            with open(bad_cfg, "w", encoding="utf-8") as fh:
                fh.write("garbage_line\ncpu=notanumber\nunknown=50\nmem=-5\ncpu=80\n")
            res = run_analyze("-l", str(SAMPLES / "normal.log"), "-c", bad_cfg)
            self.assertEqual(res.returncode, 0)
            self.assertIn("warning:", res.stderr)


if __name__ == "__main__":
    unittest.main()
