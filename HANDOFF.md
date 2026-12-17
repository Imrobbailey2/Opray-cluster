# Opray Cluster: Handoff

State as of **2026-12-17**. Update this file as work lands. `CLAUDE.md` has the standing rules.
Host names and per-node details are in `inventory.local.md` (gitignored, shared privately).

## Where things stand

- **Head:** provisioned on Dec 17: `opray-head.service` (enabled) plus Windows `-Role Head`.
  The `OprayAgent` task uses a stored password: UF refuses S4U logons (`0x8007052E`).
  **When the owner's UF password changes, rerun the Windows script with `-StorePassword`.**
- **Workers:** none in the cluster. One A4000 worker still points at the head's old IP (now an
  unrelated machine). The other four haven't been migrated. One worker is on a different subnet
  and didn't answer ping.

## Stabilization pass (Dec 17, 2026)

Done in the repo; **not yet run on any machine**:
- One start path per node: `ray-worker.service` → `ray-worker-join.sh` on workers,
  `opray-head.service` on the head. Removed `ray-worker-autostart.sh` and `ray-worker-start.sh`.
- `OprayAgent` scheduled task (`opray-agent.ps1`) runs as the distro owner and keeps WSL alive.
  It replaces `RayWorkerBoot`, which ran `wsl` as SYSTEM (no distro) under a hard-coded user.
- Pause/resume uses a flag file the agent watches. Before, the pause was undone by systemd's
  restart 30 seconds later.
- Site details moved out of git: `~/.opray.env` per machine, `inventory.local.md` for the team.
- `check.sh` + GitHub Actions: syntax, shellcheck, PowerShell parse, and a site-detail scan.

## Next steps

1. **Pilot on the A4000 worker** (at the machine; there's no SSH from the head):
   rerun both provisioning steps (README › Adding a worker), reboot, then check:
   - it appears in `ray status` on the head and stays for a day;
   - it survives sign-out and reboot with nobody signed in (`OprayAgent` task, S4U logon);
   - **Pause Membership** stops it within ~15 s, and locking the screen brings it back.
   Use `-StorePassword` on the Windows step (S4U is refused on UF machines).
2. **Migrate the other four workers** the same way once the pilot holds.
3. **Check DNS on each worker** first: `getent ahostsv4 <head-host>` must print a 10.x address.

## Open decisions

- **IP stability:** a DHCP reservation for the head from campus IT would remove the DNS dependency.
- **Tailscale cleanup:** remove the retired old head and a duplicate worker entry from the
  tailnet admin console (names in `inventory.local.md`).
- **Git history:** site details removed from current files are still in past commits. Rewriting
  history (or making the repo private) is the only way to remove them.
- **There's no `cluster_check.py`.** Older notes mention one; use `ray status`.
