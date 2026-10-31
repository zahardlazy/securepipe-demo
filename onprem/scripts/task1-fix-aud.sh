#!/usr/bin/env bash
# Task 1 fix: bound_audiences must EXACTLY match the id_tokens aud claim.
# GitLab mints the JWT with aud=https://vault.lab.local (from .gitlab-ci.yml),
# the role had vault.lab.local -> login denied -> empty client_token.
set -euo pipefail
SECRETS="$HOME/secrets"
VAULT_ADDR_HTTP=http://127.0.0.1:8200
CA="$HOME/lab-certs/lab-rootCA.pem"
PROJ=securepipe%2Fsecurepipe-demo
GITLAB=https://gitlab.lab.local
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$SECRETS/gitlab-pat")" | curl -sS -K - --cacert "$CA" "$@"; }
run() { docker exec -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault vault "$@"; }

echo "--- 1. fix role bound_audiences ---"
cat > /tmp/role-gitlab-ci.json <<'JEOF'
{
  "role_type": "jwt",
  "user_claim": "sub",
  "bound_audiences": ["https://vault.lab.local"],
  "token_policies": ["gitlab-ci"],
  "token_ttl": "15m",
  "token_max_ttl": "15m",
  "bound_claims_type": "string",
  "bound_claims": {
    "project_path": ["securepipe/securepipe-demo"],
    "ref": ["main"],
    "ref_type": ["branch"]
  }
}
JEOF
docker exec -i -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault sh -c 'vault write auth/jwt/role/gitlab-ci -' < /tmp/role-gitlab-ci.json >/dev/null
rm -f /tmp/role-gitlab-ci.json
run read -format=json auth/jwt/role/gitlab-ci | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print("bound_audiences:", d["bound_audiences"]); print("bound_claims:", d["bound_claims"])'

echo "--- 2. retry pipeline 5 ---"
code="$(api -o /dev/null -w '%{http_code}' -X POST "$GITLAB/api/v4/projects/$PROJ/pipelines/5/retry")"
[ "$code" = 201 ] && echo "retry accepted" || { echo "ERROR: retry returned $code" >&2; exit 1; }

echo "--- 3. wait ---"
ST=none i=0
while :; do
    i=$((i+1)); [ $i -gt 200 ] && { echo "TIMEOUT ($ST)" >&2; exit 1; }
    ST="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/5" | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])')"
    case "$ST" in created|pending|running|preparing) sleep 6 ;; *) break ;; esac
done
echo "pipeline 5 status: $ST"
[ "$ST" = success ] || { echo "ERROR: still not green" >&2; exit 1; }

echo "--- 4. trace evidence ---"
JID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/5/jobs" | python3 -c 'import json,sys; print(max(j["id"] for j in json.load(sys.stdin)))')"
TRACE="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID/trace")"
echo "$TRACE" | grep -m1 TRANSIT-SIGN-VERIFY-OK
echo "$TRACE" | grep -m1 KV-HARBOR-READ-OK
echo "MAIN-PROOF-OK"
