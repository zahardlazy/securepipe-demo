#!/usr/bin/env bash
# Debug helper: print job list + trace tail for a pipeline id (arg 1).
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo
PID="${1:?pipeline id required}"
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

echo "=== jobs of pipeline $PID ==="
api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" \
  | python3 -c 'import json,sys; [print(j["id"], j["status"], j["stage"], j["name"]) for j in json.load(sys.stdin)]'
JID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')"

echo "=== trace of job $JID (tail 30) ==="
api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID/trace" | tail -n 30
