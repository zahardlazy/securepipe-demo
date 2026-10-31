#!/usr/bin/env bash
# onprem/up.sh - ensure the lab network, start all compose services, wait for health.
# Manages: onprem/compose/compose.yaml (edge, gitlab, vault) and
# ~/harbor/docker-compose.yml (harbor, if installed).
set -euo pipefail
cd "$(dirname "$0")"

docker network inspect lab >/dev/null 2>&1 || docker network create lab

docker compose -f compose/compose.yaml up -d

# edge is quick; gitlab first boot can take several minutes; vault passes health even when sealed
SERVICES="edge gitlab vault gitlab-runner"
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

# harbor (installed at ~/harbor by onprem/scripts/task3-harbor-setup.sh)
HARBOR_COMPOSE="$HOME/harbor/docker-compose.yml"
if [ -f "$HARBOR_COMPOSE" ]; then
    docker compose -f "$HARBOR_COMPOSE" up -d
    PROXY="$(docker ps --format '{{.Names}}' | grep -E '(^|-)(nginx|proxy)' | head -1)"
    if [ -n "$PROXY" ]; then
        docker inspect "$PROXY" --format '{{json .NetworkSettings.Networks}}' | grep -q '"lab"' || docker network connect --alias harbor lab "$PROXY"
    fi
    printf 'waiting for harbor: '
    i=0
    until curl -sf --cacert "$HOME/lab-certs/lab-rootCA.pem" https://harbor.lab.local/api/v2.0/health >/dev/null 2>&1; do
        i=$((i+1)); [ $i -gt 90 ] && { echo TIMEOUT >&2; exit 1; }
        sleep 5
    done
    echo healthy
fi
echo "lab stack is up and healthy"
