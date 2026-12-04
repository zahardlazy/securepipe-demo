#!/usr/bin/env bash
# Install the boot units (run as root). Scripts are copied to a root-owned
# directory so that boot never runs a user-writable file as root; rerun this
# after changing them.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")/.." && pwd)
DST=/usr/local/lib/securepipe
install -d -m 755 "$DST" "$DST/front"
install -m 755 "$SRC"/pfsense/{setup-root.sh,vm.sh,vlan-services.sh} "$DST/"
install -m 644 "$SRC"/pfsense/front/*.conf "$DST/front/"
install -m 644 "$SRC"/systemd/securepipe-{pfsense,vlan}.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable securepipe-pfsense.service securepipe-vlan.service
# credential rotation runs as starfall, from the repository
if [ -f /home/starfall/secrets/vault-rotator-token ]; then
    install -m 644 "$SRC"/systemd/securepipe-rotate.{service,timer} /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now securepipe-rotate.timer
else
    echo "rotation timer skipped: run scripts/rotate-credentials.py bootstrap first"
fi
