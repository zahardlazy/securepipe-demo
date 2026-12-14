#!/usr/bin/env bash
# onprem/multihost/node.sh - turn a second machine into a SecurePipe production node.
#
# Runs as root ON THE NODE (machine 2: Ubuntu, bare metal or WSL2, amd64). It
# does not need Docker. add-node.sh on machine 1 copies it over and calls it;
# running it by hand is only needed for status, check and down.
#
#   sp-wg0      WireGuard tunnel to machine 1 (10.77.0.2 <-> 10.77.0.1). Machine 1
#               dials in, so only UDP 51820 has to reach this machine.
#   sp-vx200    VXLAN inside the tunnel: the far end is a port of machine 1's
#               802.1Q switch (sp-br-trunk), carrying VLAN 200 tagged only.
#   sp-br-trunk vlan_filtering bridge = this machine's switch; VLAN 200 only.
#   sp-v200     this machine's access port on VLAN 200, 192.168.20.104. Leaving
#               VLAN 200 (to 192.168.1.0/24, 192.168.10.0/24) goes through pfSense
#               192.168.20.1. Other traffic (internet, SSH) keeps using the LAN.
#   firewall    the tunnel carries VXLAN and nothing else: no host access to
#               machine 1 over sp-wg0, VXLAN accepted only from inside the tunnel.
#   k3s agent   node sp-node-m2 (topology.py name: k3s-worker-m2), node-ip
#               192.168.20.104, tainted so only workloads that ask for machine 2
#               land here (keeps Kyverno and other system pods on machine 1).
#
#   node.sh pubkey                       print this node's WireGuard public key
#   node.sh up SERVER_PUBKEY BUNDLE_DIR  install and start (bundle: token, CA, registries.yaml)
#   node.sh routes                       refresh routes to the other nodes' flannel addresses
#   node.sh check                        isolation and MTU as seen from this machine
#   node.sh status | down
set -euo pipefail

K3S_VERSION=${K3S_VERSION:-v1.35.5+k3s1}
NODE_IP=192.168.20.104
NODE_MTU=1370
GATEWAY=192.168.20.1
SERVER_API=192.168.20.100
WG_IF=sp-wg0 WG_LOCAL=10.77.0.2 WG_PEER=10.77.0.1 WG_PORT=51820
VX_IF=sp-vx200 BR=sp-br-trunk PORT=sp-t-node HOST_IF=sp-v200
LAB_NETS="192.168.1.0/24 192.168.10.0/24 192.168.20.0/24 10.77.0.0/30"
STATE=/var/lib/securepipe-node
NODE_NAME=${NODE_NAME:-sp-node-m2}
TAINT=securepipe.lab/machine=m2:NoSchedule
# server-side node name -> its VLAN 200 address (onprem/vlan-lab/topology.py)
PEERS="k3d-securepipe-server-0:192.168.20.100 k3d-securepipe-agent-1-0:192.168.20.101 k3d-securepipe-agent-2-0:192.168.20.102 k3d-securepipe-agent-3-0:192.168.20.103"

log() { printf '[node] %s\n' "$*"; }
die() { printf '[node] ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"
has() { ip link show "$1" >/dev/null 2>&1; }
# /run/WSL exists only inside a real WSL distro, not in a container that merely
# shares the WSL kernel (the rehearsal containers on machine 1).
is_wsl() { [ -d /run/WSL ]; }

# Debian/Ubuntu (apt) and Fedora/RHEL/Rocky/Alma (dnf). Package names follow Debian;
# dnf gets the Fedora equivalents.
pkg_install() {
    if command -v apt-get >/dev/null; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" >/dev/null
    elif command -v dnf >/dev/null; then
        local p out=()
        for p in "$@"; do
            case $p in
                iproute2) out+=(iproute) ;; iputils-ping) out+=(iputils) ;; procps) out+=(procps-ng) ;;
                wireguard-go) die "wireguard-go is only needed on WSL" ;;
                *) out+=("$p") ;;
            esac
        done
        dnf install -y -q "${out[@]}" >/dev/null
    else
        die "no apt-get or dnf: install by hand: $*"
    fi
}

