#!/usr/bin/env bash
# onprem/multihost/link-server.sh - extend VLAN 200 of the server machine to machine 2.
#
# Runs as root on the server machine (where pfSense and sp-br-trunk live).
# The server dials the node over WireGuard (works from behind WSL's NAT) and
# adds a VXLAN port to the 802.1Q switch that carries VLAN 200 tagged and
# nothing else, so machine 2 can never see the Dev or Security zones at layer 2.
#
#   link-server.sh pubkey
#   link-server.sh up NODE_ENDPOINT NODE_PUBKEY     e.g. up 192.168.1.23 <key>
#   link-server.sh status | down
set -euo pipefail
WG_IF=sp-wg0 WG_LOCAL=10.77.0.1 WG_PEER=10.77.0.2 WG_PORT=51820
VX_IF=sp-vx200 BR=sp-br-trunk
STATE=/var/lib/securepipe-multihost

log() { printf '[link] %s\n' "$*"; }
die() { printf '[link] ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"
has() { ip link show "$1" >/dev/null 2>&1; }

key() {
    command -v wg >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq wireguard-tools >/dev/null
    modprobe wireguard 2>/dev/null || true
    install -d -m 700 "$STATE"
    [ -s "$STATE/wg.key" ] || (umask 077; wg genkey > "$STATE/wg.key")
    wg pubkey < "$STATE/wg.key"
}

cmd_up() { # <endpoint> <pubkey>
    has "$BR" || die "$BR is missing - the VLAN fabric (securepipe-pfsense) is not up"
    key >/dev/null
    has "$WG_IF" || ip link add "$WG_IF" type wireguard
    wg set "$WG_IF" private-key "$STATE/wg.key" \
        peer "$2" endpoint "$1:$WG_PORT" allowed-ips "$WG_PEER/32" persistent-keepalive 15
    ip addr replace "$WG_LOCAL/30" dev "$WG_IF"
    ip link set "$WG_IF" mtu 1600 up
    has "$VX_IF" || ip link add "$VX_IF" type vxlan id 200 local "$WG_LOCAL" remote "$WG_PEER" dstport 4789 dev "$WG_IF"
    ip link set "$VX_IF" mtu 1500 master "$BR" up
    bridge vlan del dev "$VX_IF" vid 1 2>/dev/null || true
    bridge vlan add dev "$VX_IF" vid 200        # VLAN 200 tagged, nothing else
    printf '%s %s\n' "$1" "$2" > "$STATE/peer"
    for _ in $(seq 1 15); do
        ping -c1 -W2 "$WG_PEER" >/dev/null 2>&1 && { log "tunnel up: $WG_LOCAL <-> $WG_PEER ($1)"; return 0; }
        sleep 2
    done
    die "no answer from $WG_PEER over the tunnel (UDP $WG_PORT to $1 blocked?)"
}

cmd_status() {
    wg show "$WG_IF" 2>/dev/null | grep -E 'endpoint|handshake|transfer' || echo "$WG_IF absent"
    bridge vlan show dev "$VX_IF" 2>/dev/null || true
}

cmd_down() {
    ip link del "$VX_IF" 2>/dev/null || true
    ip link del "$WG_IF" 2>/dev/null || true
    log "link removed (keys kept in $STATE)"
}

case "${1:-}" in
    pubkey) key ;;
    up) cmd_up "${2:?node endpoint}" "${3:?node public key}" ;;
    reup) read -r ep pk < "$STATE/peer"; cmd_up "$ep" "$pk" ;;
    status) cmd_status ;;
    down) cmd_down ;;
    *) die "usage: $0 {pubkey|up ENDPOINT PUBKEY|reup|status|down}" ;;
esac
