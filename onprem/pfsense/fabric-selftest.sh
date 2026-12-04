#!/usr/bin/env bash
# onprem/pfsense/fabric-selftest.sh - prove sp-br-trunk does real 802.1Q.
#
# Deliberately NOT a pfSense test: it puts a temporary Linux trunk port on the
# same bridge with the same tagged-VLAN set pfSense will use, so a PASS means the
# switching fabric is correct and a FAIL points at the fabric rather than at the
# firewall. It proves the three properties the source document relies on:
#   1. hosts in the same VLAN reach each other,
#   2. hosts in different VLANs cannot reach each other at layer 2 (no flooding),
#   3. the only path between zones is the router-on-a-stick - one place to filter.
#
# Every test endpoint is a veth pair: the host end is the bridge port that carries
# the VLAN membership, the peer lives in a namespace and only ever sees frames the
# bridge has already classified. A tap cannot be used for the endpoints because a
# device enslaved to a bridge cannot be moved into another network namespace.
set -uo pipefail

TRUNK_BR=sp-br-trunk
VLANS=(10 100 200)
# Addresses match onprem/vlan-lab/topology.py so the real containers reuse them.
declare -A HOSTIP=( [10]=192.168.1.50 [100]=192.168.10.10 [200]=192.168.20.101 )
declare -A GW=( [10]=192.168.1.1 [100]=192.168.10.1 [200]=192.168.20.1 )
RT_NS=sp-ns-rt
RT_HOST=sp-st-rt           # host end of the trunk veth, tagged member of the bridge
TESTLINKS=("$RT_HOST" sp-st-200b)
TESTNS=("sp-ns-200b" "$RT_NS")

fails=0 oks=0
ok()  { printf 'PASS: %s\n' "$1"; oks=$((oks+1)); }
bad() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
nn()  { local ns="$1"; shift; ip -n "$ns" "$@"; }

cleanup() {
    [ "${SP_KEEP:-0}" = 1 ] && { printf 'SP_KEEP=1: leaving %s and the test namespaces up for inspection\n' "$TRUNK_BR"; return; }
    local v
    for v in "${VLANS[@]}"; do
        ip netns del "sp-ns-$v" 2>/dev/null || true
        ip link del "sp-st-$v" 2>/dev/null || true
    done
    for v in "${TESTLINKS[@]}"; do ip link del "$v" 2>/dev/null || true; done
    for v in "${TESTNS[@]}"; do ip netns del "$v" 2>/dev/null || true; done
}

# access_port <ns> <bridge-side-name> <ip> <vlan> <mac>
access_port() {
    local ns="$1" hostend="$2" ip="$3" vlan="$4" mac="$5"
    ip netns del "$ns" 2>/dev/null || true
    ip link del "$hostend" 2>/dev/null || true
    ip link add "$hostend" type veth peer name tmp-peer
    ip netns add "$ns"
    ip link set tmp-peer netns "$ns"
    ip link set "$hostend" up
    ip link set "$hostend" master "$TRUNK_BR"
    bridge vlan del dev "$hostend" vid 1 >/dev/null 2>&1 || true
    bridge vlan add dev "$hostend" vid "$vlan" pvid untagged
    nn "$ns" link set tmp-peer name eth0
    # Explicit MAC: without it every namespace's eth0 came up with the same
    # administratively-local address, the bridge FDB flapped between ports, and
    # two hosts in one VLAN could never resolve each other.
    nn "$ns" link set eth0 down
    nn "$ns" link set eth0 address "$mac"
    nn "$ns" link set eth0 up
    nn "$ns" link set lo up
    nn "$ns" addr add "$ip/24" dev eth0
}

# unique_mac <vlan> <slot> -> 02:50:00:00:<vlan>:<slot>, locally administered
unique_mac() { printf '02:50:00:00:%02x:%02x\n' "${1:?}" "${2:?}"; }

# `ip -n NS <cmd>` only accepts iproute2 subcommands; `ip -n NS ping` fails with
# "Object ping is unknown", which would make every reachability check below a
# silent false negative. Reaching a host needs ip netns exec.
ping_from() { ip netns exec "$1" ping -c2 -W2 -q "$2" >/dev/null 2>&1; }
show_vlan() { bridge vlan show dev "$1" 2>/dev/null | tail -n +2 | tr -d '\n' | tr -s ' '; }

# vlan_members <dev> -> one "<vid> <flags...>" line per VLAN the port belongs to.
# The text form of `bridge vlan show` cannot be grep'd reliably: "tagged" is a
# substring of "Untagged", and a tagged-only member carries no flag word at all.
vlan_members() {
    bridge -j vlan show dev "$1" 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for entry in data:
    if entry.get("ifname") == "self":
        continue
    for v in entry.get("vlans", []):
        print(v["vlan"], " ".join(v.get("flags") or ["(tagged only)"]))
'
}

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
ip link show "$TRUNK_BR" >/dev/null 2>&1 || { echo "fabric down - run setup-root.sh up first" >&2; exit 1; }
modprobe 8021q 2>/dev/null || true
cleanup
trap cleanup EXIT

# --- three access ports, plus a second host inside VLAN 200 ----------------
for v in "${VLANS[@]}"; do
    access_port "sp-ns-$v" "sp-st-$v" "${HOSTIP[$v]}" "$v" "$(unique_mac "$v" 1)"
done
access_port sp-ns-200b sp-st-200b 192.168.20.102 200 "$(unique_mac 200 2)"

