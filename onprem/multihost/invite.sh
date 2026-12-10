#!/usr/bin/env bash
# onprem/multihost/invite.sh - machine 1: add a Windows PC to the lab with one paste.
#
#   bash onprem/multihost/invite.sh          print the line, then wait and join by itself
#   bash onprem/multihost/invite.sh --json   print {"line","code","commit"} only (Nodes page)
#
# The printed line goes into an Administrator PowerShell on the new PC. It downloads
# join-windows.ps1 from GitHub at the commit pinned here, refuses to run it if the
# SHA-256 differs, and passes machine 1's SSH public key plus a one-time code. The
# PC prepares WSL and SSH, then proves itself with the code; this script finds it on
# the LAN (find-node.sh), joins it (add-node.sh) and checks it (verify-node.sh).
# Nothing has to be typed or pasted back on machine 1.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
REL=onprem/multihost/join-windows.ps1
BRANCH=${BRANCH:-onprem/shift}
KEY=$HOME/.ssh/securepipe_node2
die() { printf '[invite] ERROR: %s\n' "$*" >&2; exit 1; }
mode=${1:-wait}

[ -s "$KEY" ] || { ssh-keygen -q -t ed25519 -N '' -C securepipe-machine1 -f "$KEY"; echo "[invite] created SSH key $KEY" >&2; }

git -C "$REPO" -c credential.helper='!gh auth git-credential' fetch -q origin "$BRANCH" 2>/dev/null \
    || git -C "$REPO" fetch -q origin "$BRANCH" || die "cannot fetch origin/$BRANCH"
commit=$(git -C "$REPO" rev-parse "origin/$BRANCH")
git -C "$REPO" cat-file -e "$commit:$REL" 2>/dev/null || die "$REL is not on origin/$BRANCH yet: push it first"
sum=$(git -C "$REPO" show "$commit:$REL" | sha256sum | cut -d' ' -f1)
if ! cmp -s <(git -C "$REPO" show "$commit:$REL") "$HERE/join-windows.ps1"; then
    echo "[invite] note: local join-windows.ps1 differs from origin/$BRANCH; the pushed version is used" >&2
fi
slug=$(git -C "$REPO" remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')
url="https://raw.githubusercontent.com/$slug/$commit/$REL"
pub=$(cut -d' ' -f1,2 "$KEY.pub")
code=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
line="Set-ExecutionPolicy -Scope Process Bypass -Force; \$f=\"\$env:TEMP\\securepipe-join.ps1\"; Invoke-WebRequest -UseBasicParsing '$url' -OutFile \$f; if ((Get-FileHash \$f -Algorithm SHA256).Hash -ne '${sum^^}') { throw 'checksum mismatch: not running' }; & \$f -ServerKey '$pub' -Code '$code'"

if [ "$mode" = --json ]; then
    python3 -c 'import json,sys; print(json.dumps({"line": sys.argv[1], "code": sys.argv[2], "commit": sys.argv[3]}))' "$line" "$code" "$commit"
    exit 0
fi

cat >&2 <<EOF
[invite] On the new PC: Start -> type PowerShell -> "Run as administrator", paste this ONE line:

EOF
printf '%s\n\n' "$line"
echo "[invite] waiting here; nothing to paste back. Ctrl+C to stop." >&2
found=$(bash "$HERE/find-node.sh" "$code" "${WAIT_SECONDS:-1800}" | awk '/^FOUND/ {print $2}')
[ -n "$found" ] || die "the new PC did not show up"
bash "$HERE/add-node.sh" ssh "root@$found"
bash "$HERE/verify-node.sh"
