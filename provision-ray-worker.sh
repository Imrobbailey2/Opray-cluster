#!/bin/bash
# ============================================================
# Ray Worker Node Provisioning Script
# Provisions any Ubuntu/Debian WSL2 machine as a Ray worker.
# LAN only: the head is found by DNS name, never by Tailscale.
# Usage: bash provision-ray-worker.sh <head-host>
#   <head-host> is the head's DNS name (preferred) or its 10.x IP.
#   It is saved to ~/.opray.env (never committed). On later runs it
#   can be omitted and the saved value is used.
# Run from a clone of the repo: it installs ray-worker-join.sh
# next to it into ~/scripts.
# ============================================================

set -e

# ── Configuration ────────────────────────────────────────────
CONFIG="$HOME/.opray.env"
# shellcheck source=/dev/null
[[ -f "$CONFIG" ]] && source "$CONFIG"
HEAD_HOST="${1:-${OPRAY_HEAD_HOST:-}}"
HEAD_PORT="${OPRAY_HEAD_PORT:-6379}"
PYTHON_VERSION="3.12.13"
RAY_VERSION="2.58.0"
VENV_PATH="$HOME/venvs/ray"
SCRIPTS_PATH="$HOME/scripts"
CUDA_VERSION="cu124"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Colors ───────────────────────────────────────────────────
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log()  { echo -e "${GREEN}[OK]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }
step() { echo -e "\n${YELLOW}--- $1 ---${NC}"; }

# ── Step 1: System check ─────────────────────────────────────
step "1/9 System Check"

if [[ -z "$HEAD_HOST" ]]; then
    fail "No head given. Usage: bash provision-ray-worker.sh <head-host>  (DNS name or 10.x IP)"
fi
log "Head node target: $HEAD_HOST:$HEAD_PORT (LAN)"

# Never provision the head as a worker: J3XGWM3 keeps its own ray-worker.service
# disabled on purpose, and MediaVault's ray-head.service must not be touched.
if [[ "${HEAD_HOST%%.*}" =~ ^[A-Za-z] ]] && [[ "$(hostname | tr a-z A-Z)" == "$(echo "${HEAD_HOST%%.*}" | tr a-z A-Z)" ]]; then
    fail "This machine is the head ($HEAD_HOST). Don't run worker provisioning here."
fi

if [[ ! -f "$REPO_DIR/ray-worker-join.sh" ]]; then
    fail "ray-worker-join.sh not found next to this script. Run it from a clone of the Opray-cluster repo."
fi

# Save the site config (per machine, outside the repo)
cat > "$CONFIG" << CFGEOF
# Opray site config (written by provision-ray-worker.sh). Never commit.
OPRAY_HEAD_HOST=$HEAD_HOST
OPRAY_HEAD_PORT=$HEAD_PORT
CFGEOF
chmod 600 "$CONFIG"
log "Saved head to $CONFIG"

if ! nvidia-smi &>/dev/null; then
    fail "nvidia-smi failed. Update your Windows NVIDIA driver before provisioning."
fi
GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)
GPU_VRAM=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader 2>/dev/null | head -1)
log "GPU detected: $GPU_NAME ($GPU_VRAM)"

# ── Step 2: System dependencies ──────────────────────────────
step "2/9 System Dependencies"

sudo apt-get update -qq
sudo apt-get install -y -qq \
    make build-essential libssl-dev zlib1g-dev \
    libbz2-dev libreadline-dev libsqlite3-dev \
    wget curl llvm libncursesw5-dev xz-utils \
    tk-dev libxml2-dev libxmlsec1-dev libffi-dev \
    liblzma-dev git netcat-openbsd 2>/dev/null
log "System dependencies installed"

# ── Step 3: LAN network ──────────────────────────────────────
step "3/9 LAN Network"

# This node's LAN address (10.x, skipping WSL's 10.255.x loopback)
WORKER_IP=$(ip -4 -o addr show scope global | awk '{split($4,a,"/"); if (a[1] ~ /^10\./ && a[1] !~ /^10\.255\./) {print a[1]; exit}}')
if [[ -z "$WORKER_IP" ]]; then
    fail "No 10.x LAN address. Check WSL2 mirrored networking (run provision-ray-worker-windows.ps1, then wsl --shutdown)."
