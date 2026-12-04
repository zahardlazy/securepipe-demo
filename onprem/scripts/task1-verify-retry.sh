#!/usr/bin/env bash
# Task 1 verify: RETRY pipeline 2 via API (the fresh push reused the same commit
# SHA, so GitLab did not create a new pipeline; retry runs a NEW job on the
# runner's corrected config), poll to completion, then check the LATEST job's
# trace for HARBOR_HEALTH=200 with the mounted CA (no -k).
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo
PID=2

api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

echo "--- retry pipeline $PID ---"
code="$(api -o /dev/null -w '%{http_code}' -X POST "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/retry")"
[ "$code" = 201 ] && echo "retry accepted" || { echo "ERROR: retry returned $code" >&2; exit 1; }

echo "--- wait for pipeline ---"
ST=none
i=0
while :; do
    i=$((i+1)); [ $i -gt 150 ] && { echo "TIMEOUT (last=$ST)" >&2; exit 1; }
    ST="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID" | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])')"
    case "$ST" in created|pending|running|preparing|waiting_for_resource) sleep 6 ;; *) break ;; esac
done
echo "pipeline $PID final status: $ST"
[ "$ST" = success ] || { echo "ERROR: pipeline status = $ST" >&2; exit 1; }

echo "--- latest job trace evidence ---"
JID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; print(max(j["id"] for j in json.load(sys.stdin)))')"
echo "latest job id: $JID"
TRACE="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID/trace")"
echo "$TRACE" | grep -m1 'hello from the lab runner'
echo "$TRACE" | grep -m1 'HARBOR_HEALTH='
echo "$TRACE" | grep -m1 'healthy'
echo "$TRACE" | grep -q 'HARBOR_HEALTH=200' || { echo "ERROR: harbor health != 200 in trace" >&2; exit 1; }

echo "--- cleanup: delete throwaway remote branch ---"
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/agent%2Fsmoke-test-v2")"
[ "$code" = 204 ] && echo "remote branch deleted" || echo "WARN: branch delete returned $code"

echo "TASK1-SMOKE-TEST-PASSED"
