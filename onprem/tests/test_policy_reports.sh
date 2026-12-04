#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
NS="securepipe-app"
DEPLOY="securepipe-app"
POD=$(kubectl -n "$NS" get pod -l app=securepipe-app -o jsonpath='{.items[0].metadata.name}')
WAIT_SECONDS="${WAIT_SECONDS:-90}"
end=$((SECONDS + WAIT_SECONDS))
while :; do
    if kubectl -n "$NS" get policyreport -o json | python3 -c '
import json, sys
targets = set(sys.argv[1:])
reports = json.load(sys.stdin)["items"]
by_name = {r.get("scope", {}).get("name"): r for r in reports}
missing = [name for name in targets if name not in by_name]
if missing:
    print("missing reports:", ", ".join(sorted(missing)))
    sys.exit(1)
bad = []
for name in targets:
    for result in by_name[name].get("results", []):
        if result.get("result") in ("fail", "error"):
            bad.append((name, result.get("policy"), result.get("result")))
if bad:
    print("failing policy results:", bad)
    sys.exit(1)
' "$DEPLOY" "$POD"; then
        echo "PASS: current deployment and pod policy reports are clean"
        exit 0
    fi
    [ "$SECONDS" -lt "$end" ] || {
        echo "FAIL: policy reports did not become clean within ${WAIT_SECONDS}s"
        exit 1
    }
    sleep 3
done
