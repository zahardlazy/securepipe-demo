#!/usr/bin/env bash
# onprem/down.sh - stop all compose services (volumes and data are kept).
set -euo pipefail
cd "$(dirname "$0")"
docker compose -f compose/compose.yaml down
echo "lab stack stopped (volumes kept)"
