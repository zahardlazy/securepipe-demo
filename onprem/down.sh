#!/usr/bin/env bash
# onprem/down.sh - stop all compose services and the k3d cluster (volumes and data are kept).
set -euo pipefail
cd "$(dirname "$0")"
[ ! -f "$HOME/.securepipe-console/env" ] || bash console/start.sh stop
[ ! -d "$HOME/.securepipe-monitoring" ] || bash monitoring/monitoring.sh down
docker compose --env-file .env -f compose/compose.yaml down
if [ -f sonarqube/.env ] && [ -f sonarqube/compose.yaml ]; then
    docker compose --project-directory "$PWD/sonarqube" --env-file sonarqube/.env -f sonarqube/compose.yaml down
fi
if [ -f "$HOME/harbor/docker-compose.yml" ]; then
    docker compose -f "$HOME/harbor/docker-compose.yml" down
fi
# stop the k3d cluster containers if they exist (cluster data is kept)
AGENTS=$(docker ps -a --format '{{.Names}}' | grep '^k3d-securepipe-agent-' || true)
if docker ps -a --format '{{.Names}}' | grep -q '^k3d-securepipe-server-0$'; then
    [ -z "$AGENTS" ] || docker stop $AGENTS >/dev/null
    docker stop k3d-securepipe-serverlb k3d-securepipe-server-0 >/dev/null
    echo "k3d cluster securepipe stopped"
fi
echo "lab stack stopped (volumes kept)"
