# Ray Cluster

Distributed GPU compute cluster for LLM inference, rendering, ML training, and computational imaging.

---

## Cluster Nodes

Network: UF LAN only (10.242.22.0/23). **Tailscale is not used**: no script installs it or
uses a `100.x` address, and LAN and Tailscale addresses must never be mixed.
The head is found by DNS name, **`IF-CALS-J3XGWM3.ad.ufl.edu`**, because DHCP
moves LAN IPs around (it changed every address in the cluster between Nov and Dec 2026).

| Host | Role | GPU | VRAM | Status (Dec 2026) |
|---|---|---|---|---|
| IF-CALS-J3XGWM3 | Head + worker | RTX A4000 | 16GB | Running |
| IF-CALS-JZL88V3 | Worker | RTX A4000 | 16GB | Needs re-pointing to head hostname |
| IF-CALS-94Q1LY3 | Worker | RTX A1000 | 6GB | Not migrated |
| IF-CALS-GX640W2 | Worker | GTX 1080 | ~8GB | Not migrated |
| IF-CALS-6R4C3J4 | Worker | RTX (20GB) | 20GB | Not migrated; Z: drive must be mounted manually |
| IF-CALS-0F009QE | Worker (Surface Studio 2) | Unknown | — | Not migrated |

`firstfolk-v2` was the old head and is retired.

---

## Requirements

- Windows 11 with WSL2 (Ubuntu 24.04 or newer)
- NVIDIA GPU with CUDA 12.4 compatible driver (610.x or newer recommended)
- Python 3.12.13 (installed automatically by provisioning script)
- Machines on the same network segment or routable between segments
- Machines must be domain-joined or on the same subnet

---

## Adding a New Worker — Complete Process

> ⚠️ Every new worker machine requires **TWO** provisioning steps: a Windows-side step and a Linux-side step. Skipping the Windows step will cause the worker to repeatedly disconnect from the cluster due to firewall-blocked health checks.

### Before You Begin — Download the Windows Script

The Windows provisioning script must be run **before** WSL2 is configured, which means it must be downloaded directly. Run this in **PowerShell (Admin)** on the new worker machine:

```powershell
Invoke-WebRequest `
    -Uri "https://raw.githubusercontent.com/Imrobbailey2/Opray-cluster/main/provision-ray-worker-windows.ps1" `
    -OutFile "$env:USERPROFILE\provision-ray-worker-windows.ps1"

.\provision-ray-worker-windows.ps1
```

This works on any Windows 11 machine with no prerequisites — no WSL2, no git, no existing setup required.

---

### Step 1 — Windows Provisioning (PowerShell, run as Administrator)

The script above handles this step automatically. It:

- Configures WSL2 mirrored networking
- Opens the required Ray ports in Windows Defender Firewall (all profiles)

Without this step, the GCS health check from the head node will be blocked on port 20001 and the worker raylet will self-terminate after approximately 30–45 seconds.

After the script completes, restart WSL2:

```powershell
wsl --shutdown
```

Then relaunch your Ubuntu terminal and verify networking:

```bash
# Must return a 10.x.x.x LAN address — not 172.x.x.x or 169.254.x.x
hostname -I
ip route get 8.8.8.8 | awk '{print $7; exit}'
```

Also verify your GPU is accessible:

```bash
nvidia-smi
# If this segfaults, update your Windows NVIDIA driver to 610.x or newer before proceeding
```

---

### Step 2 — Linux Provisioning (WSL2 Ubuntu terminal)

Clone this repo and run the provisioning script:

```bash
git clone https://github.com/Imrobbailey2/Opray-cluster.git
bash Opray-cluster/provision-ray-worker.sh      # head defaults to IF-CALS-J3XGWM3.ad.ufl.edu
```

It installs Python 3.12.13, Ray 2.58.0 and PyTorch into `~/venvs/ray`, copies
`ray-worker-join.sh` to `~/scripts/`, and installs and enables `ray-worker.service`.
It refuses to run on the head node.

The provisioning script is **idempotent** — safe to run multiple times on the same machine. It detects what is already installed and skips those steps. On a fresh machine expect 5–10 minutes for Python compilation.

---

### Step 3 — Join the Cluster (systemd service)

`ray-worker.service` runs `~/scripts/ray-worker-join.sh`, which resolves the head's name
and this node's own 10.x address each time it starts, so the unit never holds an IP:

```bash
ray stop --force; rm -rf /tmp/ray
sudo systemctl restart ray-worker
journalctl -u ray-worker -n 20     # expect "ray-worker-join: head IF-CALS-J3XGWM3..."
```

**Workers set up before December 2026** (pinned IPs or Tailscale in their unit): `git pull`
the repo and rerun `bash Opray-cluster/provision-ray-worker.sh`. It upgrades Ray to 2.58.0
and rewrites the unit to use the join script. Then run the three commands above.

If the worker's DNS can't resolve `*.ad.ufl.edu` (see *WSL2 DNS resolution failure* below),
pass the head's IP instead: `bash Opray-cluster/provision-ray-worker.sh <head 10.x IP>`.

For a one-off manual join you can still run `RAY_HEAD_IP=<HEAD_IP> ~/scripts/ray-worker-start.sh`.

