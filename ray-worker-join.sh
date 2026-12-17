#!/bin/bash
# ==============================================================
# Opray Cluster - Worker join for systemd (ray-worker.service)
#   ExecStart=/home/<user>/ray-cluster/ray-worker-join.sh
# Finds the head by DNS name and this node's own LAN IP at start
# time, so DHCP changes on either side need no edit.
# Override with RAY_HEAD_HOST=... in the unit if the head moves.
# ==============================================================
set -euo pipefail

HEAD_HOST="${RAY_HEAD_HOST:-IF-CALS-J3XGWM3.ad.ufl.edu}"
export RAY_ACCEL_ENV_VAR_OVERRIDE_ON_ZERO=0
export RAY_USAGE_STATS_ENABLED=0

# DNS can also return link-local (169.254/fe80) records; Ray needs the 10.x LAN address.
HEAD_IP=$(getent ahostsv4 "$HEAD_HOST" | awk '$1 ~ /^10\./ {print $1; exit}')
# LAN only: take the 10.x source address, never the Tailscale 100.x one.
WORKER_IP=$(ip -4 -o addr show scope global | awk '{split($4,a,"/"); if (a[1] ~ /^10\./ && a[1] !~ /^10\.255\./) {print a[1]; exit}}')

if [[ -z "$HEAD_IP" || -z "$WORKER_IP" ]]; then
    echo "ray-worker-join: could not resolve head ($HEAD_HOST -> '${HEAD_IP:-}') or own LAN IP ('${WORKER_IP:-}')" >&2
    exit 1   # systemd Restart= retries
fi

echo "ray-worker-join: head $HEAD_HOST ($HEAD_IP:6379), this node $WORKER_IP"

source "$HOME/venvs/ray/bin/activate"
exec ray start \
  --address="$HEAD_IP:6379" \
  --node-ip-address="$WORKER_IP" \
  --node-manager-port=20001 \
  --object-manager-port=10002 \
  --min-worker-port=20002 \
  --max-worker-port=20100 \
  --disable-usage-stats \
  --block
