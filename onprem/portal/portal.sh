#!/usr/bin/env bash
# onprem/portal/portal.sh - up | down | status for the SecurePipe portal (RHDH) and the
# join service behind its "Thêm máy vào lab" template. Portal: http://localhost:7007
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
RHDH=${RHDH_LOCAL:-$HOME/rhdh-local}
GW=$(docker network inspect lab -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}')
JPORT=18094
PIDF=$HOME/.securepipe-join.pid
LOG=$HOME/.securepipe-join.log
say() { printf '[portal] %s\n' "$*" >&2; }
join_running() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null && grep -q nodes-ui/server.py "/proc/$(cat "$PIDF")/cmdline" 2>/dev/null; }
join_up() {
    join_running && return 0
    NODES_UI_BIND=$GW NODES_UI_PORT=$JPORT JOIN_TOKEN=$(cat "$HOME/secrets/portal-join-token") \
    MACHINES_YAML=$HERE/catalog/generated/machines.yaml PORTAL_URL=http://127.0.0.1:7007 \
        nohup python3 "$HERE/../multihost/nodes-ui/server.py" >"$LOG" 2>&1 &
    echo $! > "$PIDF"
    sleep 1; join_running || { say "join service failed, see $LOG"; exit 1; }
    say "join service on $GW:$JPORT (token-protected, log $LOG)"
}
case "${1:-up}" in
    up)
        bash "$HERE/setup.sh"
        join_up
        docker compose --project-directory "$RHDH" up -d
        say "waiting for the portal (first start downloads the plugins, a few minutes)"
        for i in $(seq 1 120); do
            [ "$(docker inspect -f '{{.State.Health.Status}}' rhdh 2>/dev/null)" = healthy ] && break
            [ "$(docker inspect -f '{{.State.Status}}' rhdh-plugins-installer 2>/dev/null)" = exited ] && \
              [ "$(docker inspect -f '{{.State.ExitCode}}' rhdh-plugins-installer)" != 0 ] && { docker logs --tail 30 rhdh-plugins-installer; exit 1; }
            sleep 5
        done
        [ "$(docker inspect -f '{{.State.Health.Status}}' rhdh)" = healthy ] || { docker logs --tail 40 rhdh; exit 1; }
        say "READY: http://localhost:7007  (sign in with a GitLab account)"
        ;;
    down)
        docker compose --project-directory "$RHDH" stop
        join_running && kill "$(cat "$PIDF")"; rm -f "$PIDF"; say stopped
        ;;
    status)
        docker inspect -f 'rhdh {{.State.Status}} {{.State.Health.Status}}' rhdh 2>/dev/null || echo "rhdh not created"
        join_running && echo "join service running ($GW:$JPORT)" || echo "join service not running"
        ;;
    *) echo "usage: $0 up|down|status" >&2; exit 2 ;;
esac