fi
log "Worker LAN IP: $WORKER_IP"

# Head's LAN address via DNS (DNS may also return link-local records; keep 10.x)
HEAD_IP=$(getent ahostsv4 "$HEAD_HOST" | awk '$1 ~ /^10\./ {print $1; exit}')
if [[ -z "$HEAD_IP" ]]; then
    warn "Can't resolve $HEAD_HOST to a 10.x address. If /etc/resolv.conf points at public DNS"
    warn "(e.g. 8.8.8.8), UF names won't resolve: restore UF DNS, or rerun with the head's 10.x IP."
elif nc -z -w5 "$HEAD_IP" "$HEAD_PORT" 2>/dev/null; then
    log "Head node reachable at $HEAD_HOST ($HEAD_IP:$HEAD_PORT)"
else
    warn "Cannot reach $HEAD_HOST ($HEAD_IP:$HEAD_PORT). Start the head before starting this worker."
fi

# ── Step 4: pyenv ─────────────────────────────────────────────
step "4/9 pyenv"

if [[ -d "$HOME/.pyenv" ]]; then
    log "pyenv already installed -- skipping"
else
    curl -fsSL https://pyenv.run | bash
    log "pyenv installed"
fi

export PYENV_ROOT="$HOME/.pyenv"
export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init -)" 2>/dev/null

if ! grep -q 'PYENV_ROOT' ~/.bashrc; then
    cat >> ~/.bashrc << 'PYENVEOF'

# pyenv
export PYENV_ROOT="$HOME/.pyenv"
export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init -)"
PYENVEOF
    log "pyenv added to .bashrc"
else
    log "pyenv already in .bashrc -- skipping"
fi

# ── Step 5: Python 3.12.13 ───────────────────────────────────
step "5/9 Python $PYTHON_VERSION"

if pyenv versions | grep -q "$PYTHON_VERSION"; then
    log "Python $PYTHON_VERSION already installed via pyenv -- skipping"
else
    log "Compiling Python $PYTHON_VERSION (this takes 3-5 minutes)..."
    pyenv install "$PYTHON_VERSION"
    log "Python $PYTHON_VERSION installed"
fi

PYTHON_BIN="$HOME/.pyenv/versions/$PYTHON_VERSION/bin/python3"

# ── Step 6: Ray venv ─────────────────────────────────────────
step "6/9 Ray Virtual Environment"

if [[ -d "$VENV_PATH" ]]; then
    EXISTING_PYTHON=$("$VENV_PATH/bin/python" --version 2>&1)
    if echo "$EXISTING_PYTHON" | grep -q "$PYTHON_VERSION"; then
        log "Ray venv exists with correct Python -- skipping"
    else
        warn "Ray venv uses wrong Python ($EXISTING_PYTHON) -- rebuilding"
        rm -rf "$VENV_PATH"
        "$PYTHON_BIN" -m venv "$VENV_PATH"
        log "Ray venv rebuilt with Python $PYTHON_VERSION"
    fi
else
    mkdir -p ~/venvs
    "$PYTHON_BIN" -m venv "$VENV_PATH"
    log "Ray venv created at $VENV_PATH"
fi

source "$VENV_PATH/bin/activate"

# ── Step 7: Ray & PyTorch ────────────────────────────────────
step "7/9 Ray $RAY_VERSION + PyTorch"

pip install --upgrade pip -q

INSTALLED_RAY=$(python -c "import ray; print(ray.__version__)" 2>/dev/null || echo "none")
if [[ "$INSTALLED_RAY" == "$RAY_VERSION" ]]; then
    log "Ray $RAY_VERSION already installed -- skipping"
else
    log "Installing Ray $RAY_VERSION..."
    pip install -q "ray[default,air,serve,train,tune,data]==$RAY_VERSION"
    log "Ray $RAY_VERSION installed"
fi

