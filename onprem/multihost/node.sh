#!/usr/bin/env bash
# onprem/multihost/node.sh - turn a second machine into a SecurePipe production node.
#
# Runs as root ON THE NODE (machine 2: Ubuntu, bare metal or WSL2). It does not
# need Docker. What it builds:
#
#   sp-wg0      WireGuard tunnel to the server machine (10.77.0.2 <-> 10.77.0.1).
#               The server dials in, so only UDP 51820 has to reach this machine.
#   sp-vx200    VXLAN over the tunnel: the far end is a port of the server's
#               802.1Q switch (sp-br-trunk), carrying VLAN 200 tagged.
#   sp-br-trunk a vlan_filtering bridge = this machine's switch. Only VLAN 200
#               exists here: the production zone, nothing else.
#   sp-v200     this machine's access port on VLAN 200, 192.168.20.104. Traffic
#               to the other zones goes through pfSense (192.168.20.1) exactly
#               as for the nodes on the server machine.
#   k3s agent   joins the cluster at 192.168.20.100:6443 with node-ip
#               192.168.20.104, so Kyverno admission applies to it unchanged.
#
#   node.sh pubkey                      print this node's WireGuard public key
#   node.sh up SERVER_PUBKEY BUNDLE_DIR install and start (bundle: token, CA, registries.yaml)
#   node.sh routes                      refresh routes to the other nodes' flannel addresses
#   node.sh check                       zone isolation as seen from this machine
#   node.sh status | down
set -euo pipefail

K3S_VERSION=${K3S_VERSION:-v1.35.5+k3s1}
NODE_IP=192.168.20.104
GATEWAY=192.168.20.1
SERVER_API=192.168.20.100
WG_IF=sp-wg0 WG_LOCAL=10.77.0.2 WG_PEER=10.77.0.1 WG_PORT=51820
VX_IF=sp-vx200 BR=sp-br-trunk PORT=sp-t-node HOST_IF=sp-v200
STATE=/var/lib/securepipe-node
NODE_NAME=${NODE_NAME:-sp-node-m2}
# server-side node name -> its VLAN 200 address (onprem/vlan-lab/topology.py)
PEERS="k3d-securepipe-server-0:192.168.20.100 k3d-securepipe-agent-1-0:192.168.20.101 k3d-securepipe-agent-2-0:192.168.20.102 k3d-securepipe-agent-3-0:192.168.20.103"

