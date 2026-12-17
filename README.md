# Opray Cluster

Ray GPU cluster for LLM inference, rendering, ML training, and computational imaging.
Windows 11 machines run Ray inside WSL2 Ubuntu with **mirrored networking**.

- **LAN only.** Tailscale isn't used. No script installs it or uses a `100.x` address.
- **Workers find the head by DNS name**, because DHCP moves LAN addresses around.
- **Site details stay out of this public repo.** Each machine keeps the head's name in
  `~/.opray.env` (see `opray.env.example`). The node list lives in `inventory.local.md`
  (gitignored), shared privately. `check.sh` fails if host names or LAN addresses are committed.

---

## How it fits together

| Piece | Where | What it does |
|---|---|---|
| `ray-worker.service` | worker, WSL | **The only thing that starts Ray on a worker.** Runs `~/scripts/ray-worker-join.sh` |
| `ray-worker-join.sh` | worker, WSL | Reads `~/.opray.env`, resolves the head and this node's 10.x IP, runs `ray start --block` |
| `opray-head.service` | head, WSL | Runs `~/scripts/ray-head-start.sh` (installed by `install-head-service.sh`) |
| `\Opray\OprayAgent` task | Windows, every node | Runs `opray-agent.ps1` as the distro owner at boot, with a stored password. Keeps one WSL session open so the distro (and systemd) stays up with nobody logged in. Applies pause/resume |
| `\Opray\RayWorkerNotify` task | Windows, worker | At sign-in, shows a dialog with **Pause Membership**, which creates `C:\ProgramData\Opray-cluster\paused` |
| `\Opray\RayWorkerResume` task | Windows, worker | On lock or sign-out, deletes that flag. The agent then restarts `ray-worker` |

Why the agent exists: WSL shuts a distro down once no WSL session is open, which kills
systemd and Ray with it. Something has to hold a session open.

---

## Requirements

- Windows 11 with WSL2 (Ubuntu 24.04 or newer), systemd enabled in WSL
- NVIDIA GPU with a CUDA 12.4 compatible driver (610.x or newer recommended)
- Python 3.12.13 and Ray 2.58.0 on every node (installed by the provisioning script)
- Machines on the same LAN (10.x)

---

## Adding a worker

Two steps on every worker: Windows, then Linux. Do both signed in as the Windows account
that owns the WSL distro.

### Step 1: Windows (PowerShell as Administrator)

```powershell
Invoke-WebRequest `
    -Uri "https://raw.githubusercontent.com/Imrobbailey2/Opray-cluster/main/provision-ray-worker-windows.ps1" `
    -OutFile "$env:USERPROFILE\provision-ray-worker-windows.ps1"

& "$env:USERPROFILE\provision-ray-worker-windows.ps1" -StorePassword
wsl --shutdown
```

It sets insomnia power settings, defers Windows Update restarts, writes `.wslconfig`
(mirrored networking, DNS tunneling), opens the Ray ports in the firewall (all profiles),
and registers the three `\Opray\` tasks. `-StorePassword` asks for your Windows password in a
credential prompt and hands it to Task Scheduler, so the agent runs with nobody signed in
(see *Agent task won't start* below). It fetches its helper scripts from this repo if
they aren't next to it. Re-running it is safe, and it removes the old `RayWorkerBoot` task.

Then open Ubuntu and check:

```bash
hostname -I     # must include a 10.x LAN address, not 172.x or 169.254.x
nvidia-smi      # if this segfaults, update the Windows NVIDIA driver to 610.x or newer
```

### Step 2: Linux (WSL Ubuntu)

```bash
git clone https://github.com/Imrobbailey2/Opray-cluster.git
bash Opray-cluster/provision-ray-worker.sh <head-host>   # head's DNS name, or its 10.x IP
```

It saves the head to `~/.opray.env`, installs Python 3.12.13, Ray 2.58.0 and PyTorch into
`~/venvs/ray`, copies `ray-worker-join.sh` to `~/scripts/`, and installs and enables
`ray-worker.service`. It's idempotent, and it refuses to run on the head.

### Step 3: Start it

```bash
ray stop --force; rm -rf /tmp/ray
sudo systemctl restart ray-worker
journalctl -u ray-worker -n 20       # expect "ray-worker-join: head <head-host> (10.x...)"
```

Then on Windows, reboot, or start the agent now:
`Start-ScheduledTask -TaskPath '\Opray\' -TaskName OprayAgent`.

**Workers set up before December 2026:** `git pull`, rerun both steps. That replaces the
old boot task and the old unit (pinned IPs or Tailscale) with the ones above.

---

## Head node

### One-time setup

On the head, from the repo clone in WSL:

```bash
bash install-head-service.sh        # installs ~/scripts/ray-head-start.sh + opray-head.service
```

