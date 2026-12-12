#!/usr/bin/env bash
# Rotate the Vault audit log when it passes the limit (default 32 MB, about two days):
# keep one old file, then SIGHUP, which makes Vault reopen the log. up.sh runs this;
# run it by hand at any time. "force" rotates whatever the size.
set -euo pipefail
LOG=/vault/logs/audit.log LIMIT=${LIMIT_MB:-32}
size=$(docker exec vault sh -c "stat -c %s $LOG 2>/dev/null || echo 0")
if [ "${1:-}" != force ] && [ "$size" -lt $((LIMIT * 1048576)) ]; then
    echo "vault audit log: $((size / 1048576)) MB, below ${LIMIT} MB, kept"; exit 0
fi
docker exec vault mv -f "$LOG" "$LOG.1"
docker kill -s HUP vault >/dev/null
sleep 1
docker exec vault test -e "$LOG" && echo "vault audit log rotated ($((size / 1048576)) MB moved to audit.log.1)"
