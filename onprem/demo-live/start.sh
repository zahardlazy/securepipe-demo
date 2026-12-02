#!/usr/bin/env bash
# onprem/demo-live/start.sh - start the LIVE demo backend (http://127.0.0.1:18090)
# Safe to re-run: stops the previous instance first, then a fresh worktree is
# built via POST /api/reset (dynamic - resolves gitlab/main at start time).
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/run"
mkdir -p "$RUN"

# stop previous instance
if [ -f "$RUN/backend.pid" ]; then
    kill "$(cat "$RUN/backend.pid")" >/dev/null 2>&1 || true
    sleep 1
fi
for pid in $(pgrep -f "demo-live/backend.py" 2>/dev/null || true); do
    [ "$pid" = "$$" ] && continue
    cmdline=$(xargs -0 -a "/proc/$pid/cmdline" printf '%s ' 2>/dev/null || true)
    case "$cmdline" in python3\ *) kill "$pid" 2>/dev/null || true ;; esac
done
sleep 1

nohup python3 "$HERE/backend.py" >>"$RUN/backend.log" 2>&1 &
echo $! > "$RUN/backend.pid"

# wait for the API
ok=""
for i in $(seq 1 20); do
    if curl -sf -o /dev/null "http://127.0.0.1:18090/api/state"; then ok=1; break; fi
    sleep 0.5
done
[ -n "$ok" ] || { echo "ERROR: backend did not start - see $RUN/backend.log" >&2; exit 1; }

# build a fresh worktree + READY state (real gitlab fetch, nothing canned)
curl -sf -X POST "http://127.0.0.1:18090/api/reset" -d '{}' >/dev/null || \
    { echo "ERROR: reset failed - see $RUN/backend.log" >&2; exit 1; }

echo "SecurePipe LIVE demo: http://127.0.0.1:18090"
