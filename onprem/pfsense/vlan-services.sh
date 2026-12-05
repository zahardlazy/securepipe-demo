#!/usr/bin/env bash
# onprem/pfsense/vlan-services.sh - put the running lab containers on their VLANs.
#
# Each container gets a second interface (spv0) on an access port of sp-br-trunk
# with the address topology.py gives it, and routes to the other two zones via
# the pfSense gateway. The Docker "lab" network stays as it is, so detaching
# returns the lab to its previous behaviour. Where a service does not itself
# listen on the documented port (TLS terminates at "edge"), a small nginx stream
# forwarder shares its network namespace.
#
# Run as root. Re-run "up" after a container or WSL restart.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
BRIDGE=sp-br-trunk
DEV_NS=sp-dev
FRONT_IMAGE=nginx:stable-alpine
CERTS=${SP_CERTS:-/home/starfall/lab-certs}
CI_NAMES="harbor.lab.local vault.lab.local sonarqube.lab.local defectdojo.lab.local k3d-securepipe-serverlb"
NODES="k3d-securepipe-server-0 k3d-securepipe-agent-1-0 k3d-securepipe-agent-2-0 k3d-securepipe-agent-3-0"
# container            port-name       vlan ip
ATTACH="gitlab                  gitlab    100 192.168.10.10
gitlab-runner           ci        100 192.168.10.15
vault                   vault     100 192.168.10.20
sonarqube               security  100 192.168.10.30
dojo-nginx              dojo      100 192.168.10.31
nginx                   harbor    100 192.168.10.40
k3d-securepipe-server-0 k3s       200 192.168.20.100
k3d-securepipe-agent-1-0 k3s-w1   200 192.168.20.101
k3d-securepipe-agent-2-0 k3s-w2   200 192.168.20.102
k3d-securepipe-agent-3-0 k3s-w3   200 192.168.20.103"
FRONTS="gitlab:gitlab security:sonarqube harbor:nginx ci:gitlab-runner"   # conf:container

die() { printf '[vlan] ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '[vlan] %s\n' "$*"; }
gateway() { case "$1" in 10) echo 192.168.1.1 ;; 100) echo 192.168.10.1 ;; 200) echo 192.168.20.1 ;; esac; }
others() { for n in 10:192.168.1.0/24 100:192.168.10.0/24 200:192.168.20.0/24; do [ "${n%%:*}" = "$1" ] || echo "${n#*:}"; done; }
pid_of() { docker inspect -f '{{.State.Pid}}' "$1"; }

# plug <netns-pid> <port-name> <vlan> <ip>
plug() {
    local pid=$1 port="sp-t-$2" vlan=$3 ip=$4 mac
    ip link del "$port" 2>/dev/null || true
    nsenter -t "$pid" -n ip link del spv0 2>/dev/null || true
    mac=$(printf '02:50:%02x:%02x:%02x:%02x' $(echo "$ip" | tr . ' '))
    ip link add "$port" type veth peer name spv0 netns "$pid" address "$mac"
    ip link set "$port" master "$BRIDGE" up
    bridge vlan add dev "$port" vid "$vlan" pvid untagged
    nsenter -t "$pid" -n ip addr add "$ip/24" dev spv0
    nsenter -t "$pid" -n ip link set spv0 up
    for net in $(others "$vlan"); do
        nsenter -t "$pid" -n ip route replace "$net" via "$(gateway "$vlan")" dev spv0
    done
    # pfSense caches ARP for ~20 min and a passive server never talks to it
    # first, so a previous holder of this address would blackhole it.
    nsenter -t "$pid" -n ping -c1 -W2 "$(gateway "$vlan")" >/dev/null || die "no reply from $(gateway "$vlan") on $port"
}

# Nodes resolve harbor.lab.local to the VLAN address, so image pulls cross
# pfSense. /etc/hosts is edited in place: Docker bind-mounts the file.
node_hosts() { # <node> add|remove
    local add=""
    [ "$2" = add ] && add='echo "192.168.10.40 harbor.lab.local # sp-vlan" >> /tmp/h;'
    docker exec "$1" sh -c "grep -v '# sp-vlan' /etc/hosts > /tmp/h; $add cat /tmp/h > /etc/hosts"
}

# Pods (Kyverno among them) resolve harbor.lab.local to the VLAN address too.
pod_dns() { # add|remove
    local k="docker exec -i k3d-securepipe-server-0 kubectl -n kube-system"
    if [ "$1" = add ]; then
        $k apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  harbor.server: |
    harbor.lab.local:53 {
        hosts {
            192.168.10.40 harbor.lab.local
        }
    }
YAML
    else
        $k delete configmap coredns-custom --ignore-not-found </dev/null >/dev/null
    fi
    $k rollout restart deployment/coredns </dev/null >/dev/null
}

