#!/usr/bin/env bash
# Installs (or removes) a systemd USER timer that runs `issue-cert.sh renew`
# once a day. The script itself only renews when fewer than 30 days remain, so
# running it daily never burns Let's Encrypt rate limits. Persistent=true runs a
# missed check at the next login/boot if the laptop was off.
#   install-cert-renew-timer.sh            install and start
#   install-cert-renew-timer.sh --remove   stop and remove
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UNIT_DIR="$HOME/.config/systemd/user"

if [ "${1:-}" = "--remove" ]; then
  systemctl --user disable --now sonimbus-cert-renew.timer 2>/dev/null || true
  rm -f "$UNIT_DIR/sonimbus-cert-renew.service" "$UNIT_DIR/sonimbus-cert-renew.timer"
  systemctl --user daemon-reload
  echo "Renovación automática eliminada"; exit 0
fi

mkdir -p "$UNIT_DIR"
cat > "$UNIT_DIR/sonimbus-cert-renew.service" <<UNIT
[Unit]
Description=Renew the Sonimbus local gateway certificate when due

[Service]
Type=oneshot
ExecStart=$HERE/issue-cert.sh renew
UNIT
cat > "$UNIT_DIR/sonimbus-cert-renew.timer" <<UNIT
[Unit]
Description=Daily check of the Sonimbus gateway certificate

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl --user daemon-reload
systemctl --user enable --now sonimbus-cert-renew.timer
echo "Instalado. Próxima ejecución: $(systemctl --user list-timers sonimbus-cert-renew.timer --no-pager | sed -n 2p | awk '{print $1, $2}')"
echo "Ver registros: journalctl --user -u sonimbus-cert-renew.service -n 20"
