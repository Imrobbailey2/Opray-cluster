# Opray Cluster

Ray GPU cluster. Windows 11 machines run Ray inside WSL2 Ubuntu with **mirrored networking**,
so each WSL instance shares its Windows host's LAN IP. `README.md` covers setup; `HANDOFF.md`
covers current state and open work. The node list (host names, GPUs) is in
`inventory.local.md`, which is gitignored and shared privately. Ask for it if it's missing.

## Hard rules

- **This repo is public. No site details in tracked files:** no host names, LAN or Tailscale
  addresses, campus domains, user names, keys or credentials. Use placeholders like
  `<head-host>`. Real values go in `~/.opray.env` (per machine) and `inventory.local.md`.
  `bash check.sh` enforces this; run it before every commit.
- **LAN only.** Never use Tailscale (`100.x`) addresses or install Tailscale.
- **Find the head by DNS name, not IP.** DHCP reassigns addresses without warning. Resolve at
  start time and keep only the `10.x` result: DNS also returns `169.254.x` and `fe80::`
  link-local records Ray can't use.
- **Never touch MediaVault.** The head machine also hosts MediaVault: `ray-head.service` and
  `~/ray-head/.venv`. Don't start, stop, edit, enable or source them, and don't reference them
  from code. Opray's venv is `~/venvs/ray`; its head unit is `opray-head.service`.
- **Don't enable the head's own old `ray-worker.service`.** It's disabled on purpose.
- **One start path per node.** Workers: `ray-worker.service` → `ray-worker-join.sh`.
  Head: `opray-head.service` → `ray-head-start.sh`. Don't add other ways to start Ray.
  Pause/resume goes through the flag file that `opray-agent.ps1` watches.
- **Version pins:** Python 3.12.13 and Ray 2.58.0 on every node.
- **Don't point WSL DNS at public resolvers** (8.8.8.8). They can't resolve campus names.

## How things run

- WSL stops a distro once no session is open. On every node, the Windows task
  `\Opray\OprayAgent` (`opray-agent.ps1`, run as the distro owner with a stored password, since
  UF refuses S4U logons) holds a session open so systemd keeps Ray up. A one-off `wsl -- ...` call does not keep anything running.
- Status: `source ~/venvs/ray/bin/activate && ray status`. Dashboard: `http://<head-host>:8265`.
- Re-point a worker: `ray stop --force; rm -rf /tmp/ray; sudo systemctl restart ray-worker`.

## Working notes for Claude

- Shell scripts use LF endings (`.gitattributes`). Run `bash check.sh` after editing.
- When driving WSL from PowerShell, write commands to a `.sh` file and run
  `wsl -d Ubuntu -- bash <file>`. Inline `bash -lc '...'` mangles quotes, `$` and `awk`.
- There's no SSH from the head to the workers. Worker changes are made at the worker.
