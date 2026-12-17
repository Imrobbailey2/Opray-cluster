#!/bin/bash
# ==============================================================
# Opray Cluster - install the head as a systemd service
# Run once on the head, inside WSL, from a clone of this repo:
#   bash install-head-service.sh
# Installs ~/scripts/ray-head-start.sh and opray-head.service, and
# enables it so the head starts with the distro. With the Windows
# OprayAgent task (provision-ray-worker-windows.ps1 -Role Head)
# keeping WSL running, the head comes back after a reboot.
#
# MediaVault: its unit is ray-head.service. This script never reads,
# stops, disables or edits that unit; ours is named opray-head.service.
# ==============================================================
set -euo pipefail

UNIT=opray-head.service
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV="$HOME/venvs/ray"

[[ "$UNIT" != "ray-head.service" ]] || { echo "refusing: that name belongs to MediaVault" >&2; exit 1; }
[[ -x "$VENV/bin/ray" ]] || { echo "Opray venv not found at $VENV" >&2; exit 1; }

mkdir -p "$HOME/scripts"
install -m 755 "$REPO_DIR/ray-head-start.sh" "$HOME/scripts/ray-head-start.sh"
echo "Installed $HOME/scripts/ray-head-start.sh"

sudo tee "/etc/systemd/system/$UNIT" > /dev/null << EOF
[Unit]
Description=Opray Ray head node (separate from MediaVault's ray-head.service)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
User=$USER
WorkingDirectory=$HOME
ExecStart=$HOME/scripts/ray-head-start.sh
ExecStop=$VENV/bin/ray stop
TimeoutStartSec=180

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable "$UNIT"
echo "Installed and enabled $UNIT (not started)."
echo ""
echo "If a head is already running by hand, stop it first (ray stop), then:"
echo "  sudo systemctl start $UNIT && systemctl status $UNIT --no-pager"
