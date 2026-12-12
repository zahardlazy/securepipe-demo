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
# After a cold boot Docker starts all agents at once and may hand them each
# other's old IPs. k3s then exits with "failed to find interface with specified
# node ip" and, restarting together, they can keep swapping. If any agent is not
# stable, stop them all and bring them up one at a time.
started_at() { docker inspect --format '{{.State.Running}} {{.State.StartedAt}}' "$@"; }
wait_stable() { # name...: succeed once nothing restarted for 75s (Docker backoff <= 60s)
    local before
    before="$(started_at "$@")"
    sleep 75
    [ "$before" = "$(started_at "$@")" ] && ! grep -q '^false' <<<"$before"
}
AGENTS=(k3d-securepipe-agent-1-0 k3d-securepipe-agent-2-0 k3d-securepipe-agent-3-0)
if ! wait_stable "${AGENTS[@]}"; then
    echo "k3s agents are restarting - starting them one at a time"
    docker stop "${AGENTS[@]}" >/dev/null
    for container in "${AGENTS[@]}"; do
        docker start "$container" >/dev/null
        tries=0
        until wait_stable "$container"; do
            tries=$((tries+1))
            [ "$tries" -lt 6 ] || { echo "TIMEOUT: $container keeps restarting" >&2; exit 1; }
        done
        echo "$container stable"
    done
fi
# only this machine's nodes: machine 2 (sp-node-*) may be switched off
# shellcheck disable=SC2046
kubectl wait --for=condition=Ready $(kubectl get node -o name | grep '^node/k3d-') --timeout=180s
kubectl get nodes -o wide
