#!/bin/bash
# ==============================================================
# Opray Cluster - Worker join (the ONLY way a worker starts Ray)
# Run by ray-worker.service:
#   ExecStart=$HOME/scripts/ray-worker-join.sh
# Reads the head from ~/.opray.env (OPRAY_HEAD_HOST) and resolves it,
# plus this node's own LAN IP, on every start, so DHCP changes on
# either side need no edit. LAN only: Tailscale addresses are never used.
# Pause/resume = `systemctl stop|start ray-worker` (see opray-agent.ps1).
# ==============================================================
set -euo pipefail

CONFIG="$HOME/.opray.env"
# shellcheck source=/dev/null
[[ -f "$CONFIG" ]] && source "$CONFIG"

HEAD_HOST="${RAY_HEAD_HOST:-${OPRAY_HEAD_HOST:-}}"
HEAD_PORT="${OPRAY_HEAD_PORT:-6379}"
if [[ -z "$HEAD_HOST" ]]; then
    echo "ray-worker-join: no head configured. Set OPRAY_HEAD_HOST in $CONFIG (see opray.env.example)." >&2
    exit 1
fi

export RAY_ACCEL_ENV_VAR_OVERRIDE_ON_ZERO=0
export RAY_USAGE_STATS_ENABLED=0

# A literal 10.x IP passes through getent unchanged; DNS names can also
# return link-local (169.254/fe80) records, which Ray can't use: keep 10.x.
HEAD_IP=$(getent ahostsv4 "$HEAD_HOST" | awk '$1 ~ /^10\./ {print $1; exit}')
# This node's LAN address (10.x), skipping WSL's 10.255.x loopback.
WORKER_IP=$(ip -4 -o addr show scope global | awk '{split($4,a,"/"); if (a[1] ~ /^10\./ && a[1] !~ /^10\.255\./) {print a[1]; exit}}')

if [[ -z "$HEAD_IP" || -z "$WORKER_IP" ]]; then
    echo "ray-worker-join: could not resolve head ($HEAD_HOST -> '${HEAD_IP:-}') or own LAN IP ('${WORKER_IP:-}')" >&2
    exit 1   # systemd Restart= retries
fi

echo "ray-worker-join: head $HEAD_HOST ($HEAD_IP:$HEAD_PORT), this node $WORKER_IP"

# shellcheck source=/dev/null
source "$HOME/venvs/ray/bin/activate"
exec ray start \
  --address="$HEAD_IP:$HEAD_PORT" \
  --node-ip-address="$WORKER_IP" \
  --node-manager-port=20001 \
  --object-manager-port=10002 \
  --min-worker-port=20002 \
  --max-worker-port=20100 \
  --disable-usage-stats \
  --block
