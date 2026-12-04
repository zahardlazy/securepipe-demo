#!/usr/bin/env bash
# onprem/pfsense/setup-root.sh - build the L2 fabric the pfSense VM sits on.
#
# Run as root INSIDE WSL (no Docker wrapper): the VM is a plain QEMU/KVM process,
# the VLANs are real 802.1Q on a vlan_filtering bridge, and pfSense is the only
# layer-3 device between them.
#
#   sp-br-wan   untagged bridge = the "outside" segment pfSense WAN hangs on,
#               NAT'd out of WSL so the Netgate Installer can fetch packages.
#   sp-br-trunk vlan_filtering bridge = the managed switch. Ports tagged 10/100/200
#               are trunks (pfSense LAN); ports with a PVID are access ports
#               (lab containers). Untagged frames never cross a PVID, so zone
#               isolation is enforced by the bridge even before pfSense routes.
#
# Interface names must stay <= 15 chars: IFNAMSIZ, and Linux appends ".100" style
# VLAN suffixes inside the guest on top of whatever name we choose here.
set -euo pipefail

TRUNK_BR=sp-br-trunk
WAN_BR=sp-br-wan
PF_WAN_TAP=sp-tap-wan0       # pfSense em0/vtnet0 -> WAN_BR (untagged)
PF_LAN_TAP=sp-tap-lan0       # pfSense em1/vtnet1 -> TRUNK_BR (tagged 10/100/200)
VLANS=(10 100 200)
WAN_NET=10.66.0.0/24
WAN_GW=10.66.0.1
STATE_DIR=/run/securepipe-pfsense
LOCK=/run/securepipe-pfsense.lock

