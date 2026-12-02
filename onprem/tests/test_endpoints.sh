#!/usr/bin/env bash
set -euo pipefail
fail=0
check() {
    local name="$1" url="$2"
    local code
    code=$(curl -sS -o /dev/null -w '%{http_code}' -m 10 "$url" </dev/null || true)
    if [ "$code" = "200" ]; then
        echo "PASS: $name HTTP 200"
    else
        echo "FAIL: $name HTTP $code"
        fail=1
    fi
}
check "Headlamp" "http://127.0.0.1:14466/"
check "Policy Reporter" "http://127.0.0.1:18082/"
check "Demo app" "http://127.0.0.1:18080/"
check "Flow Monitor" "http://127.0.0.1:18092/api/state"
check "Demo Live" "http://127.0.0.1:18090/api/state"
exit "$fail"
