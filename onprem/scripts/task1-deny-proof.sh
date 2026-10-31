#!/usr/bin/env bash
# Task 1 part B: the same vault-jwt-proof job on a TEMP branch must be DENIED
# by the role bound_claims (ref=main). Polls by the temp-branch HEAD SHA to
# avoid catching an older pipeline. Deletes the branch afterwards.
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo
BR=agent/jwt-deny-test
REF_ENC=agent%2Fjwt-deny-test
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

cd "$HOME/securepipe-demo"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 1; }

echo "--- 1. push temp branch $BR ---"
git branch -D "$BR" >/dev/null 2>&1 || true
git checkout -q -b "$BR"
git commit -q --allow-empty -m "agent deny test (throwaway)"
SHA="$(git rev-parse HEAD)"
git checkout -q onprem/shift
git branch -D "$BR" >/dev/null
AUTH="$(printf 'root:%s' "$(cat "$PAT_FILE")" | base64 | tr -d '\n')"
git -c http.https://gitlab.lab.local/.extraheader="Authorization: Basic $AUTH" push -q gitlab "$SHA":refs/heads/$BR
echo "pushed $BR (sha $SHA)"

echo "--- 2. wait for the temp-branch pipeline (by SHA) ---"
ST=none PID=0 i=0
while :; do
    i=$((i+1)); [ $i -gt 200 ] && { echo "TIMEOUT ($ST)" >&2; exit 1; }
    RESP="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines?sha=$SHA&per_page=1")"
    ST="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["status"] if d else "none")')"
    PID="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["id"] if d else 0)')"
    case "$ST" in
        none|created|pending|running|preparing) sleep 6 ;;
        *) break ;;
    esac
done
echo "temp-branch pipeline $PID status: $ST"
[ "$ST" = failed ] || { echo "ERROR: temp branch was NOT denied (status=$ST)" >&2; exit 1; }

echo "--- 3. denial evidence from the trace ---"
JID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; print(max(j["id"] for j in json.load(sys.stdin)))')"
TRACE="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID/trace")"
echo "$TRACE" | grep -m1 'VAULT-LOGIN-FAILED'
echo "$TRACE" | grep -m1 -o 'invalid IAM symbol or unrecognized role\|claim .ref. does not match\|permission denied' || echo "(denial message: see trace)"

echo "--- 4. cleanup ---"
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$REF_ENC")"
[ "$code" = 204 ] && echo "temp branch deleted" || echo "WARN: delete returned $code"

echo "TEMP-BRANCH-DENY-PROOF-PASSED"
