#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT=$(cat "$HOME/secrets/gitlab-dev1-pat")
ROOT_PAT=$(cat "$HOME/secrets/gitlab-pat")
GNUPGHOME="$HOME/secrets/gnupg-dev1"
FPFILE="$HOME/secrets/signed-commit-proof.fpr"
PUBFILE="$HOME/secrets/signed-commit-proof.asc"
BRANCH="security/signed-commit-proof"
WT="/tmp/signed-commit-proof"
API="https://gitlab.lab.local/api/v4"

mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"
export GNUPGHOME

if [ ! -s "$FPFILE" ]; then
    gpg --batch --passphrase '' --quick-generate-key 'dev1 <dev1@lab.local>' ed25519 sign 0 >/dev/null 2>&1
    gpg --with-colons --list-secret-keys dev1@lab.local |
      awk -F: '$1=="fpr" {print $10; exit}' > "$FPFILE"
fi
FP=$(cat "$FPFILE")
[ -n "$FP" ] || { echo "ERROR: no signing fingerprint" >&2; exit 1; }
gpg --armor --export "$FP" > "$PUBFILE"
chmod 600 "$FPFILE" "$PUBFILE"

code=$(curl -sS --cacert "$CA" -o /tmp/gpg-register.json -w '%{http_code}' \
  -H "PRIVATE-TOKEN: $ROOT_PAT" -H 'Content-Type: application/json' \
  -X POST "$API/users/35/gpg_keys" \
  --data-binary "$(python3 -c 'import json,sys; print(json.dumps({"key":open(sys.argv[1]).read()}))' "$PUBFILE")")
case "$code" in
  201) echo "GPG public key registered for dev1" ;;
  400)
    if grep -Eq 'already exists|already been taken' /tmp/gpg-register.json; then
      echo "GPG public key already registered"
    else
      echo "ERROR: GPG key registration HTTP 400" >&2; cat /tmp/gpg-register.json >&2; rm -f /tmp/gpg-register.json; exit 1
    fi ;;
  *) echo "ERROR: GPG key registration HTTP $code" >&2; cat /tmp/gpg-register.json >&2; rm -f /tmp/gpg-register.json; exit 1 ;;
esac
rm -f /tmp/gpg-register.json

cd "$HOME/securepipe-demo"
AUTH=$(printf 'dev1:%s' "$PAT" | base64 | tr -d '\n')
git -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $AUTH" fetch -q gitlab main
if git -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $AUTH" ls-remote --exit-code --heads gitlab "$BRANCH" >/dev/null 2>&1; then
    echo "proof branch already exists"
else
    git worktree remove --force "$WT" >/dev/null 2>&1 || true
    git branch -D "$BRANCH" >/dev/null 2>&1 || true
    git worktree add -b "$BRANCH" "$WT" FETCH_HEAD >/dev/null
    git -C "$WT" -c user.name=dev1 -c user.email=dev1@lab.local \
      -c user.signingkey="$FP" -c commit.gpgsign=true \
      commit --allow-empty -S -m 'security: signed commit proof' >/dev/null
    git -C "$WT" -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $AUTH" \
      push -q gitlab "HEAD:refs/heads/$BRANCH"
    git worktree remove --force "$WT" >/dev/null
    git branch -D "$BRANCH" >/dev/null
fi

curl -sS --cacert "$CA" -H "PRIVATE-TOKEN: $PAT" \
  "$API/projects/1/repository/branches/security%2Fsigned-commit-proof" |
  python3 -c 'import json,sys; c=json.load(sys.stdin)["commit"]; print("commit",c["short_id"],"verified",c.get("verified")); sys.exit(0 if c.get("verified") is True else 1)'
