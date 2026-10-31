#!/usr/bin/env bash
# onprem/up.sh - ensure the lab network, start all compose services, wait for health.
set -euo pipefail
cd "$(dirname "$0")"

docker network inspect lab >/dev/null 2>&1 || docker network create lab

docker compose -f compose/compose.yaml up -d

# edge is quick; gitlab first boot can take several minutes
SERVICES="edge gitlab"
for s in $SERVICES; do
    printf 'waiting for %s: ' "$s"
    i=0
    while :; do
        st="$(docker inspect --format '{{.State.Health.Status}}' "$s" 2>/dev/null || echo starting)"
        [ "$st" = healthy ] && break
        i=$((i+1))
        if [ "$i" -gt 150 ]; then echo "TIMEOUT waiting for $s (state=$st)" >&2; exit 1; fi
        sleep 4
    done
    echo healthy
done
echo "lab stack is up and healthy"
