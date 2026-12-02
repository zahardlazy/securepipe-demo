#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
count=$(kubectl get nodes --no-headers | wc -l)
echo "node count: $count"
[ "$count" -ge 4 ] || { echo "FAIL: expected 1 control-plane + 3 workers"; exit 1; }
not_ready=$(kubectl get nodes --no-headers | awk '$2 != "Ready" {print $1}')
[ -z "$not_ready" ] || { echo "FAIL: nodes not Ready: $not_ready"; exit 1; }
echo "PASS: cluster has at least four Ready nodes"
