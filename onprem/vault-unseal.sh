#!/usr/bin/env bash
# onprem/vault-unseal.sh - unseal Vault using the key stored in ~/secrets.
# The key is passed via stdin only; it is never printed and never on a command line.
set -euo pipefail
KEYFILE="$HOME/secrets/vault-unseal-key"
[ -r "$KEYFILE" ] || { echo "ERROR: $KEYFILE missing or unreadable" >&2; exit 1; }

cat "$KEYFILE" | docker exec -i -e VAULT_ADDR=http://127.0.0.1:8200 vault vault operator unseal >/dev/null

echo "vault unsealed; status:"
docker exec -e VAULT_ADDR=http://127.0.0.1:8200 vault vault status