The worker should appear in the dashboard within 30 seconds and remain connected. If it disconnects, verify the Windows firewall rules were applied in Step 1.

---

## Head Node

### Starting the Head Node (run once per WSL2 session)

The head isn't a service, so it stops on reboot or `wsl --shutdown`. WSL also stops the
distro once no WSL session is open, so start the head from a terminal that stays open:

```bash
~/scripts/ray-head-start.sh                    # activates ~/venvs/ray itself
OPRAY_METRICS=1 ~/scripts/ray-head-start.sh    # also launch Prometheus + Grafana (needs sudo)
```

`~/scripts/ray-head-start.sh` is a copy of `ray-head-start.sh` from this repo. After pulling
changes: `cp ray-head-start.sh ~/scripts/`.

### MediaVault is separate

J3XGWM3 also hosts **MediaVault**, an unrelated Ray workload. Opray and MediaVault share
nothing:

| | Opray | MediaVault |
|---|---|---|
| Venv | `~/venvs/ray` | `~/ray-head/.venv` |
| How it starts | `~/scripts/ray-head-start.sh` | `ray-head.service` (disabled) |
| In this repo | Yes | No |

- Nothing in this repo reads, starts, stops or edits `ray-head.service` or `~/ray-head/`.
- `ray-head-start.sh` refuses to run unless `ray` comes from `~/venvs/ray`, and refuses to start
  if port 6379 is already taken (for example by MediaVault), so the two heads can't collide.
- `provision-ray-worker.sh` refuses to run on the head, so it can't overwrite J3XGWM3's own
  `ray-worker.service`. That old Tailscale-era unit is **disabled on purpose**; leave it disabled.

---

## Dashboard

```
http://IF-CALS-J3XGWM3.ad.ufl.edu:8265
```

The dashboard shows all connected nodes, GPU availability, VRAM usage, and job queue status.

---

## Known Issues and Fixes

### Windows Firewall blocking health checks
Ray's GCS server performs periodic health checks from the head node to each worker on port `20001`. If Windows Defender Firewall blocks this port on the worker, the worker raylet self-terminates after missing the configured number of health checks. This is resolved by `provision-ray-worker-windows.ps1`.

### WSL2 NAT vs mirrored networking
If `hostname -I` returns a `172.x.x.x` address, WSL2 is in NAT mode. Workers in NAT mode register with an unreachable IP and immediately fail to receive health checks. Enable mirrored networking via the Windows provisioning script.

### WSL2 cgroup memory monitor
WSL2 does not expose cgroup memory information correctly. Ray's memory monitor logs warnings about negative memory values and can block the raylet's main thread long enough to fail health checks. This is resolved by setting `memory_monitor_refresh_ms` to `0` in the head node `--system-config`, which is already included in `ray-head-start.sh`. The setting propagates automatically to all workers.

### EOL Ubuntu releases
Ubuntu versions past end-of-life (e.g., Resolute) have their package repositories removed from `archive.ubuntu.com`. Running `apt-get update` will fail with "no longer has a Release file". The provisioning script does **not** fix this; point apt at the archive first, then rerun it:

```bash
sudo sed -i -E 's#(archive|security)\.ubuntu\.com#old-releases.ubuntu.com#g' /etc/apt/sources.list /etc/apt/sources.list.d/*.sources 2>/dev/null
sudo apt-get update
```

### WSL2 DNS resolution failure
Some WSL2 configurations fail to resolve hostnames (`Temporary failure resolving 'archive.ubuntu.com'`). The provisioning script does **not** change DNS. Don't fix this by pointing `/etc/resolv.conf` at public DNS such as `8.8.8.8`: public DNS can't resolve UF names like `IF-CALS-J3XGWM3.ad.ufl.edu`, so the worker would lose the head. Instead, enable `dnsTunneling=true` under `[wsl2]` in `%USERPROFILE%\.wslconfig` (the head uses it), run `wsl --shutdown`, and check:

```bash
getent ahostsv4 IF-CALS-J3XGWM3.ad.ufl.edu     # must print a 10.x address
```

If it still returns nothing, provision with the head's 10.x IP instead of its name (see Step 3).

### Head IP changed (DHCP)
LAN addresses aren't reserved. If workers can't connect, the head's IP has probably moved. Workers using `ray-worker-join.sh` pick up the new IP on their next restart (`sudo systemctl restart ray-worker`). DNS also returns link-local `169.254.x` / `fe80::` records for the head; the scripts filter those out and use only the 10.x address.

### Python version mismatch
All nodes must run the **exact same Python patch version**. This cluster uses Python 3.12.13. The provisioning script installs this version via pyenv regardless of the system Python version.

### Worker nodes joining and leaving
Workers can join and leave the cluster at any time without affecting the head node or other workers. Simply run `ray-worker-start.sh` to rejoin after a restart.

### nvidia-smi segfault
If `nvidia-smi` crashes with a segmentation fault, the Windows NVIDIA driver is too old to support the current WSL2 kernel. Update to driver version 610.x or newer via GeForce Experience or the NVIDIA driver download page.

---

## Stack

| Component | Version |
|---|---|
| Ray | 2.58.0 |
| Python | 3.12.13 |
| PyTorch | 2.6.0 |
| CUDA | 12.4 |
