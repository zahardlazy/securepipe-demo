#!/usr/bin/env bash
# onprem/demo-live/reset.sh - reset demo state to READY (backend must be running).
# Hard reset: ./stop.sh && ./start.sh
set -euo pipefail
code=$(curl -s -o /tmp/demo-live-reset.json -w '%{http_code}' -X POST "http://127.0.0.1:18090/api/reset" -d '{}')
if [ "$code" = "200" ]; then
    echo "reset: OK ($(python3 -c 'import json;print(json.load(open("/tmp/demo-live-reset.json")).get("sha",""))' 2>/dev/null))"
else
    echo "reset: HTTP $code - backend not running? use ./stop.sh && ./start.sh" >&2
    exit 1
fi
