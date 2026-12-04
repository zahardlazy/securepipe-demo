#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
SA="system:serviceaccount:headlamp:headlamp-sa"
for verb in get list; do
    answer=$(kubectl auth can-i "$verb" secrets -A --as="$SA" || true)
    if [ "$answer" != "no" ]; then
        echo "FAIL: Headlamp can $verb secrets cluster-wide"
        exit 1
    fi
done
pod_access=$(kubectl auth can-i get pods -A --as="$SA" || true)
[ "$pod_access" = "yes" ] || {
    echo "FAIL: Headlamp lost required pod read access"
    exit 1
}
echo "PASS: Headlamp reads pods but cannot read secrets"
