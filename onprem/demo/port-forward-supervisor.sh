#!/usr/bin/env bash
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
NAME="$1"
NS="$2"
SVC="$3"
LOCAL_PORT="$4"
SERVICE_PORT="$5"
LOG="$6"
CHILD=""
cleanup() {
    if [ -n "$CHILD" ]; then
        kill "$CHILD" 2>/dev/null || true
    fi
    exit 0
}
trap cleanup TERM INT
while true; do
    kubectl -n "$NS" port-forward --address 127.0.0.1 "svc/$SVC" "${LOCAL_PORT}:${SERVICE_PORT}" &
    CHILD=$!
    wait "$CHILD" || true
    CHILD=""
    echo "[$(date -Is)] $NAME port-forward exited; restarting" >> "$LOG"
    sleep 1
done
