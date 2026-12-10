#!/usr/bin/env bash
# onprem/multihost/invite.sh - machine 1: add a PC (Windows 11 or Linux) to the lab
# with one paste on that PC.
#
#   bash onprem/multihost/invite.sh          print the lines, then wait and join by itself
#   bash onprem/multihost/invite.sh --json   print {"line","line_linux","code","commit"} only
#
# Two lines are printed: one for an Administrator PowerShell (Windows 11) and one for a
# Linux terminal. Each downloads its script (join-windows.ps1 / join-linux.sh) from
# GitHub at the commit pinned here, refuses to run it if the SHA-256 differs, and passes
# machine 1's SSH public key plus a one-time code. The PC prepares SSH (and WSL on
# Windows), then proves itself with the code; this script finds it on the LAN
# (find-node.sh), joins it (add-node.sh) and checks it (verify-node.sh).
# Nothing has to be typed or pasted back on machine 1.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
REL_WIN=onprem/multihost/join-windows.ps1
REL_LINUX=onprem/multihost/join-linux.sh
BRANCH=${BRANCH:-onprem/shift}
KEY=$HOME/.ssh/securepipe_node2
die() { printf '[invite] ERROR: %s\n' "$*" >&2; exit 1; }
mode=${1:-wait}

[ -s "$KEY" ] || { ssh-keygen -q -t ed25519 -N '' -C securepipe-machine1 -f "$KEY"; echo "[invite] created SSH key $KEY" >&2; }

git -C "$REPO" -c credential.helper='!gh auth git-credential' fetch -q origin "$BRANCH" 2>/dev/null \
    || git -C "$REPO" fetch -q origin "$BRANCH" || die "cannot fetch origin/$BRANCH"
commit=$(git -C "$REPO" rev-parse "origin/$BRANCH")
for f in "$REL_WIN" "$REL_LINUX"; do
    git -C "$REPO" cat-file -e "$commit:$f" 2>/dev/null || die "$f is not on origin/$BRANCH yet: push it first"
    cmp -s <(git -C "$REPO" show "$commit:$f") "$REPO/$f" \
        || echo "[invite] note: local $f differs from origin/$BRANCH; the pushed version is used" >&2
done
sum_of() { git -C "$REPO" show "$commit:$1" | sha256sum | cut -d' ' -f1; }
slug=$(git -C "$REPO" remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')
raw="https://raw.githubusercontent.com/$slug/$commit"
pub=$(cut -d' ' -f1,2 "$KEY.pub")
code=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
sw=$(sum_of "$REL_WIN"); sl=$(sum_of "$REL_LINUX")

line_win="Set-ExecutionPolicy -Scope Process Bypass -Force; \$f=\"\$env:TEMP\\securepipe-join.ps1\"; Invoke-WebRequest -UseBasicParsing '$raw/$REL_WIN' -OutFile \$f; if ((Get-FileHash \$f -Algorithm SHA256).Hash -ne '${sw^^}') { throw 'checksum mismatch: not running' }; & \$f -ServerKey '$pub' -Code '$code'"
line_linux="f=\$(mktemp) && { curl -fsSL '$raw/$REL_LINUX' 2>/dev/null || wget -qO- '$raw/$REL_LINUX'; } > \"\$f\" && echo \"$sl  \$f\" | sha256sum -c --quiet - && sudo bash \"\$f\" '$pub' $code"

if [ "$mode" = --json ]; then
    python3 -c 'import json, sys; print(json.dumps(dict(zip(["line", "line_linux", "code", "commit"], sys.argv[1:]))))' \
        "$line_win" "$line_linux" "$code" "$commit"
    exit 0
fi

echo "[invite] On the new PC paste ONE of these lines." >&2
echo "[invite] Windows 11 - Start, PowerShell, Run as administrator:" >&2
printf '\n%s\n\n' "$line_win"
echo "[invite] Linux (Ubuntu/Debian/Fedora/RHEL, amd64) - a terminal, as a user with sudo:" >&2
printf '\n%s\n\n' "$line_linux"
echo "[invite] waiting here; nothing to paste back. Ctrl+C to stop." >&2
found=$(bash "$HERE/find-node.sh" "$code" "${WAIT_SECONDS:-1800}" | awk '/^FOUND/ {print $2}')
[ -n "$found" ] || die "the new PC did not show up"
bash "$HERE/add-node.sh" ssh "root@$found"
bash "$HERE/verify-node.sh"
