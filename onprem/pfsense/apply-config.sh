#!/usr/bin/env bash
# onprem/pfsense/apply-config.sh - regenerate the pfSense policy from topology.py and load it.
#
# Run as root on the server machine with the pfSense VM running. Steps: build
# config.new.xml from the installed factory config, show the rule diff against
# the running config, push it over the console, reload the filter.
#   apply-config.sh [--dry-run]
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
D=/var/lib/securepipe-pfsense
HASH=/home/starfall/secrets/pfsense-admin.bcrypt
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
pgrep -f '^qemu-system-x86_64 -name securepipe-pfsense' >/dev/null || { echo "pfSense is not running" >&2; exit 1; }

python3 "$HERE/gen-config.py" --base "$D/config.factory.xml" --admin-hash-file "$HASH" --out "$D/config.new.xml" >/dev/null
chmod 600 "$D/config.new.xml"
descr() { grep -o '<descr>[^<]*</descr>' "$1" | sort; }
echo "rule changes (+ new, - removed):"
changes=$(diff <(descr "$D/config.xml") <(descr "$D/config.new.xml") | grep '^[<>]' | sed 's/^</-/; s/^>/+/' || true)
echo "${changes:-  none}"
[ "${1:-}" = --dry-run ] && exit 0

python3 "$HERE/vmctl.py" type $'8\n'          # console menu: shell
sleep 4
timeout 120 python3 "$HERE/guest-xfer.py" push "$D/config.new.xml" /cf/conf/config.xml
sleep 2
python3 "$HERE/vmctl.py" type $'rm -f /tmp/config.cache; /etc/rc.filter_configure; echo done\n'
sleep 25
python3 "$HERE/vmctl.py" type $'exit\n'
cp "$D/config.new.xml" "$D/config.xml"
echo "pfSense policy loaded"
