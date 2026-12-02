#!/usr/bin/env bash
set -euo pipefail
BASE="https://harbor.lab.local"
CA="$HOME/lab-certs/lab-rootCA.pem"
ADMIN_PASS=$(cat "$HOME/secrets/harbor-admin-password")
PROJECT="securepipe"
URL="$BASE/api/v2.0/projects/$PROJECT/immutabletagrules"
PATTERN='????????-*'

rules=$(curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" "$URL?page_size=100")
rule_id=$(printf '%s' "$rules" | python3 -c '
import json,sys
rules=json.load(sys.stdin)
for r in rules:
    if r.get("action")=="immutable":
        print(r.get("id",""))
        break
')
payload=$(python3 -c 'import json,sys; rule={"priority":0,"disabled":False,"action":"immutable","template":"immutable_template","scope_selectors":{"repository":[{"kind":"doublestar","decoration":"repoMatches","pattern":"**"}]},"tag_selectors":[{"kind":"doublestar","decoration":"matches","pattern":sys.argv[1]}]}; rule["id"]=int(sys.argv[2]) if sys.argv[2] else None; print(json.dumps(rule))' "$PATTERN" "${rule_id:-}")
if [ -n "$rule_id" ]; then
    code=$(curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" -o /tmp/harbor-immutable-rule.json \
        -w '%{http_code}' -X PUT "$URL/$rule_id" -H 'Content-Type: application/json' -d "$payload")
    action=updated
else
    code=$(curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" -o /tmp/harbor-immutable-rule.json \
        -w '%{http_code}' -X POST "$URL" -H 'Content-Type: application/json' -d "$payload")
    action=created
fi
case "$code" in
    200|201) echo "Harbor CI-tag immutable rule $action" ;;
    *) echo "ERROR: immutable rule $action HTTP $code" >&2; cat /tmp/harbor-immutable-rule.json >&2; rm -f /tmp/harbor-immutable-rule.json; exit 1 ;;
esac
rm -f /tmp/harbor-immutable-rule.json
