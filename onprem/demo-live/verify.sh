#!/usr/bin/env bash
# onprem/demo-live/verify.sh - health checks for the demo-live module.
# Includes a secret-leakage audit of the backend log + a live SSE check.
# Does NOT run demo interactions (use the UI for that).
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
P=0; F=0
ok()  { printf '  [OK]   %s\n' "$1"; P=$((P+1)); }
bad() { printf '  [LOI]  %s\n' "$1"; F=$((F+1)); }

printf '== demo-live verify ==\n'

st=$(curl -s -m 5 -o /tmp/dlv-state.json -w '%{http_code}' http://127.0.0.1:18090/api/state || echo 000)
[ "$st" = "200" ] && ok "backend /api/state" || bad "backend /api/state -> $st (chay ./start.sh)"

if [ "$st" = "200" ]; then
    status=$(python3 -c 'import json;print(json.load(open("/tmp/dlv-state.json")).get("status",""))')
    case "$status" in READY|PASSED|BLOCKED|VERIFIED|RUNNING|DENIED|ERROR) ok "state machine: $status";;
        *) bad "state machine khong hop le: $status";; esac

    # SSE smoke test: first frames must arrive (timeout exit 124 is expected)
    frame=$(timeout 5 curl -s -N http://127.0.0.1:18090/api/events || true)
    if printf '%s' "$frame" | grep -q '"type"'; then
        ok "SSE stream gui event"
    else
        bad "SSE stream khong gui event dau tien"
    fi

    # secret leakage audit: PAT/token/password must never appear in API or logs
    LEAK=0
    for pat in "$(cat "$HOME/secrets/gitlab-pat")" "$(cat "$HOME/secrets/vault-root-token")" "$(cat "$HOME/secrets/harbor-admin-password")" "$(cat "$HOME/secrets/harbor-robot-securepipe-ci.secret" 2>/dev/null)"; do
        [ -n "$pat" ] || continue
        if curl -s http://127.0.0.1:18090/api/state | grep -qF -- "$pat"; then LEAK=1; fi
        if grep -qF -- "$pat" "$HERE/run/backend.log" 2>/dev/null; then LEAK=1; fi
    done
    [ "$LEAK" = "0" ] && ok "khong leak secret trong API/log" || bad "PHAT HIEN LEAK secret trong API/log!"
fi

# infrastructure the actions depend on
CA="$HOME/lab-certs/lab-rootCA.pem"
g=$(curl -s -o /dev/null -w '%{http_code}' -m 15 --cacert "$CA" https://gitlab.lab.local/users/sign_in)
[ "$g" = "200" ] && ok "gitlab" || bad "gitlab -> $g"
h=$(curl -s -o /dev/null -w '%{http_code}' -m 15 --cacert "$CA" https://harbor.lab.local/api/v2.0/ping)
[ "$h" = "200" ] && ok "harbor" || bad "harbor -> $h"
s=$(curl -s -m 10 --cacert "$CA" https://vault.lab.local/v1/sys/health | python3 -c 'import json,sys;print(json.load(sys.stdin)["sealed"])' 2>/dev/null || echo "?")
[ "$s" = "False" ] && ok "vault unsealed" || bad "vault sealed=$s"
kubectl -n securepipe-app get deploy securepipe-app >/dev/null 2>&1 && ok "k8s deploy" || bad "k8s deploy"
a=$(curl -s -o /dev/null -w '%{http_code}' -m 8 http://127.0.0.1:18080/ || echo 000)
[ "$a" = "200" ] && ok "app port-forward 18080" || bad "app 18080 -> $a (chay onprem/demo/start-gui.sh)"

printf '\n== verify: OK %d / LOI %d ==\n' "$P" "$F"
[ "$F" = "0" ]
