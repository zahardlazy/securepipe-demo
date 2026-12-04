#!/usr/bin/env bash
# onprem/demo-live/stop.sh - stop the backend (does NOT touch the lab stack)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/run"
kill_pys() {
    for pid in $(pgrep -f "demo-live/backend.py" 2>/dev/null || true); do
        [ "$pid" = "$$" ] && continue
        cmdline=$(xargs -0 -a "/proc/$pid/cmdline" printf '%s ' 2>/dev/null || true)
        case "$cmdline" in
            python3\ *) kill "$pid" 2>/dev/null || true ;;
        esac
    done
}
if [ -f "$RUN/backend.pid" ]; then
    kill "$(cat "$RUN/backend.pid")" >/dev/null 2>&1 || true
    rm -f "$RUN/backend.pid"
fi
kill_pys
echo "demo-live backend stopped"
