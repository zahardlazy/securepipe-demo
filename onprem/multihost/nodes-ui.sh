#!/usr/bin/env bash
# onprem/multihost/nodes-ui.sh - start | stop | status the Nodes page (machine 1, lab user).
# Open http://127.0.0.1:18093/ in the Windows browser.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${NODES_UI_PORT:-18093}
PIDF=$HOME/.securepipe-nodes-ui.pid
LOG=$HOME/.securepipe-nodes-ui.log
running() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null && grep -q nodes-ui/server.py "/proc/$(cat "$PIDF")/cmdline" 2>/dev/null; }
case "${1:-start}" in
    start)
        if running; then echo "already running: http://127.0.0.1:$PORT/"; exit 0; fi
        nohup python3 "$HERE/nodes-ui/server.py" >"$LOG" 2>&1 &
        echo $! > "$PIDF"
        for _ in $(seq 1 20); do curl -fsS -o /dev/null "http://127.0.0.1:$PORT/api/job" 2>/dev/null && break; sleep 0.5; done
        running || { echo "failed to start, see $LOG" >&2; exit 1; }
        echo "Nodes page: http://127.0.0.1:$PORT/  (log $LOG)"
        ;;
    stop) running && kill "$(cat "$PIDF")"; rm -f "$PIDF"; echo stopped ;;
    status) running && echo "running: http://127.0.0.1:$PORT/" || { echo "not running"; exit 1; } ;;
    *) echo "usage: $0 start|stop|status" >&2; exit 2 ;;
esac
