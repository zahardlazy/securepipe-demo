#!/usr/bin/env bash
# onprem/multihost/invite.sh - machine 1: print the one line that turns a Windows PC
# into machine 2.
#
#   bash onprem/multihost/invite.sh
#
# The printed line goes into an Administrator PowerShell on machine 2. It downloads
# join-windows.ps1 from GitHub at the commit pinned here, refuses to run it if the
# SHA-256 differs, and passes machine 1's SSH public key. When it finishes, machine 2
# prints the line to paste back here (add-node.sh + verify-node.sh).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
REL=onprem/multihost/join-windows.ps1
BRANCH=${BRANCH:-onprem/shift}
KEY=$HOME/.ssh/securepipe_node2
die() { printf '[invite] ERROR: %s\n' "$*" >&2; exit 1; }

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

cat >&2 <<EOF
[invite] On machine 2: Start -> type PowerShell -> "Run as administrator", paste this ONE line:

EOF
printf '%s\n' "Set-ExecutionPolicy -Scope Process Bypass -Force; \$f=\"\$env:TEMP\\securepipe-join.ps1\"; Invoke-WebRequest -UseBasicParsing '$url' -OutFile \$f; if ((Get-FileHash \$f -Algorithm SHA256).Hash -ne '${sum^^}') { throw 'checksum mismatch: not running' }; & \$f -ServerKey '$pub'"
cat >&2 <<EOF

[invite] machine 2 then prints the line to paste back here (it is also put in its clipboard).
EOF
