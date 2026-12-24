#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
# only this machine's nodes: machine 2 (sp-node-*) may be switched off
nodes=$(kubectl get nodes --no-headers | grep '^k3d-')
count=$(wc -l <<<"$nodes")
echo "node count: $count"
[ "$count" -ge 4 ] || { echo "FAIL: expected 1 control-plane + 3 workers"; exit 1; }
not_ready=$(awk '$2 != "Ready" {print $1}' <<<"$nodes")
[ -z "$not_ready" ] || { echo "FAIL: nodes not Ready: $not_ready"; exit 1; }
echo "PASS: cluster has at least four Ready nodes"
