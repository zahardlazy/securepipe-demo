#!/usr/bin/env bash
# Task 3 init: create project securepipe + CI robot account.
# Robot secret is stored ONLY in ~/secrets (chmod 600) and never printed.
set -euo pipefail
SECRETS="$HOME/secrets"
CERT="$HOME/lab-certs/lab-rootCA.pem"
BASE="https://harbor.lab.local"
ADMIN_PASS="$(cat "$SECRETS/harbor-admin-password")"

# 1. project securepipe (201 created / 409 already exists)
code="$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CERT" -u "admin:$ADMIN_PASS" -X POST "$BASE/api/v2.0/projects" -H 'Content-Type: application/json' -d '{"project_name":"securepipe","metadata":{"public":"false"}}')"
case "$code" in
    201|409) echo "project securepipe: created or already present (HTTP $code)" ;;
    *) echo "ERROR creating project: HTTP $code" >&2; exit 1 ;;
esac

# 2. robot account ci (push+pull on securepipe)
RESP="$(mktemp)"
code="$(curl -s -o "$RESP" -w '%{http_code}' --cacert "$CERT" -u "admin:$ADMIN_PASS" -X POST "$BASE/api/v2.0/robots" -H 'Content-Type: application/json' -d '{"name":"ci","description":"CI push/pull robot for securepipe","duration":-1,"disable":false,"level":"project","permissions":[{"kind":"project","namespace":"securepipe","access":[{"action":"pull","resource":"repository"},{"action":"push","resource":"repository"}]}]}')"
if [ "$code" = 201 ]; then
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); open(sys.argv[2],"w").write(d["secret"])' "$RESP" "$SECRETS/harbor-robot-securepipe-ci.secret"
    chmod 600 "$SECRETS/harbor-robot-securepipe-ci.secret"
    echo "robot robot\$securepipe+ci created; secret stored in ~/secrets (not printed)"
elif [ "$code" = 409 ]; then
    echo "robot already exists; if the secret file is missing, delete the robot in the Harbor UI and rerun"
else
    echo "ERROR creating robot: HTTP $code" >&2; cat "$RESP" >&2; rm -f "$RESP"; exit 1
fi
rm -f "$RESP"
# Enforce immutable tags; CI uses short-sha + job-id so retries never overwrite.
bash "$(cd "$(dirname "$0")" && pwd)/harbor-policy.sh"
echo TASK3-INIT-DONE