log() { printf '[setup-root] %s\n' "$*"; }
die() { printf '[setup-root] ERROR: %s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" = 0 ] || die "must run as root (wsl -d Ubuntu-24.04 -u root)"; }
need_tools() {
    command -v ip >/dev/null || die "iproute2 missing"
    command -v bridge >/dev/null || die "iproute2 (bridge utility) missing"
    command -v iptables >/dev/null || die "iptables missing"
    # tunctl is only a fallback; `ip tuntap add` is the primary path.
    command -v tunctl >/dev/null || log "note: tunctl absent, using ip tuntap"
}
has() { ip link show "$1" >/dev/null 2>&1; }

# The WSL kernel has 8021q but does not auto-load it for `ip link add ... type vlan`.
ensure_8021q() {
    modprobe 8021q 2>/dev/null || true
    lsmod | grep -q '^8021q ' || die "8021q module could not be loaded"
}

tap() { # <name> <bridge>
    local name="$1" br="$2"
    [ ${#name} -le 15 ] || die "interface name too long (${#name}): $name"
    if ! has "$name"; then
        ip tuntap add dev "$name" mode tap user root 2>/dev/null \
            || tunctl -t "$name" >/dev/null
        link_set_up "$name"
    fi
    [ "$(cat "/sys/class/net/$name/master" 2>/dev/null || true)" = "$br" ] \
        || ip link set "$name" master "$br"
}

link_set_up() { ip link set "$1" up; }

ensure_trunk() {
    if ! has "$TRUNK_BR"; then
        ip link add "$TRUNK_BR" type bridge vlan_filtering 1 vlan_default_pvid 0 \
            || die "could not create $TRUNK_BR"
    else
        bridge vlan show dev "$TRUNK_BR" >/dev/null 2>&1 || true
    fi
    link_set_up "$TRUNK_BR"
    # A vlan_filtering bridge drops everything until the bridge itself knows the vids.
    for v in "${VLANS[@]}"; do
        bridge vlan add dev "$TRUNK_BR" vid "$v" self >/dev/null 2>&1 || true
    done
    echo 1 > "/sys/class/net/$TRUNK_BR/bridge/vlan_filtering" 2>/dev/null || true
    echo 0 > "/sys/class/net/$TRUNK_BR/bridge/default_pvid" 2>/dev/null || true
}

ensure_wan() {
    if ! has "$WAN_BR"; then
        ip link add "$WAN_BR" type bridge vlan_default_pvid 1 || die "could not create $WAN_BR"
    fi
    link_set_up "$WAN_BR"
    if ! ip -4 addr show dev "$WAN_BR" | grep -q "inet $WAN_GW/"; then
        ip addr add "$WAN_GW/24" dev "$WAN_BR" || die "could not address $WAN_BR"
    fi
    install -d "$STATE_DIR"
    echo 1 > /proc/sys/net/ipv4/ip_forward
    ensure_nat
}

# Idempotent: `-C ! -s ...` would double the counter on every re-run.
ensure_nat() {
    if ! iptables -t nat -S POSTROUTING 2>/dev/null | grep -qF -- "$WAN_NET"; then
        iptables -t nat -A POSTROUTING -s "$WAN_NET" -o eth0 -j MASQUERADE
    fi
    if ! iptables -S FORWARD 2>/dev/null | grep -qF -- "$WAN_BR"; then
        iptables -A FORWARD -i "$WAN_BR" -o eth0 -s "$WAN_NET" -j ACCEPT
        iptables -A FORWARD -o "$WAN_BR" -i eth0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    fi
    # Docker leaves FORWARD at policy DROP, and br_netfilter hands bridged (layer 2)
    # frames to that same chain. Without this rule, two hosts in one VLAN see ARP
    # resolve but lose every ICMP/TCP packet - which looks exactly like a VLAN
    # filtering bug. The trunk bridge is a switch: L2 forwarding is not a routing
    # decision, and pfSense is what enforces anything between zones.
    if ! iptables -S FORWARD 2>/dev/null | grep -qF -- "-i $TRUNK_BR -o $TRUNK_BR"; then
        iptables -A FORWARD -i "$TRUNK_BR" -o "$TRUNK_BR" -m physdev --physdev-is-bridged -j ACCEPT
    fi
}

cmd_up() {
    need_root; need_tools; ensure_8021q
    ensure_wan
    ensure_trunk
    tap "$PF_WAN_TAP" "$WAN_BR"
    tap "$PF_LAN_TAP" "$TRUNK_BR"
    # pfSense LAN is the only trunk port: it must receive 10/100/200 tagged and
    # must never be given a PVID, or untagged access traffic leaks onto it.
    for v in "${VLANS[@]}"; do
        bridge vlan add dev "$PF_LAN_TAP" vid "$v" tagged
    done
    bridge vlan del dev "$PF_LAN_TAP" vid 1 >/dev/null 2>&1 || true
    install -d "$STATE_DIR"
    printf 'trunk=%s wan=%s vlans=%s\n' "$TRUNK_BR" "$WAN_BR" "${VLANS[*]}" > "$STATE_DIR/fabric"
    log "fabric up"
    cmd_status
}

# Access port for a lab container (one port per zone member).
cmd_port() { # <short-name> <vlan>
    need_root; need_tools; ensure_8021q
    local name="sp-t-$1" vlan="$2"
    case "$vlan" in 10|100|200) ;; *) die "vlan $vlan is not part of the lab topology" ;; esac
    ensure_trunk
    tap "$name" "$TRUNK_BR"
    bridge vlan del dev "$name" vid 1 >/dev/null 2>&1 || true
    bridge vlan add dev "$name" vid "$vlan" pvid untagged
    log "access port $name -> VLAN $vlan"
}

cmd_status() {
    printf '%-14s %-6s %-20s %s\n' LINK STATE MASTER 'VLAN-MEMBERSHIP'
    for l in "$WAN_BR" "$TRUNK_BR" "$PF_WAN_TAP" "$PF_LAN_TAP"; do
        if has "$l"; then
            printf '%-14s %-6s %-20s %s\n' "$l" \
                "$(cat /sys/class/net/$l/operstate 2>/dev/null || echo '?')" \
                "$(cat /sys/class/net/$l/master 2>/dev/null || echo '-')" \
                "$(bridge vlan show dev "$l" 2>/dev/null | tail -n +2 | tr -d '\n' | tr -s ' ' || echo '-')"
        else
            printf '%-14s %-6s\n' "$l" ABSENT
        fi
    done
    ip -o link show | grep -oE 'sp-t-[a-z0-9]+' | sort -u | while read -r l; do
        printf '%-14s %-6s %-20s %s\n' "$l" \
            "$(cat /sys/class/net/$l/operstate 2>/dev/null || echo '?')" "$TRUNK_BR" \
            "$(bridge vlan show dev "$l" 2>/dev/null | tail -n +2 | tr -d '\n' | tr -s ' ')"
    done || true
    return 0
}

cmd_down() {
    need_root
    for l in $(ip -o link show | grep -oE 'sp-(tap|t)-[a-z0-9]+' | sort -u); do
        ip link del "$l" 2>/dev/null || true
    done
    for b in "$PF_WAN_TAP" "$PF_LAN_TAP" "$TRUNK_BR" "$WAN_BR"; do
        ip link del "$b" 2>/dev/null || true
    done
    iptables -t nat -D POSTROUTING -s "$WAN_NET" -o eth0 -j MASQUERADE 2>/dev/null || true
    iptables -D FORWARD -i "$TRUNK_BR" -o "$TRUNK_BR" -m physdev --physdev-is-bridged -j ACCEPT 2>/dev/null || true
    iptables -D FORWARD -i "$WAN_BR" -o eth0 -s "$WAN_NET" -j ACCEPT 2>/dev/null || true
    iptables -D FORWARD -o "$WAN_BR" -i eth0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true
    rm -rf "$STATE_DIR"
    log "fabric down"
}

case "${1:-}" in
    up) cmd_up ;;
    down) cmd_down ;;
    status) cmd_status ;;
    port) cmd_port "${2:?usage: setup-root.sh port <short-name> <vlan>}" "${3:?usage: setup-root.sh port <short-name> <vlan>}" ;;
    *) die "usage: $0 {up|down|status|port <name> <vlan>}" ;;
esac
