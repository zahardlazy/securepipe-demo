#!/usr/bin/env bash
# DefectDojo one-time setup (batch 12, Luồng 5 C1NE10.docx). Idempotent.
# - verifies the UI through edge (lab CA, no browser needed)
# - creates/reuses the API token for the admin user, stores it in Vault KV kv/ci/defectdojo
# - creates/reuses Product "SecurePipe" + Engagement "gitlab-ci" used by the CI upload job
# Secrets are read from ~/secrets, never printed. Vault root token from ~/secrets.
set -euo pipefail
cd "$(dirname "$0")/../.."
CA="$HOME/lab-certs/lab-rootCA.pem"
VT=$(cat ~/secrets/vault-root-token)
AP=$(cat ~/secrets/defectdojo-admin-password)
BASE=https://defectdojo.lab.local
R="--cacert $CA --resolve defectdojo.lab.local:443:127.0.0.1 -sS"

echo "--- 1. UI reachable through edge"
CODE=$(curl $R -o /dev/null -w '%{http_code}' "$BASE/login")
[ "$CODE" = "200" ] || { echo "login page: HTTP $CODE (expected 200)"; exit 1; }
echo "login page HTTP 200"

echo "--- 2. API token"
TOKJSON=$(curl $R -H 'Content-Type: application/json' \
  -d "{\"username\":\"admin\",\"password\":\"$AP\"}" "$BASE/api/v2/api-token-auth/")
TOK=$(python3 -c 'import json,sys;print(json.load(sys.stdin).get("token",""))' <<<"$TOKJSON" || true)
if [ -z "$TOK" ]; then
  echo "token-auth failed (may already exist as API key); response not printed" >&2
  # fall back: list existing api keys is not possible without auth; fail loudly
  exit 1
fi

echo "--- 3. store token in Vault KV kv/ci/defectdojo"
curl -sS --cacert "$CA" -H "X-Vault-Token: $VT" -H 'Content-Type: application/json' \
  -X POST -d "{\"data\":{\"api_token\":\"$TOK\"}}" \
  https://vault.lab.local/v1/kv/data/ci/defectdojo | python3 -c 'import json,sys;print("vault kv/ci/defectdojo version", json.load(sys.stdin)["data"]["version"])'

echo "--- 4. product + engagement (idempotent)"
AH="Authorization: Token $TOK"
PID=$(curl $R -H "$AH" "$BASE/api/v2/products/?name=SecurePipe" | python3 -c 'import json,sys;r=json.load(sys.stdin);print(r["results"][0]["id"] if r["results"] else "")')
if [ -z "$PID" ]; then
  PID=$(curl $R -H "$AH" -H 'Content-Type: application/json' \
    -d '{"name":"SecurePipe","description":"SecurePipe on-prem demo app (GitLab CI findings)","prod_type":1}' \
    "$BASE/api/v2/products/" | python3 -c 'import json,sys;print(json.load(sys.stdin)["id"])')
  echo "created product SecurePipe id=$PID"
else
  echo "product SecurePipe exists id=$PID"
fi
EID=$(curl $R -H "$AH" "$BASE/api/v2/engagements/?product=$PID&name=gitlab-ci" | python3 -c 'import json,sys;r=json.load(sys.stdin);print(r["results"][0]["id"] if r["results"] else "")')
if [ -z "$EID" ]; then
  EID=$(curl $R -H "$AH" -H 'Content-Type: application/json' \
    -d "{\"name\":\"gitlab-ci\",\"engagement_type\":\"CI/CD\",\"status\":\"In Progress\",\"product\":$PID,\"target_start\":\"2026-11-01\",\"target_end\":\"2026-12-31\",\"active\":true}" \
    "$BASE/api/v2/engagements/" | python3 -c 'import json,sys;print(json.load(sys.stdin)["id"])')
  echo "created engagement gitlab-ci id=$EID"
else
  echo "engagement gitlab-ci exists id=$EID"
fi

echo "--- 5. store product/engagement ids in Vault KV (v2 merge not needed; write both)"
curl -sS --cacert "$CA" -H "X-Vault-Token: $VT" -H 'Content-Type: application/json' \
  -X POST -d "{\"data\":{\"api_token\":\"$TOK\",\"product_id\":$PID,\"engagement_id\":$EID,\"base_url\":\"$BASE\"}}" \
  https://vault.lab.local/v1/kv/data/ci/defectdojo | python3 -c 'import json,sys;print("vault kv/ci/defectdojo version", json.load(sys.stdin)["data"]["version"])'

echo "DEFECTDOJO-INIT-DONE"
