#!/usr/bin/env bash
# Commit with the lab signing key so the commit-signature CI gate accepts it.
# Usage: commit-signed.sh "message" [paths...]
set -euo pipefail
msg=$1; shift
[ $# -eq 0 ] || git add -- "$@"
git -c gpg.format=ssh -c user.signingkey="$HOME/secrets/lab-signing" -c user.email=maintainer@lab.local \
    commit -q -S -m "$msg"
git log --oneline -1
