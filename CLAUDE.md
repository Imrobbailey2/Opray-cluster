# Opray Cluster

Ray GPU cluster for FIRST (UF). Windows 11 machines run Ray inside WSL2 Ubuntu with
**mirrored networking**, so each WSL instance shares its Windows host's LAN IP.
See `README.md` for setup and `HANDOFF.md` for current state and open work.

## Hard rules

- **LAN only.** Never use Tailscale (`100.x`) addresses, never install Tailscale from these
  scripts, and never mix LAN and Tailscale addresses in one Ray config.
- **Find the head by DNS name, not IP.** The head is `IF-CALS-J3XGWM3.ad.ufl.edu`, port 6379.
  DHCP reassigns LAN IPs without warning; it moved every node between Nov and Dec 2026.
  Resolve the name at start time and keep only the `10.x` result: DNS also returns
  `169.254.x` and `fe80::` link-local records that Ray can't use
  (`getent ahostsv4 "$HOST" | awk '$1 ~ /^10\./ {print $1; exit}'`).
- **Never touch MediaVault.** J3XGWM3 also hosts MediaVault, an unrelated Ray workload:
  `ray-head.service` and `~/ray-head/.venv`. Don't start, stop, edit, enable or source them,
  and don't reference them from this repo. Opray's venv is `~/venvs/ray`.
- **Don't enable J3XGWM3's `ray-worker.service`.** It's an old Tailscale-era unit, disabled on purpose.
- **Version pins:** Python 3.12.13 and Ray 2.58.0 on every node (`ray[default]==2.58.0`).
  Mismatched versions break the cluster.
- **Don't point WSL DNS at public resolvers** (8.8.8.8). They can't resolve `*.ad.ufl.edu`.

## How things run

- **Head:** `~/scripts/ray-head-start.sh`, a copy of `ray-head-start.sh` from this repo.
  After changing the repo version: `cp ray-head-start.sh ~/scripts/`. The head isn't a service.
  WSL stops the distro once no WSL session is open, so the head must be started from a terminal
  that stays open. A one-off `wsl -- ...` call starts it and then it dies when the call exits.
  The script refuses to start if port 6379 is taken or `ray` isn't from `~/venvs/ray`.
  `OPRAY_METRICS=1` also starts Prometheus and Grafana.
- **Workers:** `ray-worker.service` runs `~/scripts/ray-worker-join.sh`, which resolves the head
  and the node's own 10.x IP on every start. `provision-ray-worker.sh` sets this up, and it
  refuses to run on the head. To re-point a worker: `ray stop --force; rm -rf /tmp/ray;
  sudo systemctl restart ray-worker`.
- **Status:** `source ~/venvs/ray/bin/activate && ray status`. Dashboard at
  `http://IF-CALS-J3XGWM3.ad.ufl.edu:8265`.

## Working notes for Claude

- Shell scripts must have LF line endings (`.gitattributes` enforces it). Run `bash -n` on them after editing.
- When driving WSL from PowerShell, write the commands to a `.sh` file and run
  `wsl -d Ubuntu -- bash <file>`. Inline `bash -lc '...'` mangles quotes, `$` and `awk`.
- There's no SSH from the head to the workers. Changes on a worker are made at that machine.
- This repo is **public**. Never commit secrets, keys, personal data or credentials.
