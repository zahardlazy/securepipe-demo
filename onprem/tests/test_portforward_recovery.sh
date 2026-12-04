#!/usr/bin/env bash
set -euo pipefail
PORT=18080
URL="http://127.0.0.1:$PORT/"
# No ^ anchor: the supervisor starts kubectl through PATH, so the command line
# records the resolved path (/home/.../.local/bin/kubectl), not a bare "kubectl".
# A rollout leaves kubectl bound to the old pod; it exits on the next request and
# the supervisor restarts it a second later, so give the process time to appear.
PID=""
for _ in $(seq 1 15); do
    PID=$(pgrep -f 'kubectl -n securepipe-app port-forward --address 127.0.0.1 svc/securepipe-app 18080:80$' | head -1 || true)
    [ -n "$PID" ] && break
    curl -s -o /dev/null -m 3 "$URL" || true
    sleep 1
done
if [ -z "$PID" ]; then
    echo "FAIL: no app port-forward process to supervise"
    exit 1
fi
kill "$PID"
end=$((SECONDS + 30))
while :; do
    code=$(curl -sS -o /dev/null -w '%{http_code}' -m 3 "$URL" </dev/null || true)
    if [ "$code" = "200" ]; then
        echo "PASS: app port-forward recovered after child process exit"
        exit 0
    fi
    [ "$SECONDS" -lt "$end" ] || {
        echo "FAIL: app port-forward did not recover within 30s"
        exit 1
    }
    sleep 1
done
