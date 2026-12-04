#!/usr/bin/env bash
# Poll the newest main pipeline by SHA until it finishes, then print job verdicts.
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo
SHA="$(git -C "$HOME/securepipe-demo" rev-parse HEAD)"
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$SECRETS/gitlab-pat")" | curl -sS -K - --cacert "$CA" "$@"; }
echo "waiting for pipeline of sha $SHA"
ST=none PID=0 i=0
while :; do
    i=$((i+1)); [ $i -gt 240 ] && { echo "TIMEOUT ($ST)"; exit 1; }
    RESP="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines?sha=$SHA&per_page=1")"
    ST="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["status"] if d else "none")')"
    PID="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["id"] if d else 0)')"
    case "$ST" in
        none|created|pending|running|preparing) sleep 8 ;;
        *) break ;;
    esac
done
echo "pipeline $PID status: $ST"
api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; [print("job:", j["name"], "->", j["status"]) for j in json.load(sys.stdin)]'
[ "$ST" = success ] || exit 1
