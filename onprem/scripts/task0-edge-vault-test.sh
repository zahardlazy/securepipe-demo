#!/usr/bin/env bash
# Task 0 housekeeping: vault route body limit 16m; routes healthy; 80 -> 301.
set -euo pipefail
CERT="$HOME/lab-certs/lab-rootCA.pem"
V=https://vault.lab.local

echo "--- 1. gitlab route ---"
C=$(curl -sS --cacert "$CERT" -o /dev/null -w '%{http_code}' https://gitlab.lab.local/)
echo "gitlab: $C (real GitLab redirects / to sign-in: 30x expected)"
case "$C" in 2*|3*) :;; *) echo "FAIL: unexpected gitlab code $C"; exit 1;; esac

echo "--- 2. harbor route ---"
C=$(curl -sS --cacert "$CERT" -o /dev/null -w '%{http_code}' https://harbor.lab.local/api/v2.0/ping)
echo "harbor ping: $C"; [ "$C" = 200 ]

echo "--- 3. vault health ---"
C=$(curl -sS --cacert "$CERT" -o /dev/null -w '%{http_code}' "$V/v1/sys/health")
echo "vault: $C"; [ "$C" = 200 ]

echo "--- 4. 8MiB POST to vault route (must NOT be 413) ---"
head -c 8388608 /dev/urandom > /tmp/p8m
C=$(curl -sS --cacert "$CERT" -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @/tmp/p8m "$V/v1/transit/sign/cosign" || true)
echo "8MiB POST: $C (expect 4xx from Vault, NOT 413)"; [ "$C" != 413 ]

echo "--- 5. 17MiB POST to vault route (expect 413) ---"
head -c 17825792 /dev/urandom > /tmp/p17m
C=$(curl -sS --cacert "$CERT" -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @/tmp/p17m "$V/v1/transit/sign/cosign" || true)
echo "17MiB POST: $C (expect 413)"; [ "$C" = 413 ]
rm -f /tmp/p8m /tmp/p17m

echo "--- 6. port 80 redirect ---"
R=$(curl -sI http://vault.lab.local/ | tr -d '\r')
printf '%s\n' "$R"
printf '%s\n' "$R" | grep -i '^HTTP/1.1 301'
printf '%s\n' "$R" | grep -i '^Location: https://vault.lab.local/'

echo "TASK0-EDGE-VAULT-TEST-PASSED"
