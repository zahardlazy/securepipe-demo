#!/usr/bin/env bash
# onprem/down.sh - stop all compose services and the k3d cluster (volumes and data are kept).
set -euo pipefail
cd "$(dirname "$0")"
docker compose --env-file .env -f compose/compose.yaml down
if [ -f "$HOME/harbor/docker-compose.yml" ]; then
    docker compose -f "$HOME/harbor/docker-compose.yml" down
fi
# stop the k3d cluster containers if they exist (cluster data is kept)
if docker ps -a --format '{{.Names}}' | grep -q '^k3d-securepipe-server-0$'; then
    docker stop k3d-securepipe-serverlb k3d-securepipe-server-0 >/dev/null
    echo "k3d cluster securepipe stopped"
fi
echo "lab stack stopped (volumes kept)"
