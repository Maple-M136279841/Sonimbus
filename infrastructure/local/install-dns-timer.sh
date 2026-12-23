#!/usr/bin/env bash
# Installs (or removes) a systemd USER timer that runs update-dns.sh every
# minute and at login. No sudo, nothing written outside ~/.config/systemd/user.
#   install-dns-timer.sh            install and start
#   install-dns-timer.sh --remove   stop and remove
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UNIT_DIR="$HOME/.config/systemd/user"

if [ "${1:-}" = "--remove" ]; then
  systemctl --user disable --now sonimbus-dns.timer 2>/dev/null || true
  rm -f "$UNIT_DIR/sonimbus-dns.service" "$UNIT_DIR/sonimbus-dns.timer"
  systemctl --user daemon-reload
  echo "Temporizador eliminado"; exit 0
fi

mkdir -p "$UNIT_DIR"
cat > "$UNIT_DIR/sonimbus-dns.service" <<EOF
[Unit]
Description=Update Sonimbus local DNS record in Porkbun

[Service]
Type=oneshot
ExecStart=$HERE/update-dns.sh
EOF
cat > "$UNIT_DIR/sonimbus-dns.timer" <<EOF
[Unit]
Description=Run the Sonimbus DNS updater every minute

[Timer]
OnStartupSec=15s
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now sonimbus-dns.timer
echo "Instalado. Ver registros: journalctl --user -u sonimbus-dns.service -n 20"