INSTALLED_TORCH=$(python -c "import torch; print(torch.__version__)" 2>/dev/null || echo "none")
if [[ "$INSTALLED_TORCH" != "none" ]]; then
    log "PyTorch already installed ($INSTALLED_TORCH) -- skipping"
else
    log "Installing PyTorch (CUDA $CUDA_VERSION)..."
    pip install -q torch --index-url "https://download.pytorch.org/whl/$CUDA_VERSION"
    log "PyTorch installed"
fi

# ── Step 8: Systemd Worker Service ───────────────────────────
step "8/9 Systemd Worker Service"

SERVICE_FILE="/etc/systemd/system/ray-worker.service"

# The service calls ray-worker-join.sh, which resolves the head and this
# node's IP each time it starts, so DHCP changes need no edit here.
mkdir -p "$SCRIPTS_PATH"
install -m 755 "$REPO_DIR/ray-worker-join.sh" "$SCRIPTS_PATH/ray-worker-join.sh"
log "Installed $SCRIPTS_PATH/ray-worker-join.sh"

sudo tee "$SERVICE_FILE" > /dev/null << SERVICEEOF
[Unit]
Description=Ray Worker Node for Opray-Cluster
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$USER
WorkingDirectory=$HOME
ExecStart=$SCRIPTS_PATH/ray-worker-join.sh
Restart=always
RestartSec=30
Environment=RAY_DISABLE_MEMORY_MONITOR=1
Environment=RAY_USAGE_STATS_ENABLED=0
Environment=RAY_ACCEL_ENV_VAR_OVERRIDE_ON_ZERO=0
Environment=RAY_health_check_timeout_ms=15000
Environment=RAY_worker_proc_graceful_shutdown_timeout_s=60

[Install]
WantedBy=multi-user.target
SERVICEEOF

sudo systemctl daemon-reload
sudo systemctl enable ray-worker.service
log "ray-worker.service installed and enabled"
log "  Head:   $HEAD_HOST:$HEAD_PORT"
log "  Worker: $WORKER_IP"

# ── Step 9: Shell Environment ─────────────────────────────────
step "9/9 Shell Environment"

declare -A ENV_VARS=(
    ["RAY_ACCEL_ENV_VAR_OVERRIDE_ON_ZERO"]="0"
    ["RAY_DISABLE_MEMORY_MONITOR"]="1"
    ["RAY_USAGE_STATS_ENABLED"]="0"
)

for VAR in "${!ENV_VARS[@]}"; do
    if ! grep -q "$VAR" ~/.bashrc; then
        echo "export $VAR=${ENV_VARS[$VAR]}" >> ~/.bashrc
        log "$VAR added to .bashrc"
    else
        log "$VAR already in .bashrc -- skipping"
    fi
done

if ! grep -q 'alias rayenv' ~/.bashrc; then
    echo "alias rayenv='source $VENV_PATH/bin/activate'" >> ~/.bashrc
    log "rayenv alias added to .bashrc"
else
    log "rayenv alias already in .bashrc -- skipping"
fi

# ── Summary ───────────────────────────────────────────────────
echo ""
echo -e "${GREEN}================================================${NC}"
echo -e "${GREEN}   Provisioning Complete                        ${NC}"
echo -e "${GREEN}================================================${NC}"
echo ""
echo "  GPU:            $GPU_NAME ($GPU_VRAM)"
echo "  Worker LAN IP:  $WORKER_IP"
echo "  Head Node:      $HEAD_HOST:$HEAD_PORT"
echo "  Python:         $PYTHON_VERSION"
echo "  Ray:            $RAY_VERSION"
echo ""
echo "  To start the worker now:"
echo "    ray stop --force; rm -rf /tmp/ray"
echo "    sudo systemctl restart ray-worker.service"
echo ""
echo "  On Windows, provision-ray-worker-windows.ps1 keeps WSL running so this"
echo "  service survives with nobody logged in. Run it if you haven't."
echo ""
echo "  To check worker status:"
echo "    sudo systemctl status ray-worker.service"
echo ""
echo "  ray-worker.service is the only thing that starts Ray on this worker."
echo ""