log() { printf '[node] %s\n' "$*"; }
die() { printf '[node] ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"
has() { ip link show "$1" >/dev/null 2>&1; }

need() {
    local missing=()
    command -v wg >/dev/null || missing+=(wireguard-tools)
    command -v bridge >/dev/null || missing+=(iproute2)
    command -v curl >/dev/null || missing+=(curl)
    command -v update-ca-certificates >/dev/null || missing+=(ca-certificates)
    if [ ${#missing[@]} -gt 0 ]; then
        log "installing ${missing[*]}"
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null
    fi
    modprobe wireguard 2>/dev/null || true
    modprobe vxlan 2>/dev/null || true
    # containerd's CRI plugin fails with "too many open files" at the default 128
    sysctl -qw fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=1048576 || true
}

key() {
    install -d -m 700 "$STATE"
    [ -s "$STATE/wg.key" ] || (umask 077; wg genkey > "$STATE/wg.key")
    wg pubkey < "$STATE/wg.key"
}

fabric() { # <server-pubkey>
    has "$WG_IF" || ip link add "$WG_IF" type wireguard
    wg set "$WG_IF" listen-port "$WG_PORT" private-key "$STATE/wg.key" \
        peer "$1" allowed-ips "$WG_PEER/32" persistent-keepalive 15
    ip addr replace "$WG_LOCAL/30" dev "$WG_IF"
    # Larger than the LAN MTU on purpose: the kernel fragments the outer UDP
    # packets, so full 1500-byte Ethernet frames cross the tunnel unchanged.
    ip link set "$WG_IF" mtu 1600 up

    has "$VX_IF" || ip link add "$VX_IF" type vxlan id 200 local "$WG_LOCAL" remote "$WG_PEER" dstport 4789 dev "$WG_IF"
    ip link set "$VX_IF" mtu 1500

    has "$BR" || ip link add "$BR" type bridge vlan_filtering 1 vlan_default_pvid 0
    ip link set "$BR" up
    bridge vlan add dev "$BR" vid 200 self 2>/dev/null || true
    ip link set "$VX_IF" master "$BR" up
    bridge vlan del dev "$VX_IF" vid 1 2>/dev/null || true
    bridge vlan add dev "$VX_IF" vid 200            # trunk: VLAN 200 tagged only

    if ! has "$PORT"; then
        ip link add "$PORT" type veth peer name "$HOST_IF" address 02:50:c0:a8:14:68
    fi
    ip link set "$PORT" master "$BR" up
    bridge vlan del dev "$PORT" vid 1 2>/dev/null || true
    bridge vlan add dev "$PORT" vid 200 pvid untagged   # access port
    ip addr replace "$NODE_IP/24" dev "$HOST_IF"
    ip link set "$HOST_IF" up
    for net in 192.168.1.0/24 192.168.10.0/24; do
        ip route replace "$net" via "$GATEWAY" dev "$HOST_IF"
    done
    # Docker sets FORWARD to DROP and br_netfilter would hand bridged frames to it.
    if command -v iptables >/dev/null && ! iptables -C FORWARD -i "$BR" -o "$BR" -j ACCEPT 2>/dev/null; then
        iptables -I FORWARD -i "$BR" -o "$BR" -j ACCEPT 2>/dev/null || true
    fi
}

wait_gateway() {
    for _ in $(seq 1 30); do
        ping -c1 -W2 -I "$HOST_IF" "$GATEWAY" >/dev/null 2>&1 && return 0
        sleep 2
    done
    die "pfSense $GATEWAY does not answer on VLAN 200 (is the server side linked?)"
}

# Edited in place: in containers /etc/hosts is a bind mount and cannot be renamed.
hosts_entry() { # add|remove
    local t; t=$(grep -v '# securepipe$' /etc/hosts || true)
    [ "$1" = add ] && t="$t"$'\n'"192.168.10.40 harbor.lab.local # securepipe"
    printf '%s\n' "$t" > /etc/hosts
}

trust() { # <bundle>
    install -m 644 "$1/lab-rootCA.pem" /usr/local/share/ca-certificates/securepipe-lab-rootCA.crt
    update-ca-certificates >/dev/null 2>&1
    install -d /etc/ssl/certs
    install -m 644 "$1/lab-rootCA.pem" /etc/ssl/certs/lab-rootCA.pem
    install -d -m 755 /etc/rancher/k3s
    install -m 600 "$1/registries.yaml" /etc/rancher/k3s/registries.yaml
    # image pulls go to Harbor's VLAN address, through pfSense
    hosts_entry add
}

k3s_binary() {
    local base="https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION/+/%2B}" tmp
    if [ -x /usr/local/bin/k3s ] && /usr/local/bin/k3s --version | grep -qF "$K3S_VERSION"; then return; fi
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/k3s" "$base/k3s"
    curl -fsSL -o "$tmp/sums" "$base/sha256sum-amd64.txt"
    (cd "$tmp" && grep ' k3s$' sums | sha256sum -c - >/dev/null) || die "k3s checksum mismatch"
    install -m 755 "$tmp/k3s" /usr/local/bin/k3s
    rm -rf "$tmp"
    log "k3s $K3S_VERSION installed (checksum verified)"
}

agent() { # <bundle>
    install -m 600 "$1/token" "$STATE/token"
    local args=(agent --server "https://$SERVER_API:6443" --token-file "$STATE/token"
                --node-ip "$NODE_IP" --flannel-iface "$HOST_IF" --node-name "$NODE_NAME"
                --node-label securepipe.lab/machine=m2)
    if [ -d /run/systemd/system ]; then
        cat > /etc/systemd/system/securepipe-node.service <<EOF
[Unit]
Description=SecurePipe production node (k3s agent on VLAN 200)
After=network-online.target
[Service]
ExecStartPre=/usr/bin/bash $STATE/node.sh up-net
ExecStart=/usr/local/bin/k3s ${args[*]}
Restart=always
RestartSec=5
KillMode=process
Delegate=yes
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
        cat > /etc/systemd/system/securepipe-node-routes.service <<EOF
[Unit]
Description=SecurePipe: routes to the flannel addresses of the server-side nodes
[Service]
Type=oneshot
ExecStart=/usr/bin/bash $STATE/node.sh routes
EOF
        cat > /etc/systemd/system/securepipe-node-routes.timer <<'EOF'
[Unit]
Description=Refresh SecurePipe node routes every 30 seconds
[Timer]
OnBootSec=30
OnUnitActiveSec=30
AccuracySec=2
[Install]
WantedBy=timers.target
EOF
        systemctl daemon-reload
        systemctl enable -q --now securepipe-node.service securepipe-node-routes.timer
        systemctl restart securepipe-node.service
    else
        # containers used for rehearsal have no systemd
        pkill -f '^/usr/local/bin/k3s agent' 2>/dev/null || true
        pkill -f 'node.sh routes' 2>/dev/null || true
        nohup /usr/local/bin/k3s "${args[@]}" > /var/log/securepipe-node.log 2>&1 &
        nohup bash -c "while sleep 30; do bash $STATE/node.sh routes >/dev/null 2>&1; done" >/dev/null 2>&1 &
    fi
}

# The server-side nodes announce their Docker addresses as flannel endpoints.
# Reach each one through its VLAN 200 address; they change after a reboot.
cmd_routes() {
    local kc=/var/lib/rancher/k3s/agent/k3scontroller.kubeconfig  # flannel's identity: may list nodes pair name vip pub
    [ -s "$kc" ] || exit 0
    for pair in $PEERS; do
        name=${pair%%:*} vip=${pair#*:}
        pub=$(/usr/local/bin/k3s kubectl --kubeconfig "$kc" get node "$name" \
            -o jsonpath='{.metadata.annotations.flannel\.alpha\.coreos\.com/public-ip}' 2>/dev/null) || continue
        [ -n "$pub" ] && [ "$pub" != "$vip" ] && ip route replace "$pub/32" via "$vip" dev "$HOST_IF"
    done
}

cmd_up() { # <server-pubkey> <bundle>
    local pub=$1 bundle=$2
    for f in token lab-rootCA.pem registries.yaml; do [ -s "$bundle/$f" ] || die "bundle is missing $f"; done
    need; key >/dev/null
    printf '%s\n' "$pub" > "$STATE/server.pub"
    install -m 755 "$0" "$STATE/node.sh"
    fabric "$pub"; wait_gateway
    log "VLAN 200 reachable: $NODE_IP -> pfSense $GATEWAY"
    trust "$bundle"; k3s_binary; agent "$bundle"
    log "k3s agent started as $NODE_NAME"
}

# Zone isolation as seen from this machine: only Harbor may be reached outside VLAN 200.
cmd_check() {
    local t r bad=0
    for t in "allow Harbor 192.168.10.40 443" "deny Vault 192.168.10.20 8200" \
             "deny GitLab 192.168.10.10 443" "deny SonarQube 192.168.10.30 8080" "deny Dev 192.168.1.50 22"; do
        set -- $t
        if timeout 4 bash -c "</dev/tcp/$3/$4" 2>/dev/null; then r=OPEN; else r=BLOCKED; fi
        { [ "$1" = allow ] && [ $r = OPEN ]; } || { [ "$1" = deny ] && [ $r = BLOCKED ]; } || bad=1
        printf '  %-10s %s:%s %s\n' "$2" "$3" "$4" "$r"
    done
    [ $bad = 0 ] && echo "  zone isolation as designed" || { echo "  zone isolation NOT as designed"; return 1; }
}

cmd_status() {
    wg show "$WG_IF" 2>/dev/null | grep -E 'peer|handshake|transfer' || echo "$WG_IF absent"
    bridge vlan show 2>/dev/null | grep -E "$VX_IF|$PORT" || true
    ip -br addr show "$HOST_IF" 2>/dev/null || true
    pgrep -fa '^/usr/local/bin/k3s agent' >/dev/null && echo "k3s agent: running" || echo "k3s agent: stopped"
}

cmd_down() {
    if [ -d /run/systemd/system ]; then
        systemctl disable -q --now securepipe-node.service securepipe-node-routes.timer 2>/dev/null || true
    fi
    pkill -f '^/usr/local/bin/k3s agent' 2>/dev/null || true
    /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true
    for l in "$PORT" "$VX_IF" "$BR" "$WG_IF"; do ip link del "$l" 2>/dev/null || true; done
    hosts_entry remove
    log "node stopped (state kept in $STATE)"
}

case "${1:-}" in
    pubkey) need; key ;;
    up) cmd_up "${2:?server public key}" "${3:?bundle directory}" ;;
    up-net) fabric "$(cat "$STATE/server.pub")"; wait_gateway ;;
    routes) cmd_routes ;;
    check) cmd_check ;;
    status) cmd_status ;;
    down) cmd_down ;;
    *) die "usage: $0 {pubkey|up SERVER_PUBKEY BUNDLE|routes|check|status|down}" ;;
esac
