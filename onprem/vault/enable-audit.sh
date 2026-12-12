#!/usr/bin/env bash
# Turn on the Vault audit log (idempotent). Every Vault request and answer is written
# as one JSON line to /vault/logs/audit.log, the log volume of the Vault image. Never put it
# under /vault/data: /vault/data/audit is Vault's own storage. Secret values are HMAC-hashed by
# Vault; the operations console reads only the signing, login and refused lines (page Audit).
# The root token is read from ~/secrets and passed on stdin, never printed.
set -euo pipefail
FILE=/vault/logs/audit.log
vt() { docker exec -i vault sh -c 'read -r VAULT_TOKEN; export VAULT_TOKEN VAULT_ADDR=http://127.0.0.1:8200; '"$1" < "$HOME/secrets/vault-root-token"; }
if vt 'vault audit list -format=json' | python3 -c 'import json,sys; sys.exit(0 if "file/" in json.load(sys.stdin) else 1)'; then
    echo "audit device file/ already on"
else
    vt "vault audit enable -description='every Vault request (values HMAC-hashed); read by the console Audit page' file file_path=$FILE"
fi
vt 'vault audit list -detailed'