# --- the temporary router-on-a-stick ---------------------------------------
ip link del "$RT_HOST" 2>/dev/null || true
ip netns del "$RT_NS" 2>/dev/null || true
ip link add "$RT_HOST" type veth peer name rt-peer
ip netns add "$RT_NS"
ip link set rt-peer netns "$RT_NS"
ip link set "$RT_HOST" up
ip link set "$RT_HOST" master "$TRUNK_BR"
bridge vlan del dev "$RT_HOST" vid 1 >/dev/null 2>&1 || true
for v in "${VLANS[@]}"; do bridge vlan add dev "$RT_HOST" vid "$v" tagged; done
nn "$RT_NS" link set rt-peer name eth0
nn "$RT_NS" link set eth0 down
nn "$RT_NS" link set eth0 address 02:50:00:00:fe:01
nn "$RT_NS" link set eth0 up
nn "$RT_NS" link set lo up
# `ip -n NS sysctl` is not an ip subcommand; forwarding has to be set through the
# namespace's own sysctl, otherwise the router silently drops every crossed zone.
ip netns exec "$RT_NS" sysctl -w net.ipv4.ip_forward=1 >/dev/null
for v in "${VLANS[@]}"; do
    nn "$RT_NS" link add link eth0 name "eth0.$v" type vlan id "$v" \
        || { bad "could not create 8021q subinterface eth0.$v in $RT_NS"; exit 1; }
    nn "$RT_NS" addr add "${GW[$v]}/24" dev "eth0.$v"
    nn "$RT_NS" link set "eth0.$v" up
done

echo "--- 0. bridge port membership ---"
for v in "${VLANS[@]}"; do printf '    %-9s %s\n' "sp-st-$v" "$(show_vlan "sp-st-$v")"; done
printf '    %-9s %s\n' "$RT_HOST" "$(show_vlan "$RT_HOST")"
echo "    router subinterfaces: $(nn "$RT_NS" -o link show | grep -oE 'eth0\.[0-9]+' | tr '\n' ' ')"

for v in "${VLANS[@]}"; do
    members=$(vlan_members "sp-st-$v")
    count=$(printf %s "$members" | grep -c . || true)
    if [ "$count" = 1 ] && printf %s "$members" | grep -q "^$v .*PVID.*Egress Untagged"; then
        ok "sp-st-$v is a clean access port: exactly VLAN $v, untagged"
    else
        bad "sp-st-$v is not a clean access port (VLAN $v): $members"
    fi
done
trunk=$(vlan_members "$RT_HOST")
missing=0
for v in "${VLANS[@]}"; do
    printf %s "$trunk" | grep -q "^$v (tagged only)$" || missing=1
done
if [ "$missing" = 0 ]; then
    ok "$RT_HOST carries tagged 10/100/200 with no untagged membership"
else
    bad "$RT_HOST is not a clean trunk: $trunk"
fi
if [ "$(nn "$RT_NS" -o link show | grep -c 'eth0\.')" = 3 ]; then
    ok "the trunk port delivers all three VLANs to the router"
else
    bad "the trunk port did not deliver three VLANs"
fi

echo "--- 0b. endpoint MAC uniqueness ---"
# A duplicated MAC inside one VLAN makes the bridge flap its FDB and looks exactly
# like a VLAN-filtering bug, so assert it before blaming the fabric.
macs=""
for ns in sp-ns-10 sp-ns-100 sp-ns-200 sp-ns-200b "$RT_NS"; do
    macs+="$(nn "$ns" -o link show eth0 | grep -oE 'link/ether ([0-9a-f:]{17})' | awk '{print $2}'); $ns"$'\n'
done
printf '%s' "$macs" | sed 's/^/    /'
total=$(printf %s "$macs" | grep -c .)
uniq=$(printf %s "$macs" | awk -F';' '{print $1}' | sort -u | grep -c .)
if [ "$total" = 5 ] && [ "$total" = "$uniq" ]; then
    ok "all $total endpoints have distinct MACs"
else
    bad "MAC check inconclusive: $total endpoints listed, $uniq unique"
fi

echo "--- 1. same-VLAN reachability (no router involved) ---"
if ping_from sp-ns-200 192.168.20.102; then ok "192.168.20.101 -> .102 inside VLAN 200"; else bad "intra-VLAN-200 traffic blocked"; fi

echo "--- 2. cross-VLAN must NOT work at layer 2 ---"
for pair in "10 100" "10 200" "100 200"; do
    set -- $pair
    if ping_from "sp-ns-$1" "${HOSTIP[$2]}"; then
        bad "VLAN $1 -> VLAN $2 reached each other with no router (bridge is leaking)"
    else
        ok "VLAN $1 -> VLAN $2 isolated at layer 2"
    fi
done

echo "--- 3. with the router-on-a-stick as default gateway, zones interconnect ---"
for v in "${VLANS[@]}"; do nn "sp-ns-$v" route add default via "${GW[$v]}" dev eth0 || bad "no default route in VLAN $v"; done
for pair in "10 100" "100 10" "10 200" "100 200" "200 100"; do
    set -- $pair
    if ping_from "sp-ns-$1" "${HOSTIP[$2]}"; then
        ok "VLAN $1 -> VLAN $2 routed through $RT_HOST"
    else
        bad "VLAN $1 -> VLAN $2 not routed via the trunk port"
    fi
done

rx=$(nn "$RT_NS" -s link show eth0 | awk '/RX:/{getline; print $2}')
printf '    frames seen on the trunk: %s\n' "${rx:-0}"
[ "${rx:-0}" -gt 0 ] && ok "the trunk port actually carried the inter-zone frames" || bad "the trunk saw no traffic"

echo
printf 'fabric self-test: %d passed, %d failed\n' "$oks" "$fails"
[ "$fails" = 0 ] || exit 1
