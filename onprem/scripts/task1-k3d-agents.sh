#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
CLUSTER="securepipe"
NETWORK="lab"
MEMORY="1g"
for name in securepipe-agent-1 securepipe-agent-2 securepipe-agent-3; do
    container="k3d-${name}-0"
    if docker ps -a --format '{{.Names}}' | grep -qx "$container"; then
        echo "node $container already exists"
        docker start "$container" >/dev/null
        continue
    fi
    echo "creating $container"
    k3d node create "$name" --cluster "$CLUSTER" --role agent --network "$NETWORK" --memory "$MEMORY" --wait
done
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl get nodes -o wide
