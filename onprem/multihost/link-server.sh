#!/usr/bin/env bash
# onprem/multihost/link-server.sh - extend VLAN 200 of machine 1 to machine 2.
#
# Runs as root on machine 1 (where pfSense and sp-br-trunk live). Machine 1
# dials machine 2 over WireGuard (this works from behind WSL's NAT) and adds a
# VXLAN port to the 802.1Q switch that carries VLAN 200 tagged and nothing
# else, so machine 2 never sees the Dev or Security zones at layer 2. The
# tunnel itself gives no access to machine 1's host: only VXLAN and ICMP.
#
#   link-server.sh pubkey
#   link-server.sh up NODE_ENDPOINT NODE_PUBKEY   e.g. up 192.168.50.23 <key>
#   link-server.sh reup        rebuild from the saved peer (after a WSL restart)
#   link-server.sh install     boot unit that runs "reup" after the VLAN fabric
#   link-server.sh status | down
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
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

firewall() {
    iptables -N SP-WG-IN 2>/dev/null || iptables -F SP-WG-IN
    iptables -A SP-WG-IN -p udp --dport 4789 ! -i "$WG_IF" -j DROP
    iptables -A SP-WG-IN -i "$WG_IF" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -p icmp -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -p udp --dport 4789 -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -j DROP
    iptables -C INPUT -j SP-WG-IN 2>/dev/null || iptables -I INPUT 1 -j SP-WG-IN
    iptables -C FORWARD -i "$WG_IF" -j DROP 2>/dev/null || iptables -I FORWARD 1 -i "$WG_IF" -j DROP
    # Docker publishes ports through DNAT in PREROUTING, before INPUT: a packet
    # from the tunnel to 10.77.0.1:443 would be forwarded to "edge". Stop it there.
    iptables -t raw -C PREROUTING -i "$WG_IF" -p tcp -j DROP 2>/dev/null \
        || iptables -t raw -I PREROUTING 1 -i "$WG_IF" -p tcp -j DROP
}

cmd_up() { # <endpoint> <pubkey>
    has "$BR" || die "$BR is missing - the VLAN fabric (securepipe-pfsense) is not up"
    key >/dev/null
    # k3s nodes inside k3d share this kernel; containerd fails at the default 128
    sysctl -qw fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=1048576 || true
    has "$WG_IF" || ip link add "$WG_IF" type wireguard
    wg set "$WG_IF" private-key "$STATE/wg.key" \
        peer "$2" endpoint "$1:$WG_PORT" allowed-ips "$WG_PEER/32" persistent-keepalive 15
    ip addr replace "$WG_LOCAL/30" dev "$WG_IF"
    ip link set "$WG_IF" mtu 1600 up
    has "$VX_IF" || ip link add "$VX_IF" type vxlan id 200 local "$WG_LOCAL" remote "$WG_PEER" dstport 4789 dev "$WG_IF"
    ip link set "$VX_IF" mtu 1500 master "$BR" up
    bridge vlan del dev "$VX_IF" vid 1 2>/dev/null || true
    bridge vlan add dev "$VX_IF" vid 200        # VLAN 200 tagged, nothing else
    firewall
    printf '%s %s\n' "$1" "$2" > "$STATE/peer"
    for _ in $(seq 1 15); do
        ping -c1 -W2 "$WG_PEER" >/dev/null 2>&1 && { log "tunnel up: $WG_LOCAL <-> $WG_PEER ($1)"; return 0; }
        sleep 2
    done
    die "no answer from $WG_PEER over the tunnel: UDP $WG_PORT to $1 blocked, wrong IP, or node.sh not started"
}

cmd_install() {
    install -d /usr/local/lib/securepipe
    install -m 755 "$HERE/link-server.sh" /usr/local/lib/securepipe/link-server.sh
    cat > /etc/systemd/system/securepipe-link.service <<'EOF'
[Unit]
Description=SecurePipe: VLAN 200 tunnel to machine 2
After=securepipe-pfsense.service securepipe-vlan.service
Wants=securepipe-pfsense.service
ConditionPathExists=/var/lib/securepipe-multihost/peer
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=/bin/sh -c 'for i in $(seq 1 120); do ip link show sp-br-trunk >/dev/null 2>&1 && exit 0; sleep 5; done; exit 1'
ExecStart=/usr/local/lib/securepipe/link-server.sh reup
ExecStop=/usr/local/lib/securepipe/link-server.sh down
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable -q securepipe-link.service
    log "securepipe-link.service enabled: the tunnel comes back after a restart"
}

cmd_status() {
    wg show "$WG_IF" 2>/dev/null | grep -E 'endpoint|handshake|transfer' || echo "$WG_IF absent"
    bridge vlan show dev "$VX_IF" 2>/dev/null || true
}

cmd_down() {
    ip link del "$VX_IF" 2>/dev/null || true
    ip link del "$WG_IF" 2>/dev/null || true
    iptables -D INPUT -j SP-WG-IN 2>/dev/null || true
    iptables -F SP-WG-IN 2>/dev/null || true; iptables -X SP-WG-IN 2>/dev/null || true
    iptables -D FORWARD -i "$WG_IF" -j DROP 2>/dev/null || true
    iptables -t raw -D PREROUTING -i "$WG_IF" -p tcp -j DROP 2>/dev/null || true
    log "link removed (keys and saved peer kept in $STATE)"
}

case "${1:-}" in
    pubkey) key ;;
    up) cmd_up "${2:?node endpoint}" "${3:?node public key}" ;;
    reup) [ -s "$STATE/peer" ] || die "no saved peer - run add-node.sh first"; read -r ep pk < "$STATE/peer"; cmd_up "$ep" "$pk" ;;
    install) cmd_install ;;
    status) cmd_status ;;
    down) cmd_down ;;
    *) die "usage: $0 {pubkey|up ENDPOINT PUBKEY|reup|install|status|down}" ;;
esac