# CI job containers resolve these names to the runner's lab address, where the
# "ci" forwarder (front/ci.conf) relays them over the VLANs from 192.168.10.15.
# The names stay, so TLS verification is unchanged. The runner reloads the file.
runner_extra_hosts() { # add|remove
    local cfg=/etc/gitlab-runner/config.toml line="" list ip n
    if [ "$1" = add ]; then
        ip=$(docker inspect -f '{{(index .NetworkSettings.Networks "lab").IPAddress}}' gitlab-runner)
        list=""
        for n in $CI_NAMES; do list="$list${list:+, }\"$n:$ip\""; done
        line="s|^\\( *\\)network_mode = .*|&\\n\\1extra_hosts = [$list] # sp-vlan|"
    fi
    docker exec gitlab-runner sed -i -e '/# sp-vlan$/d' ${line:+-e "$line"} "$cfg"
}

cmd_up() {
    ip link show "$BRIDGE" >/dev/null 2>&1 || die "fabric is down - run setup-root.sh up"
    pgrep -f '^qemu-system-x86_64 -name securepipe-pfsense' >/dev/null || die "pfSense is not running"
    # right after boot the guest and some containers are still starting
    ready=0
    for _ in $(seq 1 60); do
        ip netns del sp-probe 2>/dev/null || true; ip link del sp-t-probe 2>/dev/null || true
        ip netns add sp-probe
        ip link add sp-t-probe type veth peer name spv0 netns sp-probe
        ip link set sp-t-probe master "$BRIDGE" up
        bridge vlan add dev sp-t-probe vid 100 pvid untagged
        ip -n sp-probe addr add 192.168.10.250/24 dev spv0
        ip -n sp-probe link set spv0 up
        ip netns exec sp-probe ping -c1 -W3 192.168.10.1 >/dev/null 2>&1 && ready=1
        ip netns del sp-probe; ip link del sp-t-probe 2>/dev/null || true
        [ "$ready" = 1 ] && break
        sleep 5
    done
    [ "$ready" = 1 ] || die "pfSense does not answer on VLAN 100"
    while read -r name _ _ _; do
        [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" = true ] || die "container $name is not running yet"
    done <<<"$ATTACH"
    while read -r name port vlan ip; do
        plug "$(pid_of "$name")" "$port" "$vlan" "$ip"
        log "$name -> VLAN $vlan $ip"
    done <<<"$ATTACH"
    for f in $FRONTS; do
        docker rm -f "sp-front-${f%%:*}" >/dev/null 2>&1 || true
        mounts=()
        if [ "${f%%:*}" = ci ]; then
            for n in vault sonarqube defectdojo; do
                mounts+=(-v "$CERTS/$n.lab.local.crt:/certs/$n.lab.local.crt:ro" -v "$CERTS/$n.lab.local.key:/certs/$n.lab.local.key:ro")
            done
        fi
        docker run -d --name "sp-front-${f%%:*}" --network "container:${f#*:}" "${mounts[@]}" \
            -v "$HERE/front/${f%%:*}.conf:/etc/nginx/nginx.conf:ro" "$FRONT_IMAGE" >/dev/null
    done
    # developer workstation: a plain namespace, VLAN 10 being its only network
    ip netns del "$DEV_NS" 2>/dev/null || true
    ip link del sp-t-dev 2>/dev/null || true
    ip netns add "$DEV_NS"
    ip link add sp-t-dev type veth peer name spv0 netns "$DEV_NS" address 02:50:c0:a8:01:32
    ip link set sp-t-dev master "$BRIDGE" up
    bridge vlan add dev sp-t-dev vid 10 pvid untagged
    ip -n "$DEV_NS" link set lo up
    ip -n "$DEV_NS" addr add 192.168.1.50/24 dev spv0
    ip -n "$DEV_NS" link set spv0 up
    ip -n "$DEV_NS" route add default via 192.168.1.1
    ip netns exec "$DEV_NS" ping -c1 -W2 192.168.1.1 >/dev/null || die "no reply from 192.168.1.1"
    log "$DEV_NS -> VLAN 10 192.168.1.50"
    for n in $NODES; do node_hosts "$n" add; done
    pod_dns add
    log "k3s nodes and pods resolve harbor.lab.local to 192.168.10.40"
    runner_extra_hosts add
    log "CI jobs reach Harbor, Vault, SonarQube, DefectDojo and the K3s API over the VLANs"
}

cmd_down() {
    for n in $NODES; do node_hosts "$n" remove || true; done
    runner_extra_hosts remove || true
    pod_dns remove || true
    for f in $FRONTS; do docker rm -f "sp-front-${f%%:*}" >/dev/null 2>&1 || true; done
    while read -r _ port _ _; do ip link del "sp-t-$port" 2>/dev/null || true; done <<<"$ATTACH"
    ip link del sp-t-dev 2>/dev/null || true
    ip netns del "$DEV_NS" 2>/dev/null || true
    log "lab services detached from the VLANs"
}

[ "$(id -u)" = 0 ] || die "run as root"
case "${1:-}" in
    up) cmd_up ;;
    down) cmd_down ;;
    *) die "usage: $0 {up|down}" ;;
esac
