#!/usr/bin/env bash
# onprem/dashboard/start.sh - start|stop|restart|status the SecurePipe Flow Monitor (127.0.0.1 only).
set -euo pipefail
DASH="$(cd "$(dirname "$0")" && pwd)"
VENV="$DASH/.venv"
LOGDIR="$HOME/.flow-monitor"
PIDFILE="$LOGDIR/collector.pid"
mkdir -p "$LOGDIR"

port() { grep -E '^PORT=' "$DASH/.env" | cut -d= -f2; }

ensure_venv() {
    if [ ! -x "$VENV/bin/python" ]; then
        python3 -m venv --without-pip "$VENV"
    fi
    if ! "$VENV/bin/python" -c 'import fastapi, uvicorn, httpx' 2>/dev/null; then
        # host has no pip/ensurepip; reuse the pinned pip from the pre-commit venv to install into ours
        "$HOME/.venvs/pre-commit/bin/pip" --python "$VENV/bin/python" install --quiet -r "$DASH/backend/requirements.txt"
    fi
}

# a PID file survives a reboot and the number gets reused: check it is our process
running() {
    [ -f "$PIDFILE" ] && grep -qa 'backend.app:app' "/proc/$(cat "$PIDFILE")/cmdline" 2>/dev/null
}

stop() {
    if running; then
        local pid
        pid=$(cat "$PIDFILE")
        kill "$pid"
        for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
        echo "collector stopped (pid $pid)"
    else
        echo "collector not running"
    fi
    rm -f "$PIDFILE"
}

start() {
    [ -f "$DASH/.env" ] || { echo "ERROR: $DASH/.env missing - run: python3 $DASH/setup/setup_credentials.py" >&2; exit 1; }
    if running; then
        echo "collector already running (pid $(cat "$PIDFILE"))"; return
    fi
    ensure_venv
    if [ -d "$DASH/frontend" ] && [ ! -f "$DASH/frontend/dist/index.html" ] && [ -x "$DASH/frontend/build.sh" ]; then
        "$DASH/frontend/build.sh"
    fi
    cd "$DASH"
    # --reload: the supervisor keeps the listening socket open while workers restart on backend edits.
    # Re-binding the port while Windows browsers hold SSE connections leaves wslrelay.exe with a stale mapping.
    nohup "$VENV/bin/python" -m uvicorn backend.app:app --host 127.0.0.1 --port "$(port)" --no-access-log \
        --reload --reload-dir "$DASH/backend" > "$LOGDIR/collector.log" 2>&1 < /dev/null &
    echo $! > "$PIDFILE"
    disown || true
    for _ in $(seq 1 30); do
        curl -sf -o /dev/null "http://127.0.0.1:$(port)/api/state" && break
        sleep 1
    done
    if curl -sf -o /dev/null "http://127.0.0.1:$(port)/api/state"; then
        echo "collector up: http://127.0.0.1:$(port)/  (pid $(cat "$PIDFILE"), log $LOGDIR/collector.log)"
    else
        echo "ERROR: collector did not answer; last log lines:" >&2
        tail -20 "$LOGDIR/collector.log" >&2
        exit 1
    fi
    # the browser runs on Windows: check the WSL localhost relay really forwards this port
    WINCURL=/mnt/c/Windows/System32/curl.exe
    if [ -x "$WINCURL" ]; then
        code=000
        for _ in $(seq 1 10); do
            code=$("$WINCURL" -s -o NUL -w '%{http_code}' --max-time 3 "http://127.0.0.1:$(port)/api/state" </dev/null || true)
            [ "$code" = 200 ] && break
            sleep 1
        done
        if [ "$code" = 200 ]; then
            echo "Windows side reaches it: HTTP 200"
        else
            echo "WARNING: Windows cannot reach 127.0.0.1:$(port) (HTTP $code) - the WSL localhost relay (wslrelay.exe)" >&2
            echo "         is holding a stale mapping for this port. Set PORT to a free port in $DASH/.env and restart." >&2
        fi
    fi
}

case "${1:-start}" in
    start) start ;;
    stop) stop ;;
    restart) stop; sleep 3; start ;;
    status) if running; then echo "running pid $(cat "$PIDFILE")"; else echo "stopped"; fi ;;
    *) echo "usage: $0 [start|stop|restart|status]" >&2; exit 2 ;;
esac
