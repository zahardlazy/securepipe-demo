#!/usr/bin/env bash
# onprem/console/start.sh - start|stop|restart|status the SecurePipe console (127.0.0.1 only).
set -euo pipefail
DASH="$(cd "$(dirname "$0")" && pwd)"
VENV="$DASH/.venv"
LOGDIR="$HOME/.securepipe-console"
ENVFILE="$LOGDIR/env"
PIDFILE="$LOGDIR/console.pid"
mkdir -p -m 700 "$LOGDIR"

port() { grep -E '^PORT=' "$ENVFILE" | cut -d= -f2; }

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
        echo "console stopped (pid $pid)"
    else
        echo "console not running"
    fi
    rm -f "$PIDFILE"
}

start() {
    # same read-only credentials as the Flow Monitor, kept outside the repository
    if [ ! -f "$ENVFILE" ]; then
        SRC="${DASHBOARD_ENV:-$HOME/securepipe-demo/onprem/dashboard/.env}"
        [ -f "$SRC" ] || { echo "ERROR: $SRC missing - run: python3 onprem/dashboard/setup/setup_credentials.py" >&2; exit 1; }
        (umask 077; sed 's/^PORT=.*/PORT=18095/' "$SRC" > "$ENVFILE")
    fi
    if running; then
        echo "console already running (pid $(cat "$PIDFILE"))"; return
    fi
    ensure_venv
    if [ -d "$DASH/frontend" ] && [ ! -f "$DASH/frontend/dist/index.html" ] && [ -x "$DASH/frontend/build.sh" ]; then
        "$DASH/frontend/build.sh"
    fi
    cd "$DASH"
    nohup "$VENV/bin/python" -m uvicorn backend.app:app --host 127.0.0.1 --port "$(port)" --no-access-log \
        > "$LOGDIR/console.log" 2>&1 < /dev/null &
    echo $! > "$PIDFILE"
    disown || true
    for _ in $(seq 1 30); do
        curl -sf -o /dev/null "http://127.0.0.1:$(port)/api/state" && break
        sleep 1
    done
    if curl -sf -o /dev/null "http://127.0.0.1:$(port)/api/state"; then
        echo "console up: http://127.0.0.1:$(port)/  (pid $(cat "$PIDFILE"), log $LOGDIR/console.log)"
    else
        echo "ERROR: console did not answer; last log lines:" >&2
        tail -20 "$LOGDIR/console.log" >&2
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
            echo "         is holding a stale mapping for this port. Set PORT to a free port in $ENVFILE and restart." >&2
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
