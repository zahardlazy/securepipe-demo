#!/usr/bin/env bash
# Recover Vault control after every root token is lost or revoked.
#
# SonarQube/Vault bootstrap scripts and onprem/tests/test_sonarqube.sh read
# ~/secrets/vault-root-token. Since Vault 2.x, sys/generate-root is an
# AUTHENTICATED endpoint unless the server is started with
#   enable_unauthenticated_access = ["generate-root"]
# so this script toggles that key for the duration of the recovery only, then
# restores config.hcl byte-for-byte (trap, including on failure paths).
#
# Prerequisites: the Shamir unseal key (also the recovery key) at
# ~/secrets/vault-unseal-key and a file-seal Vault container named "vault".
# No secret value is ever printed.
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CFG="$REPO/onprem/vault/config.hcl"
SECRETS="$HOME/secrets"
KEY_FILE="$SECRETS/vault-unseal-key"
OUT_FILE="$SECRETS/vault-root-token"
MARKER='enable_unauthenticated_access = ["generate-root"]'

[ -r "$KEY_FILE" ] || { echo "ERROR: missing $KEY_FILE" >&2; exit 1; }
[ -r "$CFG" ] || { echo "ERROR: missing $CFG" >&2; exit 1; }
KEY="$(<"$KEY_FILE")"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$CFG" "$WORK/config.hcl.orig"
restore_config() {
    if cmp -s "$WORK/config.hcl.orig" "$CFG"; then return 0; fi
    cp "$WORK/config.hcl.orig" "$CFG"
    echo "restored $CFG"
}
trap 'restore_config; rm -rf "$WORK"' EXIT

addr() { printf 'http://%s:8200' "$(docker inspect vault --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')"; }
V="$(addr)"
is_sealed() { curl -fsS "$V/v1/sys/seal-status" | jq -r '.sealed'; }
unseal() {
    printf '{"key":"%s"}' "$KEY" > "$WORK/unseal.json"
    curl -fsS -o /dev/null -X PUT --data @"$WORK/unseal.json" "$V/v1/sys/unseal"
}
wait_api() {
    for _ in $(seq 1 60); do
        curl -fsS -o /dev/null "$V/v1/sys/seal-status" 2>/dev/null && return 0
        sleep 1
    done
    echo "ERROR: Vault API did not answer on $V" >&2; return 1
}

# Nothing to do while the stored token still has root.
if [ -r "$OUT_FILE" ]; then
    code="$(curl -sS -o /dev/null -w '%{http_code}' -H "X-Vault-Token: $(<"$OUT_FILE")" "$V/v1/auth/token/lookup-self" || echo 000)"
    if [ "$code" = "200" ]; then
        echo "$OUT_FILE is still valid (HTTP 200); nothing to recover"
        exit 0
    fi
    echo "stored root token is dead (HTTP $code) - generating a new one"
fi

if ! grep -q "$MARKER" "$CFG"; then
    printf '\n%s\n' "$MARKER" >> "$CFG"
fi
docker restart vault >/dev/null
wait_api
[ "$(is_sealed)" = true ] || echo "note: Vault was already unsealed"
unseal
for _ in $(seq 1 30); do [ "$(is_sealed)" = false ] && break; sleep 1; done
[ "$(is_sealed)" = false ] || { echo "ERROR: Vault did not unseal" >&2; exit 1; }

# Vault rejects a new attempt while one is pending; a stale attempt is safe to drop.
curl -fsS -o /dev/null -X DELETE "$V/v1/sys/generate-root/attempt" 2>/dev/null || true

# The OTP must be exactly token length + prefix length = 24 + 4 characters.
OTP="$(python3 -c 'import secrets;A="0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";print("".join(secrets.choice(A) for _ in range(28)))')"
printf '%s' "$OTP" > "$WORK/otp"
printf '{"otp":"%s"}' "$OTP" > "$WORK/attempt.json"
curl -fsS -o "$WORK/attempt.out" -X POST --data @"$WORK/attempt.json" "$V/v1/sys/generate-root/attempt"
NONCE="$(jq -er '.data.nonce // .nonce' "$WORK/attempt.out")"

printf '{"key":"%s","nonce":"%s"}' "$KEY" "$NONCE" > "$WORK/update.json"
curl -fsS -o "$WORK/update.out" -X POST --data @"$WORK/update.json" "$V/v1/sys/generate-root/update"

python3 - "$WORK/update.out" "$WORK/otp" "$OUT_FILE" <<'PY'
import base64, json, os, sys, tempfile
resp = json.load(open(sys.argv[1]))
data = resp.get("data") or resp
otp = open(sys.argv[2]).read().strip().encode()
for field in ("encoded_token", "encoded_root_token", "encrypted_key"):
    value = data.get(field)
    if not value:
        continue
    token = bytes(a ^ b for a, b in zip(otp, base64.b64decode(value + "=" * (-len(value) % 4)))).decode()
    if not token.startswith("hvs."):
        sys.exit(f"FAIL: decoded {field} is not an hvs. token")
    path = sys.argv[3]
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as fh:
        fh.write(token)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    print(f"new root token written to {path} (from {field}, {len(token)} chars, value not printed)")
    break
else:
    sys.exit("FAIL: no encoded root token in the generate-root/update response")
PY

# Restart with the original config so the unauthenticated endpoints close again.
restore_config
docker restart vault >/dev/null
wait_api
unseal
for _ in $(seq 1 30); do [ "$(is_sealed)" = false ] && break; sleep 1; done
[ "$(is_sealed)" = false ] || { echo "ERROR: Vault did not unseal after recovery" >&2; exit 1; }

TOKEN="$(<"$OUT_FILE")"
curl -fsS -H "X-Vault-Token: $TOKEN" "$V/v1/auth/token/lookup-self" \
    | jq -e '.data.policies | index("root")' >/dev/null \
    || { echo "ERROR: recovered token lacks the root policy" >&2; exit 1; }
pass() { echo "PASS: $*"; }
pass "recovered token has the root policy"
curl -fsS --cacert "$HOME/lab-certs/lab-rootCA.pem" --resolve vault.lab.local:443:127.0.0.1 \
    -X LIST -H "X-Vault-Token: $TOKEN" https://vault.lab.local/v1/kv/metadata/ci \
    | jq -e '.data.keys | length > 0' >/dev/null || { echo "ERROR: kv/ci is not readable through edge TLS" >&2; exit 1; }
pass "kv/ci reads through edge TLS"
grep -q "$MARKER" "$CFG" && { echo "ERROR: unauthenticated access still enabled in $CFG" >&2; exit 1; }
pass "config.hcl no longer enables unauthenticated generate-root"
echo "VAULT-ROOT-RECOVERED"
