#!/usr/bin/env bash
# Install and start the admission-deny alert timer (run as root).
set -euo pipefail
cd "$(dirname "$0")"
install -m 0644 securepipe-deny-alert.service securepipe-deny-alert.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now securepipe-deny-alert.timer
