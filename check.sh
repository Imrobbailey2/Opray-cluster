#!/bin/bash
# ==============================================================
# Opray Cluster - pre-commit checks (also run by GitHub Actions)
#   bash check.sh
# 1. bash -n on every shell script
# 2. shellcheck (if installed)
# 3. PowerShell parse (if pwsh is installed)
# 4. No site details in tracked files: this repo is public.
# ==============================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
fail=0

mapfile -t SH < <(git ls-files '*.sh')
mapfile -t PS < <(git ls-files '*.ps1')

echo "== bash -n"
for f in "${SH[@]}"; do
    bash -n "$f" || { echo "FAIL syntax: $f"; fail=1; }
done

echo "== shellcheck"
if command -v shellcheck >/dev/null; then
    shellcheck -S warning "${SH[@]}" || fail=1
else
    echo "skipped (shellcheck not installed)"
fi

echo "== PowerShell parse"
if command -v pwsh >/dev/null; then
    for f in "${PS[@]}"; do
        pwsh -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile('$f',[ref]\$null,[ref]\$e); if (\$e) { \$e | ForEach-Object { Write-Host \"FAIL $f : \$_\" }; exit 1 }" || fail=1
    done
else
    echo "skipped (pwsh not installed)"
fi

echo "== site details"
# Host names, campus domain, real LAN subnets, Tailscale addresses, retired hosts.
PATTERN='IF-CALS-[A-Z0-9]|\.ad\.ufl\.edu|\b10\.(242|136)\.[0-9]+|\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]+\.[0-9]+|firstfolk'
if git grep -n -I -i -E "$PATTERN" -- . ':!check.sh'; then
    echo "FAIL: site details above must not be committed. Use placeholders; real values go in ~/.opray.env or inventory.local.md."
    fail=1
fi

if [[ $fail -eq 0 ]]; then echo "ALL CHECKS PASSED"; else echo "CHECKS FAILED"; fi
exit $fail
