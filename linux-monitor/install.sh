#!/usr/bin/env bash
#
# install.sh - Zero-sudo user installer for the Linux System Performance Monitor.
#
# Creates:
#   1. Desktop Application launcher (~/.local/share/applications/sysmon.desktop)
#      so non-technical users can launch the interactive monitor menu from the
#      Applications menu.
#   2. Command shortcut (~/.local/bin/sysmon) so 'sysmon', 'sysmon ui',
#      and 'sysmon analyze' work from any folder.
#
# Usage:
#   bash install.sh              # install for current user (no sudo needed)
#   bash install.sh --uninstall  # remove launcher and command shortcut
#
set -u

SCRIPT_PATH="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"
APP_DIR="${HOME}/.local/share/applications"
BIN_DIR="${HOME}/.local/bin"
DESKTOP_FILE="${APP_DIR}/sysmon.desktop"
BIN_LINK="${BIN_DIR}/sysmon"

usage() {
  cat <<EOF
Usage: bash install.sh [--uninstall | --help]

Installs a Desktop Application launcher and 'sysmon' command for the
current user (no root/sudo privileges required).
EOF
}

case "${1:-}" in
  -h|--help)
    usage; exit 0 ;;
  --uninstall)
    rm -f -- "$DESKTOP_FILE" "$BIN_LINK"
    printf 'Uninstalled:\n  - %s\n  - %s\n' "$DESKTOP_FILE" "$BIN_LINK"
    exit 0 ;;
  "") ;;
  *)
    printf 'install.sh: error: unknown option "%s" (use --help)\n' "$1" >&2
    exit 1 ;;
esac

mkdir -p -- "$APP_DIR" "$BIN_DIR"

# Wrapper in ~/.local/bin/sysmon (works even if package is on a VM shared folder without +x)
cat > "$BIN_LINK" <<EOF
#!/usr/bin/env bash
exec bash "$DIR/sysmon.sh" "\$@"
EOF
chmod +x "$BIN_LINK" 2>/dev/null || true

# Desktop application launcher (opens the interactive terminal menu)
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=System Performance Monitor
Comment=Monitor CPU, Memory, Disk, Network and detect performance anomalies
Exec=bash "$DIR/sysmon.sh"
Icon=utilities-system-monitor
Terminal=true
Categories=System;Monitor;Utility;
EOF
chmod +x "$DESKTOP_FILE" 2>/dev/null || true

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APP_DIR" 2>/dev/null || true
fi

printf 'Installed successfully (no sudo required)!\n\n'
printf '  Desktop app : %s\n' "$DESKTOP_FILE"
printf '  CLI command : %s\n' "$BIN_LINK"
printf '\nYou can now:\n'
printf '  - Open "System Performance Monitor" from your Applications menu\n'
printf '  - Or run "sysmon", "sysmon ui", or "sysmon analyze" from any terminal\n'

case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *)
    printf '\nNote: add ~/.local/bin to your PATH if "sysmon" is not found:\n'
    printf '  echo '\''export PATH="$HOME/.local/bin:$PATH"'\'' >> ~/.bashrc && source ~/.bashrc\n' ;;
esac
