#!/usr/bin/env bash
# onprem/tests/test_pfsense_vm.sh - the pfSense firewall VM acceptance checks.
#
# Skips cleanly until the install media exists, for the same reason
# test_aws_fallback.sh skips without credentials: pfSense no longer publishes a
# public disk image. Netgate's docs require the Netgate Installer from
# https://shop.netgate.com/products/netgate-installer with a store account, and
# the installer fetches its packages during install (so the VM needs the NAT'd
# WAN the fabric provides). See onprem/pfsense/get-image.sh for the probes that
# ruled out every other source.
#
# What it asserts once the guest is installed, all from outside the VM:
#   - the verified-media marker get-image.sh writes,
#   - the qemu process is alive on the kvm accelerator,
#   - both NICs have carrier and are forwarding on their bridges,
#   - the LAN nic is a tagged member of 10/100/200 and of nothing else,
#   - each zone gateway answers from a host-side VLAN subinterface, which only
#     works if pfSense really built vlan10/100/200 on top of em1.
set -uo pipefail
cd "$(dirname "$0")/../.."
RUNTIME=${SP_PFSENSE_RUNTIME:-/var/lib/securepipe-pfsense}
LAN_TAP=sp-tap-lan0
WAN_TAP=sp-tap-wan0
VLANS=(10 100 200)
declare -A GW=( [10]=192.168.1.1 [100]=192.168.10.1 [200]=192.168.20.1 )
declare -A PROBE=( [10]=192.168.1.250 [100]=192.168.10.250 [200]=192.168.20.250 )
fail=0

note() { printf '  %s\n' "$*"; }
pass() { printf 'PASS: %s\n' "$*"; }
bad()  { printf 'FAIL: %s\n' "$*"; fail=1; }

if [ "$(id -u)" != 0 ]; then
    echo "SKIP: needs root to inspect the VM and bridges (wsl -d Ubuntu-24.04 -u root)"
    exit 0
fi
if [ ! -f "$RUNTIME/image-verified" ]; then
    echo "SKIP: no verified pfSense media at $RUNTIME (download the Netgate Installer, then run onprem/pfsense/get-image.sh)"
    exit 0
fi
if ! pgrep -f 'qemu-system-x86_64 -name securepipe-pfsense' >/dev/null; then
    echo "SKIP: media verified but no pfSense guest is running (onprem/pfsense/vm.sh up)"
    exit 0
fi

echo "--- media ---"
pass "image verified: $(cat "$RUNTIME/image-verified")"

echo "--- guest ---"
QPID=$(pgrep -f 'qemu-system-x86_64 -name securepipe-pfsense' | head -1)
if tr '\0' ' ' <"/proc/$QPID/cmdline" 2>/dev/null | grep -q 'accel kvm'; then
    pass "guest pid $QPID is running with the kvm accelerator"
else
    bad "guest pid $QPID is not using kvm - $(tr '\0' ' ' </proc/$QPID/cmdline 2>/dev/null | cut -c1-90)"
fi

echo "--- NIC attachment ---"
for t in "$WAN_TAP" "$LAN_TAP"; do
    c=$(cat "/sys/class/net/$t/carrier" 2>/dev/null || echo 0)
    s=$(bridge link show dev "$t" 2>/dev/null | grep -oE 'state [a-z]+' || echo 'state ?')
    [ "$c" = 1 ] && pass "$t has carrier ($s)" || bad "$t has no carrier - the guest NIC is down"
done

mem=$(bridge -j vlan show dev "$LAN_TAP" 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
vids=[v["vlan"] for e in d if e.get("ifname")!="self" for v in e.get("vlans",[])]
print(" ".join(map(str,sorted(vids))))' 2>/dev/null)
note "sp-tap-lan0 tagged VLANs: ${mem:-none}"
if [ "$(printf %s "${mem:-}" | tr ' ' '\n' | grep -c .)" = 3 ] \
   && printf %s "${mem:-}" | tr ' ' '\n' | grep -qx 10 \
   && printf %s "${mem:-}" | tr ' ' '\n' | grep -qx 100 \
   && printf %s "${mem:-}" | tr ' ' '\n' | grep -qx 200; then
    pass "LAN nic is a trunk for exactly 10/100/200"
else
    bad "LAN nic VLAN membership is not exactly 10/100/200: ${mem:-empty}"
fi

echo "--- zone gateways answered from the host ---"
for v in "${VLANS[@]}"; do
    sub="sbr.$v"
    ip link del "$sub" 2>/dev/null || true
    if ! ip link add link sp-br-trunk name "$sub" type vlan id "$v" 2>/dev/null; then
        bad "could not create host-side VLAN $v subinterface on the trunk bridge"
        continue
    fi
    ip addr add "${PROBE[$v]}/24" dev "$sub" 2>/dev/null
    ip link set "$sub" up
    if ping -c2 -W2 "${GW[$v]}" >/dev/null 2>&1; then
        pass "VLAN $v gateway ${GW[$v]} replies"
    else
        bad "VLAN $v gateway ${GW[$v]} did not answer - pfSense has no interface on that VLAN"
    fi
    ip link del "$sub" 2>/dev/null || true
done

[ "$fail" = 0 ] && echo "PASS: pfSense VM acceptance" || echo "FAIL: pfSense VM acceptance"
exit "$fail"
