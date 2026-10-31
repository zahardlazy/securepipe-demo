#!/usr/bin/env bash
# Task 1: Vault JWT auth for GitLab CI. (v2: role written via JSON payload on
# stdin - the vault CLI parses bound_claims=... as a plain string otherwise)
set -euo pipefail
SECRETS="$HOME/secrets"
VAULT_ADDR_HTTP=http://127.0.0.1:8200

[ -r "$SECRETS/harbor-robot-securepipe-ci.secret" ] || { echo "ERROR: robot secret file missing" >&2; exit 1; }

docker exec vault ls /vault/certs/ >/dev/null && echo "vault sees the CA"
bash "$HOME/securepipe-demo/onprem/vault-unseal.sh" >/dev/null 2>&1 || true
docker exec vault vault status | grep -e Sealed -e Version

run() { docker exec -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault vault "$@"; }

echo "--- 2. enable jwt auth ---"
run auth list | grep -q jwt/ || run auth enable jwt
run auth list | grep -q jwt/ && echo "jwt auth enabled"

echo "--- 3. jwks config with lab CA (idempotent) ---"
run read -format=json auth/jwt/config | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; sys.exit(0 if d["jwks_url"].endswith("gitlab.lab.local/oauth/discovery/keys") and d["jwks_ca_pem"] else 1)' \
  || docker exec -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault sh -c 'vault write auth/jwt/config jwks_url=https://gitlab.lab.local/oauth/discovery/keys jwks_ca_pem=@/vault/certs/lab-rootCA.pem bound_issuer=""'
run read -format=json auth/jwt/config | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print("jwks_url:", d["jwks_url"]); print("jwks_ca_pem set:", bool(d["jwks_ca_pem"]))'

echo "--- 4. role gitlab-ci (JSON payload via stdin) ---"
cat > /tmp/role-gitlab-ci.json <<'JEOF'
{
  "role_type": "jwt",
  "user_claim": "sub",
  "bound_audiences": ["vault.lab.local"],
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
docker exec -i -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault sh -c 'vault write auth/jwt/role/gitlab-ci -' < /tmp/role-gitlab-ci.json
rm -f /tmp/role-gitlab-ci.json
run read -format=json auth/jwt/role/gitlab-ci | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print("role gitlab-ci: bound_claims =", d["bound_claims"]); print("token_ttl:", d["token_ttl"], "- policies:", d["token_policies"])'

echo "--- 5. kv v2: harbor robot creds (presence check only) ---"
run secrets list | grep -q '^kv/' || run secrets enable -path=kv kv-v2
run kv get -field=robot_user kv/ci/harbor >/dev/null 2>&1 \
  || docker exec -i -e VAULT_ADDR=$VAULT_ADDR_HTTP -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault sh -c 'vault kv put kv/ci/harbor robot_user="$1" robot_secret="$2" >/dev/null' sh 'robot$securepipe+ci' "$(cat "$SECRETS/harbor-robot-securepipe-ci.secret")"
run kv get -format=json kv/ci/harbor | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]["data"]; print("kv/ci/harbor keys:", sorted(d.keys()))'

echo "--- 6. policy gitlab-ci ---"
run policy write gitlab-ci /vault/policies/gitlab-ci.hcl
run policy read gitlab-ci | head -n 4

echo "--- 7. vault reaches the GitLab jwks through edge with the CA ---"
docker exec vault wget -q -O /dev/null --ca-certificate=/vault/certs/lab-rootCA.pem https://gitlab.lab.local/oauth/discovery/keys \
    && echo "vault reached jwks via edge with lab CA (200)" \
    || { echo "ERROR: vault cannot reach jwks with CA" >&2; exit 1; }

echo "TASK1-VAULT-JWT-SETUP-DONE"