need() {
    [ "$(uname -m)" = x86_64 ] || die "only amd64 is supported (this machine: $(uname -m))"
    local missing=()
    command -v wg >/dev/null || missing+=(wireguard-tools)
    command -v bridge >/dev/null || missing+=(iproute2)
    command -v curl >/dev/null || missing+=(curl)
    command -v iptables >/dev/null || missing+=(iptables)
    command -v python3 >/dev/null || missing+=(python3)
    command -v ping >/dev/null || missing+=(iputils-ping)
    command -v pgrep >/dev/null || missing+=(procps)
    if is_wsl; then command -v wireguard-go >/dev/null || missing+=(wireguard-go); fi
    command -v update-ca-certificates >/dev/null || command -v update-ca-trust >/dev/null || missing+=(ca-certificates)
    if [ ${#missing[@]} -gt 0 ]; then
        log "installing ${missing[*]}"
        pkg_install "${missing[@]}"
    fi
    modprobe wireguard 2>/dev/null || true
    modprobe vxlan 2>/dev/null || true
}

# The lab address ranges must not already exist on this machine's own LAN,
# or the routes to pfSense would swallow the WireGuard and SSH traffic to
# machine 1 and cut the tunnel. One overlap is tolerated: a home router on
# 192.168.1.0/24, the lab's Dev zone. This machine only needs one Dev address
# (192.168.1.50, the developer workstation, for ingress replies), so it then
# routes that single host through pfSense instead of the whole /24 - provided
# 192.168.1.50 is not this machine and not the machine 1 it talks to.
preflight_ranges() {
    install -d -m 700 "$STATE"
    local rc=0 ssh_peer=${SSH_CLIENT:-}   # unset when add-node runs it through docker exec
    python3 - "$LAB_NETS" "${ssh_peer%% *}" <<'PY' || rc=$?
import ipaddress, json, subprocess, sys
lab = [ipaddress.ip_network(n) for n in sys.argv[1].split()]
dev, dev_host = ipaddress.ip_network("192.168.1.0/24"), ipaddress.ip_address("192.168.1.50")
peer = sys.argv[2] if len(sys.argv) > 2 else ""
bad, devhit, mine = [], [], set()
for a in json.loads(subprocess.check_output(["ip", "-j", "-4", "addr"])):
    if a["ifname"].startswith("sp-") or a["ifname"] == "lo":
        continue
    for i in a.get("addr_info", []):
        mine.add(ipaddress.ip_address(i["local"]))
        net = ipaddress.ip_interface(f'{i["local"]}/{i["prefixlen"]}').network
        for n in lab:
            if net.overlaps(n):
                (devhit if n == dev else bad).append(f'{a["ifname"]} {net} overlaps {n}')
for r in json.loads(subprocess.check_output(["ip", "-j", "-4", "route"])):
    if r.get("dev", "").startswith("sp-") or r["dst"] == "default":
        continue
    try:
        net = ipaddress.ip_network(r["dst"], strict=False)
    except ValueError:
        continue
    for n in lab:
        if net.overlaps(n):
            (devhit if n == dev else bad).append(f'route {net} dev {r.get("dev")} overlaps {n}')
if devhit and (dev_host in mine or (peer and ipaddress.ip_address(peer) == dev_host)):
    bad.append("192.168.1.50 (the lab's developer workstation) is in use on this LAN")
for b in sorted(set(bad)):
    print("[node] " + b, file=sys.stderr)
sys.exit(1 if bad else 3 if devhit else 0)
PY
    case $rc in
        0) echo net > "$STATE/dev-route" ;;
        3) echo host > "$STATE/dev-route"
           log "this LAN uses 192.168.1.0/24 (the lab's Dev range): routing only 192.168.1.50/32 through pfSense" ;;
        *) die "a lab address range overlaps this machine's network (see above); use another network or router range (docs/multihost.md, Điều kiện)" ;;
    esac
}

