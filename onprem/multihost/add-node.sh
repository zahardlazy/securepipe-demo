#!/usr/bin/env bash
# onprem/multihost/add-node.sh - add a second machine to the lab with one command.
#
# Run on the server machine as the lab user (root parts go through wsl.exe -u root).
#
#   add-node.sh ssh root@192.168.1.23            a real second machine
#   add-node.sh docker sp-m2sim 172.30.0.2       a rehearsal container
#
# Steps: build a bundle (join token, lab CA, registry config) -> copy it and
# node.sh to the node -> exchange WireGuard keys -> node joins VLAN 200 and the
# cluster -> wait for the node to be Ready. Secrets travel inside the SSH or
# docker channel and are never printed.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KUBECTL=${KUBECTL:-$HOME/.local/bin/kubectl}
NODE_NAME=${NODE_NAME:-sp-node-m2}
REMOTE_DIR=/root/securepipe-node
mode=${1:?ssh|docker} target=${2:?target}
start=$(date +%s)

log() { printf '[add-node %3ss] %s\n' "$(( $(date +%s) - start ))" "$*"; }
asroot() { wsl.exe -d Ubuntu-24.04 -u root -- "$@" </dev/null | tr -d '\r'; }

case "$mode" in
    ssh)
        endpoint=${3:-${target#*@}}
        SSH=(ssh -i "$HOME/.ssh/securepipe_node2" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "$target")
        remote() { "${SSH[@]}" "$@"; }
        push() { tar -C "$1" -cf - . | "${SSH[@]}" "rm -rf $REMOTE_DIR && mkdir -m 700 $REMOTE_DIR && tar -C $REMOTE_DIR -xf -"; }
        ;;
    docker)
        endpoint=${3:?container address}
        remote() { docker exec -i "$target" "$@"; }
        push() { remote sh -c "rm -rf $REMOTE_DIR && mkdir -m 700 $REMOTE_DIR"; tar -C "$1" -cf - . | docker exec -i "$target" tar -C "$REMOTE_DIR" -xf -; }
        ;;
    *) echo "usage: $0 ssh USER@HOST [ENDPOINT] | docker CONTAINER ADDRESS" >&2; exit 2 ;;
esac

remote true || { echo "cannot reach $target" >&2; exit 1; }
log "connected to $target (endpoint $endpoint)"

bundle=$(mktemp -d); trap 'rm -rf "$bundle"' EXIT
docker exec k3d-securepipe-server-0 cat /var/lib/rancher/k3s/server/node-token > "$bundle/token"
cp "$HOME/lab-certs/lab-rootCA.pem" "$bundle/lab-rootCA.pem"
cp "$HOME/secrets/registries.yaml" "$bundle/registries.yaml"
cp "$HERE/node.sh" "$bundle/node.sh"
chmod 600 "$bundle"/*
push "$bundle"
log "bundle copied (node.sh, join token, lab CA, registry config)"

node_pub=$(remote bash "$REMOTE_DIR/node.sh" pubkey | tail -1)
server_pub=$(asroot bash "$HERE/link-server.sh" pubkey | tail -1)
[ ${#node_pub} = 44 ] && [ ${#server_pub} = 44 ] || { echo "key exchange failed" >&2; exit 1; }
log "WireGuard keys exchanged"

remote env NODE_NAME="$NODE_NAME" bash "$REMOTE_DIR/node.sh" up "$server_pub" "$REMOTE_DIR" > "$bundle/node.log" 2>&1 &
node_job=$!
asroot bash "$HERE/link-server.sh" up "$endpoint" "$node_pub"
if ! wait "$node_job"; then cat "$bundle/node.log" >&2; exit 1; fi
sed 's/^/    /' "$bundle/node.log"
remote sh -c "rm -f $REMOTE_DIR/token $REMOTE_DIR/registries.yaml"

log "waiting for $NODE_NAME to be Ready"
for _ in $(seq 1 60); do
    [ "$("$KUBECTL" get node "$NODE_NAME" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ] && break
    sleep 5
done
"$KUBECTL" get node "$NODE_NAME" -o wide
[ "$("$KUBECTL" get node "$NODE_NAME" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True ] || { echo "node not Ready" >&2; exit 1; }
log "zone isolation from the node (pfSense):"
remote bash "$REMOTE_DIR/node.sh" check
log "DONE: $NODE_NAME joined VLAN 200 and the cluster"
