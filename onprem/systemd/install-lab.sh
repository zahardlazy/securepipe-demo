#!/usr/bin/env bash
# Install the boot unit and its helper (run as root).
set -euo pipefail
cd "$(dirname "$0")"
install -m 0755 securepipe-lab-up /usr/local/bin/securepipe-lab-up
install -m 0644 securepipe-lab.service /etc/systemd/system/securepipe-lab.service
systemctl daemon-reload