key() {
    install -d -m 700 "$STATE"
    [ -s "$STATE/wg.key" ] || (umask 077; wg genkey > "$STATE/wg.key")
    wg pubkey < "$STATE/wg.key"
}

# The tunnel is a cable for VXLAN, not a path into either host.
firewall() {
    iptables -N SP-WG-IN 2>/dev/null || iptables -F SP-WG-IN
    iptables -A SP-WG-IN -p udp --dport 4789 ! -i "$WG_IF" -j DROP
    iptables -A SP-WG-IN -i "$WG_IF" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -p icmp -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -p udp --dport 4789 -j RETURN
    iptables -A SP-WG-IN -i "$WG_IF" -j DROP
    iptables -C INPUT -j SP-WG-IN 2>/dev/null || iptables -I INPUT 1 -j SP-WG-IN
    iptables -C FORWARD -i "$WG_IF" -j DROP 2>/dev/null || iptables -I FORWARD 1 -i "$WG_IF" -j DROP
    # Docker port publishing DNATs in PREROUTING, before INPUT; no TCP over the tunnel at all.
    iptables -t raw -C PREROUTING -i "$WG_IF" -p tcp -j DROP 2>/dev/null \
        || iptables -t raw -I PREROUTING 1 -i "$WG_IF" -p tcp -j DROP
    # Docker, if present, sets FORWARD to DROP and br_netfilter hands bridged frames to it.
    iptables -C FORWARD -i "$BR" -o "$BR" -j ACCEPT 2>/dev/null || iptables -I FORWARD 2 -i "$BR" -o "$BR" -j ACCEPT
}

# WSL "mirrored" networking delivers inbound UDP only to sockets that a Linux
# process binds; the kernel WireGuard socket never sees it (tested on machine 2:
# a Python socket on 51820 received machine 1's packets, kernel sp-wg0 none).
# On WSL the tunnel therefore runs in userspace (wireguard-go): same protocol,
# same keys, a normal socket on 51820. Bare Linux keeps the kernel module.
wg_create() {
    if is_wsl; then
        # replace a kernel interface left by an earlier version, and the old socat relay
        if has "$WG_IF" && ! ip -d link show "$WG_IF" | grep -q ' tun '; then ip link del "$WG_IF"; fi
        if [ -f /etc/systemd/system/securepipe-node-relay.service ]; then
            systemctl disable -q --now securepipe-node-relay.service 2>/dev/null || true
            rm -f /etc/systemd/system/securepipe-node-relay.service; systemctl daemon-reload
        fi
        has "$WG_IF" || WG_I_PREFER_BUGGY_USERSPACE_TO_POLISHED_KMOD=1 wireguard-go "$WG_IF" >/dev/null 2>&1
    else
        has "$WG_IF" || ip link add "$WG_IF" type wireguard
    fi
}

fabric() { # <server-pubkey>
    wg_create
    wg set "$WG_IF" listen-port "$WG_PORT" private-key "$STATE/wg.key" \
        peer "$1" allowed-ips "$WG_PEER/32" persistent-keepalive 15
    ip addr replace "$WG_LOCAL/30" dev "$WG_IF"
    # Fragmenting the outer UDP packets does not survive a real Wi-Fi path
    # (tested: 1400-byte pings to 192.168.20.100 were lost, 1300 passed).
    # Instead this machine's VLAN 200 address gets MTU $NODE_MTU below, so TCP
    # negotiates segments whose encapsulation stays under 1500 bytes:
    # 1370 + 18 (Ethernet + 802.1Q) + 36 (VXLAN/UDP/IP) + 60 (WireGuard) = 1484.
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
    ip link set "$HOST_IF" mtu "$NODE_MTU" up
    local dev_net=192.168.1.0/24
    [ "$(cat "$STATE/dev-route" 2>/dev/null)" = host ] && dev_net=192.168.1.50/32
    for net in "$dev_net" 192.168.10.0/24; do
        ip route replace "$net" via "$GATEWAY" dev "$HOST_IF"
    done
    firewall
}

