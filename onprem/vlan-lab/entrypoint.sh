#!/usr/bin/env bash
# Build the isolated 802.1Q trunk, attach Docker endpoint netns, then boot OPNsense.
set -euo pipefail

: "${SP_ENDPOINTS:?SP_ENDPOINTS must contain name:id:vlan:ip:gateway entries}"
: "${SP_QEMU_MEMORY:=2048}"

[[ -c /dev/kvm ]] || { echo "missing /dev/kvm" >&2; exit 1; }
[[ -c /dev/net/tun ]] || { echo "missing /dev/net/tun" >&2; exit 1; }
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo "/dev/kvm is not read-write" >&2; exit 1; }

/lab/cleanup.sh

ip link add sp-trunk-br type bridge
ip link set sp-trunk-br type bridge vlan_filtering 1
ip link set sp-trunk-br up

ip tuntap add dev sp-tap-lan mode tap
ip link set sp-tap-lan master sp-trunk-br
ip link set sp-tap-lan up
if [[ -f /run/sp-vlan/configured ]]; then
    # A configured router expects every zone as an 802.1Q-tagged VLAN.
    for vlan in 10 100 200; do
        bridge vlan add dev sp-tap-lan vid "$vlan"
    done
else
    # First boot uses OPNsense's default untagged LAN so its GUI/API is reachable
    # for initial configuration. VLAN 10 becomes tagged after configuration.
    bridge vlan add dev sp-tap-lan vid 10 pvid untagged
    for vlan in 100 200; do
        bridge vlan add dev sp-tap-lan vid "$vlan"
    done
fi

IFS=',' read -r -a endpoint_entries <<< "$SP_ENDPOINTS"
for entry in "${endpoint_entries[@]}"; do
    IFS=':' read -r name container_id vlan address gateway <<< "$entry"
    case "$name" in
        gitlab) code=gl ;;
        vault) code=va ;;
        security) code=sec ;;
        harbor) code=har ;;
        k3s-control) code=k3s ;;
        *) code="$name" ;;
    esac
    host_if="sp-veth-$code"
    peer_if="sp-peer-$code"
    pid=$(python3 /lab/find_pid.py "$container_id")

    ip link add "$host_if" type veth peer name "$peer_if"
    ip link set "$host_if" master sp-trunk-br
    ip link set "$host_if" up
    bridge vlan add dev "$host_if" vid "$vlan" pvid untagged
    bridge vlan del dev "$host_if" vid 1 2>/dev/null || true

    ip link set "$peer_if" netns "$pid"
    nsenter --target "$pid" --net ip link set "$peer_if" name speth0
    nsenter --target "$pid" --net ip link set speth0 up
    nsenter --target "$pid" --net ip addr add "$address/24" dev speth0
    nsenter --target "$pid" --net ip route add default via "$gateway" dev speth0
    printf 'attached %s pid=%s vlan=%s ip=%s\n' "$name" "$pid" "$vlan" "$address"
done

printf 'VLAN trunk ready: tap=%s access_vlans=10,100,200\n' sp-tap-lan
exec qemu-system-x86_64 \
    -name sp-router \
    -accel kvm \
    -cpu host \
    -m "$SP_QEMU_MEMORY" \
    -smp 2 \
    -drive file=/run/sp-vlan/opnsense.qcow2,format=qcow2,if=virtio,cache=writeback \
    -netdev tap,id=lan,ifname=sp-tap-lan,script=no,downscript=no \
    -device virtio-net-pci,netdev=lan,mac=52:54:00:10:00:01 \
    -netdev user,id=wan,hostfwd=tcp:127.0.0.1:18443-:443 \
    -device virtio-net-pci,netdev=wan,mac=52:54:00:10:00:02 \
    -serial tcp:127.0.0.1:15022,server=on,wait=off \
    -display none \
    -monitor none
