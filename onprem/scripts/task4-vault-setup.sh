#!/usr/bin/env bash
# Task 4 setup: init Vault (1 key share, lab scale), unseal via the committed
# helper, enable transit, create the ecdsa-p256 key "cosign", load the
# least-privilege policy. Unseal key + root token live ONLY in ~/secrets
# (chmod 600) and are never printed.
set -euo pipefail
SECRETS="$HOME/secrets"
REPO="$HOME/securepipe-demo"

docker ps --format '{{.Names}}' | grep -qx vault || { echo "ERROR: vault container not running (run onprem/up.sh first)" >&2; exit 1; }

# 1. initialize once (1 share / threshold 1)
if [ ! -s "$SECRETS/vault-root-token" ]; then
    INIT_JSON="$(mktemp)"
    docker exec -e VAULT_ADDR=http://127.0.0.1:8200 vault vault operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT_JSON"
    python3 - "$INIT_JSON" "$SECRETS" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
s = sys.argv[2]
open(s + "/vault-unseal-key", "w").write(d["unseal_keys_b64"][0] + "\n")
open(s + "/vault-root-token", "w").write(d["root_token"] + "\n")
PYEOF
    rm -f "$INIT_JSON"
    chmod 600 "$SECRETS/vault-unseal-key" "$SECRETS/vault-root-token"
    echo "vault initialized; unseal key + root token stored in ~/secrets (not printed)"
else
    echo "vault already initialized (~/secrets/vault-root-token present)"
fi

# 2. unseal via the committed helper (reads ~/secrets, never prints the key)
bash "$REPO/onprem/vault-unseal.sh"

# 3. transit engine + cosign key + policy (idempotent)
run_vault() { docker exec -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" vault vault "$@"; }
run_vault secrets list | grep -q transit || run_vault secrets enable transit
run_vault read transit/keys/cosign >/dev/null 2>&1 || run_vault write -f transit/keys/cosign type=ecdsa-p256
run_vault policy write cosign /vault/policies/cosign.hcl

# 4. verify (public metadata only)
echo "=== cosign key type (expect ecdsa-p256) ==="
run_vault read -field=type transit/keys/cosign
echo "=== cosign policy ==="
run_vault policy read cosign | head -6
echo "=== vault status ==="
docker exec -e VAULT_ADDR=http://127.0.0.1:8200 vault vault status | grep -e Sealed -e Storage -e "Version"
echo TASK4-SETUP-DONE
