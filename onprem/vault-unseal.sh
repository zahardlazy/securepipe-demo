#!/usr/bin/env bash
# onprem/vault-unseal.sh - unseal Vault using the key stored in ~/secrets.
# The key is read from the file by python3 and sent to the API via stdin
# (curl -d @-): it is never printed and never appears on a command line.
# (The vault CLI refuses piped unseal keys on non-tty stdin, hence the API.)
set -euo pipefail
KEYFILE="$HOME/secrets/vault-unseal-key"
CERT="$HOME/lab-certs/lab-rootCA.pem"
[ -r "$KEYFILE" ] || { echo "ERROR: $KEYFILE missing or unreadable" >&2; exit 1; }
[ -r "$CERT" ] || { echo "ERROR: $CERT missing" >&2; exit 1; }

echo "unsealing vault via API (key from $KEYFILE, never printed)..."
python3 -c 'import json,sys; sys.stdout.write(json.dumps({"key": open(sys.argv[1]).read().strip()}))' "$KEYFILE" \
  | curl -sS --cacert "$CERT" -X PUT -d @- https://vault.lab.local/v1/sys/unseal
echo
echo "vault health:"
curl -sS --cacert "$CERT" https://vault.lab.local/v1/sys/health \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); print("sealed:", d.get("sealed"), "- version:", d.get("version"))'
