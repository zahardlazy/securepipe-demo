#!/usr/bin/env bash
# Install the signature pre-receive hook on the lab project only (Gitaly
# per-repository custom hooks; no GitLab reconfigure or restart). Re-run after
# adding a signing key. "remove" uninstalls it.
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT=securepipe%2Fsecurepipe-demo
API=https://gitlab.lab.local/api/v4/projects/$PROJECT
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/custom_hooks"
api() { curl -fsS --cacert "$HOME/lab-certs/lab-rootCA.pem" -H @<(printf 'PRIVATE-TOKEN: %s' "$(cat "$HOME/secrets/gitlab-pat")") "$1"; }
id=$(api "$API" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
hash=$(printf '%s' "$id" | sha256sum | cut -d' ' -f1)
repo="@hashed/${hash:0:2}/${hash:2:2}/$hash.git"
if [ "${1:-}" != remove ]; then
    api "$API/variables/ALLOWED_SIGNERS" | python3 -c 'import json,sys; print(json.load(sys.stdin)["value"], end="")' > "$tmp/custom_hooks/allowed_signers"
    cp gitlab-hooks/pre-receive ci/scripts/verify_commit_signatures.sh "$tmp/custom_hooks/"
    chmod 0755 "$tmp/custom_hooks/pre-receive"
fi
tar -C "$tmp" -cf - custom_hooks | docker exec -i -u git gitlab /opt/gitlab/embedded/bin/gitaly hooks set \
    --storage default --repository "$repo" --config /var/opt/gitlab/gitaly/config.toml
echo "hooks set for project $id ($repo)"
