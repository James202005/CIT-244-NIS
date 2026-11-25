#!/usr/bin/env bash
#
# package.sh - Build clean distributable archives (tar.gz + zip) of the
# Linux System Performance Monitor package after running verification checks.
#
# Output:
#   dist/linux-monitor.tar.gz
#   dist/linux-monitor.zip
#
set -u

SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"

printf '==> Step 1: Running Python unit test suite\n'
if ! python3 -m unittest discover -s "$DIR/tests" -v; then
  printf 'package.sh: error: tests failed; aborting package build.\n' >&2
  exit 1
fi

printf '\n==> Step 2: Building clean archives in dist/\n'
python3 - "$DIR" <<'PYEOF'
import os
import sys
import tarfile
import zipfile
from pathlib import Path

root = Path(sys.argv[1]).resolve()
dist = root / "dist"
dist.mkdir(parents=True, exist_ok=True)

include_files = [
    "sysmon.sh",
    "monitor.sh",
    "analyze.py",
    "demo.sh",
    "install.sh",
    "package.sh",
    "thresholds.conf",
    "DESIGN.md",
    "README.md",
    "DEMO_GUIDE.md",
    "tests/test_analyze.py",
    "tests/test_cli.sh",
]
samples_dir = root / "tests" / "samples"
if samples_dir.is_dir():
    for p in sorted(samples_dir.glob("*.log")):
        include_files.append(f"tests/samples/{p.name}")

# Verify Unix LF endings on all packaged scripts
for rel in include_files:
    p = root / rel
    if not p.is_file():
        sys.exit(f"package.sh: error: missing expected file {rel}")
    if b"\r\n" in p.read_bytes():
        sys.exit(f"package.sh: error: CRLF line endings found in {rel}")

pkg_name = "linux-monitor"
tar_path = dist / f"{pkg_name}.tar.gz"
zip_path = dist / f"{pkg_name}.zip"

with tarfile.open(tar_path, "w:gz") as tf:
    for rel in include_files:
        tf.add(root / rel, arcname=f"{pkg_name}/{rel}")
    for empty_dir in ("logs", "logs/archives", "reports"):
        ti = tarfile.TarInfo(name=f"{pkg_name}/{empty_dir}")
        ti.type = tarfile.DIRTYPE
        ti.mode = 0o755
        tf.addfile(ti)

with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for rel in include_files:
        zf.write(root / rel, arcname=f"{pkg_name}/{rel}")
    for empty_dir in ("logs/", "logs/archives/", "reports/"):
        zf.writestr(f"{pkg_name}/{empty_dir}", "")

print(f"Built: {tar_path} ({tar_path.stat().st_size} bytes)")
print(f"Built: {zip_path} ({zip_path.stat().st_size} bytes)")
PYEOF