wait_gateway() {
    for _ in $(seq 1 30); do
        ping -c1 -W2 -I "$HOST_IF" "$GATEWAY" >/dev/null 2>&1 && return 0
        sleep 2
    done
    die "pfSense $GATEWAY does not answer on VLAN 200 (is machine 1 linked? see docs/multihost.md, troubleshooting)"
}

# Edited in place: in containers /etc/hosts is a bind mount and cannot be renamed.
hosts_entry() { # add|remove
    local t; t=$(grep -v '# securepipe$' /etc/hosts || true)
    [ "$1" = add ] && t="$t"$'\n'"192.168.10.40 harbor.lab.local # securepipe"
    printf '%s\n' "$t" > /etc/hosts
}

# Everything a reboot loses; run by "up" and again by the boot unit.
host_settings() {
    # containerd's CRI plugin fails with "too many open files" at the default 128
    sysctl -qw fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=1048576 || true
    hosts_entry add
    # WSL rewrites /etc/hosts at every start unless told not to.
    if is_wsl && ! grep -qE '^\s*generateHosts\s*=\s*false' /etc/wsl.conf 2>/dev/null; then
        if grep -q '^\[network\]' /etc/wsl.conf 2>/dev/null; then
            sed -i '/^\[network\]/a generateHosts=false' /etc/wsl.conf
        else
            printf '\n[network]\ngenerateHosts=false\n' >> /etc/wsl.conf
        fi
        log "WSL: generateHosts=false set in /etc/wsl.conf"
    fi
}

trust() { # <bundle>
    if command -v update-ca-certificates >/dev/null; then
        install -m 644 "$1/lab-rootCA.pem" /usr/local/share/ca-certificates/securepipe-lab-rootCA.crt
        update-ca-certificates >/dev/null 2>&1
    else
        install -m 644 "$1/lab-rootCA.pem" /etc/pki/ca-trust/source/anchors/securepipe-lab-rootCA.pem
        update-ca-trust extract
    fi
    install -d /etc/ssl/certs
    install -m 644 "$1/lab-rootCA.pem" /etc/ssl/certs/lab-rootCA.pem
    install -d -m 755 /etc/rancher/k3s
    install -m 600 "$1/registries.yaml" /etc/rancher/k3s/registries.yaml
}

k3s_binary() {
    local base="https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION/+/%2B}" tmp
    if [ -x /usr/local/bin/k3s ] && /usr/local/bin/k3s --version | grep -qF "$K3S_VERSION"; then
        log "k3s $K3S_VERSION already present"; return
    fi
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/k3s" "$base/k3s"
    curl -fsSL -o "$tmp/sums" "$base/sha256sum-amd64.txt"
    # The checksum file comes from the same GitHub release over HTTPS: this
    # catches a corrupt download, it does not authenticate the publisher.
    (cd "$tmp" && grep ' k3s$' sums | sha256sum -c - >/dev/null) || die "k3s checksum mismatch"
    install -m 755 "$tmp/k3s" /usr/local/bin/k3s
    rm -rf "$tmp"
    log "k3s $K3S_VERSION downloaded (checksum verified)"
}

agent() { # <bundle>
    # A one-time bootstrap token: add-node.sh deletes it on the server once this
    # node is Ready, after which the copy kept here is useless.
    install -m 600 "$1/token" "$STATE/token"
    local args=(agent --server "https://$SERVER_API:6443" --token-file "$STATE/token"
                --node-ip "$NODE_IP" --flannel-iface "$HOST_IF" --node-name "$NODE_NAME"
                --node-label securepipe.lab/machine=m2 --node-taint "$TAINT")
    if [ -d /run/systemd/system ]; then
        cat > /etc/systemd/system/securepipe-node.service <<EOF
[Unit]
Description=SecurePipe production node (k3s agent on VLAN 200)
After=network-online.target
Wants=network-online.target
[Service]
ExecStartPre=/bin/bash $STATE/node.sh up-net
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
ExecStart=/bin/bash $STATE/node.sh routes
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
        # rehearsal containers have no systemd
        pkill -f '^/usr/local/bin/k3s agent' 2>/dev/null || true
        pkill -f 'node.sh routes' 2>/dev/null || true
        nohup /usr/local/bin/k3s "${args[@]}" > /var/log/securepipe-node.log 2>&1 &
        nohup bash -c "while sleep 30; do bash $STATE/node.sh routes >/dev/null 2>&1; done" >/dev/null 2>&1 &
    fi
}

