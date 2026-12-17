#!/bin/bash
# ==============================================================
# Opray Cluster - Head Node Startup Script
# Runs on the head (WSL2, mirrored networking), LAN only.
# Workers find the head by the DNS name in their ~/.opray.env.
#
# Install as a service: bash install-head-service.sh  (opray-head.service)
# Or run by hand from a terminal that stays open.
#
# MediaVault is a separate workload on this machine (ray-head.service,
# ~/ray-head/.venv). Opray never uses that venv or that service, and
# this script refuses to start if anything else already holds port 6379.
#
# Optional: OPRAY_METRICS=1 also launches Prometheus and Grafana.
# ==============================================================

export RAY_ACCEL_ENV_VAR_OVERRIDE_ON_ZERO=0
export RAY_USAGE_STATS_ENABLED=0

OPRAY_VENV="$HOME/venvs/ray"

if [[ ! -f "$OPRAY_VENV/bin/activate" ]]; then
    echo "ERROR: Opray venv not found at $OPRAY_VENV" >&2
    exit 1
fi
source "$OPRAY_VENV/bin/activate"

# Guard: must be running Ray from the Opray venv, never MediaVault's.
if [[ "$(command -v ray)" != "$OPRAY_VENV/bin/ray" ]]; then
    echo "ERROR: 'ray' resolves to $(command -v ray), not $OPRAY_VENV/bin/ray" >&2
    exit 1
fi

# Guard: don't collide with another Ray head (e.g. MediaVault) on the GCS port.
if ss -ltn 'sport = :6379' 2>/dev/null | grep -q LISTEN; then
    echo "ERROR: port 6379 is already in use. Is MediaVault's ray-head.service or another Ray head running?" >&2
    echo "       Opray and MediaVault must not share a head; stop the other one first." >&2
    exit 1
fi

# LAN address only (10.x, skipping WSL's 10.255.x loopback); never Tailscale.
LAN_IP=$(ip -4 -o addr show scope global | awk '{split($4,a,"/"); if (a[1] ~ /^10\./ && a[1] !~ /^10\.255\./) {print a[1]; exit}}')
if [[ -z "$LAN_IP" ]]; then
    echo "ERROR: no 10.x LAN address found. Check WSL2 mirrored networking." >&2
    exit 1
fi
echo "Starting Ray head node on: $LAN_IP"

ray start --head \
  --node-ip-address=$LAN_IP \
  --port=6379 \
  --dashboard-host=0.0.0.0 \
  --dashboard-port=8265 \
  --ray-client-server-port=10001 \
  --node-manager-port=20001 \
  --object-manager-port=10002 \
  --min-worker-port=20002 \
  --max-worker-port=20100 \
  --num-gpus=1 \
  --disable-usage-stats \
  --system-config='{"memory_monitor_refresh_ms":0,"health_check_initial_delay_ms":5000,"health_check_period_ms":5000,"health_check_timeout_ms":30000,"health_check_failure_threshold":6}' \
  --verbose

echo ""
HEAD_NAME=$(hostname -f 2>/dev/null || hostname)
echo "Ray Dashboard: http://$HEAD_NAME:8265  ($LAN_IP)"
echo "Ray Address for workers: $HEAD_NAME:6379  ($LAN_IP)"

if [[ "${OPRAY_METRICS:-0}" == "1" ]]; then
    echo "Starting Prometheus..."
    ray metrics launch-prometheus &
    sleep 3

    echo "Starting Grafana (needs sudo)..."
    # The log is written as the invoking user on purpose.
    # shellcheck disable=SC2024
    sudo grafana-server \
        --config /tmp/ray/session_latest/metrics/grafana/grafana.ini \
        --homepath /usr/share/grafana \
        web >> /tmp/grafana.log 2>&1 &

    echo "Prometheus: http://$LAN_IP:9090"
    echo "Grafana:    http://$LAN_IP:3000"
fi
