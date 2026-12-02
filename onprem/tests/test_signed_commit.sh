#!/usr/bin/env bash
set -euo pipefail
CA="$HOME/.local/share/mkcert/rootCA.pem"
PAT=$(cat "$HOME/secrets/gitlab-pat")
BRANCH='security/signed-commit-proof'
code=$(curl -sS -o /tmp/signed-branch.json -w '%{http_code}' --cacert "$CA" \
  -H "PRIVATE-TOKEN: $PAT" \
  "https://gitlab.lab.local/api/v4/projects/1/repository/branches/security%2Fsigned-commit-proof" </dev/null || true)
if [ "$code" != "200" ]; then
  echo "FAIL: signed-commit proof branch missing (HTTP $code)"
  exit 1
fi
SHA=$(python3 -c 'import json; print(json.load(open("/tmp/signed-branch.json"))["commit"]["id"])')
rm -f /tmp/signed-branch.json
curl -sS --cacert "$CA" -H "PRIVATE-TOKEN: $PAT" \
  "https://gitlab.lab.local/api/v4/projects/1/repository/commits/$SHA/signature" |
  python3 -c 'import json,sys; s=json.load(sys.stdin); print("commit",sys.argv[1][:8],"type",s.get("signature_type"),"status",s.get("verification_status")); sys.exit(0 if s.get("signature_type")=="PGP" and s.get("verification_status")=="verified" else 1)' "$SHA"
echo "PASS: GitLab verifies the signed proof commit"