# The server-side nodes announce their Docker addresses as flannel endpoints.
# Reach each one through its VLAN 200 address; they change after a reboot.
cmd_routes() {
    local kc=/var/lib/rancher/k3s/agent/k3scontroller.kubeconfig  # flannel's identity: may list nodes
    local pair name vip pub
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
    need; preflight_ranges; key >/dev/null
    printf '%s\n' "$pub" > "$STATE/server.pub"
    install -m 755 "$0" "$STATE/node.sh"
    fabric "$pub"; wait_gateway
    log "VLAN 200 reachable: $NODE_IP -> pfSense $GATEWAY"
    host_settings; trust "$bundle"; k3s_binary; agent "$bundle"
    log "k3s agent started as $NODE_NAME (taint $TAINT)"
}

# What this machine can reach. Expected: Harbor only outside VLAN 200, nothing
# on machine 1's host through the tunnel, full-size frames across the tunnel.
# add-node.sh first proves each denied service is listening (from its own zone),
# so BLOCKED here means "filtered", not "nobody home".
cmd_check() {
    local t r bad=0
    for t in "allow Harbor 192.168.10.40 443" "deny Vault 192.168.10.20 8200" \
             "deny GitLab 192.168.10.10 443" "deny SonarQube 192.168.10.30 8080" \
             "deny machine-1-host 10.77.0.1 443"; do
        set -- $t
        if timeout 4 bash -c "</dev/tcp/$3/$4" 2>/dev/null; then r=OPEN; else r=BLOCKED; fi
        { [ "$1" = allow ] && [ $r = OPEN ]; } || { [ "$1" = deny ] && [ $r = BLOCKED ]; } || bad=1
        printf '  %-15s %s:%s %s\n' "$2" "$3" "$4" "$r"
    done
    if ping -c2 -W3 -M do -s $((NODE_MTU - 28)) -I "$HOST_IF" "$SERVER_API" >/dev/null 2>&1; then
        echo "  MTU            $NODE_MTU-byte packets to the K3s API across the tunnel: OK"
    else
        echo "  MTU            $NODE_MTU-byte packets to the K3s API across the tunnel: FAIL"; bad=1
    fi
    [ $bad = 0 ] && echo "  isolation and MTU as designed" || { echo "  isolation or MTU NOT as designed"; return 1; }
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
    pkill -f 'node.sh routes' 2>/dev/null || true
    for l in "$PORT" "$VX_IF" "$BR" "$WG_IF"; do ip link del "$l" 2>/dev/null || true; done
    iptables -D INPUT -j SP-WG-IN 2>/dev/null || true
    iptables -F SP-WG-IN 2>/dev/null || true; iptables -X SP-WG-IN 2>/dev/null || true
    iptables -D FORWARD -i "$WG_IF" -j DROP 2>/dev/null || true
    iptables -D FORWARD -i "$BR" -o "$BR" -j ACCEPT 2>/dev/null || true
    iptables -t raw -D PREROUTING -i "$WG_IF" -p tcp -j DROP 2>/dev/null || true
    hosts_entry remove
    rm -f "$STATE/token"
    log "node stopped (WireGuard key kept in $STATE; remove the node on machine 1: kubectl delete node $NODE_NAME)"
}

case "${1:-}" in
    pubkey) need; key ;;
    up) cmd_up "${2:?server public key}" "${3:?bundle directory}" ;;
    up-net) fabric "$(cat "$STATE/server.pub")"; host_settings; wait_gateway ;;
    routes) cmd_routes ;;
    check) cmd_check ;;
    status) cmd_status ;;
    down) cmd_down ;;
    *) die "usage: $0 {pubkey|up SERVER_PUBKEY BUNDLE|routes|check|status|down}" ;;
esac
