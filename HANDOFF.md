# Opray Cluster: Handoff

State as of **2026-12-17**. Update this file as work lands; `CLAUDE.md` has the standing rules.

## Topology now

DHCP reassigned every LAN address since November 2026. Addresses below are what DNS returned on
Dec 17; don't rely on them. Use host names.

| Host | GPU | Address (Dec 17) | State |
|---|---|---|---|
| IF-CALS-J3XGWM3 (head) | RTX A4000 16GB | 10.242.22.60 | Ray head running (12 CPU, 1 GPU), started from an open terminal |
| IF-CALS-JZL88V3 | RTX A4000 16GB | 10.242.22.53 | Not in cluster. Its unit still points at the old head IP 10.242.22.58, which is now an unrelated machine |
| IF-CALS-94Q1LY3 | RTX A1000 6GB | 10.136.29.64 (other subnet, no ping reply) | Not migrated |
| IF-CALS-GX640W2 | GTX 1080 ~8GB | 10.242.22.56 | Not migrated |
| IF-CALS-6R4C3J4 | RTX 20GB | 10.242.22.71 | Not migrated. Z: drive must be mounted manually |
| IF-CALS-0F009QE | Unknown (Surface Studio 2) | 10.242.22.65 | Not migrated |

`firstfolk-v2` (old head) is retired.

## Done (Dec 17, 2026)

- Head restarted on J3XGWM3 at its new IP, from a terminal tab that stays open.
- Workers now find the head by DNS name: `ray-worker-join.sh` (new), `ray-worker-autostart.sh`.
- Removed the Tailscale-era leftovers: the provisioning scripts no longer install Tailscale, and
  the repo's `ray-head-start.sh` no longer sources MediaVault's venv.
- Added MediaVault guards: the head script refuses to start if port 6379 is taken or `ray` isn't
  from `~/venvs/ray`; worker provisioning refuses to run on the head.
- README updated: node list, Ray 2.58.0, join steps, DNS/DHCP troubleshooting.
- The guards passed syntax and logic checks but haven't been exercised live yet.

## Next steps

1. **Re-point JZL88V3** (at the machine; there's no SSH from the head). In WSL:
   `git pull` the repo, run `bash provision-ray-worker.sh`, then
   `ray stop --force; rm -rf /tmp/ray; sudo systemctl restart ray-worker`.
   Check that it appears in `ray status` on the head and stays up.
2. **Migrate the other workers** the same way: GX640W2, 6R4C3J4, 0F009QE, 94Q1LY3.
   94Q1LY3 is on a different subnet (10.136.x) and didn't answer ping. Check that it can
   reach the head on 6379 first.
3. **Check DNS on each worker** before provisioning:
   `getent ahostsv4 IF-CALS-J3XGWM3.ad.ufl.edu` must print a 10.x address. If it doesn't, see
   README › WSL2 DNS resolution failure, or provision with the head's IP as the argument.
4. **There's no `cluster_check.py`.** The old notes mention one, but it isn't in the repo or on
   the head. Use `ray status` or the dashboard.

## Open decisions

- **Head autostart.** The head stops on reboot or when the last WSL session closes. Options:
  a Windows Task Scheduler job that keeps a WSL session open, or WSL idle-timeout settings
  (untested). Leave MediaVault's `ray-head.service` out of this entirely.
- **IP stability.** DNS names work around DHCP changes. A DHCP reservation for the head from
  UF IT would remove the dependence on DNS.
- **Tailscale cleanup.** Remove `firstfolk-v2` and the duplicate `if-cals-0f009qe-1` from the
  tailnet admin console. J3XGWM3's WSL still has a `tailscale0` interface; the scripts ignore it.
- **Repo visibility.** The repo is public and documents internal UF host names and subnet.
  Decide whether that's acceptable or the repo should be private.
