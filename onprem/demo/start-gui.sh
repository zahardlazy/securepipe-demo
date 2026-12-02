#!/usr/bin/env bash
# onprem/demo/start-gui.sh - start the demo GUIs via kubectl port-forward.
# Bindings are 127.0.0.1 ONLY (never exposed to the LAN):
#   Headlamp          http://127.0.0.1:14466   (login: token from ~/secrets/headlamp-token)
#   Policy Reporter   http://127.0.0.1:18082
#   Demo app          http://127.0.0.1:18080   (securepipe-app Service)
# Prints the URLs and the token file path; the token itself is NEVER printed.
# Safe to re-run: existing forwards on these ports are stopped first.
# Windows note: ports 14466/18082/18080 are reachable from Windows browsers at the
# same addresses (WSL2 localhost forwarding); do not use 8080 (taken on Windows).
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

LOGDIR="$HOME/.gui-portforward-logs"
mkdir -p "$LOGDIR"

kubectl get node k3d-securepipe-server-0 >/dev/null 2>&1 \
    || { echo "ERROR: k3d cluster not reachable (run onprem/up.sh)" >&2; exit 1; }

# Stop only our own previous supervisors and forwards, then rebind cleanly.
# Two different keys are needed: the supervisor is tracked by its pid file (named
# after the start() label below), while the live kubectl child is tracked by the
# local port it holds. Matching the child on service name alone is not enough -
# a forward started by hand against svc/policy-reporter still owns 18082, so the
# new svc/policy-reporter-ui child fails to bind and the port serves the API's 404.
for NAME in headlamp policy-reporter app; do
    if [ -f "$LOGDIR/$NAME.pid" ]; then
        kill "$(cat "$LOGDIR/$NAME.pid")" 2>/dev/null || true
    fi
done
for LP in 14466 18082 18080; do
    PIDS=$(pgrep -f "port-forward --address 127\.0\.0\.1 svc/[A-Za-z0-9-]+ ${LP}:" || true)
    [ -n "$PIDS" ] && kill $PIDS 2>/dev/null || true
done
sleep 1

SUPERVISOR="$(cd "$(dirname "$0")" && pwd)/port-forward-supervisor.sh"
start() { # <name> <namespace> <svc> <localport> <svcport>
    local name="$1" ns="$2" svc="$3" lp="$4" sp="$5"
    kubectl -n "$ns" get svc "$svc" >/dev/null 2>&1 || { echo "ERROR: svc/$svc not in ns $ns" >&2; return 1; }
    nohup bash "$SUPERVISOR" "$name" "$ns" "$svc" "$lp" "$sp" "$LOGDIR/$name.log" \
        >"$LOGDIR/$name.log" 2>&1 </dev/null &
    disown
    echo $! > "$LOGDIR/$name.pid"
}

start headlamp        headlamp         headlamp            14466 80
start policy-reporter policy-reporter  policy-reporter-ui  18082 8080
start app             securepipe-app   securepipe-app      18080 80

# wait until all three answer
printf 'waiting for endpoints: '
ok=0
for i in $(seq 1 30); do
    ok=1
    curl -sf -o /dev/null http://127.0.0.1:14466/ || ok=0
    curl -sf -o /dev/null http://127.0.0.1:18082/ || ok=0
    curl -sf -o /dev/null http://127.0.0.1:18080/ || ok=0
    [ "$ok" = 1 ] && break
    sleep 2
done
[ "$ok" = 1 ] || { echo "TIMEOUT - check $LOGDIR/*.log" >&2; exit 1; }
echo ready

echo
echo "=== Demo GUIs (Ctrl+C-safe: they keep running in background) ==="
echo "Headlamp:         http://127.0.0.1:14466"
echo "Policy Reporter:  http://127.0.0.1:18082"
echo "Demo app:         http://127.0.0.1:18080"
echo "Headlamp login token file: $HOME/secrets/headlamp-token (600; never printed)"