On Windows (Admin PowerShell, distro owner): `.\provision-ray-worker-windows.ps1 -Role Head -StorePassword`.
Run it from a local folder, not from `\\wsl.localhost\...`: elevated sessions often can't see the WSL share.
That adds the agent, which keeps WSL running so the head survives sign-out and comes back
after a reboot. The Pause/Resume tasks are worker-only.

### Day to day

```bash
sudo systemctl start opray-head      # or: ~/scripts/ray-head-start.sh in a terminal that stays open
source ~/venvs/ray/bin/activate && ray status
OPRAY_METRICS=1 ~/scripts/ray-head-start.sh   # by hand, also starts Prometheus + Grafana (sudo)
```

Dashboard: `http://<head-host>:8265`. After pulling changes to `ray-head-start.sh`,
rerun `bash install-head-service.sh`.

### MediaVault is separate

The head machine also hosts **MediaVault**, an unrelated Ray workload. Opray and MediaVault
share nothing:

| | Opray | MediaVault |
|---|---|---|
| Venv | `~/venvs/ray` | `~/ray-head/.venv` |
| Service | `opray-head.service` | `ray-head.service` (disabled) |
| In this repo | Yes | No |

- Nothing in this repo reads, starts, stops or edits `ray-head.service` or `~/ray-head/`.
- `ray-head-start.sh` refuses to run unless `ray` comes from `~/venvs/ray`, and refuses to start
  if port 6379 is already taken (for example by MediaVault), so the two heads can't collide.
- `provision-ray-worker.sh` refuses to run on the head, so it can't overwrite the head's own
  old `ray-worker.service`. That Tailscale-era unit is **disabled on purpose**; leave it disabled.

---

## Development

Run `bash check.sh` before committing. It runs `bash -n` and `shellcheck` on every script,
parses the PowerShell files when `pwsh` is available, and fails if a host name, a LAN or
Tailscale address, or another site detail is committed. GitHub Actions runs the same check
on every push.

---

## Known issues and fixes

### Windows Firewall blocking health checks
The head health-checks each worker on port `20001`. If the firewall blocks it, the worker
raylet self-terminates after 30 to 45 seconds. `provision-ray-worker-windows.ps1` opens it.

### WSL2 NAT vs mirrored networking
If `hostname -I` shows only `172.x`, WSL2 is in NAT mode, and the worker registers with an
unreachable IP. The Windows provisioning script turns on mirrored networking.

### WSL shuts down when nobody is signed in
WSL stops a distro once no session is open, and Ray goes with it. The `OprayAgent` task holds a
session open. If a node drops out after sign-out, check that the task is running and read
`C:\ProgramData\Opray-cluster\agent.log`.

### Agent task won't start (UF domain)
Task Scheduler logs `LogonUserS4U` failing with `0x8007052E`: the domain refuses the password-less
S4U logon. Provision with `-StorePassword`. When your Windows password changes, the task stops
starting; rerun the Windows script with `-StorePassword`, or update the password in Task Scheduler
(`\Opray\OprayAgent` › Properties › OK). A dedicated service account from IT would avoid this.
Check the task with `Get-ScheduledTaskInfo -TaskPath '\Opray\' -TaskName OprayAgent`
(`LastTaskResult` 267009 = running).

### WSL2 cgroup memory monitor
WSL2 reports cgroup memory wrongly, and Ray's memory monitor can block the raylet long enough
to fail health checks. `ray-head-start.sh` sets `memory_monitor_refresh_ms` to `0` in
`--system-config`, which propagates to all workers.

### EOL Ubuntu releases
Past end-of-life, `apt-get update` fails with "no longer has a Release file". The provisioning
script doesn't fix this. Point apt at the archive, then rerun it:

```bash
sudo sed -i -E 's#(archive|security)\.ubuntu\.com#old-releases.ubuntu.com#g' /etc/apt/sources.list /etc/apt/sources.list.d/*.sources 2>/dev/null
sudo apt-get update
```

### WSL2 DNS resolution failure
If names don't resolve, don't point `/etc/resolv.conf` at public DNS such as `8.8.8.8`: it can't
resolve campus names, so the worker loses the head. Keep `dnsTunneling=true` in `.wslconfig`
(the Windows script sets it), run `wsl --shutdown`, and check:

```bash
getent ahostsv4 <head-host>      # must print a 10.x address
```

If it still fails, put the head's 10.x IP in `~/.opray.env` instead of its name.

### Head IP changed (DHCP)
LAN addresses aren't reserved. Workers re-resolve the head every time `ray-worker` starts:
`sudo systemctl restart ray-worker`. DNS also returns link-local `169.254.x` and `fe80::`
records; the scripts use only the 10.x address.

### Python version mismatch
All nodes must run the exact same Python patch version (3.12.13). The provisioning script
installs it with pyenv.

### nvidia-smi segfault
The Windows NVIDIA driver is too old for the WSL2 kernel. Update to 610.x or newer.

---

## Stack

| Component | Version |
|---|---|
| Ray | 2.58.0 |
| Python | 3.12.13 |
| PyTorch | 2.6.0 |
| CUDA | 12.4 |
